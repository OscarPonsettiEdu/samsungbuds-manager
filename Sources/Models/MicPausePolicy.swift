/// Decides when to pause and resume Mac audio around use of the Buds microphone.
/// Only playback that this feature paused is ever resumed.
struct MicPausePolicy {
    struct Playback: Equatable {
        let app: String
        let playing: Bool
    }

    /// `pauseAgain`: playback resumed moments ago and may not have started yet, so
    /// its state cannot be trusted. Pause first, then inspect.
    enum Step { case none, inspect, pauseAgain, settle }
    enum Command { case pause, play }

    private(set) var microphoneActive = false
    private static let resuming: Duration = .seconds(8)
    private var pausedApp: String?
    private var resumed: (app: String, at: ContinuousClock.Instant)?

    /// `inspect`: the microphone came on, look for playback to pause.
    /// `settle`: it went off and the Buds are back in the music profile.
    mutating func microphone(active: Bool, at now: ContinuousClock.Instant) -> Step {
        guard active != microphoneActive else { return .none }
        microphoneActive = active
        guard active else { return .settle }
        guard let last = resumed, now - last.at < Self.resuming else { return .inspect }
        pausedApp = last.app
        return .pauseAgain
    }

    /// Pausing twice is harmless, so pause even when the player is unknown.
    /// Without knowing what was playing there is nothing safe to resume.
    mutating func inspected(_ playback: Playback?) -> Command? {
        guard microphoneActive else { return nil }
        guard let playback else { return .pause }
        guard playback.playing else { return nil }
        pausedApp = playback.app
        return .pause
    }

    /// A play command reaches whichever app is current. Drop the resume if the
    /// user switched player or already started playback again.
    mutating func settled(_ playback: Playback?, at now: ContinuousClock.Instant) -> Command? {
        guard !microphoneActive, let app = pausedApp else { return nil }
        pausedApp = nil
        guard let playback, playback.app == app, !playback.playing else { return nil }
        resumed = (app, now)
        return .play
    }
}

/// Tells when the Buds microphone is in use, from signals measured on macOS 26:
/// - an app starts recording: seen at once, but its end is not reported reliably;
/// - the Buds input runs: seen up to 4 seconds late, but its end is seen at once.
/// So either one can start a use, and only the input ends it.
struct MicUsage {
    /// macOS restores the music profile 2.3 to 2.6 seconds after recording ends.
    static let releaseDelay: Duration = .milliseconds(2600)
    /// If the input has not been seen running by now, the recording was brief.
    static let confirmDelay: Duration = .seconds(5)
    /// Switching to the call profile stops and restarts a new recording, so the
    /// input going quiet within this time is not the end of a dictation.
    private static let startup: Duration = .seconds(1)

    /// Ask again after `delay` with `check`, unless a newer request replaced it.
    struct Check: Equatable {
        let id: Int
        let delay: Duration
    }

    /// Repeated reports of the same ending arrive within this time.
    private static let repeats: Duration = .milliseconds(500)

    private(set) var active = false
    private var began: ContinuousClock.Instant?
    private var ended: ContinuousClock.Instant?
    private var inputRunning = false
    private var latest = 0

    mutating func appRecording(at now: ContinuousClock.Instant) -> Check? {
        active ? nil : begin(at: now)
    }

    /// `changed`: macOS announced a change. If the input is quiet by the time it is
    /// read, a new recording has just been interrupted by the profile change.
    mutating func input(running: Bool, changed: Bool = false, at now: ContinuousClock.Instant) -> Check? {
        inputRunning = running
        // Another dictation can start before the last one is released.
        let restarted = ended.map { running || (changed && now - $0 > Self.repeats) } ?? false
        if restarted || (!active && (running || changed)) { return begin(at: now) }
        // Nothing to do for a burst at the start: its check is already pending.
        // A short dictation can end before its input was ever seen running.
        guard active, !running, ended == nil, let began, now - began >= Self.startup else { return nil }
        ended = now
        return next(Self.releaseDelay)
    }

    /// The Buds are gone.
    mutating func reset() {
        active = false
        ended = nil
        inputRunning = false
        latest += 1
    }

    private mutating func begin(at now: ContinuousClock.Instant) -> Check {
        active = true
        began = now
        ended = nil
        return next(Self.confirmDelay)
    }

    /// Must not depend on a new Core Audio reading. Those block until about four
    /// seconds after a recording ends, long after the music profile is back.
    mutating func check(_ check: Check) {
        guard active, check.id == latest, !inputRunning else { return }
        active = false
        ended = nil
    }

    private mutating func next(_ delay: Duration) -> Check {
        latest += 1
        return Check(id: latest, delay: delay)
    }
}
