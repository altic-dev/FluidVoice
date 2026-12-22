import Foundation
import UserNotifications

enum NotificationService {
    /// What a notification is about, stored in its `userInfo` so a click can be routed.
    enum Payload: Equatable {
        case yearReview(year: Int)
        case aiProcessingFallback
        case commandModeFailure

        init?(userInfo: [AnyHashable: Any]) {
            switch userInfo["kind"] as? String {
            case "yearReview":
                guard let year = userInfo["year"] as? Int else { return nil }
                self = .yearReview(year: year)
            case "aiProcessingFallback": self = .aiProcessingFallback
            case "commandModeFailure": self = .commandModeFailure
            default: return nil
            }
        }

        var userInfo: [AnyHashable: Any] {
            switch self {
            case let .yearReview(year): ["kind": "yearReview", "year": year]
            case .aiProcessingFallback: ["kind": "aiProcessingFallback"]
            case .commandModeFailure: ["kind": "commandModeFailure"]
            }
        }
    }

    enum Permission: Equatable {
        case granted, undetermined, denied

        init(status: UNAuthorizationStatus) {
            switch status {
            case .authorized, .provisional, .ephemeral: self = .granted
            case .notDetermined: self = .undetermined
            default: self = .denied
            }
        }
    }

    static func permission() async -> Permission {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return Permission(status: settings.authorizationStatus)
    }

    static func requestPermission(options: UNAuthorizationOptions) async -> Bool {
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: options)
        } catch {
            DebugLogger.shared.warning("Notification permission request failed: \(error.localizedDescription)", source: "NotificationService")
            return false
        }
    }

    static func yearReviewContent(year: Int) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Your \(year) in FluidVoice is ready"
        content.body = "What made the cut? Play your year out loud."
        content.userInfo = Payload.yearReview(year: year).userInfo
        return content
    }

    static func removeYearReview(identifier: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    static func showAIProcessingFallback(error: String) {
        self.showFailure(
            .aiProcessingFallback,
            title: "AI Enhancement failed",
            subtitle: error,
            body: "Typed raw transcription instead.",
            identifierPrefix: "ai-cleanup-fallback"
        )
    }

    static func showCommandModeFailure(error: String) {
        self.showFailure(
            .commandModeFailure,
            title: "Command Mode needs setup",
            body: error,
            identifierPrefix: "command-mode-failure"
        )
    }

    private static func showFailure(_ payload: Payload, title: String, subtitle: String = "", body: String, identifierPrefix: String) {
        guard SettingsStore.shared.notifyAIProcessingFailures else { return }

        Task {
            switch await self.permission() {
            case .granted: break
            case .undetermined:
                guard await self.requestPermission(options: [.alert, .sound]) else { return }
            case .denied:
                DebugLogger.shared.debug("Skipping \(identifierPrefix) notification because permission is denied", source: "NotificationService")
                return
            }

            let content = UNMutableNotificationContent()
            content.title = title
            content.subtitle = subtitle
            content.body = body
            content.userInfo = payload.userInfo
            _ = await self.send(content, identifier: "\(identifierPrefix)-\(UUID().uuidString)")
        }
    }

    static func send(_ content: UNNotificationContent, identifier: String) async -> Bool {
        do {
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            DebugLogger.shared.warning("Failed to show notification \(identifier): \(error.localizedDescription)", source: "NotificationService")
            return false
        }
    }
}
