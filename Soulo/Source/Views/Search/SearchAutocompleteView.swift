import SwiftUI
import CoreData

struct SearchAutocompleteView: View {
    struct Item: Identifiable, Equatable {
        var destination: SearchDestination?
        let term: String
        let isHistory: Bool
        let id: String

        init(term: String, isHistory: Bool) {
            self.term = term
            self.isHistory = isHistory
            id = term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        }

        init(_ source: SearchDestination) {
            destination = source
            id = "url:" + source.address
            term = source.title
            isHistory = false
        }

        static func results(query: String, history: [String], suggestions: [String], limit: Int) -> [Item] {
            guard limit > 0 else { return [] }
            let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
            var seen = Set<String>()
            var items: [Item] = []
            for (terms, isHistory) in [(history, true), (suggestions, false)] {
                if !isHistory && search.isEmpty { break }
                for term in terms where !term.isEmpty {
                    if isHistory && !search.isEmpty && !term.localizedStandardContains(search) { continue }
                    let item = Item(term: term, isHistory: isHistory)
                    if seen.insert(item.id).inserted { items.append(item) }
                    if items.count == limit { return items }
                }
            }
            return items
        }
    }

    static let rowHeight: CGFloat = 44
    let items: [Item]
    let query: String
    let darkVariant: Bool
    var embedded = false
    let fieldBelow: Bool
    var onSelect: (String) -> Void
    var onFill: ((String) -> Void)?
    let onDelete: (String) -> Void
    var onClear: (() -> Void)?
    var openDestination: ((SearchDestination) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(spacing: 0) {
                    Text(LanguageManager.shared.localizedString("recent_searches"))
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 14)
                        .accessibilityAddTraits(.isHeader)
                    if let onClear { ClearRecentSearchesButton(action: onClear) }
                }
                .foregroundStyle(iconColor)
            }
            ForEach(items) { item in
                row(item)
                if item.id != items.last?.id {
                    Divider()
                        .background(dividerColor)
                        .padding(.leading, 42)
                }
            }
        }
        .background {
            if !embedded {
                let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                shape.fill(.regularMaterial)
                    .environment(\.colorScheme, darkVariant ? .dark : .light)
                    .overlay { shape.strokeBorder(borderColor, lineWidth: 0.5) }
                    .shadow(color: .black.opacity(darkVariant ? 0.24 : 0.10), radius: 14, y: 5)
            }
        }
    }

    // MARK: - Row

    private func row(_ item: Item) -> some View {
        HStack(spacing: 0) {
            Button {
                HapticsManager.light()
                if let source = item.destination { openDestination?(source) }
                else { onSelect(item.term) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: item.destination?.icon ?? (item.isHistory ? "clock.arrow.circlepath" : "magnifyingglass"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(iconColor)
                        .frame(width: 20)
                        .accessibilityHidden(true)

                    if let source = item.destination {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: item.term)
                                .font(.subheadline.weight(.medium)).lineLimit(1).foregroundStyle(textColor)
                            Text(verbatim: source.detail)
                                .font(.caption).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(darkVariant ? Color.white.opacity(0.72) : Color.secondary)
                        }
                    } else { highlightedText(item.term) }

                    Spacer(minLength: 4)
                    if item.destination == nil && embedded {
                        Image(systemName: fieldBelow ? "arrow.turn.down.left" : "arrow.turn.up.left")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(iconColor)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: Self.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(HomePressButtonStyle(scale: 0.98, enabled: darkVariant))
            .accessibilityLabel(item.destination.map { $0.title + ", " + $0.detail } ?? (item.isHistory ? AppAccessibility.formatted("accessibility_recent_search", item.term) : item.term))
            .accessibilityHint(item.destination != nil ? "" :
                LanguageManager.shared.localizedString(embedded ? "accessibility_fill_search_hint" : "accessibility_search_suggestion_hint")
            )
            .accessibilityIdentifier(item.destination.map { "home.search." + $0.kind.rawValue } ?? (item.isHistory ? "home.search.history-item" : "home.search.suggestion-item"))

            if let onFill {
                Button {
                    HapticsManager.light()
                    onFill(item.destination?.address ?? item.term)
                } label: {
                    Image(systemName: fieldBelow ? "arrow.down.left" : "arrow.up.left")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(iconColor)
                        .frame(width: Self.rowHeight, height: Self.rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HomePressButtonStyle(enabled: darkVariant))
                .accessibilityLabel(AppAccessibility.formatted("accessibility_fill_search", item.term))
                .accessibilityHint(LanguageManager.shared.localizedString("accessibility_fill_search_hint"))
                .accessibilityIdentifier("home.search.fill")
            }

            if item.isHistory {
                Button {
                    onDelete(item.term)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(iconColor)
                        .frame(width: Self.rowHeight, height: Self.rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HomePressButtonStyle(enabled: darkVariant))
                .accessibilityLabel(LanguageManager.shared.localizedString("delete"))
                .accessibilityValue(item.term)
                .accessibilityIdentifier("home.search.delete")
            }
        }
    }

    // MARK: - Highlighted text

    /// Highlights the query portion (matches) vs the rest (suggested addition).
    private func highlightedText(_ suggestion: String) -> some View {
        buildHighlightedText(suggestion)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private func buildHighlightedText(_ suggestion: String) -> Text {
        guard let parts = Self.highlightedParts(suggestion, query: query) else {
            return Text(suggestion)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(textColor)
        }

        let prefixText = Text(parts.prefix).font(.system(size: 14)).foregroundColor(addendumColor)
        let middleText = Text(parts.match).font(.system(size: 14, weight: .semibold)).foregroundColor(textColor)
        let suffixText = Text(parts.suffix).font(.system(size: 14)).foregroundColor(addendumColor)
        return prefixText + middleText + suffixText
    }

    static func highlightedParts(_ suggestion: String, query: String) -> (prefix: String, match: String, suffix: String)? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Case conversion can change Unicode length and string storage. Always
        // obtain the range from the same string that will be sliced.
        guard !trimmed.isEmpty, let range = suggestion.range(of: trimmed, options: .caseInsensitive) else { return nil }
        return (String(suggestion[..<range.lowerBound]), String(suggestion[range]), String(suggestion[range.upperBound...]))
    }

    // MARK: - Colors

    private var textColor: Color {
        darkVariant ? Color.white.opacity(0.95) : Color(UIColor.label)
    }

    private var addendumColor: Color {
        darkVariant ? Color.white.opacity(0.55) : Color(UIColor.secondaryLabel)
    }

    private var iconColor: Color {
        darkVariant ? Color.white.opacity(0.55) : Color(UIColor.secondaryLabel)
    }

    private var dividerColor: Color {
        darkVariant ? Color.white.opacity(0.08) : Color(UIColor.separator).opacity(0.3)
    }

    private var borderColor: Color {
        darkVariant ? Color.white.opacity(0.1) : Color(UIColor.separator).opacity(0.3)
    }
}

struct ClearRecentSearchesButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "trash")
                .font(.system(size: 14, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(LanguageManager.shared.localizedString("clear_search_history"))
        .accessibilityIdentifier("home.search.clear-history")
    }
}


struct SearchDestination: Equatable, Sendable {
    enum Kind: String, Sendable { case tab, bookmark, visit }
    let kind: Kind
    let title: String
    let address: String
    let tabID: UUID?

    init?(_ kind: Kind, title: String, address: String, tabID: UUID? = nil) {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()),
              let host = url.host, url.user == nil, url.password == nil else { return nil }
        self.kind = kind
        self.title = title.isEmpty ? host : title
        self.address = address
        self.tabID = tabID
    }
    var icon: String {
        switch kind {
        case .tab: "square.on.square"
        case .bookmark: "bookmark.fill"
        case .visit: "clock.arrow.circlepath"
        }
    }
    @MainActor var detail: String {
        let name = switch kind {
        case .tab: LanguageManager.shared.localizedString("browser_tabs")
        case .bookmark: LibrarySection.bookmarks.tabTitle
        case .visit: LibrarySection.history.tabTitle
        }
        guard let url = URL(string: address), let host = url.host else { return name }
        let port = url.port.map { ":" + String($0) } ?? ""
        return name + " · " + host + port
    }

    // Fetch only display strings. Never materialize favicons or managed objects
    // on the input thread, and never send local matches to a suggestion provider.
    static func libraryMatches(_ query: String, in context: NSManagedObjectContext) async -> [Self] {
        await context.perform {
            func lookup(_ kind: Kind, entity: String, title: String, address: String, date: String) -> [Self] {
                let request = NSFetchRequest<NSDictionary>(entityName: entity)
                request.resultType = .dictionaryResultType
                request.propertiesToFetch = [title, address]
                request.fetchLimit = 6
                request.predicate = NSPredicate(format: "%K != nil AND (%K CONTAINS[cd] %@ OR %K CONTAINS[cd] %@)",
                                                address, title, query, address, query)
                request.sortDescriptors = [NSSortDescriptor(key: date, ascending: false)]
                return ((try? context.fetch(request)) ?? []).compactMap { row in
                    guard let value = row[address] as? String else { return nil }
                    return Self(kind, title: row[title] as? String ?? "", address: value)
                }
            }
            return lookup(.bookmark, entity: "BookmarkRecord", title: "title", address: "urlString", date: "dateAdded")
                + lookup(.visit, entity: "SearchHistoryRecord", title: "keyword", address: "visitedURLString", date: "timestamp")
        }
    }

    static func ranked(_ candidates: [Self]) -> [Self] {
        var seen = Set<String>()
        let priority = [Kind.tab, .bookmark, .visit]
        let distinct = priority.flatMap { kind in
            candidates.filter { $0.kind == kind && seen.insert($0.address).inserted }
        }
        // Leave room for each source, even if many tabs share the search term.
        var result = [Self]()
        for kind in priority {
            if let first = distinct.first(where: { $0.kind == kind }) { result.append(first) }
        }
        if let more = distinct.first(where: { !result.contains($0) }) { result.append(more) }
        return result
    }
}
