import Foundation

/// Evaluates fresh device readings only; absent values cannot arm or rearm an alert.
struct LowBatteryAlertPolicy {
    enum Part: Hashable {
        case left, right, chargingCase
    }

    struct Reading {
        let part: Part
        let percent: Int
        let charging: Bool
    }

    static let lowLevel = 15
    private static let recoveredLevel = 20
    private var alerted: Set<Part> = []

    mutating func evaluate(_ readings: [Reading]) -> [Reading] {
        readings.filter { reading in
            // The protocol currently represents a missing percentage as 0.
            guard (1...100).contains(reading.percent) else { return false }
            if reading.percent >= Self.recoveredLevel { alerted.remove(reading.part) }
            guard !reading.charging, reading.percent <= Self.lowLevel else { return false }
            return alerted.insert(reading.part).inserted
        }
    }
}

/// Two friendly reminders: both earbuds are charged, or one was left out of the
/// case. Each comes once, and only from what was seen during this connection.
struct EarbudReminderPolicy {
    enum Reminder: Equatable { case charged, leftOut(left: Bool) }

    static let patience: TimeInterval = 10 * 60
    private var sawCharging = false
    private var loose: (left: Bool, since: Date, told: Bool)?
    /// Every connection has its own status object.
    private weak var connection: BudsStatus?

    mutating func evaluate(_ status: BudsStatus, now: Date = Date()) -> Reminder? {
        // Nobody knows where the earbuds were while disconnected, so start over.
        if connection !== status {
            self = EarbudReminderPolicy()
            connection = status
        }
        if status.isLeftCharging && (1..<100).contains(status.batteryLeft)
            || status.isRightCharging && (1..<100).contains(status.batteryRight) { sawCharging = true }
        if !status.docked { sawCharging = false }

        // Closing the lid silences the earbud inside; it is still there.
        let left = status.placement(left: true), right = status.placement(left: false)
        if left == .notWearing && right.isInCase { track(left: true, now) }
        else if right == .notWearing && left.isInCase { track(left: false, now) }
        else { loose = nil }

        if sawCharging, status.bothDocked, status.batteryLeft == 100, status.batteryRight == 100 {
            sawCharging = false
            return .charged
        }
        if let current = loose, !current.told, now.timeIntervalSince(current.since) >= Self.patience {
            loose?.told = true
            return .leftOut(left: current.left)
        }
        return nil
    }

    private mutating func track(left: Bool, _ now: Date) {
        if loose?.left != left { loose = (left, now, false) }
    }
}
