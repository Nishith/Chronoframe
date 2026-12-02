#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import Foundation
import UserNotifications

/// App-target implementation of the AppCore `GuardianNotifying` seam. Posts a
/// local user notification when a scrub finds suspected bit rot. Kept in the App
/// target because AppCore must not depend on `ChronoframeApp`; the app already
/// owns the `UNUserNotificationCenter` delegate.
///
/// Stateless, so it is trivially `Sendable` and safe to hand to the off-main-actor
/// Guardian engine path.
struct GuardianUserNotifier: GuardianNotifying {
    func notifyBitRotDetected(libraryName: String, corruptCount: Int) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Guardian found possible bit rot", bundle: .module)
        content.body = corruptCount == 1
            ? String(localized: "1 file in \(libraryName) no longer matches the trusted copy. Your originals were not changed.", bundle: .module)
            : String(localized: "\(corruptCount) files in \(libraryName) no longer match the trusted copy. Your originals were not changed.", bundle: .module)
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "guardian.bitrot.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}

/// Posts "Verify found changes" after a scheduled check found changed or missing files.
extension GuardianUserNotifier: GuardianVerifyNotifying {
    func notifyVerifyFindings(folderName: String, changed: Int, missing: Int) {
        let content = UNMutableNotificationContent()
        content.title = VerifyCopy.notificationTitle
        content.body = VerifyCopy.notificationBody(folderName: folderName, count: changed + missing)
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "verify.findings.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}
