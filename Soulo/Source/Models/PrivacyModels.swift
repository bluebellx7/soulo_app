import Foundation

enum TrackerCategory: String, Codable, CaseIterable, Identifiable {
    case advertising
    case analytics
    case social
    case content
    case unknown

    var id: String { rawValue }

    var title: String {
        switch self {
        case .advertising: return "Advertising"
        case .analytics: return "Analytics"
        case .social: return "Social"
        case .content: return "Content"
        case .unknown: return "Other"
        }
    }

    var systemImage: String {
        switch self {
        case .advertising: return "megaphone.fill"
        case .analytics: return "chart.line.uptrend.xyaxis"
        case .social: return "person.2.fill"
        case .content: return "rectangle.stack.fill"
        case .unknown: return "questionmark.circle.fill"
        }
    }
}

struct TrackerClassification: Codable, Equatable, Hashable {
    let host: String
    let company: String
    let category: TrackerCategory
}

enum TrackerRequestState: String, Codable, Equatable, Hashable {
    case blocked
    case allowedProtectionDisabled
    case allowedOwnedByFirstParty
    case allowedOtherThirdPartyRequest
}

struct TrackerRequest: Codable, Identifiable {
    var urlString: String
    var host: String
    var eTLDplus1: String
    var pageURLString: String
    var ownerName: String
    var entityName: String
    var category: TrackerCategory
    var prevalence: Double?
    var state: TrackerRequestState

    var id: String {
        "\(entityName)|\(host)|\(state.rawValue)"
    }

    var isBlocked: Bool {
        state == .blocked
    }

    var networkNameForDisplay: String {
        entityName.isEmpty ? eTLDplus1 : entityName
    }
}

extension TrackerRequest: Equatable, Hashable {
    static func == (lhs: TrackerRequest, rhs: TrackerRequest) -> Bool {
        lhs.entityName == rhs.entityName
            && lhs.host == rhs.host
            && lhs.state == rhs.state
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(entityName)
        hasher.combine(host)
        hasher.combine(state)
    }
}

struct ResourceObservation: Codable, Equatable {
    var urlString: String
    var resourceType: String
    var pageURLString: String
    var potentiallyBlocked: Bool
}

struct SitePrivacySummary: Codable, Equatable {
    var host: String
    var trackerHostsByCategory: [TrackerCategory: Set<String>] = [:]
    var trackerCompanies: Set<String> = []
    var trackerRequests: Set<TrackerRequest> = []
    var hiddenElementCount: Int = 0
    var httpsUpgradeCount: Int = 0
    var strippedTrackingParameterCount: Int = 0
    var cookieBannerActionCount: Int = 0

    var trackerHostCount: Int {
        let legacyCount = trackerHostsByCategory.values.reduce(0) { $0 + $1.count }
        guard legacyCount == 0 else { return legacyCount }
        return Set(trackerRequests.filter { $0.state != .allowedOtherThirdPartyRequest }.map(\.host)).count
    }

    var detectedTrackerCount: Int {
        trackerRequests.filter { !$0.isBlocked && $0.state != .allowedOtherThirdPartyRequest }.count
    }

    var thirdPartyRequestCount: Int {
        trackerRequests.filter { $0.state == .allowedOtherThirdPartyRequest }.count
    }

    var blockedTrackerCount: Int {
        trackerRequests.filter(\.isBlocked).count
    }

    var protectionCount: Int {
        SafeNumericValue.totalCount([trackerHostCount, hiddenElementCount, httpsUpgradeCount,
            strippedTrackingParameterCount, cookieBannerActionCount])
    }

    static func empty(host: String) -> SitePrivacySummary {
        SitePrivacySummary(host: host)
    }

    enum CodingKeys: String, CodingKey {
        case host
        case trackerHostsByCategory
        case trackerCompanies
        case trackerRequests
        case hiddenElementCount
        case httpsUpgradeCount
        case strippedTrackingParameterCount
        case cookieBannerActionCount
    }

    init(host: String) {
        self.host = host
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        host = try container.decode(String.self, forKey: .host)
        trackerHostsByCategory = try container.decodeIfPresent([TrackerCategory: Set<String>].self, forKey: .trackerHostsByCategory) ?? [:]
        trackerCompanies = try container.decodeIfPresent(Set<String>.self, forKey: .trackerCompanies) ?? []
        trackerRequests = try container.decodeIfPresent(Set<TrackerRequest>.self, forKey: .trackerRequests) ?? []
        hiddenElementCount = try container.decodeIfPresent(Int.self, forKey: .hiddenElementCount) ?? 0
        httpsUpgradeCount = try container.decodeIfPresent(Int.self, forKey: .httpsUpgradeCount) ?? 0
        strippedTrackingParameterCount = try container.decodeIfPresent(Int.self, forKey: .strippedTrackingParameterCount) ?? 0
        cookieBannerActionCount = try container.decodeIfPresent(Int.self, forKey: .cookieBannerActionCount) ?? 0
    }
}

enum BrowserDownloadStatus: String, Codable, Hashable {
    case inProgress
    case paused
    case finished
    case failed
    case canceled
}

struct BrowserDownloadItem: Identifiable, Codable, Equatable {
    enum Transport: String, Codable { case webKit, background, streaming, hls, separated, torrent, ed2k }
    let id: UUID
    var fileName: String
    var sourceURLString: String
    var localPath: String
    var startedAt: Date
    var completedAt: Date?
    var status: BrowserDownloadStatus
    var errorMessage: String
    var progress: Double
    var receivedBytes: Int64
    var expectedBytes: Int64
    var transport: Transport
    var userScriptPolicy: UserScriptDownloadPolicy?
    /// Only regular browsing may consult persistent web cookies after relaunch.
    var hlsUsesPersistentCookies: Bool?
    var backgroundUsesPersistentCookies: Bool?
    var startedInPrivateBrowsing: Bool?
    var originatingPageHost: String?
    var originatingPageURL: URL?
    var pendingForegroundMP4: Bool?
    var requiresOriginalRequest: Bool?

    init(
        id: UUID,
        fileName: String,
        sourceURLString: String,
        localPath: String,
        startedAt: Date,
        completedAt: Date?,
        status: BrowserDownloadStatus,
        errorMessage: String,
        progress: Double = 0,
        receivedBytes: Int64 = 0,
        expectedBytes: Int64 = 0,
        transport: Transport = .webKit,
        userScriptPolicy: UserScriptDownloadPolicy? = nil,
        hlsUsesPersistentCookies: Bool? = nil,
        backgroundUsesPersistentCookies: Bool? = nil,
        startedInPrivateBrowsing: Bool? = nil,
        originatingPageHost: String? = nil,
        originatingPageURL: URL? = nil,
        pendingForegroundMP4: Bool? = nil
    ) {
        self.id = id
        self.fileName = fileName
        self.sourceURLString = sourceURLString
        self.localPath = localPath
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.status = status
        self.errorMessage = errorMessage
        self.progress = progress
        self.receivedBytes = receivedBytes
        self.expectedBytes = expectedBytes
        self.transport = transport
        self.userScriptPolicy = userScriptPolicy
        self.hlsUsesPersistentCookies = hlsUsesPersistentCookies
        self.backgroundUsesPersistentCookies = backgroundUsesPersistentCookies
        self.startedInPrivateBrowsing = startedInPrivateBrowsing
        self.originatingPageHost = originatingPageHost
        self.originatingPageURL = originatingPageURL
        self.pendingForegroundMP4 = pendingForegroundMP4
    }

    private enum CodingKeys: String, CodingKey {
        case id, fileName, sourceURLString, localPath, startedAt, completedAt, status
        case errorMessage, progress, receivedBytes, expectedBytes, transport, userScriptPolicy, hlsUsesPersistentCookies
        case backgroundUsesPersistentCookies, startedInPrivateBrowsing, originatingPageHost, originatingPageURL, pendingForegroundMP4, requiresOriginalRequest
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        fileName = try container.decode(String.self, forKey: .fileName)
        sourceURLString = try container.decode(String.self, forKey: .sourceURLString)
        localPath = try container.decode(String.self, forKey: .localPath)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
        status = try container.decode(BrowserDownloadStatus.self, forKey: .status)
        errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage) ?? ""
        progress = try container.decodeIfPresent(Double.self, forKey: .progress) ?? (status == .finished ? 1 : 0)
        receivedBytes = try container.decodeIfPresent(Int64.self, forKey: .receivedBytes) ?? 0
        expectedBytes = try container.decodeIfPresent(Int64.self, forKey: .expectedBytes) ?? 0
        transport = try container.decodeIfPresent(Transport.self, forKey: .transport) ?? .webKit
        userScriptPolicy = try container.decodeIfPresent(UserScriptDownloadPolicy.self, forKey: .userScriptPolicy)
        hlsUsesPersistentCookies = try container.decodeIfPresent(Bool.self, forKey: .hlsUsesPersistentCookies)
        backgroundUsesPersistentCookies = try container.decodeIfPresent(Bool.self, forKey: .backgroundUsesPersistentCookies)
        startedInPrivateBrowsing = try container.decodeIfPresent(Bool.self, forKey: .startedInPrivateBrowsing)
        originatingPageHost = try container.decodeIfPresent(String.self, forKey: .originatingPageHost)
        originatingPageURL = try container.decodeIfPresent(URL.self, forKey: .originatingPageURL)
        pendingForegroundMP4 = try container.decodeIfPresent(Bool.self, forKey: .pendingForegroundMP4)
        requiresOriginalRequest = try container.decodeIfPresent(Bool.self, forKey: .requiresOriginalRequest)
    }

    var localURL: URL {
        URL(fileURLWithPath: localPath)
    }

    var copyableDownloadLink: String? {
        guard let url = URL(string: sourceURLString), let scheme = url.scheme?.lowercased(),
              url.user == nil, url.password == nil else { return nil }
        switch scheme {
        case "http", "https": guard url.host?.isEmpty == false else { return nil }
        case "magnet": guard transport == .torrent else { return nil }
        case "ed2k": guard transport == .ed2k else { return nil }
        default: return nil
        }
        // Preserve the original query and escaping of signed media links.
        return sourceURLString
    }

    var canRetryDownload: Bool {
        guard status == .failed, requiresOriginalRequest != true else { return false }
        switch transport {
        case .ed2k, .torrent: return true
        case .webKit, .background, .hls: return copyableDownloadLink != nil
        case .streaming, .separated:
            // Recover both tracks from the original page, never save the
            // watch page or an isolated video track as a complete movie.
            return copyableDownloadLink != nil && failedSourcePageURL != nil
        }
    }

    var failedSourcePageURL: URL? {
        guard status == .failed, startedInPrivateBrowsing == false else { return nil }
        let resource = WebVideoHistoryEntry.webURL(URL(string: sourceURLString))
        if let page = WebVideoHistoryEntry.webURL(originatingPageURL), page != resource { return page }
        // Older streaming records can contain a canonical YouTube watch URL
        // as their source. Other missing origins cannot be recovered from a file URL.
        guard transport == .streaming || transport == .hls, let resource else { return nil }
        return WebResourceMediaService.youtubeCanonicalURL(for: resource)
    }
}
