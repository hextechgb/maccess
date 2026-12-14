import Foundation
import UserNotifications

/// Tells the person at the Mac when a device takes control.
enum Notifier {
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func connected(_ deviceName: String) {
        let content = UNMutableNotificationContent()
        content.title = "\(deviceName) connected"
        content.body = "This Mac is being viewed and controlled from \(deviceName)."
        let request = UNNotificationRequest(identifier: "deskport.connected", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    static func post(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
