import AtlasCore
import Foundation
import UserNotifications

enum RiskySkillNotifications {
    static let enabledKey = "notifyRiskyNewSkills"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

  /// Posted when the person taps the notification. `LibraryView` opens the skill’s Security tab.
    static let openSkillNotification = Notification.Name("SkillsAtlasOpenRiskySkill")

    @MainActor private static let delegate = Delegate()

    @MainActor
    static func configure() {
        UNUserNotificationCenter.current().delegate = delegate
    }

    static func requestPermissionIfNeeded() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }

    @MainActor
    static func post(_ candidates: [RiskyNewSkillCandidate]) async {
        guard !candidates.isEmpty, await requestPermissionIfNeeded() else { return }
        let center = UNUserNotificationCenter.current()
        for candidate in candidates {
            let content = UNMutableNotificationContent()
            content.title = "New skill needs a look"
            content.body = "“\(candidate.skillName)” downloads and runs code."
            content.userInfo = ["skillID": candidate.skillID, "locationID": candidate.locationID]
            let request = UNNotificationRequest(
                identifier: "risky-\(candidate.id)",
                content: content,
                trigger: nil
            )
            try? await center.add(request)
        }
    }

    private final class Delegate: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(
            _ center: UNUserNotificationCenter,
            didReceive response: UNNotificationResponse
        ) async {
            let info = response.notification.request.content.userInfo
            guard let skillID = info["skillID"] as? String else { return }
            NotificationCenter.default.post(
                name: openSkillNotification,
                object: nil,
                userInfo: ["skillID": skillID, "locationID": info["locationID"] as? String as Any]
            )
        }

        func userNotificationCenter(
            _ center: UNUserNotificationCenter,
            willPresent notification: UNNotification
        ) async -> UNNotificationPresentationOptions { [.banner, .sound] }
    }
}