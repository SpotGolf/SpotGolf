import UIKit

/// Takes the silent push CloudKit sends when another golfer saves a pin on the course being
/// played. iCloud sync's own pushes need nothing here: `CKSyncEngine` takes them itself.
@MainActor
final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    /// Set by the app at launch: the delegate is made before the services.
    static var pinShare: PinShareCoordinator?

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        guard CloudKitPinSharing.isPinPush(userInfo), let pinShare = Self.pinShare else {
            completionHandler(.noData)
            return
        }
        Log.pins.notice("A pin was saved on the course: fetching the shared pins")
        Task {
            await pinShare.pushed()
            completionHandler(.newData)
        }
    }
}
