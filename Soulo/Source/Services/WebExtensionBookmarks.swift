import CoreData
import WebKit

/// Maps the browser extension bookmark tree onto the same library shown by Soulo.
@MainActor
final class WebExtensionBookmarkTree {
    struct Node: Equatable {
        let id: String
        var parent: String?
        var title: String
        var url: String?
        var date: Date? = nil
        var order: Int64 = 0
    }

    static let root = "0"
    static let library = "1"
    private let context: NSManagedObjectContext

    init(context: NSManagedObjectContext) { self.context = context }

    struct Snapshot {
        var nodes: [String: Node]
        var children: [String: [String]]

        func value(_ id: String, recursive: Bool = false) -> [String: Any] {
            var value: [String: Any] = [:]
            guard let node = nodes[id] else { return value }
            value["id"] = node.id
            value["title"] = node.title
            value["url"] = node.url
            value["dateAdded"] = node.date.map { Int64($0.timeIntervalSince1970 * 1000) }
            if let parent = node.parent {
                value["parentId"] = parent
                value["index"] = children[parent]?.firstIndex(of: id) ?? 0
            }
            if recursive, node.url == nil {
                value["children"] = (children[id] ?? []).map { self.value($0, recursive: true) }
            }
            return value
        }
    }

    private struct Records {
        var folders: [String: BookmarkFolderRecord] = [:]
        var links: [String: BookmarkRecord] = [:]

        func assign(_ id: String, parent: UUID?, order: Int64) {
            folders[id]?.parentID = parent
            folders[id]?.sortOrder = order
            links[id]?.folderID = parent
            links[id]?.sortOrder = order
        }
    }

    private func load() throws -> (Snapshot, Records) {
        let root = Self.root, library = Self.library
        var nodes: [String: Node] = [
            root: Node(id: root, title: ""),
            library: Node(id: library, parent: root, title: AppLocalization.string("bookmarks"))
        ]
        var records = Records()
        for folder in try context.fetch(BookmarkFolderRecord.request()) {
            let id = folder.id.uuidString
            records.folders[id] = folder
            nodes[id] = Node(id: id, parent: folder.parentID?.uuidString ?? library,
                             title: folder.title, date: folder.dateAdded, order: folder.sortOrder)
        }
        for item in try context.fetch(BookmarkService.savedRequest()) {
            let id = item.id.uuidString
            records.links[id] = item
            nodes[id] = Node(id: id, parent: item.folderID?.uuidString ?? library,
                             title: item.title, url: item.urlString, date: item.dateAdded, order: item.sortOrder)
        }
        // Keep orphaned or cyclic legacy records reachable from the library root.
        var reachable = Set([root, library])
        for id in nodes.keys where !reachable.contains(id) {
            var path: Set<String> = []
            var cursor = id
            while !reachable.contains(cursor) {
                guard let parent = nodes[cursor]?.parent, nodes[parent]?.url == nil,
                      nodes[parent] != nil, path.insert(cursor).inserted else {
                    nodes[cursor]?.parent = library
                    break
                }
                cursor = parent
            }
            reachable.formUnion(path)
        }
        var children: [String: [String]] = [:]
        for node in nodes.values.sorted(by: {
            if $0.order != $1.order { return $0.order < $1.order }
            if $0.date != $1.date { return ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            return $0.id < $1.id
        }) {
            if let parent = node.parent { children[parent, default: []].append(node.id) }
        }
        return (Snapshot(nodes: nodes, children: children), records)
    }

    func snapshot() throws -> Snapshot { try load().0 }

    func perform(_ operation: String, arguments args: [Any]) throws -> Any? {
        var (tree, records) = try load()
        func node(_ raw: Any?) throws -> Node {
            guard let id = raw as? String, let value = tree.nodes[id] else {
                throw Self.failure("Bookmark not found.")
            }
            return value
        }
        func mutableNode() throws -> Node {
            let value = try node(args.first)
            guard value.id != Self.root, value.id != Self.library else {
                throw Self.failure("The bookmark root cannot be changed.")
            }
            return value
        }
        func destination(_ raw: Any?) throws -> Node {
            let value = try node(raw)
            guard value.id != Self.root, value.url == nil else {
                throw Self.failure("Choose a bookmark folder.")
            }
            return value
        }
        func assign(_ id: String, to parent: String, index: Int?) throws {
            var entries = (tree.children[parent] ?? []).filter { $0 != id }
            let position = index ?? entries.count
            guard position >= 0 else { throw Self.failure("Invalid bookmark position.") }
            entries.insert(id, at: min(position, entries.count))
            for (offset, child) in entries.enumerated() {
                records.assign(child, parent: UUID(uuidString: parent), order: Int64(offset + 1))
            }
        }
        let details = args.last as? [String: Any] ?? [:]
        switch operation {
        case "getTree":
            return [tree.value(Self.root, recursive: true)]
        case "get":
            let ids = args.first as? [String] ?? (args.first as? String).map { [$0] } ?? []
            return try ids.map { tree.value(try node($0).id) }
        case "getChildren":
            return (tree.children[try node(args.first).id] ?? []).map { tree.value($0) }
        case "getSubTree":
            return [tree.value(try node(args.first).id, recursive: true)]
        case "getRecent":
            let count = args.first as? Int ?? 0
            guard count > 0 else { throw Self.failure("Invalid bookmark count.") }
            return tree.nodes.values.filter { $0.url != nil }
                .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
                .prefix(count).map { tree.value($0.id) }
        case "search":
            let query = args.first as? String ?? details["query"] as? String ?? ""
            let words = query.split(whereSeparator: \.isWhitespace)
            return tree.nodes.values.filter { value in
                value.id != Self.root
                    && (details["title"] as? String).map { $0 == value.title } != false
                    && (details["url"] as? String).map { $0 == value.url } != false
                    && words.allSatisfy { value.title.localizedCaseInsensitiveContains($0) ||
                        value.url?.localizedCaseInsensitiveContains($0) == true }
            }.sorted { $0.id < $1.id }.map { tree.value($0.id) }
        default:
            break
        }

        // Mutations are synchronous on the library's main context. Finish any
        // existing edit first so rollback cannot discard another feature's work.
        if context.hasChanges { try context.save() }
        let changedID: String?
        do {
            switch operation {
            case "create":
                let parent = try destination(details["parentId"] ?? Self.library)
                let title = details["title"] as? String ?? ""
                if let raw = details["url"] as? String {
                    let link = BookmarkRecord(title: title, urlString: try Self.bookmarkURL(raw))
                    context.insert(link)
                    changedID = link.id.uuidString
                    records.links[link.id.uuidString] = link
                } else {
                    let folder = BookmarkFolderRecord(title: title)
                    context.insert(folder)
                    changedID = folder.id.uuidString
                    records.folders[folder.id.uuidString] = folder
                }
                if let changedID { try assign(changedID, to: parent.id, index: details["index"] as? Int) }
            case "update":
                let current = try mutableNode()
                if let raw = details["url"] as? String {
                    guard let link = records.links[current.id] else {
                        throw Self.failure("A folder cannot have a URL.")
                    }
                    link.urlString = try Self.bookmarkURL(raw)
                    if raw != current.url { link.faviconData = nil }
                }
                if let title = details["title"] as? String {
                    records.folders[current.id]?.title = title
                    records.links[current.id]?.title = title
                }
                changedID = current.id
            case "move":
                let current = try mutableNode()
                let parent = try destination(details["parentId"] ?? current.parent)
                var ancestor: String? = parent.id
                while let id = ancestor {
                    guard id != current.id else { throw Self.failure("A folder cannot contain itself.") }
                    ancestor = tree.nodes[id]?.parent
                }
                let index = details["index"] as? Int
                if index != nil || parent.id != current.parent {
                    try assign(current.id, to: parent.id, index: index)
                }
                changedID = current.id
            case "remove", "removeTree":
                let current = try mutableNode()
                guard operation == "removeTree" || tree.children[current.id, default: []].isEmpty else {
                    throw Self.failure("The bookmark folder is not empty.")
                }
                var pending = [current.id]
                while let id = pending.popLast() {
                    pending.append(contentsOf: tree.children[id] ?? [])
                    if let item = records.links[id] { context.delete(item) }
                    if let folder = records.folders[id] { context.delete(folder) }
                }
                changedID = nil
            default:
                throw Self.failure("Unsupported bookmark operation.")
            }
            if context.hasChanges { try context.save() }
        } catch {
            context.rollback()
            throw error
        }
        guard let changedID else { return nil }
        tree = try snapshot()
        return tree.value(changedID)
    }

    private static func bookmarkURL(_ raw: String) throws -> String {
        if BookmarkService.isDesktopBrowserPage(raw) { return raw }
        guard let url = URLComponents(string: raw), let scheme = url.scheme?.lowercased(),
              ["http", "https", "ftp"].contains(scheme), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            throw failure("Unsupported or invalid bookmark URL.")
        }
        return raw
    }

    static func failure(_ message: String) -> NSError {
        NSError(domain: "SouloWebExtensionBookmarks", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}

@MainActor
@available(iOS 18.4, *)
final class WebExtensionBookmarks {
    static let portIdentifier = WebExtensionCompatibilityHost.applicationIdentifier + ".bookmarks"
    private struct Subscription {
        let port: WKWebExtension.MessagePort
        let owner: String
    }
    private var subscriptions: [ObjectIdentifier: Subscription] = [:]
    private var context: NSManagedObjectContext?
    private var observer: NSObjectProtocol?
    private var previous: WebExtensionBookmarkTree.Snapshot?

    func handle(_ values: [String: Any]) throws -> Any? {
        guard let operation = values["operation"] as? String,
              let context = BrowserIntentLibrary.shared.context else {
            throw WebExtensionBookmarkTree.failure("The bookmark library is unavailable.")
        }
        return try WebExtensionBookmarkTree(context: context)
            .perform(operation, arguments: values["args"] as? [Any] ?? [])
    }

    func connect(_ port: WKWebExtension.MessagePort, owner: String, completion: @escaping (Error?) -> Void) {
        guard let context = BrowserIntentLibrary.shared.context else {
            completion(WebExtensionBookmarkTree.failure("The bookmark library is unavailable."))
            return
        }
        if self.context !== context {
            stopObserving()
            self.context = context
            previous = try? WebExtensionBookmarkTree(context: context).snapshot()
            observer = NotificationCenter.default.addObserver(forName: .NSManagedObjectContextDidSave,
                                                               object: context, queue: nil) { [weak self] _ in
                Task { @MainActor in self?.publish() }
            }
        }
        let key = ObjectIdentifier(port)
        subscriptions[key] = Subscription(port: port, owner: owner)
        port.disconnectHandler = { [weak self] _ in
            self?.subscriptions.removeValue(forKey: key)
            if self?.subscriptions.isEmpty == true { self?.stopObserving() }
        }
        completion(nil)
    }

    func disconnect(owner: String) {
        for (key, subscription) in subscriptions where subscription.owner == owner {
            subscriptions.removeValue(forKey: key)
            subscription.port.disconnect(throwing: nil)
        }
        if subscriptions.isEmpty { stopObserving() }
    }

    private func stopObserving() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        context = nil
        previous = nil
    }

    private func publish() {
        guard let context, let current = try? WebExtensionBookmarkTree(context: context).snapshot(),
              let old = previous else { return }
        previous = current
        func emit(_ event: String, _ args: [Any]) {
            for subscription in subscriptions.values {
                subscription.port.sendMessage(["event": event, "args": args], completionHandler: nil)
            }
        }
        for value in current.nodes.values where value.parent != nil {
            let id = value.id
            guard let prior = old.nodes[id] else {
                emit("onCreated", [id, current.value(id)])
                continue
            }
            if prior.title != value.title || prior.url != value.url {
                var details = ["title": value.title]
                details["url"] = value.url
                emit("onChanged", [id, details])
            }
            if let parent = value.parent, let oldParent = prior.parent,
               let index = current.children[parent]?.firstIndex(of: id),
               let oldIndex = old.children[oldParent]?.firstIndex(of: id),
               parent != oldParent || (prior.order != value.order && index != oldIndex) {
                emit("onMoved", [id, ["parentId": parent, "index": index,
                                      "oldParentId": oldParent, "oldIndex": oldIndex]])
            }
        }
        for prior in old.nodes.values where current.nodes[prior.id] == nil {
            guard let parent = prior.parent, current.nodes[parent] != nil,
                  let index = old.children[parent]?.firstIndex(of: prior.id) else { continue }
            emit("onRemoved", [prior.id, ["parentId": parent, "index": index,
                                         "node": old.value(prior.id, recursive: true)]])
        }
    }

}

enum WebExtensionBookmarksScript {
    static let javaScript = #"""
    function(chrome, root, manifest, native, setIfMissing, host) {
      const permissions = [...(manifest.permissions || []), ...(manifest.optional_permissions || [])];
      if (!permissions.includes('bookmarks')) return;
      if (typeof chrome.bookmarks?.getTree === 'function') return;
      const bookmarks = chrome.bookmarks || {};
      const listeners = new Map();
      let connection;
      function connect() {
        if (connection || ![...listeners.values()].some(set => set.size)) return;
        try {
          const port = chrome.runtime.connectNative(host + '.bookmarks');
          connection = port;
          port.onMessage.addListener(message => {
            for (const listener of listeners.get(message.event) || []) {
              try { listener(...message.args); } catch (error) { console.error(error); }
            }
          });
          port.onDisconnect.addListener(() => { if (connection === port) connection = undefined; });
        } catch (_) {}
      }
      for (const name of ['onCreated', 'onRemoved', 'onChanged', 'onMoved', 'onChildrenReordered',
                          'onImportBegan', 'onImportEnded']) {
        const callbacks = new Set();
        listeners.set(name, callbacks);
        setIfMissing(bookmarks, name, {
          addListener(callback) { callbacks.add(callback); connect(); },
          removeListener(callback) { callbacks.delete(callback); },
          hasListener(callback) { return callbacks.has(callback); },
          hasListeners() { return !!callbacks.size; }
        });
      }
      let lastError;
      const runtime = chrome.runtime;
      const nativeLastError = Object.getOwnPropertyDescriptor(runtime, 'lastError');
      if (!nativeLastError || nativeLastError.configurable) {
        try {
          Object.defineProperty(runtime, 'lastError', {
            configurable: true,
            get() { return lastError || nativeLastError?.get?.call(runtime) || nativeLastError?.value; }
          });
        } catch (_) {}
      }
      for (const operation of ['getTree', 'getSubTree', 'get', 'getChildren', 'getRecent', 'search',
                               'create', 'update', 'move', 'remove', 'removeTree']) {
        setIfMissing(bookmarks, operation, (...args) => {
          const callback = typeof args.at(-1) === 'function' ? args.pop() : undefined;
          connect();
          const result = native({souloCompatibility: 1, api: 'bookmarks', operation, args})
            .then(reply => {
              if (reply?.error) throw new Error(reply.error);
              return reply?.value;
            });
          if (!callback) return result;
          result.then(callback, error => {
            lastError = {message: error.message};
            try { callback(); } finally { lastError = undefined; }
          });
        });
      }
      setIfMissing(chrome, 'bookmarks', bookmarks);
      if (root.browser && root.browser !== chrome) setIfMissing(root.browser, 'bookmarks', bookmarks);
    }
    """#
}
