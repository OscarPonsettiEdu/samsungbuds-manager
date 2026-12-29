import Foundation

/// Listening time left, from how fast the lower worn earbud has been draining.
/// Says nothing until it has seen enough. Only the average pace is kept.
struct BatteryEstimate {
    private static let key = "batteryPace.v1"
    private static let minimumTime: TimeInterval = 30 * 60
    private static let minimumDrop = 5
    /// Longer silence means sleep or a lost link, so that time doesn't count.
    private static let maximumGap: TimeInterval = 10 * 60
    private static let plausible = 2.0...60.0

    private struct Session {
        let start: Date
        let level: Int
        let worn: [Bool]
        var last: Date
        var lastLevel: Int
    }

    private var session: Session?
    /// Percent per hour from earlier sessions.
    private let earlier: Double?
    private(set) var pace: Double?
    private var level = 0
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        let saved = defaults?.double(forKey: Self.key) ?? 0
        earlier = Self.plausible.contains(saved) ? saved : nil
        pace = earlier
    }

    mutating func record(left: Int, right: Int, wornLeft: Bool, wornRight: Bool, now: Date = Date()) {
        let worn = [wornLeft, wornRight]
        let levels = zip([left, right], worn).compactMap { $1 ? $0 : nil }
        guard let lowest = levels.min(), (1...100).contains(lowest) else {
            session = nil
            level = 0
            return
        }
        level = lowest
        guard var current = session, current.worn == worn, lowest <= current.lastLevel,
              (0...Self.maximumGap).contains(now.timeIntervalSince(current.last)) else {
            session = Session(start: now, level: lowest, worn: worn, last: now, lastLevel: lowest)
            return
        }
        let dropped = lowest < current.lastLevel
        current.last = now
        current.lastLevel = lowest
        session = current
        // Levels move in whole steps, so only measure when one has just changed.
        let time = now.timeIntervalSince(current.start)
        guard dropped, time >= Self.minimumTime, current.level - lowest >= Self.minimumDrop else { return }
        let measured = Double(current.level - lowest) / (time / 3600)
        guard Self.plausible.contains(measured) else { return }
        let average = earlier.map { $0 * 0.5 + measured * 0.5 } ?? measured
        pace = average
        defaults?.set(average, forKey: Self.key)
    }

    /// Rounded to half hours. Nil when nothing trustworthy can be said.
    var label: String? {
        guard let pace, level > 0 else { return nil }
        let halves = Int((Double(level) / pace * 2).rounded())
        if halves < 2 { return String(localized: "Less than 1 h left") }
        let hours = "\(halves / 2)\(halves % 2 == 1 ? "½" : "")"
        return String(localized: "About \(hours) h left")
    }
}
