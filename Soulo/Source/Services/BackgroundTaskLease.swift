import UIKit

@MainActor protocol BackgroundTaskApplication: AnyObject {
    func beginBackgroundTask(withName name: String?, expirationHandler: (@MainActor @Sendable () -> Void)?) -> UIBackgroundTaskIdentifier
    func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier)
}

extension UIApplication: BackgroundTaskApplication {}

/// One lease per UIKit request. Expiration must release its own identifier
/// synchronously, even if the owner is gone or cancellation needs more time.
@MainActor final class BackgroundTaskLease {
    private let application: BackgroundTaskApplication
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    private init(application: BackgroundTaskApplication) { self.application = application }

    static func begin(_ name: String, using application: BackgroundTaskApplication? = nil,
                      onExpiration: @escaping @MainActor () -> Void = {}) -> BackgroundTaskLease? {
        let lease = BackgroundTaskLease(application: application ?? UIApplication.shared)
        lease.identifier = lease.application.beginBackgroundTask(withName: name) {
            guard lease.end() else { return }
            onExpiration()
        }
        return lease.identifier == .invalid ? nil : lease
    }

    @discardableResult func end() -> Bool {
        guard identifier != .invalid else { return false }
        let value = identifier
        identifier = .invalid
        application.endBackgroundTask(value)
        return true
    }
}
