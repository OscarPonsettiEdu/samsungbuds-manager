import CoreAudio
import Foundation

/// Reports when any app starts or stops using the Buds microphone. This reads
/// Core Audio state only: no audio is captured and no consent is needed.
///
/// Reading a Bluetooth device can block for seconds while macOS switches it to
/// the call profile, which is exactly when an answer is needed. So nothing here
/// runs on the main thread, and app activity, which does not depend on the
/// device, is read on a queue of its own.
final class BudsMicrophone: @unchecked Sendable {
    private struct Watch: Hashable {
        let object: AudioObjectID
        let selector: AudioObjectPropertySelector
        var scope = kAudioObjectPropertyScopeGlobal
    }

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    /// Call profiles run at 8 to 24 kHz, music at 44.1 kHz or more.
    private static let musicSampleRate = 32_000.0
    private static let answerTime: TimeInterval = 0.3
    private static let heldTime: TimeInterval = 4
    private static let playbackInterval: TimeInterval = 1

    enum Change: Sendable, Equatable {
        case on
        /// Released, and the music profile is back.
        case off
        /// Recording ended a while ago, but an app keeps the Buds in call quality.
        case held
        /// The app that recorded started or stopped playing audio.
        case playback(Bool)
        /// The Buds left. Resuming now would play through the Mac's speakers.
        case disconnected
    }

    let changes: AsyncStream<Change>
    private let output: AsyncStream<Change>.Continuation
    private let appQueue = DispatchQueue(label: "mybuds.microphone.apps", qos: .userInitiated)
    private let deviceQueue = DispatchQueue(label: "mybuds.microphone.devices", qos: .userInitiated)
    private let profileQueue = DispatchQueue(label: "mybuds.microphone.profile", qos: .userInitiated)

    // Each set of watches belongs to its queue.
    private var appWatches: Set<Watch> = []
    private var apps: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var deviceWatches: Set<Watch> = []
    private var profileWatches: Set<Watch> = []
    private var playback = RecorderPlayback()
    private var followingPlayback = false
    private lazy var appListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scanApps() }
    private lazy var deviceListener: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
        let listChanged = (0..<Int(count)).contains { addresses[$0].mSelector == kAudioHardwarePropertyDevices }
        if listChanged { self?.scanDevices() } else { self?.readDevices(changed: true) }
    }

    private lazy var profileListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.readProfile() }

    private struct State {
        var inputs: Set<AudioDeviceID> = []
        var outputs: Set<AudioDeviceID> = []
        var usage = MicUsage()
        var stopped = false
    }
    private let lock = NSLock()
    private var state = State()

    init() {
        (changes, output) = AsyncStream.makeStream(of: Change.self)
    }

    func start() {
        deviceQueue.async { [self] in
            scanDevices()
            // Apps are matched against the Buds input found by the scan.
            appQueue.async { [self] in
                watch([Watch(object: Self.system, selector: kAudioHardwarePropertyProcessObjectList)],
                      in: &appWatches, on: appQueue, appListener)
                scanApps()
            }
        }
    }

    func stop() {
        update { $0.stopped = true }
        output.finish()
        appQueue.async { [self] in
            watch([], in: &appWatches, on: appQueue, appListener)
            for (app, listener) in apps {
                for item in Self.watches(for: app) {
                    var property = Self.address(item.selector, scope: item.scope)
                    AudioObjectRemovePropertyListenerBlock(app, &property, appQueue, listener)
                }
            }
            apps = [:]
        }
        deviceQueue.async { [self] in watch([], in: &deviceWatches, on: deviceQueue, deviceListener) }
        profileQueue.async { [self] in watch([], in: &profileWatches, on: profileQueue, profileListener) }
    }

    /// Changes are published in order, whichever queue noticed them.
    private func update(_ change: (inout State) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !state.stopped else { return }
        let before = state.usage.active
        let wasHeld = state.usage.held
        change(&state)
        if state.usage.held && !wasHeld { reportIfStillHeld() }
        guard state.usage.active != before else { return }
        output.yield(state.usage.active ? .on : state.inputs.isEmpty ? .disconnected : .off)
    }

    private func updateUsage(_ change: (inout MicUsage) -> MicUsage.Check?) {
        var check: MicUsage.Check?
        update { check = change(&$0.usage) }
        guard let check else { return }
        // Not on the queues above, which may be waiting for Core Audio.
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + check.delay.seconds) { [weak self] in
            self?.answer(check)
        }
    }

    /// Reads the profile, but does not wait for long: Core Audio can take seconds.
    private func answer(_ check: MicUsage.Check) {
        let outputs = read(\.outputs)
        let once = NSLock()
        var answered = false
        func first() -> Bool {
            once.lock()
            defer { once.unlock() }
            defer { answered = true }
            return !answered
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let call = Self.isCallProfile(outputs)
            if first() { self?.update { $0.usage.check(check, call: call) } }
            else { self?.updateUsage { $0.profile(call: call, at: .now) } }
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + Self.answerTime) { [weak self] in
            if first() { self?.update { $0.usage.check(check, call: nil) } }
        }
    }

    private func reportIfStillHeld() {
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.heldTime) { [weak self] in
            self?.update { [output = self?.output] in if $0.usage.held { output?.yield(.held) } }
        }
    }

    private func read<Value>(_ value: (State) -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value(state)
    }

    // MARK: - Apps

    /// Each reading can take 10 milliseconds, during which macOS may keep a volume
    /// key waiting, and the list changes often. So only look at apps that are new.
    private func scanApps() {
        guard !read(\.stopped) else { return }
        let current = Set(Self.objects(Self.system, kAudioHardwarePropertyProcessObjectList))
        // Core Audio drops the listeners of an app that quit.
        apps = apps.filter { current.contains($0.key) }
        for app in current where apps[app] == nil {
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.readApp(app) }
            apps[app] = listener
            for item in Self.watches(for: app) {
                var property = Self.address(item.selector, scope: item.scope)
                AudioObjectAddPropertyListenerBlock(app, &property, appQueue, listener)
            }
            readApp(app)
        }
    }

    private static func watches(for app: AudioObjectID) -> [Watch] {
        [Watch(object: app, selector: kAudioProcessPropertyIsRunningInput),
         Watch(object: app, selector: kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput)]
    }

    private func readApp(_ app: AudioObjectID) {
        guard !read(\.stopped), Self.uint32(app, kAudioProcessPropertyIsRunningInput) == 1,
              !read(\.inputs).isDisjoint(with: Self.objects(app, kAudioProcessPropertyDevices,
                                                           scope: kAudioObjectPropertyScopeInput))
        else { return }
        updateUsage { $0.appRecording(at: .now) }
        playback.recording(app, outputOpen: Self.uint32(app, kAudioProcessPropertyIsRunningOutput) == 1, at: .now)
        guard !followingPlayback else { return }
        followingPlayback = true
        followPlayback()
    }

    /// Runs on the app queue, only from a recording until a minute after it.
    private func followPlayback() {
        guard !read(\.stopped), !playback.watched.isEmpty else {
            followingPlayback = false
            return
        }
        let before = playback.playing
        let open = playback.watched.filter { Self.uint32($0, kAudioProcessPropertyIsRunningOutput) == 1 }
        playback.update(outputOpen: Set(open), microphoneActive: read(\.usage.active), at: .now)
        if playback.playing != before { output.yield(.playback(playback.playing)) }
        appQueue.asyncAfter(deadline: .now() + Self.playbackInterval) { [weak self] in self?.followPlayback() }
    }

    // MARK: - Profile

    private func readProfile() {
        let outputs = read(\.outputs)
        guard !outputs.isEmpty else { return }
        let call = Self.isCallProfile(outputs)
        updateUsage { $0.profile(call: call, at: .now) }
    }

    private static func isCallProfile(_ outputs: Set<AudioDeviceID>) -> Bool {
        outputs.contains { id in
            var property = address(kAudioDevicePropertyNominalSampleRate)
            var rate = 0.0
            var size = UInt32(MemoryLayout.size(ofValue: rate))
            guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &rate) == noErr else { return false }
            return rate > 0 && rate < musicSampleRate
        }
    }

    // MARK: - Devices

    /// macOS lists the Buds microphone apart from their output. The output starting
    /// or stopping is only a cue to read its profile, which macOS announces late.
    private func scanDevices() {
        guard !read(\.stopped) else { return }
        var wanted: Set<Watch> = [Watch(object: Self.system, selector: kAudioHardwarePropertyDevices)]
        var inputs: Set<AudioDeviceID> = []
        var outputs: Set<AudioDeviceID> = []
        for id in Self.objects(Self.system, kAudioHardwarePropertyDevices) {
            guard let transport = Self.uint32(id, kAudioDevicePropertyTransportType),
                  transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE,
                  let name = Self.name(id), BudsModel.detect(from: name)?.isSupported == true else { continue }
            guard Self.objects(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput).isEmpty else {
                outputs.insert(id)
                continue
            }
            guard !Self.objects(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).isEmpty
            else { continue }
            wanted.insert(Watch(object: id, selector: kAudioDevicePropertyDeviceIsRunningSomewhere))
            inputs.insert(id)
        }
        watch(wanted, in: &deviceWatches, on: deviceQueue, deviceListener)
        let inputsChanged = inputs != read(\.inputs)
        update {
            $0.inputs = inputs
            $0.outputs = outputs
            if inputs.isEmpty { $0.usage.reset() }
        }
        readDevices()
        if inputsChanged {
            appQueue.async { [weak self] in
                guard let self else { return }
                for app in self.apps.keys { self.readApp(app) }
            }
        }
        profileQueue.async { [weak self] in
            guard let self, !self.read(\.stopped) else { return }
            self.watch(Set(outputs.flatMap { [Watch(object: $0, selector: kAudioDevicePropertyNominalSampleRate),
                                              Watch(object: $0, selector: kAudioDevicePropertyDeviceIsRunningSomewhere)] }),
                       in: &self.profileWatches, on: self.profileQueue, self.profileListener)
        }
    }

    private func readDevices(changed: Bool = false) {
        let running = deviceWatches.contains {
            $0.selector == kAudioDevicePropertyDeviceIsRunningSomewhere && Self.uint32($0.object, $0.selector) == 1
        }
        // A device that is going away also announces a change.
        let present = deviceWatches.contains {
            $0.selector == kAudioDevicePropertyDeviceIsRunningSomewhere
                && Self.uint32($0.object, kAudioDevicePropertyDeviceIsAlive) == 1
        }
        updateUsage { $0.input(running: running, changed: changed && present, at: .now) }
    }

    // MARK: - Core Audio

    private func watch(_ wanted: Set<Watch>, in current: inout Set<Watch>, on queue: DispatchQueue,
                       _ listener: @escaping AudioObjectPropertyListenerBlock) {
        for item in current.subtracting(wanted) {
            var property = Self.address(item.selector, scope: item.scope)
            AudioObjectRemovePropertyListenerBlock(item.object, &property, queue, listener)
        }
        for item in wanted.subtracting(current) {
            var property = Self.address(item.selector, scope: item.scope)
            AudioObjectAddPropertyListenerBlock(item.object, &property, queue, listener)
        }
        current = wanted
    }

    private static func objects(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var property = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &property, 0, nil, &size) == noErr, size > 0 else { return [] }
        let stride = MemoryLayout<AudioObjectID>.stride
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / stride))
    }

    private static func name(_ id: AudioDeviceID) -> String? {
        var property = address(kAudioObjectPropertyName)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var property = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
