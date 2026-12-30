import Foundation
import UniformTypeIdentifiers

struct WebImageResource: Identifiable, Hashable {
    let url: URL
    let width: Int
    let height: Int
    let title: String

    var id: String { url.absoluteString }
}

struct WebMediaResource: Identifiable, Hashable {
    enum Kind: String {
        case video
        case audio
    }

    enum Delivery: String {
        case direct
        case hls
        case dash
        case youtubeSABR
        case separateTracks
    }

    let kind: Kind
    let url: URL
    let title: String
    let titleIsVerified: Bool
    let posterURL: URL?
    let delivery: Delivery
    let companionAudioURL: URL?
    let sourcePageURL: URL?

    init(
        kind: Kind,
        url: URL,
        title: String,
        posterURL: URL?,
        delivery: Delivery = .direct,
        companionAudioURL: URL? = nil,
        sourcePageURL: URL? = nil,
        titleIsVerified: Bool = false
    ) {
        self.kind = kind
        self.url = url
        self.title = title
        self.titleIsVerified = titleIsVerified
        self.posterURL = posterURL
        self.delivery = delivery
        self.companionAudioURL = companionAudioURL
        self.sourcePageURL = sourcePageURL
    }

    var id: String { "\(kind.rawValue):\(url.absoluteString)" }

    var suggestedFilename: String {
        let decodedPathName = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        let defaultName = title.isEmpty ? (kind == .video ? "Video" : "Audio") : title
        let baseName = delivery == .youtubeSABR
            ? defaultName
            : (decodedPathName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? defaultName
                : decodedPathName)
        return mediaFilename(baseName)
    }

    // A CDN may give a confirmed media resource an opaque file suffix.
    // Never change arbitrary files or a caller's custom download name.
    func mediaFilename(_ name: String) -> String {
        let suffix = (name as NSString).pathExtension.lowercased()
        guard suffix.isEmpty || suffix == "dat" else { return name }
        let stem = (name as NSString).deletingPathExtension
        return "\(stem).\(mediaExtension)"
    }

    private var mediaExtension: String {
        let fallback = kind == .video ? "mp4" : "m4a"
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return fallback
        }
        let mimeValue = components.queryItems?
            .first(where: {
                ["mime", "mime_type", "type", "content-type", "content_type"]
                    .contains($0.name.lowercased())
            })?
            .value?
            .split(separator: ";", maxSplits: 1)
            .first
            .map(String.init)
        let normalizedMIMEValue = mimeValue.map { value in
            if value.contains("/") { return value }
            if let separator = value.firstIndex(where: { $0 == "_" || $0 == "-" }) {
                return "\(value[..<separator])/\(value[value.index(after: separator)...])"
            }
            return value
        }
        if let mime = normalizedMIMEValue?.lowercased(), mime.hasPrefix(kind.rawValue + "/"),
           let filenameExtension = UTType(mimeType: mime)?.preferredFilenameExtension {
            return filenameExtension
        }
        return fallback
    }
}

struct WebLinkResource: Identifiable, Hashable {
    let url: URL
    let title: String

    var id: String { url.absoluteString }
}

struct WebTextResource: Identifiable, Hashable {
    let text: String

    var id: String { text }
}

struct WebColorResource: Identifiable, Hashable {
    let value: String
    let count: Int

    var id: String { value }
}

struct WebDocumentResource: Identifiable, Hashable {
    let url: URL
    let title: String

    var id: String { url.absoluteString }
}

struct WebResourceSnapshot {
    let pageTitle: String
    let pageURL: URL?
    let images: [WebImageResource]
    let videos: [WebMediaResource]
    let configuredVideos: [WebMediaResource]
    let audio: [WebMediaResource]
    let links: [WebLinkResource]
    let textFragments: [WebTextResource]
    let colors: [WebColorResource]
    let documents: [WebDocumentResource]

    static let empty = WebResourceSnapshot(
        pageTitle: "",
        pageURL: nil,
        images: [],
        videos: [],
        audio: [],
        links: [],
        textFragments: [],
        colors: [],
        documents: []
    )

    var isEmpty: Bool {
        images.isEmpty
            && videos.isEmpty
            && audio.isEmpty
            && links.isEmpty
            && textFragments.isEmpty
            && colors.isEmpty
            && documents.isEmpty
    }

    init(
        pageTitle: String,
        pageURL: URL?,
        images: [WebImageResource],
        videos: [WebMediaResource],
        audio: [WebMediaResource],
        links: [WebLinkResource],
        textFragments: [WebTextResource],
        colors: [WebColorResource],
        documents: [WebDocumentResource],
        configuredVideos: [WebMediaResource] = []
    ) {
        self.pageTitle = pageTitle
        self.pageURL = pageURL
        self.images = images
        self.videos = videos
        self.configuredVideos = configuredVideos
        self.audio = audio
        self.links = links
        self.textFragments = textFragments
        self.colors = colors
        self.documents = documents
    }

    init(dictionary: [String: Any]) {
        pageTitle = dictionary["pageTitle"] as? String ?? ""
        pageURL = (dictionary["pageURL"] as? String).flatMap(URL.init(string:))

        images = Self.unique((dictionary["images"] as? [[String: Any]] ?? []).compactMap { value in
            guard let url = Self.webURL(value["url"] as? String) else { return nil }
            return WebImageResource(
                url: url,
                width: Self.integer(value["width"]),
                height: Self.integer(value["height"]),
                title: Self.cleanText(value["title"] as? String)
            )
        }, id: \.id)

        let mediaSourcePageURL = ["http", "https"].contains(pageURL?.scheme?.lowercased() ?? "")
            ? pageURL : nil
        videos = Self.mediaResources(dictionary["videos"], kind: .video, sourcePageURL: mediaSourcePageURL)
        let configuredURLs = Set((dictionary["configuredVideoURLs"] as? [String] ?? []).compactMap(Self.webURL))
        configuredVideos = videos.filter { configuredURLs.contains($0.url) }
        audio = Self.mediaResources(dictionary["audio"], kind: .audio, sourcePageURL: mediaSourcePageURL)

        links = Self.uniqueLinks((dictionary["links"] as? [[String: Any]] ?? []).compactMap { value in
            guard let url = Self.webURL(value["url"] as? String) else { return nil }
            return WebLinkResource(
                url: url,
                title: Self.cleanText(value["title"] as? String)
            )
        })

        textFragments = Self.unique((dictionary["texts"] as? [String] ?? []).compactMap { value in
            let text = Self.cleanText(value)
            return text.isEmpty ? nil : WebTextResource(text: text)
        }, id: \.id)

        colors = Self.unique((dictionary["colors"] as? [[String: Any]] ?? []).compactMap { value in
            guard let color = value["value"] as? String, !color.isEmpty else { return nil }
            return WebColorResource(value: color.uppercased(), count: Self.integer(value["count"]))
        }, id: \.id)

        documents = Self.unique((dictionary["documents"] as? [[String: Any]] ?? []).compactMap { value in
            guard let url = Self.webURL(value["url"] as? String) else { return nil }
            return WebDocumentResource(
                url: url,
                title: Self.cleanText(value["title"] as? String)
            )
        }, id: \.id)
    }

    func mergingMedia(from frame: WebResourceSnapshot) -> WebResourceSnapshot {
        func merged(_ original: [WebMediaResource], _ extra: [WebMediaResource]) -> [WebMediaResource] {
            var values = original
            for resource in extra {
                if let index = values.firstIndex(where: { $0.id == resource.id }) {
                    values[index] = resource
                } else {
                    values.append(resource)
                }
            }
            return values
        }
        return WebResourceSnapshot(
            pageTitle: pageTitle,
            pageURL: pageURL,
            images: images,
            videos: merged(videos, frame.videos),
            audio: merged(audio, frame.audio),
            links: links,
            textFragments: textFragments,
            colors: colors,
            documents: documents,
            configuredVideos: Self.unique(configuredVideos + frame.configuredVideos, id: \.id)
        )
    }

    private static func mediaResources(
        _ rawValue: Any?,
        kind: WebMediaResource.Kind,
        sourcePageURL: URL?
    ) -> [WebMediaResource] {
        unique((rawValue as? [[String: Any]] ?? []).compactMap { value in
            guard let url = webURL(value["url"] as? String) else { return nil }
            return WebMediaResource(
                kind: kind,
                url: url,
                title: cleanText(value["title"] as? String),
                posterURL: webURL(value["poster"] as? String),
                delivery: WebMediaResource.Delivery(
                    rawValue: value["delivery"] as? String ?? ""
                ) ?? inferredDelivery(for: url),
                companionAudioURL: webURL(value["audioURL"] as? String),
                sourcePageURL: sourcePageURL
            )
        }, id: \.id)
    }

    private static func inferredDelivery(for url: URL) -> WebMediaResource.Delivery {
        let value = url.absoluteString.lowercased()
        if value.contains(".m3u8") { return .hls }
        if value.contains(".mpd") { return .dash }
        return .direct
    }

    private static func webURL(_ value: String?) -> URL? {
        guard let value,
              let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    private static func cleanText(_ value: String?) -> String {
        (value ?? "")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func integer(_ value: Any?) -> Int {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        if let value = value as? String { return Int(value) ?? 0 }
        return 0
    }

    private static func unique<Element, ID: Hashable>(
        _ values: [Element],
        id: KeyPath<Element, ID>
    ) -> [Element] {
        var seen = Set<ID>()
        return values.filter { seen.insert($0[keyPath: id]).inserted }
    }

    private static func uniqueLinks(_ values: [WebLinkResource]) -> [WebLinkResource] {
        var seen = Set<String>()
        return values.filter { seen.insert(normalizedLinkKey($0.url)).inserted }
    }

    private static func normalizedLinkKey(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }

        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        if (components.scheme == "https" && components.port == 443)
            || (components.scheme == "http" && components.port == 80) {
            components.port = nil
        }

        var path = components.percentEncodedPath
        if path.isEmpty {
            path = "/"
        } else if path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        components.percentEncodedPath = path
        return components.string ?? url.absoluteString
    }
}

struct WebContextResource: Equatable {
    enum Kind: String {
        case image
        case video
        case audio
        case file

        var allowsDirectDownload: Bool {
            self != .video || VideoPlaybackPreferences.showsWebDownloadControls()
        }
    }

    let kind: Kind
    let url: URL
    let suggestedFilename: String
    let imageAspectRatio: Double?

    init?(dictionary: [String: Any]) {
        guard let rawKind = dictionary["kind"] as? String,
              let kind = Kind(rawValue: rawKind),
              let urlString = dictionary["url"] as? String,
              let url = URL(string: urlString),
              (["http", "https"].contains(url.scheme?.lowercased() ?? "") ||
               (kind == .image && (urlString.hasPrefix("data:image/") || url.scheme == "blob"))) else {
            return nil
        }
        self.kind = kind
        self.url = url
        let filename = (dictionary["filename"] as? String) ?? url.lastPathComponent
        if let mediaKind = WebMediaResource.Kind(rawValue: kind.rawValue),
           (filename as NSString).pathExtension.lowercased() == "dat" {
            suggestedFilename = WebMediaResource(kind: mediaKind, url: url, title: "", posterURL: nil).mediaFilename(filename)
        } else {
            suggestedFilename = filename
        }
        if kind == .image, let ratio = dictionary["imageAspectRatio"] as? Double, ratio.isFinite, ratio > 0 {
            imageAspectRatio = ratio
        } else {
            imageAspectRatio = nil
        }
    }
}

struct WebLinkDomainGroup: Identifiable {
    var id: String { domain }
    let domain: String
    var links: [WebLinkResource]
    static func group(_ links: [WebLinkResource]) -> [Self] {
        var positions: [String: Int] = [:]
        var groups: [Self] = []
        for link in links {
            let domain = link.url.host?.lowercased() ?? link.url.scheme ?? ""
            if let index = positions[domain] { groups[index].links.append(link) }
            else { positions[domain] = groups.count; groups.append(Self(domain: domain, links: [link])) }
        }
        return groups
    }
}
