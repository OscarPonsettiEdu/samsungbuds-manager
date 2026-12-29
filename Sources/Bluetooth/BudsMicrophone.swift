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

    enum Change: Sendable {
        case on
        /// Released, and the music profile is back.
        case off
        /// The Buds left. Resuming now would play through the Mac's speakers.
        case disconnected
    }

    let changes: AsyncStream<Change>
    private let output: AsyncStream<Change>.Continuation
    private let appQueue = DispatchQueue(label: "mybuds.microphone.apps", qos: .userInitiated)
    private let deviceQueue = DispatchQueue(label: "mybuds.microphone.devices", qos: .userInitiated)

    // Each set of watches belongs to its queue.
    private var appWatches: Set<Watch> = []
    private var deviceWatches: Set<Watch> = []
    private lazy var appListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.readApps() }
    private lazy var deviceListener: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
        let listChanged = (0..<Int(count)).contains { addresses[$0].mSelector == kAudioHardwarePropertyDevices }
        if listChanged { self?.scanDevices() } else { self?.readDevices(changed: true) }
    }

    private struct State {
        var inputs: Set<AudioDeviceID> = []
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
            appQueue.async { [self] in readApps() }
        }
    }

    func stop() {
        update { $0.stopped = true }
        output.finish()
        appQueue.async { [self] in watch([], in: &appWatches, on: appQueue, appListener) }
        deviceQueue.async { [self] in watch([], in: &deviceWatches, on: deviceQueue, deviceListener) }
    }

    /// Changes are published in order, whichever queue noticed them.
    private func update(_ change: (inout State) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !state.stopped else { return }
        let before = state.usage.active
        change(&state)
        guard state.usage.active != before else { return }
        output.yield(state.usage.active ? .on : state.inputs.isEmpty ? .disconnected : .off)
    }

    private func updateUsage(_ change: (inout MicUsage) -> MicUsage.Check?) {
        var check: MicUsage.Check?
        update { check = change(&$0.usage) }
        guard let check else { return }
        // Not on the queues above, which may be waiting for Core Audio.
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + check.delay.seconds) { [weak self] in
            self?.update { $0.usage.check(check) }
        }
    }

    private func read<Value>(_ value: (State) -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value(state)
    }

    // MARK: - Apps

    private func readApps() {
        guard !read(\.stopped) else { return }
        let apps = Self.objects(Self.system, kAudioHardwarePropertyProcessObjectList)
        var wanted: Set<Watch> = [Watch(object: Self.system, selector: kAudioHardwarePropertyProcessObjectList)]
        for app in apps {
            wanted.insert(Watch(object: app, selector: kAudioProcessPropertyIsRunningInput))
            wanted.insert(Watch(object: app, selector: kAudioProcessPropertyDevices,
                                scope: kAudioObjectPropertyScopeInput))
        }
        watch(wanted, in: &appWatches, on: appQueue, appListener)
        let inputs = read(\.inputs)
        let recording = apps.contains { app in
            Self.uint32(app, kAudioProcessPropertyIsRunningInput) == 1 &&
                !inputs.isDisjoint(with: Self.objects(app, kAudioProcessPropertyDevices,
                                                      scope: kAudioObjectPropertyScopeInput))
        }
        if recording { updateUsage { $0.appRecording(at: .now) } }
    }

    // MARK: - Devices

    /// macOS lists the Buds microphone apart from their output. Watch only the
    /// input, so that ordinary music playback never looks like recording.
    private func scanDevices() {
        guard !read(\.stopped) else { return }
        var wanted: Set<Watch> = [Watch(object: Self.system, selector: kAudioHardwarePropertyDevices)]
        var inputs: Set<AudioDeviceID> = []
        for id in Self.objects(Self.system, kAudioHardwarePropertyDevices) {
            guard let transport = Self.uint32(id, kAudioDevicePropertyTransportType),
                  transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE,
                  let name = Self.name(id), BudsModel.detect(from: name)?.isSupported == true else { continue }
            guard Self.objects(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput).isEmpty,
                  !Self.objects(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).isEmpty
            else { continue }
            wanted.insert(Watch(object: id, selector: kAudioDevicePropertyDeviceIsRunningSomewhere))
            inputs.insert(id)
        }
        watch(wanted, in: &deviceWatches, on: deviceQueue, deviceListener)
        update {
            $0.inputs = inputs
            if inputs.isEmpty { $0.usage.reset() }
        }
        readDevices()
        appQueue.async { [weak self] in self?.readApps() }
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
