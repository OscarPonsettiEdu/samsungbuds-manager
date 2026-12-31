import Foundation

/// Bluetooth drops the Buds to call quality while their microphone is in use.
/// This pauses Mac audio for that time, then resumes what it paused.
@Observable
@MainActor
final class MicPause {
    static let shared = MicPause()
    private static let preferenceKey = "pauseAudioWhileMicActive"

    private(set) var enabled = UserDefaults.standard.bool(forKey: preferenceKey)
    @ObservationIgnored private var microphone: BudsMicrophone?
    @ObservationIgnored var session: MicPauseSession?
    /// Also called with false when the option itself changes.
    @ObservationIgnored var onMicrophone: (@MainActor (Bool) -> Void)?
    /// True if an app keeps the Buds in call quality without recording.
    @ObservationIgnored var onHeld: (@MainActor (Bool) -> Void)?

    func startIfEnabled() {
        guard enabled, microphone == nil else { return }
        let microphone = BudsMicrophone()
        self.microphone = microphone
        let changes = microphone.changes
        let session = MicPauseSession()
        self.session = session
        Task.detached(priority: .userInitiated) {
            for await change in changes {
                await session.handle(change)
                if case .playback = change { continue }
                await MicPause.shared.onHeld?(change == .held)
                if change == .held { continue }
                await MicPause.shared.onMicrophone?(change == .on)
            }
            await session.finish()
        }
        microphone.start()
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        UserDefaults.standard.set(value, forKey: Self.preferenceKey)
        if value {
            startIfEnabled()
        } else {
            microphone?.stop()
            microphone = nil
        }
        onMicrophone?(false)
    }

    /// MyBuds is quitting: give back the music it paused while there is still time.
    func quit() {
        microphone?.stop()
        session?.finishNow()
    }
}

/// Kept off the main actor so that a busy interface never delays the pause.
actor MicPauseSession {
    private static let recheckDelay: Duration = .milliseconds(400)

    private let current: @Sendable () async -> MicPausePolicy.Playback?
    private let send: @Sendable (MicPausePolicy.Command) -> Bool
    private var policy = MicPausePolicy()
    private var task: Task<Void, Never>?
    private var recording = false
    private var listening = false

    /// Tests stand in for the player.
    init(current: @escaping @Sendable () async -> MicPausePolicy.Playback? = { await MediaPlayback.current() },
         send: @escaping @Sendable (MicPausePolicy.Command) -> Bool = { MediaPlayback.send($0) }) {
        self.current = current
        self.send = send
    }

    func handle(_ change: BudsMicrophone.Change) {
        switch change {
        case .on: recording = true
        case .off: recording = false
        case .playback(let playing): listening = playing
        case .held: return
        case .disconnected:
            task?.cancel()
            policy = MicPausePolicy()
            recording = false
            return
        }
        // Listening back to a recording keeps other audio paused, like the microphone.
        switch policy.microphone(active: recording || listening, at: .now) {
        case .none: return
        case .inspect:
            task?.cancel()
            task = Task { await pausePlayback() }
        case .pauseAgain:
            task?.cancel()
            _ = send(.pause)
            DiagnosticsLog.shared.log("microphone in use: pause sent, playback was still resuming")
            task = Task { await pausePlayback() }
        case .settle:
            task?.cancel()
            task = Task { await resumePlayback() }
        }
    }

    /// The option was switched off or MyBuds is quitting, perhaps in the middle of
    /// a recording. Nothing will report the end of it any more, so give back what
    /// was paused now. Returns once a resume, also one already begun, is complete.
    func finish() async {
        recording = false
        listening = false
        if policy.microphone(active: false, at: .now) == .settle {
            task?.cancel()
            task = Task { await resumePlayback() }
        }
        await task?.value
    }

    /// Waits for `finish()`, but never holds up quitting for long. Nothing in this
    /// actor needs the main thread, so it can be blocked meanwhile.
    nonisolated func finishNow() {
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            await self.finish()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 3)
    }

    /// Check again after pausing: a second app may take over as the current one.
    private func pausePlayback() async {
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: Self.recheckDelay) }
            let playback = await current()
            guard !Task.isCancelled else { return }
            // No answer yet. Ask again, and leave the player alone if none comes.
            guard let playback else {
                DiagnosticsLog.shared.log("microphone in use: playback state unavailable")
                continue
            }
            guard let command = policy.inspected(playback) else { return }
            let sent = send(command)
            DiagnosticsLog.shared.log("microphone in use: pause \(sent ? "sent" : "unavailable")")
        }
    }

    private func resumePlayback() async {
        // The player can take a moment to answer while its audio output changes.
        var playback: MicPausePolicy.Playback?
        for _ in 0..<3 where playback == nil && !Task.isCancelled {
            playback = await current()
        }
        guard !Task.isCancelled else { return }
        guard let command = policy.settled(playback, at: .now) else {
            DiagnosticsLog.shared.log("microphone released: nothing to resume")
            return
        }
        let sent = send(command)
        DiagnosticsLog.shared.log("microphone released: resume \(sent ? "sent" : "unavailable")")
    }
}
