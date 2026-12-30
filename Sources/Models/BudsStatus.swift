import Foundation

@Observable
final class BudsStatus: @unchecked Sendable {
    var batteryLeft: Int = 0
    var batteryRight: Int = 0
    private(set) var batteryCase = 0
    private(set) var lastCaseReading: (percent: Int, date: Date?)?
    private(set) var caseCharging = false
    private(set) var isLeftCharging = false
    private(set) var isRightCharging = false
    var settings = Buds4Settings()
    var health = BudsHealth()
    var overheating = false
    /// Last levels from an earbud that has since dropped its link, for example in a closed case.
    private(set) var lastLeft: Int?
    private(set) var lastRight: Int?
    private var caseReadingIsRestored = false
    /// Closing the lid turns off an earbud inside, which then reports nothing.
    private var wentQuietLeft = false
    private var wentQuietRight = false

    /// Where an earbud is, including one that went quiet inside the case.
    func placement(left: Bool) -> Placement {
        (left ? wentQuietLeft : wentQuietRight) ? .inClosedCase : left ? placementLeft : placementRight
    }

    var bothDocked: Bool { placementLeft.isInCase && placementRight.isInCase }
    var docked: Bool { placementLeft.isInCase || placementRight.isInCase }
    var caseLive: Bool { docked && (batteryCase > 0 || caseCharging) }
    var displayedCaseLevel: Int { caseLive ? batteryCase : lastCaseReading?.percent ?? 0 }
    var lidClosed: Bool { placementLeft == .inClosedCase || placementRight == .inClosedCase }
    var caseLabel: String { caseLabel(now: Date()) }
    func caseLabel(now: Date) -> String {
        if caseCharging { return String(localized: "Charging") }
        if caseLive { return batteryCase == 100 ? String(localized: "Full") : lidClosed ? String(localized: "Lid closed") : String(localized: "In range") }
        guard let reading = lastCaseReading else { return String(localized: "No reading") }
        guard let date = reading.date else { return String(localized: "Last reported") }
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 1 { return String(localized: "Just now") }
        if minutes < 60 { return String(localized: "\(minutes) min ago") }
        return minutes < 1440 ? String(localized: "\(minutes / 60) h ago") : String(localized: "\(minutes / 1440) d ago")
    }
    /// A disconnected earbud reports no level, so fall back to its last one.
    func displayedLevel(left: Bool) -> (percent: Int, live: Bool) {
        let level = left ? batteryLeft : batteryRight
        let known = left ? lastLeft : lastRight
        if (left ? placementLeft : placementRight) == .unknown, let known { return (known, false) }
        return (level, true)
    }

    /// Bring back the reading saved by an earlier session. An undated copy with
    /// the same percentage is that reading; a different one is newer.
    func restoreCaseReading(percent: Int, date: Date) {
        guard !docked else { return }
        if let current = lastCaseReading, current.date != nil || current.percent != percent { return }
        lastCaseReading = (percent, date)
        caseReadingIsRestored = true
    }
    var caseHint: String {
        if caseLive { return caseCharging ? String(localized: "The case reports external power.") : String(localized: "Case level reported by a docked earbud.") }
        let hint = String(localized: "Put an earbud inside and open the lid to check case charging.")
        guard let date = lastCaseReading?.date else { return hint }
        let day: Date.FormatStyle.DateStyle = Calendar.current.isDateInToday(date) ? .omitted : .abbreviated
        return String(localized: "Last docked reading: \(date.formatted(date: day, time: .shortened)).") + " " + hint
    }

    /// A worn earbud can repeat the case percentage it saw before removal.
    /// Never advance the timestamp or infer current charging from that copy.
    func updatePower(left: UInt8, right: UInt8, placement: UInt8, caseLevel: UInt8, flags: UInt8,
                     now: Date = Date()) {
        batteryLeft = left <= 100 ? Int(left) : 0
        batteryRight = right <= 100 ? Int(right) : 0
        let before = (left: self.placement(left: true), right: self.placement(left: false))
        placementLeft = Placement(rawValue: Int(placement >> 4)) ?? .unknown
        placementRight = Placement(rawValue: Int(placement & 15)) ?? .unknown
        wentQuietLeft = placementLeft == .unknown && before.left.isInCase
        wentQuietRight = placementRight == .unknown && before.right.isInCase
        if placementLeft != .unknown && batteryLeft > 0 { lastLeft = batteryLeft }
        if placementRight != .unknown && batteryRight > 0 { lastRight = batteryRight }
        isLeftWearing = placementLeft == .wearing
        isRightWearing = placementRight == .wearing
        isLeftCharging = flags & 16 != 0 && !isLeftWearing
        isRightCharging = flags & 4 != 0 && !isRightWearing
        caseCharging = docked && flags & 1 != 0
        let level = (1...100).contains(caseLevel) ? Int(caseLevel) : 0
        batteryCase = docked ? level : 0
        // The case was used elsewhere since the saved reading if a worn earbud disagrees with it.
        let outdated = caseReadingIsRestored && lastCaseReading?.percent != level
        if level > 0 && (docked || lastCaseReading == nil || outdated) {
            lastCaseReading = (level, docked ? now : nil)
            caseReadingIsRestored = false
        }
    }

    /// Wear bits sent with a noise control change: 16 left, 1 right.
    func disagreesWithWear(_ bits: UInt8) -> Bool {
        guard bits & ~17 == 0 else { return false }
        return (bits & 16 != 0) != isLeftWearing || (bits & 1 != 0) != isRightWearing
    }

    /// Ringing is safe only when neither earbud is in an ear.
    var canRing: Bool {
        !isLeftWearing && !isRightWearing && (placementLeft == .notWearing || placementRight == .notWearing)
    }

    var isLeftWearing: Bool = false
    var isRightWearing: Bool = false

    var placementLeft: Placement = .unknown
    var placementRight: Placement = .unknown

    var isCoupled: Bool = false
    var mainConnection: MainConnection = .right

    var ambientSoundEnabled: Bool = false
    var ambientSoundVolume: Int = 0
    var ambientVoiceFocus: Bool = false

    var noiseControlMode: NoiseControlMode = .off

    // Sound & ANC detail settings (Buds3/4 Pro).
    var ancLevel: Int = 0                    // ANC strength, 0-based step
    var ncWithOneEarbud: Bool = false        // allow noise control with one bud
    var ambientCustomEnabled: Bool = false   // customize ambient per side
    var ambientCustomLeft: Int = 1           // 0...4
    var ambientCustomRight: Int = 1          // 0...4
    var ambientTone: Int = 1                 // 0=low,1=mid,2=high
    var detectConversations: Bool = false
    var detectConversationsDuration: Int = 0 // 0=5s,1=10s,2=15s
    var sidetone: Bool = false               // own voice during calls
    var ambientDuringCalls: Bool = false     // call path control

    // Earbud touch controls (Buds3/4 Pro).
    var touchHoldLeft: TouchHoldAction = .noiseControl
    var touchHoldRight: TouchHoldAction = .noiseControl
    var noiseCycleLeft: NoiseControlCycle = .ancAmbient
    var noiseCycleRight: NoiseControlCycle = .ancAmbient

    // About / Diagnostics.
    var softwareVersion: String = ""
    var fitLeft: FitResult = .unknown
    var fitRight: FitResult = .unknown

    enum FitResult: Int, Sendable {
        case bad = 0
        case good = 1
        case failed = 2
        case unknown = 99
    }

    // Connection
    /// Samsung Seamless Connection (Bluetooth multipoint between two hosts).
    var seamlessConnectionEnabled: Bool = false

    var equalizerPreset: EqualizerPreset = .off
    /// Per-band gains for the custom 9-band equalizer (Buds4 Pro). Each band is
    /// a signed value in -10...+10. Index 0 = lowest band, 8 = highest.
    var customEqualizerBands: [Int] = Array(repeating: 0, count: 9)
    var customEqualizerEnabled: Bool = false
    /// Per-preset band curves reported by the device via CUSTOM_EQUALIZE_RECV.
    /// Used to visualise each preset's shape on the graph. Index 0 = Normal,
    /// 1 = Bass Boost, … matching EqualizerPreset (excluding .custom). Each
    /// entry is 9 signed gains. Empty until the device responds.
    var presetEqualizerCurves: [[Int]] = []
    var touchpadLocked: Bool = false

    var deviceColor: DeviceColor = .black

    enum Placement: Int, Sendable {
        case unknown = 0
        case wearing = 1
        case notWearing = 2
        case inCase = 3
        case inClosedCase = 4

        /// Open or closed, the bud is on the charging pins either way.
        var isInCase: Bool { self == .inCase || self == .inClosedCase }
    }

    enum MainConnection: Int, Sendable {
        case right = 0
        case left = 1
    }

    enum DeviceColor: Int, Sendable {
        case black = 0
        case white = 1
        case pink = 2
        case blue = 3
        case gold = 4
        case gray = 5
        case green = 6
        case purple = 7
        case violet = 8
        case silver = 9

        var displayName: String {
            switch self {
            case .black: String(localized: "Black")
            case .white: String(localized: "White")
            case .pink: String(localized: "Pink")
            case .blue: String(localized: "Blue")
            case .gold: String(localized: "Gold")
            case .gray: String(localized: "Gray")
            case .green: String(localized: "Green")
            case .purple: String(localized: "Purple")
            case .violet: String(localized: "Violet")
            case .silver: String(localized: "Silver")
            }
        }
    }
}

extension BudsStatus {
    /// A missing or malformed preset reply is not a flat EQ. Normal is flat
    /// by definition; other built-in curves are shown only when reported.
    var curve: [Int]? {
        if equalizerPreset == .off { return Array(repeating: 0, count: 9) }
        let index = equalizerPreset.rawValue
        let bands = equalizerPreset == .custom ? customEqualizerBands :
            (presetEqualizerCurves.indices.contains(index) ? presetEqualizerCurves[index] : [])
        guard bands.count == 9 else { return nil }
        return bands.map { min(10, max(-10, $0)) }
    }
}

/// Uses a monotonic clock so clock corrections cannot delay automatic refresh.
/// Unsolicited device reports take priority; polling fills in silent periods.
struct BatteryRefreshSchedule {
    static let tick: Duration = .seconds(15)
    private var lastRequest: ContinuousClock.Instant?
    private var lastStatus: ContinuousClock.Instant?

    mutating func recordRequest(at now: ContinuousClock.Instant) { lastRequest = now }
    mutating func recordStatus(at now: ContinuousClock.Instant) { lastStatus = now }

    func shouldPoll(at now: ContinuousClock.Instant, docked: Bool) -> Bool {
        let interval: Duration = docked || lastStatus == nil ? Self.tick : .seconds(45)
        if let lastRequest, now - lastRequest < interval { return false }
        if let lastStatus, now - lastStatus < interval { return false }
        return true
    }
}

/// Notices a control channel that closed without telling the app. Some macOS
/// builds report an open channel as closed from the start, so only a channel
/// that has been seen open can be lost.
struct LinkWatch {
    private var wasOpen = false

    mutating func isLost(open: Bool) -> Bool {
        if open { wasOpen = true }
        return wasOpen && !open
    }
}
