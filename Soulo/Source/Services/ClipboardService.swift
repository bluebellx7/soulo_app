import UIKit
import Foundation

enum ClipboardPromptPreference {
    static let enabledKey = "clipboard_prompt_enabled"
    static let defaultEnabled = true

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? defaultEnabled
    }
}

@MainActor
protocol ClipboardReading {
    var changeCount: Int { get }
    func hasSearchableContent() async -> Bool
    func readText() async -> String?
}

@MainActor
struct SystemClipboardReader: ClipboardReading {
    var changeCount: Int { UIPasteboard.general.changeCount }

    func hasSearchableContent() async -> Bool {
        // Pattern detection does not read the copied text or request permission.
        let patterns = try? await UIPasteboard.general.detectedPatterns(for: [\.probableWebURL, \.number, \.probableWebSearch])
        return patterns?.isEmpty == false
    }

    func readText() async -> String? {
        guard let provider = UIPasteboard.general.itemProviders.first else { return nil }
        let text: String?
        if provider.canLoadObject(ofClass: NSString.self) {
            text = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                    continuation.resume(returning: value as? String)
                }
            }
        } else if provider.canLoadObject(ofClass: NSURL.self) {
            text = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSURL.self) { value, _ in
                    continuation.resume(returning: (value as? URL)?.absoluteString)
                }
            }
        } else {
            text = nil
        }
        return text?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct ClipboardService {

    private static let lastHashKey = "last_clipboard_hash"

    // MARK: - Detect Searchable Content

    static func detectSearchableContent() -> String? {
        guard let raw = UIPasteboard.general.string else { return nil }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 1, trimmed.count <= 200 else { return nil }

        let hash = contentHash(trimmed)
        let lastHash = UserDefaults.standard.string(forKey: lastHashKey)

        guard hash != lastHash else { return nil }

        return trimmed
    }

    // MARK: - Mark As Seen

    static func markAsSeen(_ content: String) {
        let hash = contentHash(content)
        UserDefaults.standard.set(hash, forKey: lastHashKey)
    }

    // MARK: - Private

    private static func contentHash(_ content: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in content.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}
