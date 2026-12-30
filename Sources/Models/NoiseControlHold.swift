/// Keeps the listening mode chosen before the microphone came on.
struct NoiseControlHold {
    let mode: NoiseControlMode
    /// Once only: repeated corrections would be heard as the mode moving around.
    private var corrected = false

    init(_ mode: NoiseControlMode) { self.mode = mode }

    /// Returns true if the mode should be sent again.
    mutating func reported(_ current: NoiseControlMode) -> Bool {
        guard current != mode, !corrected else { return false }
        corrected = true
        return true
    }
}

/// Remembers the mode in use before the Buds changed it on their own. They can
/// switch for a call before the Mac reports that the microphone is on.
struct NoiseControlHistory {
    private static let window: Duration = .seconds(4)
    private var current: NoiseControlMode?
    private var previous: NoiseControlMode?
    private var changed: ContinuousClock.Instant?
    private var requested: NoiseControlMode?

    /// The user picked this mode in MyBuds, so its confirmation is not a surprise.
    mutating func request(_ mode: NoiseControlMode) { requested = mode }

    mutating func report(_ mode: NoiseControlMode, at now: ContinuousClock.Instant) {
        guard mode != current else { return }
        previous = mode == requested ? nil : current
        requested = nil
        current = mode
        changed = now
    }

    func modeBeforeMicrophone(at now: ContinuousClock.Instant) -> NoiseControlMode? {
        guard let previous, let changed, now - changed <= Self.window else { return current }
        return previous
    }
}
