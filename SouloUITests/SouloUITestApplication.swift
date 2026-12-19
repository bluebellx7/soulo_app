import Foundation
import Speech

/// Physical acceptance uses a separately signed app, leaving the user's
/// installed browser and its data outside the automation target.
enum SouloUITestApplication {
    static var bundleIdentifier: String {
        ProcessInfo.processInfo.environment["SOULO_TEST_APP_BUNDLE_ID"] ?? "com.dkluge.Soulo"
    }

    static var supportsVideoCaptions: Bool {
        get async {
            guard #available(iOS 26, *), SpeechTranscriber.isAvailable else { return false }
            return await !SpeechTranscriber.supportedLocales.isEmpty
        }
    }
}
