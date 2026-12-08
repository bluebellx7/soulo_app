import ActivityKit
import Foundation

@available(iOS 16.2, *)
struct SouloDownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        enum Phase: String, Codable, Hashable, Sendable {
            case downloading, saving, requiresForeground, paused, finished, failed, canceled
        }

        let phase: Phase
        let taskCount: Int
        let percent: Int?
        var receivedBytes: Int64? = nil
    }

    let startedAt: Date
}
