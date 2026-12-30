import Foundation
import UserNotifications

/// Local Mac notifications. No identifiers, logs, or battery data leave the app.
@Observable
@MainActor
final class LowBatteryAlerts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = LowBatteryAlerts()
    private static let preferenceKey = "lowBatteryAlertsEnabled"
    private static let notificationID = "budspanel.low-battery"
    private static let reminderID = "budspanel.reminder"
    private var policy = LowBatteryAlertPolicy()
    private var reminders = EarbudReminderPolicy()
    private(set) var enabled = UserDefaults.standard.bool(forKey: preferenceKey)
    private(set) var isRequestingPermission = false
    private(set) var permissionDenied = false

    func setEnabled(_ value: Bool) {
        guard !isRequestingPermission else { return }
        let center = UNUserNotificationCenter.current()
        if !value {
            saveEnabled(false)
            policy = LowBatteryAlertPolicy()
            reminders = EarbudReminderPolicy()
            permissionDenied = false
            let all = [Self.notificationID, Self.reminderID]
            center.removePendingNotificationRequests(withIdentifiers: all)
            center.removeDeliveredNotifications(withIdentifiers: all)
            return
        }
        isRequestingPermission = true
        permissionDenied = false
        Task { @MainActor in
            defer { isRequestingPermission = false }
            let granted = (try? await center.requestAuthorization(options: [.alert])) == true
            saveEnabled(granted)
            permissionDenied = !granted
        }
    }

    func receive(_ status: BudsStatus) {
        guard enabled else { return }
        switch reminders.evaluate(status) {
        case .charged:
            deliver(Self.reminderID, title: String(localized: "Earbuds charged"), body: String(localized: "Both earbuds are at 100%."))
        case .leftOut(let left):
            deliver(Self.reminderID, title: left ? String(localized: "Your left earbud isn’t in the case") : String(localized: "Your right earbud isn’t in the case"),
                    body: String(localized: "Put it back to keep it charged."))
        case nil: break
        }
        var readings: [LowBatteryAlertPolicy.Reading] = [
            .init(part: .left, percent: status.batteryLeft, charging: status.isLeftCharging),
            .init(part: .right, percent: status.batteryRight, charging: status.isRightCharging)
        ]
        // A case percentage reported without a docked bud can be historical.
        if status.caseLive {
            readings.append(.init(part: .chargingCase, percent: status.batteryCase,
                                  charging: status.caseCharging))
        }
        let low = policy.evaluate(readings)
        guard !low.isEmpty else { return }
        deliver(Self.notificationID, title: String(localized: "Galaxy Buds battery low"), body: low.map { reading in
            let part = switch reading.part {
            case .left: String(localized: "Left earbud")
            case .right: String(localized: "Right earbud")
            case .chargingCase: String(localized: "Charging case")
            }
            return "\(part): \(reading.percent.formatted(.percent.scale(1)))"
        }.joined(separator: "\n"))
    }

    private func deliver(_ id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        Task { @MainActor in
            guard enabled else { return }
            do { try await center.add(request) }
            catch { DiagnosticsLog.shared.log("battery notification could not be delivered") }
            if !enabled { center.removeDeliveredNotifications(withIdentifiers: [id]) }
        }
    }

    // Banner and Notification Center, but no sound; the user can opt out in macOS.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    private func saveEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: Self.preferenceKey)
    }
}
