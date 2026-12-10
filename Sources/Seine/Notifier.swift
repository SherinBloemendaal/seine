import AppKit
import Foundation
import UserNotifications

/// The system notifications: a new device on the network, a favourite that went offline.
///
/// Notifications need an app bundle. A build that is run without one (`swift run`) has no
/// notification centre, so every call is then a no-op.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private static let newDeviceCategory = "new-device"
    private static let viewAction = "view"
    private static let markKnownAction = "mark-known"

    private let isAvailable = Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    /// Opens the device with this id in the main window.
    var view: ((String) -> Void)?
    var markKnown: ((String) -> Void)?

    private var center: UNUserNotificationCenter? {
        isAvailable ? .current() : nil
    }

    func start() {
        guard let center else { return }
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.newDeviceCategory,
                actions: [
                    UNNotificationAction(identifier: Self.viewAction, title: L("View"), options: [.foreground]),
                    UNNotificationAction(identifier: Self.markKnownAction, title: L("Mark as Known")),
                ],
                intentIdentifiers: []
            ),
        ])
    }

    func authorizationStatus() async -> UNAuthorizationStatus? {
        await center?.notificationSettings().authorizationStatus
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        guard let center else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// Tells what a finished scan changed, as far as the settings ask for it.
    func report(_ outcome: ScanOutcome, settings: AppSettings) {
        guard let center else { return }
        Task {
            guard await requestAuthorization() else { return }
            if settings.notifiesNewDevice {
                for device in outcome.newDevices {
                    let content = UNMutableNotificationContent()
                    content.title = String(format: L("New device on %@"), outcome.networkName)
                    let joined = String(format: L("%@ (%@) has connected."), device.displayName, device.address.description)
                    content.body = device.hasPrivateAddress ? joined + " " + L("It uses a private MAC address.") : joined
                    content.categoryIdentifier = Self.newDeviceCategory
                    content.userInfo = ["device": device.id]
                    content.sound = .default
                    try? await center.add(UNNotificationRequest(identifier: "new:" + device.id, content: content, trigger: nil))
                }
            }
            // These were chosen per device, or by the setting for favourites, when the scan ended.
            for device in outcome.wentOffline {
                let content = UNMutableNotificationContent()
                content.title = String(format: L("%@ is offline"), device.displayName)
                content.body = String(format: L("It no longer answers on %@ (%@)."), outcome.networkName, device.address.description)
                content.userInfo = ["device": device.id]
                try? await center.add(UNNotificationRequest(identifier: "offline:" + device.id, content: content, trigger: nil))
            }
            for device in outcome.cameOnline {
                let content = UNMutableNotificationContent()
                content.title = String(format: L("%@ is online"), device.displayName)
                content.body = String(format: L("It answers on %@ (%@)."), outcome.networkName, device.address.description)
                content.userInfo = ["device": device.id]
                try? await center.add(UNNotificationRequest(identifier: "online:" + device.id, content: content, trigger: nil))
            }
            for change in outcome.addressChanged {
                let content = UNMutableNotificationContent()
                content.title = String(format: L("%@ has a new IP address"), change.device.displayName)
                content.body = String(format: L("It moved from %@ to %@."), change.previous.description, change.device.address.description)
                content.userInfo = ["device": change.device.id]
                try? await center.add(UNNotificationRequest(identifier: "address:" + change.device.id, content: content, trigger: nil))
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = response.notification.request.content.userInfo["device"] as? String else { return }
        let action = response.actionIdentifier
        await MainActor.run {
            if action == Self.markKnownAction {
                markKnown?(id)
            } else {
                view?(id)
            }
        }
    }
}
