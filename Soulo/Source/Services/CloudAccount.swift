import Foundation

/// Identity notifications also arrive when Drive becomes unavailable. Bind
/// one local archive, compare the opaque objects, and keep its original scope
/// even when Foundation would encode the same identity differently later.
enum CloudAccount: Equatable {
    case ready(String)
    case unavailable
    case needsReview
    case changed

    private static let archiveKey = "soulo.data.accountToken"
    static let scopeKey = "soulo.data.account"

    static func current(bind: Bool = false) -> Self {
        evaluate(FileManager.default.ubiquityIdentityToken as? NSObject, defaults: .standard, bind: bind)
    }

    static func evaluate(_ token: NSObject?, defaults: UserDefaults, bind: Bool) -> Self {
        guard let token else { return .unavailable }
        if let archive = defaults.data(forKey: archiveKey) {
            if token is NSSecureCoding, let previous = try? NSKeyedUnarchiver.unarchivedObject(
                ofClasses: [type(of: token), NSString.self, NSData.self, NSUUID.self, NSNumber.self],
                from: archive
            ) as? NSObject {
                guard previous.isEqual(token) else { return .changed }
            } else {
                // The API guarantees NSCoding, not NSSecureCoding. Never
                // deserialize arbitrary classes or infer a change from bytes.
                guard let current = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false),
                      archive == current else { return .needsReview }
            }
            return .ready(CloudIdentity.hash(archive))
        }
        guard bind, let archive = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false) else {
            return .unavailable
        }
        let scope = CloudIdentity.hash(archive)
        // Migrate the legacy digest only if it belongs to this account.
        if let old = defaults.string(forKey: scopeKey) ?? defaults.string(forKey: "soulo.bookmarks.lastCloudAccount"),
           old != scope { return .needsReview }
        defaults.set(archive, forKey: archiveKey)
        return .ready(scope)
    }

    static func unbind(_ defaults: UserDefaults) {
        defaults.removeObject(forKey: archiveKey)
        defaults.removeObject(forKey: scopeKey)
        defaults.removeObject(forKey: "soulo.bookmarks.lastCloudAccount")
    }
}
