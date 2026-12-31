import AppKit
import Foundation
@preconcurrency import IOBluetooth
@preconcurrency import CoreBluetooth
import Combine

@Observable
@MainActor
final class BluetoothManager: NSObject, @unchecked Sendable {
    var isConnected = false
    var isScanning = false
    var discoveredDevices: [DiscoveredDevice] = []
    var connectedModel: BudsModel?
    /// The user's custom Bluetooth name for the device (e.g. "Vedat's Buds4 Pro").
    var connectedName: String?
    var status = BudsStatus()
    let multipoint = MultipointSession()
    private(set) var extraFeatures = ExtraFeatures.enabled()

    func setExtraFeatures(_ enabled: Bool) {
        guard extraFeatures != enabled else { return }
        extraFeatures = enabled
        ExtraFeatures.save(enabled)
        if enabled {
            refreshFocus()
        } else {
            endExtraSession()
        }
    }

    func configureMultipoint(_ enabled: Bool) {
        guard connectedModel == .buds4Pro, canControl else { return }
        if enabled { multipoint.stop() }
        multipoint.setEnabled(enabled)
        multipoint.refresh(using: self, device: connectedDevice)
    }

    func requestMultipointReport() {
        guard canControl, connectedModel == .buds4Pro, multipoint.enabled else { return }
        sendMessage(SppMessage(messageId: .multipointInfo), reportFailure: false)
    }
    var artworkID: Int {
        if status.settings.hasStatus { return status.settings.modelID }
        if let last = LastBuds.read(), connectedModel == nil || BudsModel.fromDeviceID(last) == connectedModel {
            return last
        }
        // Older versions only supported Pro and did not store the finish.
        return connectedModel == .buds4 ? 355 : 359
    }
    var connectionError: String?
    var bluetoothReady = false
    enum Access { case checking, ask, awaiting, denied, poweredOff, ready, unavailable }
    private(set) var access: Access = .checking

    // Checking authorization alone does not instantiate a manager or prompt.
    private func checkAuthorization() {
        switch CBManager.authorization {
        case .allowedAlways:
            if centralManager == nil { access = .checking; primeBluetoothPermission() }
        case .notDetermined:
            if centralManager == nil { access = .ask }
        case .denied, .restricted:
            access = .denied
            bluetoothReady = false
        @unknown default: access = .unavailable
        }
    }

    func requestAccess() {
        guard access == .ask else { return }
        access = .awaiting
        primeBluetoothPermission()
    }

    struct DiscoveredDevice: Identifiable, Sendable {
        let id: String
        let name: String
        let address: String
        let device: IOBluetoothDevice

        nonisolated init(device: IOBluetoothDevice) {
            self.id = device.addressString ?? UUID().uuidString
            self.name = device.name ?? "Unknown"
            self.address = device.addressString ?? ""
            self.device = device
        }
    }

    private var rfcommChannel: IOBluetoothRFCOMMChannel?
    @ObservationIgnored private var batteryRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var batteryRefresh = BatteryRefreshSchedule()
    private var receiveStream = SppStream()
    /// True from the moment a connection attempt starts until it succeeds or
    /// fails. Guards against overlapping attempts (auto-connect racing the
    /// wizard) that would otherwise reset the timeout and clobber `silentConnect`.
    private(set) var isConnecting = false
    /// Current auto-retry attempt (0 = first try). Connection failures trigger
    /// up to `maxConnectRetries` automatic retries before surfacing an error.
    private var connectRetryCount = 0
    private let maxConnectRetries = 2
    /// Watchdog for a *single* attempt. The previous shared timeout spanned all
    /// attempts, so it fired mid-retry and reported "timed out" before the
    /// retries had run. 35s is measured headroom: `openConnection` alone blocks
    /// up to ~15s before the ~8s SDP poll even starts, and anything tighter
    /// fails a device that was merely slow — which is how the old 12s shared
    /// timeout produced "connection timed out" on healthy hardware.
    private let attemptTimeout: TimeInterval = 35
    /// Ceiling on the whole connect, retries included: once passed, no further
    /// retry starts. Bounds the worst case at roughly one attempt beyond it.
    private let connectBudget: TimeInterval = 45
    private var connectDeadline = Date.distantPast
    /// Bumped per `connect()` so a timed-out attempt's stale resolve task can't
    /// resurrect a connection the manager has already moved past.
    private var connectGeneration = 0
    /// Skip the cached SDP record on the next attempt. After sleep or a dropped
    /// link the buds can come back on a different RFCOMM channel while macOS
    /// still serves the old record; the cache hit returned before any fresh
    /// query ran, so every retry dialled the dead channel and the manual
    /// "Connect" kept spinning without ever succeeding.
    private var preferFreshSDP = false
    /// While true, the buds were intentionally handed off to the phone: the Mac
    /// drops the full Bluetooth link (A2DP audio + SPP control) so the buds fall
    /// back to the phone, and auto-reconnect is suppressed until the user
    /// requests it back. macOS exposes no API to drop only A2DP, so this is the
    /// only way to make the buds release the Mac's audio claim.
    var handedOffToPhone = false
    private var connectedDevice: IOBluetoothDevice?
    private var inquiry: IOBluetoothDeviceInquiry?
    private var centralManager: CBCentralManager?
    private var pendingScan = false
    private var attemptTimeoutTask: Task<Void, Never>?

    // Auto-connect: connects to an already-paired Galaxy Buds automatically on
    // launch and whenever one connects to the Mac later.
    private var autoConnectArmed = false
    private var connectNotification: IOBluetoothUserNotification?
    private var autoConnectShouldNotify = false
    private var suppressAutoConnect = false
    private var lastAutoAttempt: Date?
    /// Last reason `pollAutoConnect` declined to run, so the 2s poll logs a
    /// change of state rather than the same line over and over.
    private var lastPollSkipReason: String?
    private let autoConnectCooldown: TimeInterval = 15
    /// While true, connection failures don't surface an error (auto-connect
    /// attempts shouldn't pop error UI when the buds are simply away).
    private var silentConnect = false
    /// Invoked when an auto-connect (triggered by a device connecting) succeeds,
    /// so the UI can surface the panel — an AirPods-like pop-up on connect.
    var onAutoConnected: (@MainActor () -> Void)?
    /// Called after a device power packet is accepted, never for previews or cached UI values.
    var onPowerStatus: (@MainActor (BudsStatus) -> Void)?

    /// Largest single write the open channel accepts, 0 when disconnected.
    var channelMtu: Int { Int(rfcommChannel?.getMTU() ?? 0) }

    /// Instantiates CoreBluetooth to trigger the system Bluetooth permission
    /// prompt and to gate IOBluetooth access. On modern macOS,
    /// `IOBluetoothDevice.pairedDevices()` routes through CoreBluetooth and
    /// aborts the process if accessed before authorization — so nothing
    /// IOBluetooth-related may run until `centralManagerDidUpdateState` reports
    /// `.poweredOn`.
    /// Arms auto-connect and primes Bluetooth permission. Once authorized, the
    /// manager connects to any already-connected paired Galaxy Buds and listens
    /// for future connections.
    func startAutoConnect() {
        autoConnectArmed = true
        loadCustomEqualizer()
        checkAuthorization()
        if CommandLine.arguments.contains("--probe"), access == .ask {
            print("Bluetooth permission pending. Open the app and choose Allow Bluetooth first.")
        }
        if bluetoothReady { armConnectNotifications() }
    }

    private func armConnectNotifications() {
        guard connectNotification == nil else { return }
        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(deviceDidConnect(_:device:))
        )
        attemptAutoConnect(notify: false)
    }

    @objc nonisolated func deviceDidConnect(
        _ notification: IOBluetoothUserNotification!,
        device: IOBluetoothDevice!
    ) {
        let name = device?.name ?? ""
        Task { @MainActor in
            guard self.isGalaxyBudsName(name), !self.isConnected else { return }
            self.attemptAutoConnect(notify: true)
        }
    }

    /// The paired Galaxy Buds to talk to: the one macOS reports as connected
    /// when there is one, otherwise the first paired. Picking blindly by
    /// `first` dialled a set left in a drawer while another pair was in use.
    private func preferredPairedBuds() -> IOBluetoothDevice? {
        guard bluetoothReady,
              let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]
        else { return nil }
        let buds = paired.filter { isGalaxyBudsName($0.name ?? "") }
        return buds.first(where: { $0.isConnected() }) ?? buds.first
    }

    /// The one-click "Connect": a foreground connect to the paired buds with
    /// the model read from their name, so nobody is asked to pick a model for
    /// buds the Mac already knows. Returns false when there are no paired buds
    /// (or the name doesn't say which model), and the caller falls back to the
    /// setup wizard.
    @discardableResult
    func connectToPairedBuds() -> Bool {
        guard let device = preferredPairedBuds(),
              let model = BudsModel.detect(from: device.name ?? "")
        else { return false }
        handedOffToPhone = false
        suppressAutoConnect = false
        connect(to: DiscoveredDevice(device: device), model: model)
        return true
    }

    /// Connects to the first already-connected, paired Galaxy Buds, if any.
    private func attemptAutoConnect(notify: Bool) {
        guard bluetoothReady, !isConnected, rfcommChannel == nil, !isConnecting,
              !handedOffToPhone else { return }
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return }
        for device in paired where device.isConnected() && isGalaxyBudsName(device.name ?? "") {
            autoConnectShouldNotify = notify
            guard let model = BudsModel.detect(from: device.name ?? ""), model.isSupported else { return }
            connect(to: DiscoveredDevice(device: device), model: model, silent: true)
            return
        }
    }

    func primeBluetoothPermission() {
        if centralManager == nil {
            centralManager = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
    }

    func startScanning() {
        isScanning = true
        discoveredDevices = []
        connectionError = nil

        primeBluetoothPermission()

        // Defer the actual IOBluetooth work until CoreBluetooth is authorized
        // and powered on; otherwise the process is killed by TCC.
        if bluetoothReady {
            performScan()
        } else {
            pendingScan = true
        }
    }

    private func performScan() {
        let inq = IOBluetoothDeviceInquiry(delegate: self)
        inq?.updateNewDeviceNames = true
        inq?.searchType = kIOBluetoothDeviceSearchClassic.rawValue
        inquiry = inq
        inq?.start()

        if let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] {
            for device in paired {
                let name = device.name ?? ""
                if isGalaxyBudsName(name) {
                    let discovered = DiscoveredDevice(device: device)
                    if !discoveredDevices.contains(where: { $0.address == discovered.address }) {
                        discoveredDevices.append(discovered)
                    }
                }
            }
        }
    }

    func stopScanning() {
        inquiry?.stop()
        inquiry = nil
        isScanning = false
    }

    func connect(to device: DiscoveredDevice, model: BudsModel, silent: Bool = false) {
        // Single in-flight attempt: a second connect (e.g. auto-connect racing
        // the wizard) must not reset the timeout or flip `silentConnect`, which
        // previously left the wizard stuck on "Connecting" forever. A foreground
        // (non-silent) request arriving mid-flight just promotes the in-flight
        // attempt to surface its result instead of failing quietly.
        if isConnecting {
            if !silent { silentConnect = false }
            return
        }
        guard model.isSupported, device.device.isPaired() else { return }
        experimentalControls = false
        receiveStream = SppStream()
        feedback = nil
        status = BudsStatus()
        loadCustomEqualizer()
        isConnecting = true
        silentConnect = silent
        // Only a foreground connect clears a surfaced error. A silent
        // auto-connect used to clear it too, which flipped the wizard from
        // "Connection Failed" back to the spinner every cooldown and then back
        // again on the next timeout — the endless connect/fail loop in issue #2.
        // A silent attempt that actually succeeds clears the error in
        // `markConnected()` instead.
        if !silent { connectionError = nil }
        connectedModel = model
        connectedName = device.name
        connectedDevice = device.device
        connectRetryCount = 0
        connectDeadline = Date().addingTimeInterval(connectBudget)
        connectGeneration &+= 1
        DiagnosticsLog.shared.log(
            "connect: \(model.rawValue), silent=\(silent)")
        attemptConnection(device: device, model: model)
    }

    /// Runs one connection attempt: resolves the RFCOMM channel off the main
    /// thread, then opens it on the main thread. On failure, retries up to
    /// `maxConnectRetries` times before giving up.
    private func attemptConnection(device: DiscoveredDevice, model: BudsModel) {
        let target = device.device
        let uuidStrings = [BudsModel.ServiceUUID.modern]
        let generation = connectGeneration
        // A retry means the last channel didn't answer, so don't trust the
        // record it came from either.
        let useCachedSDP = connectRetryCount == 0 && !preferFreshSDP
        DiagnosticsLog.shared.log(
            "attempt \(connectRetryCount + 1)/\(maxConnectRetries + 1) started, cached SDP \(useCachedSDP ? "allowed" : "skipped")")
        startAttemptTimeout(device: device, model: model, generation: generation)

        // Resolve the RFCOMM channel off the main thread: this ensures the
        // baseband link is up and performs/polls the SDP query (which can take
        // up to ~8s). The actual channel is then opened back on the main thread
        // so its data callbacks bind to the always-pumping main run loop.
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let (channelId, _) = self.resolveChannel(
                target: target, uuidStrings: uuidStrings, useCache: useCachedSDP)
            await MainActor.run {
                guard self.isConnecting, self.connectGeneration == generation else { return }
                if let channelId {
                    self.connectViaRFCOMM(
                        device: device, model: model,
                        channelId: channelId, generation: generation)
                } else {
                    self.handleConnectFailure(device: device, model: model)
                }
            }
        }
    }

    /// Fails the *current attempt* (not the whole connect) once it overruns
    /// `attemptTimeout`, so `handleConnectFailure` can retry. Covers the whole
    /// attempt — SDP resolve and RFCOMM open alike; the open path previously had
    /// no failure route of its own when the channel never came up.
    private func startAttemptTimeout(
        device: DiscoveredDevice, model: BudsModel, generation: Int
    ) {
        attemptTimeoutTask?.cancel()
        attemptTimeoutTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(self.attemptTimeout))
            guard !Task.isCancelled, self.isConnecting, !self.isConnected,
                  self.connectGeneration == generation else { return }
            DiagnosticsLog.shared.log("attempt timed out after \(Int(self.attemptTimeout))s")
            self.handleConnectFailure(device: device, model: model)
        }
    }

    private func cancelAttemptTimeout() {
        attemptTimeoutTask?.cancel()
        attemptTimeoutTask = nil
    }

    /// Handles a single connection attempt failure: retries automatically up to
    /// `maxConnectRetries` times (with a short backoff between tries) before
    /// surfacing the error to the user. Auto-connect (silent) attempts always
    /// fail quietly regardless of retry count.
    private func handleConnectFailure(device: DiscoveredDevice, model: BudsModel) {
        guard isConnecting else { return }
        cancelAttemptTimeout()
        // Retire the attempt: a resolve task still running for it must not open
        // a channel once the manager has moved on, and the half-open channel
        // this attempt left behind has to be released before the next one
        // replaces it.
        connectGeneration &+= 1
        rfcommChannel?.close()
        rfcommChannel = nil
        connectRetryCount += 1

        if connectRetryCount <= maxConnectRetries, Date() < connectDeadline {
            let generation = connectGeneration
            // Retry after a short backoff (1s, then 2s).
            Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: .seconds(self.connectRetryCount))
                guard self.isConnecting, self.connectGeneration == generation else { return }
                self.attemptConnection(device: device, model: model)
            }
            return
        }
        DiagnosticsLog.shared.log("connect failed after \(connectRetryCount) attempt(s)")

        // All retries exhausted — surface the error (unless silent/auto-connect).
        failConnect(String(
            localized: "Couldn't connect after multiple tries. Make sure the earbuds aren't connected to another device, then try again."))
    }

    /// Ensures the baseband connection, runs an SDP query, and polls for the
    /// model's SPP service record to read its advertised RFCOMM channel. Mirrors
    /// GalaxyBudsClient's macOS approach (query all records, then look up by
    /// UUID — UUID-filtered SDP queries silently fail since Ventura). Runs on a
    /// background thread; returns nil if the channel can't be resolved.
    private nonisolated func resolveChannel(
        target: IOBluetoothDevice,
        uuidStrings: [String],
        useCache: Bool
    ) -> (channel: BluetoothRFCOMMChannelID?, linkUp: Bool) {
        // `isConnected()` reads false for these buds even with audio playing,
        // so an `openConnection` that succeeds at once also counts as a link
        // that was already up. Buds that are away fail it after seconds.
        var linkUp = target.isConnected()
        if !linkUp {
            let started = Date()
            let result = target.openConnection()
            linkUp = result == kIOReturnSuccess && Date().timeIntervalSince(started) < 1
            DiagnosticsLog.shared.log(String(
                format: "openConnection returned 0x%08x in %.1fs (connected=%@)",
                UInt32(bitPattern: result),
                Date().timeIntervalSince(started),
                target.isConnected() ? "yes" : "no"))
        }

        let uuids: [(string: String, uuid: IOBluetoothSDPUUID)] = uuidStrings.map { string in
            let bytes = uuidStringToBytes(string)
            return (string, IOBluetoothSDPUUID(bytes: bytes, length: bytes.count))
        }

        // Try cached SDP first, then force a fresh query and poll for ~8s.
        // The original 2.5s window was too short — the buds often take 3-5s to
        // expose their SPP service after the baseband link comes up, especially
        // when recovering from a phone multipoint session.
        if useCache, let match = firstChannel(on: target, uuids: uuids) {
            DiagnosticsLog.shared.log("SPP found in cached SDP: \(match.string) → rfcomm \(match.channel)")
            return (match.channel, linkUp)
        }
        _ = target.performSDPQuery(nil)
        for _ in 0..<40 {
            Thread.sleep(forTimeInterval: 0.2)
            if let match = firstChannel(on: target, uuids: uuids) {
                DiagnosticsLog.shared.log("SPP found after SDP query: \(match.string) → rfcomm \(match.channel)")
                return (match.channel, linkUp)
            }
        }
        DiagnosticsLog.shared.log(
            "no SPP record for \(uuidStrings.count) known UUIDs")
        return (nil, linkUp)
    }

    /// First of the candidate UUIDs that resolves to an RFCOMM channel on the
    /// device. Probing all of them (rather than only the model's expected one)
    /// covers firmware revisions and Samsung's alternative mode, which publish
    /// the control channel under a different service record.
    private nonisolated func firstChannel(
        on target: IOBluetoothDevice,
        uuids: [(string: String, uuid: IOBluetoothSDPUUID)]
    ) -> (string: String, channel: BluetoothRFCOMMChannelID)? {
        for candidate in uuids {
            if let channel = rfcommChannel(on: target, uuid: candidate.uuid) {
                return (candidate.string, channel)
            }
        }
        return nil
    }

    private nonisolated func rfcommChannel(
        on target: IOBluetoothDevice,
        uuid: IOBluetoothSDPUUID
    ) -> BluetoothRFCOMMChannelID? {
        guard let record = target.getServiceRecord(for: uuid) else { return nil }
        var channelId: BluetoothRFCOMMChannelID = 0
        guard record.getRFCOMMChannelID(&channelId) == kIOReturnSuccess else { return nil }
        return channelId
    }

    func disconnect() {
        endSession()
        rfcommChannel?.close()
        rfcommChannel = nil
        connectedDevice?.closeConnection()
        connectedDevice = nil
        isConnected = false
        connectedModel = nil
        connectedName = nil
        isConnecting = false
        cancelAttemptTimeout()
        // Hold off auto-reconnect briefly after a manual disconnect, then allow
        // it again (e.g. the user takes the buds out and puts them back).
        suppressAutoConnect = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(30))
            self.suppressAutoConnect = false
        }
    }

    /// Hands the buds off to the phone: drops the full Bluetooth link (A2DP
    /// audio + SPP control) so the buds fall back to the phone for audio, and
    /// suppresses auto-reconnect until `reclaimFromPhone()` is called. This is
    /// the only way to make the buds release the Mac's audio claim, since macOS
    /// has no API to drop just the A2DP profile while keeping SPP.
    func handOffToPhone() {
        endSession()
        handedOffToPhone = true
        rfcommChannel?.close()
        rfcommChannel = nil
        connectedDevice?.closeConnection()
        isConnected = false
        isConnecting = false
        cancelAttemptTimeout()
    }

    /// Reclaims the buds on the Mac: clears the hand-off and immediately
    /// attempts to reconnect (control channel + audio).
    func reclaimFromPhone() {
        handedOffToPhone = false
        suppressAutoConnect = false
        lastAutoAttempt = nil
        connectToPairedBuds()
    }

    /// Drops the control channel before the Mac sleeps. The link doesn't survive
    /// sleep, and a channel left half-open (no close callback arrives on some
    /// macOS builds) kept `rfcommChannel` set, which the poll reads as "still
    /// connected" and never reconnects.
    func prepareForSleep() {
        endSession()
        dropLink("system will sleep: closing control channel")
    }

    /// Clears a session whose link is gone, so the panel stops showing it as
    /// connected and auto-connect can open a new one. Forgets the channel first:
    /// ending the session must not write to a dead link.
    private func dropLink(_ reason: String) {
        DiagnosticsLog.shared.log(reason)
        connectGeneration &+= 1
        cancelAttemptTimeout()
        let channel = rfcommChannel
        rfcommChannel = nil
        isConnected = false
        isConnecting = false
        silentConnect = false
        preferFreshSDP = true
        endSession()
        channel?.close()
    }

    /// Reconnects shortly after wake. The Bluetooth stack needs a few seconds to
    /// come back, so the first attempt is held back rather than fired into a
    /// controller that isn't up yet and then parked behind the cooldown.
    func resumeAfterWake() {
        DiagnosticsLog.shared.log("system did wake: reconnecting soon")
        // The sleep notification isn't delivered on every path (a lid close
        // during a long operation, say), so a link that silently died while
        // we slept would still read as connected here. Drop it if the channel
        // isn't actually open any more.
        if rfcommChannel != nil, rfcommChannel?.isOpen() != true {
            dropLink("channel did not survive sleep")
        }
        preferFreshSDP = true
        lastAutoAttempt = Date().addingTimeInterval(5 - autoConnectCooldown)
    }

    /// Pretends a Buds4 series device is connected, with plausible status, so every
    /// screen can be shown without hardware — App Review has no Galaxy Buds,
    /// and the previews are rendered from the same state. With no channel open
    /// nothing is sent, so controls keep the sample values. Auto-
    /// connect stays out of the way because `isConnected` is true, and
    /// `disconnect()` leaves demo mode like any other disconnect.
    func enterDemoMode(model: BudsModel = .buds4Pro, extras: Bool = false) {
        if CommandLine.arguments.contains("--preview") {
            extraFeatures = extras
            appPresets = [:]
        }
        DiagnosticsLog.shared.log("demo mode: stand-in device")
        cancelAttemptTimeout()
        isConnecting = false
        connectedModel = model
        connectedName = model.rawValue
        let demo = BudsStatus()
        demo.settings.modelID = model == .buds4 ? 355 : 359
        demo.settings.gestures = 255
        if model == .buds4Pro {
            demo.settings.spatial = Buds4Settings.Pair(1,1)
            demo.settings.effects = Buds4Settings.Pair(0,0)
            demo.detectConversations = true
            demo.settings.response = 0
            demo.softwareVersion = "R640XXU0AZD2"
            demo.settings.voiceLanguage = 13
            demo.health.caseFirmware = "SW1.0.0"
        }
        demo.presetEqualizerCurves = [Array(repeating:0,count:9), [5,5,4,1,0,0,0,0,0]]
        demo.settings.adaptiveEQ = true
        demo.isCoupled = true
        demo.health.left = .init(temperature: 31.4, cycles: 86)
        demo.health.right = .init(temperature: 30.9, cycles: 91)
        demo.updatePower(left: 77, right: 70, placement: 0x11, caseLevel: 79, flags: 0)
        demo.noiseControlMode = .anc
        demo.ancLevel = 4
        demo.equalizerPreset = .bassBoost
        demo.seamlessConnectionEnabled = true
        status = demo
        let hours = "3½"
        demoTimeLeft = String(localized: "About \(hours) h left")
        isConnected = true
        connectionError = nil
    }

    @ObservationIgnored private var simulatedLink: ((SppMessage) -> Bool)?

    /// Connects to earbuds that exist only in the integration tests. Everything
    /// above the radio runs as it does with real ones.
    func connectSimulated(_ model: BudsModel, link: @escaping (SppMessage) -> Bool) {
        simulatedLink = link
        connectedModel = model
        connectedName = model.rawValue
        status = BudsStatus()
        loadCustomEqualizer()
        isConnected = true
    }

    /// Whether the app has anything to look at every two seconds: earbuds to
    /// connect to, or the app in front when some apps have their own preset.
    var needsPolling: Bool { !isConnected || !bluetoothReady || (extraFeatures && !appPresets.isEmpty) }

    /// Polled (~every 2s) while disconnected: connects to an already-connected paired
    /// Galaxy Buds. More reliable than IOBluetooth connect notifications, which
    /// don't fire dependably on all macOS versions.
    func pollAutoConnect() {
        if autoConnectArmed && !bluetoothReady { checkAuthorization() }
        guard autoConnectArmed, bluetoothReady, !isConnected,
              rfcommChannel == nil, !isConnecting, !suppressAutoConnect,
              !handedOffToPhone else {
            notePollSkip(
                !autoConnectArmed ? "auto-connect not armed"
                    : !bluetoothReady ? "Bluetooth not ready (permission or powered off)"
                    : isConnected ? "already connected"
                    : isConnecting ? "attempt in flight"
                    : suppressAutoConnect ? "suppressed after manual disconnect"
                    : handedOffToPhone ? "handed off to phone"
                    : "channel still open")
            return
        }
        // Core Audio can confirm an active pair when isConnected() is stale.
        if let last = lastAutoAttempt, Date().timeIntervalSince(last) < autoConnectCooldown {
            return
        }
        let candidate = preferredPairedBuds()
        let active = AudioRoute.currentBuds()
        if CommandLine.arguments.contains("--probe") {
            DiagnosticsLog.shared.log("paired match: \(candidate != nil), audio match: \(active != nil)")
        }
        guard let device = active ?? candidate, active != nil || device.isConnected() else {
            notePollSkip("no paired Galaxy Buds")
            return
        }

        notePollSkip(nil)
        lastAutoAttempt = Date()
        autoConnectShouldNotify = true
        guard let model = BudsModel.detect(from: device.name ?? ""), model.isSupported else { return }
        connect(to: DiscoveredDevice(device: device), model: model, silent: true)
    }

    /// Logs a poll-skip reason once per change, keeping the 2s poll from
    /// flooding the diagnostics buffer with an unchanging line.
    private func notePollSkip(_ reason: String?) {
        guard reason != lastPollSkipReason else { return }
        lastPollSkipReason = reason
        if let reason {
            DiagnosticsLog.shared.log("auto-connect idle: \(reason)")
        }
    }

    private(set) var experimentalControls = false
    var canControl: Bool {
        isConnected && status.settings.permits(.equalizer, connected: connectedModel, experimental: experimentalControls)
    }

    func enableBuds4Controls() {
        guard isConnected, connectedModel == .buds4, status.settings.model == .buds4 else { return }
        experimentalControls = true
    }

    private static let writeFailure = String(localized: "Couldn’t send setting. Reconnect to refresh.")

    @discardableResult
    func sendMessage(_ message: SppMessage, reportFailure: Bool = true) -> Bool {
        guard message.messageId != .smep, simulatedLink != nil || rfcommChannel != nil else { return false }
        var isSetting = false
        switch message.messageId {
        case .resp, .managerInfo, .debugGetAllData, .customEqualizeRecv, .extendedStatusUpdated, .batteryCycles: break
        // The standard Buds4 don't answer this one.
        case .caseInfo where connectedModel == .buds4Pro: break
        default:
            isSetting = reportFailure
            guard status.settings.permits(message.messageId, connected: connectedModel, experimental: experimentalControls) else { return false }
        }

        if let simulatedLink { return simulatedLink(message) }
        guard let channel = rfcommChannel else { return false }

        let legacy = connectedModel?.usesLegacyProtocol ?? false
        var encoded = message.encode(legacy: legacy)
        // RFCOMM rejects a single write larger than the channel MTU. Control
        // messages are tiny, but firmware chunks run right up against it, so
        // split on the boundary — the receiver reassembles from the frame's own
        // length field either way.
        let limit = max(1, Int(channel.getMTU()))

        let sent = encoded.withUnsafeMutableBytes { ptr -> Bool in
            guard let baseAddress = ptr.baseAddress else { return false }
            var offset = 0
            while offset < ptr.count {
                let size = min(limit, ptr.count - offset)
                let result = channel.writeSync(
                    baseAddress.advanced(by: offset).assumingMemoryBound(to: UInt8.self),
                    length: UInt16(size)
                )
                if result != kIOReturnSuccess { return false }
                offset += size
            }
            return true
        }
        if sent {
            if isSetting, feedback == Self.writeFailure { feedback = nil }
        } else if !channel.isOpen() {
            dropLink("channel was closed when sending")
        } else if reportFailure {
            feedback = Self.writeFailure
        }
        return sent
    }

    private(set) var gaming = false
    private(set) var gesturesRequested = false
    private(set) var lastGesture: String?
    private(set) var motionActive = false
    private(set) var angle: Double?
    @ObservationIgnored private var origin: BudPose?
    @ObservationIgnored private var motionTimer: Task<Void, Never>?
    @ObservationIgnored private var lastSample = Date.distantPast

    func setEffect(dialogue: Bool? = nil, loudness: Bool? = nil) {
        guard var pair = status.settings.effects else { return }
        pair.first = dialogue ?? pair.first
        pair.second = loudness ?? pair.second
        // This command persists without sending a reply. A new status
        // packet replaces the requested values on reconnect.
        if sendMessage(SppMessage(messageId: .soundEffects, payload: pair.data)) {
            status.settings.effects = pair
        }
    }

    func setSpatial(enabled: Bool? = nil, tracking: Bool? = nil) {
        guard var pair = status.settings.spatial else { return }
        pair.first = enabled ?? pair.first
        pair.second = tracking ?? pair.second
        sendMessage(SppMessage(messageId: .spatialSettings, payload: pair.data))
    }

    func requestGame(_ on: Bool) {
        guard !on || extraFeatures else { return }
        if sendMessage(SppMessage(messageId: .gameMode, payload: Data([on ? 17 : 1, 0]))) {
            gaming = on
        }
    }

    func requestGestures(_ on: Bool) {
        guard !on || extraFeatures else { return }
        if sendMessage(SppMessage(messageId: .headGesture, payload: Data([on ? 7 : 2]))) {
            gesturesRequested = on
            lastGesture = nil
        }
    }

    func centerMotion() {
        origin = nil
        angle = nil
    }

    func startMotion() {
        guard extraFeatures, !motionActive, isConnected, status.settings.hasStatus else { return }
        centerMotion()
        sendMessage(SppMessage(messageId: .sensor, payload: Data([6])))
        guard sendMessage(SppMessage(messageId: .sensor, payload: Data([0]))) else { return }
        motionActive = true
        motionTimer = Task { @MainActor [weak self] in
            for _ in 0..<60 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.motionActive else { return }
                if Date().timeIntervalSince(self.lastSample) > 1.5 { self.angle = nil }
                self.sendMessage(SppMessage(messageId: .sensor, payload: Data([4])))
            }
            self?.stopMotion()
        }
    }

    func stopMotion() {
        motionTimer?.cancel()
        motionTimer = nil
        if motionActive { sendMessage(SppMessage(messageId: .sensor, payload: Data([1]))) }
        motionActive = false
        centerMotion()
    }

    private var focusEQ = FocusEQ()
    private(set) var appPresets = UserDefaults.standard.dictionary(forKey: "focusEQ.v1") as? [String:Int] ?? [:]

    func assignPreset(_ preset: EqualizerPreset?, to app: String) {
        appPresets[app] = preset?.rawValue
        UserDefaults.standard.set(appPresets, forKey: "focusEQ.v1")
        refreshFocus()
    }

    func refreshFocus(ending: Bool = false) {
        guard canControl, rfcommChannel != nil else { return }
        let front = ending || !extraFeatures || appPresets.isEmpty ? nil : NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard let preset = focusEQ.change(to: front, rules: appPresets, current: status.equalizerPreset) else { return }
        // Switch to the existing preset by index, including when restoring Custom.
        let wire = UInt8(preset == .custom ? 7 : preset.rawValue)
        if sendMessage(SppMessage(messageId: .equalizer, payload: Data([wire]))) {
            status.equalizerPreset = preset
            status.customEqualizerEnabled = preset == .custom
        } else {
            focusEQ = FocusEQ()
        }
    }

    func endSession() {
        caseFollowUp?.cancel()
        eqCheck?.cancel()
        // Tell the earbuds while the channel may still be open, then forget both.
        findMyBuds(start: false)
        if fitTestActive { setFitTest(active: false) }
        multipoint.stop()
        batteryRefreshTask?.cancel()
        batteryRefreshTask = nil
        batteryRefresh = BatteryRefreshSchedule()
        endExtraSession()
    }

    // Stop only temporary features. Preserve the phone link, stored app rules
    // and the settings the user has written to the earbuds.
    private func endExtraSession() {
        refreshFocus(ending: true)
        focusEQ = FocusEQ()
        stopMotion()
        if gaming { requestGame(false) }
        if gesturesRequested { requestGestures(false) }
        gaming = false
        gesturesRequested = false
        lastGesture = nil
    }

    func setNoiseControl(_ mode: NoiseControlMode) {
        // A mode chosen by hand replaces the one being held.
        if noiseHold != nil { noiseHold = NoiseControlHold(mode) }
        noiseHistory.request(mode)
        sendNoiseControl(mode)
    }

    @ObservationIgnored private var noiseHold: NoiseControlHold?
    @ObservationIgnored private var noiseHoldTask: Task<Void, Never>?
    @ObservationIgnored private var noiseHistory = NoiseControlHistory()
    /// Settings switched off for the length of a recording. Saved, so they come
    /// back on the next connection if this one ends in the middle.
    private static let suspendedKey = "suspendedNoiseSettings"
    private var suspended: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.suspendedKey) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: Self.suspendedKey) }
    }

    /// Keeps the listening mode steady while the Buds microphone is in use. Voice
    /// detect changes it when the user speaks, so suspend it for that time.
    func microphoneChanged(active: Bool) {
        noiseHoldTask?.cancel()
        guard canControl else { noiseHold = nil; return }
        if active {
            let mode = noiseHistory.modeBeforeMicrophone(at: .now) ?? status.noiseControlMode
            noiseHold = NoiseControlHold(noiseHold?.mode ?? mode)
            DiagnosticsLog.shared.log("noise: microphone on, now \(status.noiseControlMode), keeping \(mode), "
                + "voice detect \(status.detectConversations), ambient in calls \(status.ambientDuringCalls)")
            if status.detectConversations, sendVoiceDetect(false) { suspended.insert("voice") }
            if mode != status.noiseControlMode { noiseControlReported(status.noiseControlMode, source: "earlier change") }
            return
        }
        DiagnosticsLog.shared.log("noise: microphone off, now \(status.noiseControlMode)")
        syncSuspendedSettings()
        guard let hold = noiseHold, !hold.yielded else { noiseHold = nil; return }
        let mode = hold.mode
        // The Buds go back on their own when the call profile ends. Check that
        // they did, with one more correction if they did not.
        noiseHold = NoiseControlHold(mode)
        noiseHoldTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(1))
                self?.requestStatusUpdate(reportFailure: false)
                try await Task.sleep(for: .seconds(3))
            } catch { return }
            self?.noiseHold = nil
        }
    }

    /// Ambient sound during calls takes effect as soon as the microphone opens, too
    /// early to react to. Keep it off for as long as the option is on.
    private func syncSuspendedSettings() {
        restoreVoiceDetect()
        if MicPause.shared.enabled {
            if status.ambientDuringCalls, sendAmbientDuringCalls(false) { suspended.insert("calls") }
        } else if suspended.contains("calls"), sendAmbientDuringCalls(true) {
            suspended.remove("calls")
        }
    }

    /// Voice detect goes back on after a recording, or when MyBuds quits during one.
    func restoreVoiceDetect() {
        if suspended.contains("voice"), sendVoiceDetect(true) { suspended.remove("voice") }
    }

    /// Explains why paused audio has not come back.
    func callQualityHeld(_ held: Bool) {
        let note = String(localized: "An app is keeping the Buds in call quality. Quit it to get your music back.")
        if held {
            feedback = note
            DiagnosticsLog.shared.log("microphone released, but an app keeps the call profile")
        } else if feedback == note {
            feedback = nil
        }
    }

    private func noiseControlReported(_ mode: NoiseControlMode, source: String) {
        if status.noiseControlMode != mode { verifyCustomEqualizer() }
        status.noiseControlMode = mode
        noiseHistory.report(mode, at: .now)
        guard noiseHold != nil else { return }
        let resend = noiseHold?.reported(mode) == true
        DiagnosticsLog.shared.log("noise: \(source) reports \(mode)\(resend ? ", restoring" : "")")
        if resend, let wanted = noiseHold?.mode { sendNoiseControl(wanted) }
    }

    private func sendNoiseControl(_ mode: NoiseControlMode) {
        let msg = SppMessage(
            messageId: .noiseControls,
            payload: Data([UInt8(mode.rawValue)])
        )
        sendMessage(msg)
        // Only show a new mode after an acknowledgement or a device push.
    }

    func setAmbientSound(enabled: Bool) {
        let msg = SppMessage(
            messageId: .setAmbientMode,
            payload: Data([enabled ? 1 : 0])
        )
        sendMessage(msg)
    }

    func setAmbientVolume(_ volume: Int) {
        guard let model = connectedModel, (0...model.maxAmbientVolume).contains(volume) else { return }
        let msg = SppMessage(
            messageId: .ambientVolume,
            payload: Data([UInt8(volume)])
        )
        if sendMessage(msg) { status.ambientSoundVolume = volume }
    }

    /// Sets ANC strength. The value is a 0-based step; the device echoes it back
    /// in the extended status, which is how the range was established against
    /// Buds4 Pro hardware. Older models only distinguish 0 and 1.
    func setAncLevel(_ level: Int) {
        guard let model = connectedModel, model.supportsAncStrength else { return }
        let count = model.ancLevelCount
        let clamped = max(0, min(count - 1, level))
        DiagnosticsLog.shared.log("ANC strength: sending step \(clamped) of \(count)")
        if sendMessage(SppMessage(messageId: .noiseReductionLevel, payload: Data([UInt8(clamped)]))) {
            status.ancLevel = clamped
        }
    }

    func setNoiseControlWithOneEarbud(_ enabled: Bool) {
        if sendMessage(SppMessage(messageId: .setAncWithOneEarbud, payload: Data([enabled ? 1 : 0]))) {
            status.ncWithOneEarbud = enabled
        }
    }

    func setCustomAmbient(enabled: Bool, left: Int, right: Int, boost: Bool? = nil, reduction: Int? = nil) {
        var next = status.settings
        next.boost = boost ?? next.boost
        next.reduction = reduction ?? next.reduction
        let payload = next.ambient(enabled, left, right)
        guard sendMessage(SppMessage(messageId: .customizeAmbientSound, payload: payload)) else { return }
        status.settings = next
        status.ambientCustomEnabled = enabled
        status.ambientCustomLeft = left
        status.ambientCustomRight = right
    }

    func updateAmbient(boost: Bool? = nil, reduction: Int? = nil) {
        setCustomAmbient(enabled: status.ambientCustomEnabled, left: status.ambientCustomLeft,
                         right: status.ambientCustomRight, boost: boost, reduction: reduction)
    }

    var feedback: String?
    func setOption(_ id: MessageId, _ on: Bool) {
        let value: UInt8 = on ? 1 : 0
        var data = Data([value])
        switch id {
        case .adaptiveVolume, .autoPause, .siren, .adaptiveEQ: break
        case .voiceCommands: data = Data([1,value])
        case .noiseMonitor:
            guard let params = status.settings.monitor(on) else { return }
            data = params
        default: return
        }
        let sent = sendMessage(SppMessage(messageId: id, payload: data))
        // R640XXU0AZD2 persists this without replying. Confirmed on reconnect.
        if sent, id == .adaptiveEQ { status.settings.adaptiveEQ = on }
    }

    func setBalance(_ level: Int) {
        let value = max(0,min(32,level))
        if sendMessage(SppMessage(messageId: .balance, payload: Data([UInt8(value)]))) {
            status.settings.balance = value
        }
    }

    func setGesture(_ gesture: Buds4Settings.Gesture, _ on: Bool) {
        var next = status.settings
        next.set(gesture,on)
        sendMessage(SppMessage(messageId: .lockTouchpad, payload: next.gesturePayload))
    }

    private func applyReply(_ id: MessageId, _ p: Data) {
        guard status.settings.hasStatus, let value = p.first else { return }
        if connectedModel == .buds4 && !status.settings.permits(id, connected: connectedModel, experimental: true) {
            return
        }
        let on = value == 1
        switch id {
        case .spatialSettings where p.count == 2:
            if let pair = Buds4Settings.Pair(value,p[1]) { status.settings.spatial = pair }
        case .soundEffects where p.count == 2:
            if let pair = Buds4Settings.Pair(value,p[1]) { status.settings.effects = pair }
        case .noiseControls:
            if let mode = NoiseControlMode(rawValue: Int(value)) { noiseControlReported(mode, source: "status") }
        case .noiseReductionLevel where value <= 4: status.ancLevel = Int(value)
        case .ambientVolume where Int(value) <= (connectedModel?.maxAmbientVolume ?? 0): status.ambientSoundVolume = Int(value)
        case .balance where value <= 32: status.settings.balance = Int(value)
        case .autoPause: status.settings.autoPause = on
        case .adaptiveVolume: status.settings.adaptiveVolume = on
        case .adaptiveEQ: status.settings.adaptiveEQ = on
        case .siren: status.settings.siren = on
        case .voiceCommands where p.count >= 2 && value == 1: status.settings.voice = p[1] == 1
        case .noiseMonitor where p.count >= 3:
            status.settings.response = value
            status.settings.loudReduction = p[1] == 1
        case .setDetectConversations: status.detectConversations = on
        case .setDetectConversationsDuration where value < 3: status.detectConversationsDuration = Int(value)
        case .setAncWithOneEarbud: status.ncWithOneEarbud = on
        case .setSidetone: status.sidetone = on
        case .setCallPathControl: status.ambientDuringCalls = value == 0
        case .setSeamlessConnection where value <= 1:
            status.seamlessConnectionEnabled = value == 0
            multipoint.refresh(using: self, device: connectedDevice)
        case .equalizer:
            if let preset = EqualizerPreset(rawValue: value == 7 ? 6 : Int(value)) {
                status.equalizerPreset = preset
                status.customEqualizerEnabled = preset == .custom
            }
        case .lockTouchpad where p.count >= 8:
            for (i,g) in Buds4Settings.Gesture.allCases.enumerated() { status.settings.set(g,p[i+1] == 1) }
        case .setTouchpadOption where p.count >= 2:
            status.touchHoldLeft = TouchHoldAction(rawValue: Int(value)) ?? status.touchHoldLeft
            status.touchHoldRight = TouchHoldAction(rawValue: Int(p[1])) ?? status.touchHoldRight
        case .setTouchAndHoldNoiseControls where p.count >= 2:
            status.noiseCycleLeft = NoiseControlCycle(rawValue: Int(value)) ?? status.noiseCycleLeft
            status.noiseCycleRight = NoiseControlCycle(rawValue: Int(p[1])) ?? status.noiseCycleRight
        case .customizeAmbientSound where p.count >= 6:
            status.ambientCustomEnabled = on
            status.ambientCustomLeft = Int(p[1])
            status.ambientCustomRight = Int(p[2])
            status.settings.beam = p[3]
            status.settings.boost = p[4] == 1
            status.settings.reduction = Int(p[5])
        default: break
        }
    }

    func setDetectConversations(_ enabled: Bool) {
        guard sendVoiceDetect(enabled) else { return }
        suspended.remove("voice")
        status.detectConversations = enabled
    }

    @discardableResult
    private func sendVoiceDetect(_ enabled: Bool) -> Bool {
        sendMessage(SppMessage(messageId: .setDetectConversations, payload: Data([enabled ? 1 : 0])))
    }

    /// Conversation-detect timeout: 0 = 5s, 1 = 10s, 2 = 15s.
    func setDetectConversationsDuration(_ duration: Int) {
        if sendMessage(SppMessage(
            messageId: .setDetectConversationsDuration, payload: Data([UInt8(duration)]))) {
            status.detectConversationsDuration = duration
        }
    }

    func setSidetone(_ enabled: Bool) {
        if sendMessage(SppMessage(messageId: .setSidetone, payload: Data([enabled ? 1 : 0]))) {
            status.sidetone = enabled
        }
    }

    /// Ambient sound during calls. The wire value is inverted: enabled → 0.
    func setAmbientDuringCalls(_ enabled: Bool) {
        guard sendAmbientDuringCalls(enabled) else { return }
        suspended.remove("calls")
        status.ambientDuringCalls = enabled
    }

    @discardableResult
    private func sendAmbientDuringCalls(_ enabled: Bool) -> Bool {
        sendMessage(SppMessage(messageId: .setCallPathControl, payload: Data([enabled ? 0 : 1])))
    }

    /// Seamless connection is separate from the Mac Auto Switch version.
    func setSeamlessConnection(_ enabled: Bool) {
        if sendMessage(SppMessage(messageId: .setSeamlessConnection, payload: Data([enabled ? 0 : 1]))) {
            requestStatusUpdate(reportFailure: false)
        }
    }

    func setEqualizer(_ preset: EqualizerPreset) {
        if preset == .custom {
            // Custom preset: push the saved band table then select it. The
            // EQUALIZER wire value for custom is 7 (custom index 6 + 1).
            setCustomEqualizer(bands: status.customEqualizerBands)
            return
        }
        // Modern models (Buds3/4 Pro) expect a single byte: 0 = off, else
        // preset+1. Our EqualizerPreset raw values already match that wire scale
        // (off=0, bassBoost=1 … trebleBoost=5).
        let msg = SppMessage(
            messageId: .equalizer,
            payload: Data([UInt8(preset.rawValue)])
        )
        guard sendMessage(msg) else { return }
        status.equalizerPreset = preset
        status.customEqualizerEnabled = false
    }

    /// Sets the custom 9-band equalizer. Each band is a signed gain in -10...+10.
    /// Sends the band table (id 137) then selects the custom preset via the
    /// EQUALIZER message (value 7 = custom index 6 + 1), matching the upstream
    /// protocol verified against Buds4 Pro hardware. Persists the curve so it
    /// survives disconnects/restarts.
    func setCustomEqualizer(bands: [Int]) {
        let clamped = (0..<9).map { i in
            Int8(max(-10, min(10, bands.indices.contains(i) ? bands[i] : 0)))
        }
        var payload = Data([9]) // band count
        for band in clamped {
            payload.append(UInt8(bitPattern: band))
        }
        guard sendMessage(SppMessage(messageId: .customEqualize, payload: payload)),
              sendMessage(SppMessage(messageId: .equalizer, payload: Data([7]))) else { return }
        let intBands = clamped.map { Int($0) }
        status.customEqualizerBands = intBands
        status.customEqualizerEnabled = true
        status.equalizerPreset = .custom
        saveCustomEqualizer(intBands)
    }

    // MARK: - Keeping the custom curve

    private static let recoveryKey = "restoreCustomEqualizer"
    /// Off unless asked for: a curve the earbuds lost looks the same as a flat one
    /// chosen on a phone.
    private(set) var restoresCustomEqualizer = UserDefaults.standard.bool(forKey: recoveryKey)

    func setRestoresCustomEqualizer(_ enabled: Bool) {
        restoresCustomEqualizer = enabled
        UserDefaults.standard.set(enabled, forKey: Self.recoveryKey)
        if enabled { verifyCustomEqualizer() } else { eqCheck?.cancel() }
    }

    @ObservationIgnored private var eqGuard = CustomEQGuard()
    @ObservationIgnored private var eqCheck: Task<Void, Never>?

    /// Reads the curve again after something that can make the earbuds drop it.
    private func verifyCustomEqualizer() {
        guard restoresCustomEqualizer, connectedModel?.supportsCustomEqualizer == true else { return }
        eqGuard.reset()
        eqCheck?.cancel()
        eqCheck = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: CustomEQGuard.settle) } catch { return }
            guard let self else { return }
            if self.status.equalizerPreset == .custom {
                self.requestPresetCurves()
            }
        }
    }

    /// Updates a single custom EQ band in-place and re-pushes the table.
    func setCustomEqualizerBand(_ index: Int, value: Int) {
        var bands = status.customEqualizerBands
        guard bands.indices.contains(index) else { return }
        bands[index] = max(-10, min(10, value))
        setCustomEqualizer(bands: bands)
    }

    /// Asks the device for its full EQ preset band-curve table (id 105). The
    /// response is parsed in `parseCustomEqualizerData`. Used to visualise each
    /// preset's shape on the equalizer graph.
    @discardableResult
    func requestPresetCurves() -> Bool {
        sendMessage(SppMessage(messageId: .customEqualizeRecv), reportFailure: false)
    }

    /// Sets the touch-and-hold action per earbud (id 146, payload [left, right]).
    func setTouchHoldActions(left: TouchHoldAction, right: TouchHoldAction) {
        let payload = Data([UInt8(left.rawValue), UInt8(right.rawValue)])
        guard sendMessage(SppMessage(messageId: .setTouchpadOption, payload: payload)) else { return }
        status.touchHoldLeft = left
        status.touchHoldRight = right
    }

    /// Sets which noise-control modes the hold gesture cycles, per side
    /// (id 121, payload [leftMask, rightMask]).
    func setNoiseControlCycle(left: NoiseControlCycle, right: NoiseControlCycle) {
        let payload = Data([UInt8(left.rawValue), UInt8(right.rawValue)])
        guard sendMessage(SppMessage(messageId: .setTouchAndHoldNoiseControls, payload: payload)) else { return }
        status.noiseCycleLeft = left
        status.noiseCycleRight = right
    }

    private(set) var isRinging = false
    private(set) var muted = (left: false, right: false)
    @ObservationIgnored private var ringStarted = Date.distantPast

    func findMyBuds(start: Bool) {
        guard start != isRinging, !start || canRing else { return }
        let sent = sendMessage(SppMessage(messageId: start ? .findMyEarbudsStart : .findMyEarbudsStop))
        isRinging = start && sent
        guard isRinging else { return }
        ringStarted = Date()
        muted = (false, false)
        // Only the misplaced earbud needs to ring, not the one in the case.
        if status.docked {
            setMuteEarbud(left: status.placementLeft.isInCase, right: status.placementRight.isInCase)
        }
    }

    var canRing: Bool { isConnected && status.canRing }

    /// Silences one earbud while the find tone plays (id 162, [left, right]).
    func setMuteEarbud(left: Bool, right: Bool) {
        sendMessage(SppMessage(
            messageId: .muteEarbud, payload: Data([left ? 1 : 0, right ? 1 : 0])))
        muted = (left, right)
    }

    /// Manual fallback: one request now, without restarting the refresh loop.
    @discardableResult
    func requestStatusUpdate(reportFailure: Bool = true) -> Bool {
        guard isConnected, simulatedLink != nil || (bluetoothReady && rfcommChannel?.isOpen() == true) else { return false }
        batteryRefresh.recordRequest(at: .now)
        return sendMessage(SppMessage(messageId: .extendedStatusUpdated), reportFailure: reportFailure)
    }

    private func startBatteryRefresh() {
        batteryRefreshTask?.cancel()
        batteryRefresh = BatteryRefreshSchedule()
        requestStatusUpdate(reportFailure: false)

        // This belongs to the open session, not to any particular window.
        batteryRefreshTask = Task { @MainActor [weak self] in
            var link = LinkWatch()
            _ = link.isLost(open: self?.rfcommChannel?.isOpen() == true)
            while !Task.isCancelled {
                do { try await Task.sleep(for: BatteryRefreshSchedule.tick, tolerance: .seconds(3)) }
                catch { return }
                guard !Task.isCancelled, let self, self.isConnected,
                      let channel = self.rfcommChannel else { return }
                let open = channel.isOpen()
                if link.isLost(open: open) {
                    self.dropLink("channel closed without a callback")
                    return
                }
                guard self.bluetoothReady, open,
                      self.batteryRefresh.shouldPoll(at: .now, docked: self.status.docked)
                else { continue }
                self.requestStatusUpdate(reportFailure: false)
            }
        }
    }

    /// Read the installed software version.
    func requestAboutInfo() {
        sendMessage(SppMessage(messageId: .debugGetAllData))

    }

    /// Temperature, battery wear and case firmware. Read-only.
    func requestHealth() {
        guard status.settings.hasStatus else { return }
        for id in [MessageId.debugGetAllData, .batteryCycles, .caseInfo] {
            sendMessage(SppMessage(messageId: id), reportFailure: false)
        }
    }

    @ObservationIgnored private var estimate = BatteryEstimate()
    /// Kept apart, so views redraw only when the text itself changes.
    private var estimateLabel: String?
    /// "About 3 h left", once there is enough to go on.
    var timeLeft: String? {
        guard isConnected, status.isLeftWearing || status.isRightWearing else { return nil }
        return demoTimeLeft ?? estimateLabel
    }
    @ObservationIgnored var demoTimeLeft: String?

    @ObservationIgnored private var lastPlaces = ""
    @ObservationIgnored private var caseFollowUp: Task<Void, Never>?

    /// Every accepted power packet ends here. Right after docking the earbud can
    /// still repeat its old case level, so ask again once it has read the case.
    private func acceptedPower(wasDocked: Bool) {
        let places = "\(status.placementLeft), \(status.placementRight)"
        if places != lastPlaces {
            lastPlaces = places
            DiagnosticsLog.shared.log("earbuds: \(places)")
        }
        batteryRefresh.recordStatus(at: .now)
        LastCase.remember(status)
        estimate.record(left: status.batteryLeft, right: status.batteryRight,
                        wornLeft: status.isLeftWearing, wornRight: status.isRightWearing)
        estimateLabel = estimate.label
        onPowerStatus?(status)
        guard status.docked, !wasDocked else { return }
        caseFollowUp?.cancel()
        caseFollowUp = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.requestStatusUpdate(reportFailure: false)
        }
    }

    private(set) var fitTestActive = false

    /// Starts/stops the earbud fit (seal) test. Results arrive via id 158.
    /// Clears the previous result on start; keeps it on stop so the user can
    /// read the final result.
    func setFitTest(active: Bool) {
        if active {
            status.fitLeft = .unknown
            status.fitRight = .unknown
        }
        let sent = sendMessage(SppMessage(messageId: .checkFitOfEarbuds, payload: Data([active ? 1 : 0])))
        fitTestActive = active && sent
    }

    // MARK: - Private

    private func connectViaRFCOMM(
        device: DiscoveredDevice,
        model: BudsModel,
        channelId: BluetoothRFCOMMChannelID,
        generation: Int
    ) {
        guard device.device.isPaired() else {
            failConnect(String(localized: "Pair your Buds in Bluetooth settings first."))
            return
        }
        receiveStream = SppStream()
        var channel: IOBluetoothRFCOMMChannel?
        // Async open on the main thread so the channel's data/open callbacks
        // bind to the main run loop. The init status is unreliable on macOS, so
        // success is confirmed via `rfcommChannelOpenComplete` or by polling
        // `isOpen` below.
        _ = device.device.openRFCOMMChannelAsync(
            &channel,
            withChannelID: channelId,
            delegate: self
        )
        self.rfcommChannel = channel
        self.connectedDevice = device.device

        // Fallback: openRFCOMMChannelAsync can both lie about its status and, on
        // some macOS builds, never fire the completion delegate. Poll isOpen,
        // then fail the attempt rather than letting it idle out: macOS keeps
        // serving a stale SDP record for buds that are away, so the channel id
        // resolves fine and only the open reveals that nothing is there.
        Task { @MainActor [weak self] in
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.connectGeneration == generation else { return }
                if self.isConnected { return }
                if self.rfcommChannel?.isOpen() == true {
                    self.markConnected()
                    return
                }
            }
            guard let self, self.connectGeneration == generation, self.isConnecting else { return }
            DiagnosticsLog.shared.log("rfcomm channel never opened")
            self.handleConnectFailure(device: device, model: model)
        }
    }

    /// Idempotent: completes the connection exactly once regardless of whether
    /// the open delegate or the isOpen poll detects success first.
    private func markConnected() {
        guard !isConnected, rfcommChannel != nil else { return }
        cancelAttemptTimeout()
        isConnecting = false
        silentConnect = false
        preferFreshSDP = false
        isConnected = true
        noiseHold = nil
        noiseHistory = NoiseControlHistory()
        // A silent attempt no longer clears the error up front, so clear it here
        // once one actually succeeds.
        connectionError = nil
        DiagnosticsLog.shared.log(
            "connected to \(connectedModel?.rawValue ?? "?"), channel mtu \(channelMtu)")
        stopScanning()
        sendInitialHandshake()
        // Read the software version at connect for diagnostics.
        requestAboutInfo()
        // Fetch the device's EQ preset curves so the graph can visualise each
        // preset's shape. Best-effort: some firmware replies flat or not at all.
        if connectedModel?.supportsCustomEqualizer == true {
            requestPresetCurves()
        }
        startBatteryRefresh()
        if autoConnectShouldNotify {
            autoConnectShouldNotify = false
            onAutoConnected?()
        }
    }

    /// Aborts the in-flight connection. Surfaces an error only for manual
    /// connects; auto-connect attempts fail quietly.
    private func failConnect(_ message: String) {
        cancelAttemptTimeout()
        isConnecting = false
        rfcommChannel?.close()
        rfcommChannel = nil
        let silent = silentConnect
        silentConnect = false
        if !silent { connectionError = message }
    }

    private func sendInitialHandshake() {
        let resp = SppMessage(messageId: .resp, payload: Data([0]))
        sendMessage(resp)

        let managerInfo = SppMessage(
            messageId: .managerInfo,
            payload: Data([1, 1, 0, 1])
        )
        sendMessage(managerInfo)

    }

    func handleReceivedData(_ data: Data) {
        let known = receiveStream.unknownIDs
        for message in receiveStream.receive(data) {
            handleMessage(message)
        }
        for id in receiveStream.unknownIDs.subtracting(known).sorted() {
            DiagnosticsLog.shared.log("unrecognized message id \(id)")
        }
    }

    private func probe(_ text: @autoclosure () -> String) {
        guard CommandLine.arguments.contains("--probe") else { return }
        print(text())
        fflush(stdout)
    }

    private func handleMessage(_ message: SppMessage) {
        guard !message.isFragment else { return }
        if CommandLine.arguments.contains("--probe") {
            print("RX", message.messageId, message.payload.count)
            fflush(stdout)
        }
        switch message.messageId {
        case .multipointInfo:
            multipoint.update(message.payload)
        case .orientation:
            guard motionActive, let pose = BudPose(message.payload) else { return }
            lastSample = Date()
            if origin == nil { origin = pose }
            if let origin { angle = pose.degrees(from: origin) }
        case .headGesture:
            guard gesturesRequested, message.payload.count == 1,
                  let event = message.payload.first, event <= 1,
                  status.isLeftWearing || status.isRightWearing else { return }
            lastGesture = event == 1 ? String(localized: "Nod") : String(localized: "Shake")
            setNoiseControl(event == 1 ? .anc : .ambient)
        case .spatialSettings, .soundEffects:
            applyReply(message.messageId, message.payload)
        case .acknowledgement:
            guard let first = message.payload.first, let id = MessageId(rawValue: first) else { return }
            let reply = Data(message.payload.dropFirst())
            if id == .multipointInfo { multipoint.update(reply) }
            else { applyReply(id, reply) }
        case .extendedStatusUpdated:
            parseExtendedStatusUpdate(message.payload)
            let ack = SppMessage(messageId: .resp, payload: Data([message.messageId.rawValue, 0]))
            sendMessage(ack)
        case .voiceCommands, .noiseMonitor, .noiseReductionLevel, .adaptiveEQ, .setTouchpadOption:
            applyReply(message.messageId, message.payload)
        case .statusUpdated:
            parseStatusUpdate(message.payload)
        case .noiseControlsUpdate:
            // Pushed when the user changes ANC on the earbud itself.
            if !message.payload.isEmpty,
               let mode = NoiseControlMode(rawValue: Int(message.payload[0])) {
                noiseControlReported(mode, source: "earbud")
            }
            // The push also says which earbuds are worn. Placement stays the
            // authority, so a mismatch only asks for a fresh status.
            if message.payload.count >= 2, status.disagreesWithWear(message.payload[1]) {
                requestStatusUpdate(reportFailure: false)
            }
        case .batteryCycles:
            status.health.readCycles(message.payload)
            probe("Cycles \(status.health.left.cycles ?? -1) \(status.health.right.cycles ?? -1)")
        case .caseInfo:
            status.health.readCase(message.payload)
            probe("Case firmware \(status.health.caseFirmware ?? "none")")
        case .overheat:
            guard let value = message.payload.first else { return }
            status.overheating = value != 0
            DiagnosticsLog.shared.log("overheat \(value != 0 ? "reported" : "cleared")")
        case .findMyEarbudsStop:
            // The earbuds end the tone themselves when one is put in. Ignore
            // the late reply to an earlier stop just after a restart.
            if Date().timeIntervalSince(ringStarted) > 1 { isRinging = false }
        case .muteEarbudUpdated where message.payload.count >= 2:
            muted = (message.payload[0] != 0, message.payload[1] != 0)
        case .debugGetAllData:
            parseGetAllData(message.payload)
            status.health.readSensors(message.payload)
            probe("Temperature \(status.health.left.temperature ?? 0) \(status.health.right.temperature ?? 0)")
            // Case flag and level as each earbud saw them. Unverified, so only the probe shows them.
            if message.payload.count >= 101 { probe("Cradle \([UInt8](message.payload[97...100]))") }
            if CommandLine.arguments.contains("--probe") { print("Build",status.softwareVersion); fflush(stdout) }
        case .checkFitResult:
            parseFitResult(message.payload)
        case .customEqualizeRecv:
            parseCustomEqualizerData(message.payload)
        default:
            break
        }
    }

    /// Software version from DEBUG_GET_ALL_DATA. Buds3/4 Pro put 20 ASCII bytes
    /// at offset 2, but older models (Buds2, Buds2 Pro) lay the payload out
    /// differently, and decoding that fixed window as text showed binary noise
    /// as the version. Look for the Samsung build name (e.g. "R510XXU0AWE1")
    /// anywhere in the payload instead; leave the version empty when there's
    /// none, which also keeps the firmware check from comparing against junk.
    private func parseGetAllData(_ payload: Data) {
        if let version = Self.firmwareBuildName(in: payload) {
            status.softwareVersion = version
            DiagnosticsLog.shared.log("software version received")
        } else {
            DiagnosticsLog.shared.log("software version: not found in \(payload.count)-byte payload")
        }
    }

    /// The first Samsung firmware build name in `payload`: a letter, three
    /// digits, then eight uppercase letters or digits.
    nonisolated static func firmwareBuildName(in payload: Data) -> String? {
        let text = String(payload.map { byte -> Character in
            (0x20...0x7E).contains(byte) ? Character(UnicodeScalar(byte)) : " "
        })
        guard let range = text.range(of: "[A-Z][0-9]{3}[A-Z0-9]{8}", options: .regularExpression)
        else { return nil }
        return String(text[range])
    }

    private func parseFitResult(_ payload: Data) {
        guard payload.count >= 2 else { return }
        if fitTestActive { setFitTest(active: false) }
        status.fitLeft = BudsStatus.FitResult(rawValue: Int(payload[0])) ?? .unknown
        status.fitRight = BudsStatus.FitResult(rawValue: Int(payload[1])) ?? .unknown
    }

    /// Parses the CUSTOM_EQUALIZE_RECV payload:
    ///   [presetCount][bandCount][(presetCount - 1) * bandCount preset table][bandCount custom gains]
    /// The flat first preset is omitted on the wire. Each gain is a signed byte.
    /// Populates `presetEqualizerCurves` (for the graph) and, if the custom
    /// block is present and non-flat, `customEqualizerBands`.
    private func parseCustomEqualizerData(_ payload: Data) {
        guard payload.count >= 2 else { return }
        let presetCount = Int(payload[0])
        let bandCount = Int(payload[1])
        guard bandCount > 0, presetCount >= 1 else { return }

        // Reconstruct the full preset table. Preset 0 (Normal) is flat and not
        // sent; presets 1…presetCount-1 follow at offset 2.
        var curves: [[Int]] = [Array(repeating: 0, count: bandCount)] // Normal
        let tableStart = 2
        for p in 1..<presetCount {
            let base = tableStart + (p - 1) * bandCount
            guard base + bandCount <= payload.count else { break }
            var bands: [Int] = []
            for i in 0..<bandCount {
                bands.append(Int(Int8(bitPattern: payload[base + i])))
            }
            curves.append(bands)
        }
        if !curves.isEmpty { status.presetEqualizerCurves = curves }

        // Custom band gains follow the preset table.
        let customStart = 2 + (presetCount - 1) * bandCount
        guard customStart + bandCount <= payload.count else { return }
        var custom: [Int] = []
        for i in 0..<bandCount {
            custom.append(Int(Int8(bitPattern: payload[customStart + i])))
        }
        // CUSTOM_EQUALIZE (send) and the EQ graph are both fixed at 9 bands, so
        // a different firmware band count never reaches the UI.
        guard custom.count == 9 else { return }
        let active = status.equalizerPreset == .custom
        guard restoresCustomEqualizer, CustomEQGuard.isFlat(custom), let saved = savedCustomEqualizer() else {
            // The earbuds' own curve wins, including a flat one.
            status.customEqualizerBands = custom
            // One set on another device is the one to protect from now on.
            if active && !CustomEQGuard.isFlat(custom) { saveCustomEqualizer(custom) }
            return
        }
        if eqGuard.restores(reported: custom, saved: saved, customActive: active) {
            DiagnosticsLog.shared.log("custom EQ was reported flat, sending the saved one again")
            setCustomEqualizer(bands: saved)
        } else {
            // The Buds4 Pro can report a flat table for a curve they are playing,
            // so an empty one never hides the saved curve.
            status.customEqualizerBands = saved
        }
    }

    // MARK: - Custom EQ persistence

    /// UserDefaults key for the persisted custom EQ band table.
    private let customEQKey = "local.ryanfernandes.budspanel.customEqualizerBands"
    /// Where the curve lived under the two earlier bundle identifiers.
    /// Preferences are keyed by bundle id, so an upgrade lands in an empty
    /// domain and the user's curve would silently reset without this.
    private let legacyDomains = ["com.nivorbit.galaxybuds", "com.nivorbit.budsapp"]

    private func savedCustomEqualizer() -> [Int]? {
        guard let saved = UserDefaults.standard.array(forKey: customEQKey) as? [Int], saved.count == 9 else { return nil }
        return saved
    }

    /// Loads the saved custom EQ bands into `status`, if any. Called once on
    /// startup so the user's last custom curve survives reconnects/restarts.
    private func loadCustomEqualizer() {
        if let saved = savedCustomEqualizer() {
            status.customEqualizerBands = saved
            return
        }
        migrateCustomEqualizer()
    }

    /// One-shot carry-over of the curve saved under the previous bundle
    /// identifier. Copies rather than moves: the old domain is left intact so a
    /// downgrade still finds it.
    private func migrateCustomEqualizer() {
        for domain in legacyDomains {
            guard let legacy = UserDefaults(suiteName: domain),
                  let saved = legacy.array(forKey: "\(domain).customEqualizerBands") as? [Int],
                  saved.count == 9
            else { continue }
            status.customEqualizerBands = saved
            UserDefaults.standard.set(saved, forKey: customEQKey)
            DiagnosticsLog.shared.log("migrated custom EQ curve from \(domain)")
            return
        }
    }

    private func saveCustomEqualizer(_ bands: [Int]) {
        UserDefaults.standard.set(bands, forKey: customEQKey)
    }

    private func parseStatusUpdate(_ payload: Data) {
        guard payload.count >= 8 else { return }
        let wasDocked = status.docked
        status.updatePower(left: payload[1], right: payload[2], placement: payload[5],
                           caseLevel: payload[6], flags: payload[7])
        status.isCoupled = payload[3] == 1
        status.mainConnection = BudsStatus.MainConnection(rawValue: Int(payload[4])) ?? status.mainConnection
        acceptedPower(wasDocked: wasDocked)
    }

    private func parseExtendedStatusUpdate(_ p: Data) {
        guard let settings = Buds4Settings(p), settings.model == connectedModel else {
            status.settings = Buds4Settings()
            experimentalControls = false
            multipoint.stop()
            feedback = String(localized: "Unrecognized Buds status. Controls unavailable.")
            return
        }
        let firstStatus = !status.settings.hasStatus
        if firstStatus {
            feedback = nil
            if let saved = LastCase.read(modelID: settings.modelID) {
                status.restoreCaseReading(percent: saved.percent, date: saved.date)
            }
        }
        LastBuds.remember(settings, connected: connectedModel)
        status.settings = settings
        let wasDocked = status.docked
        status.updatePower(left: p[2], right: p[3], placement: p[6], caseLevel: p[7], flags: p[43])
        acceptedPower(wasDocked: wasDocked)
        status.isCoupled = p[4] == 1
        status.mainConnection = BudsStatus.MainConnection(rawValue: Int(p[5])) ?? .right
        status.deviceColor = [356, 360].contains(settings.modelID) ? .white : settings.modelID == 361 ? .pink : .black
        applyReply(.equalizer, Data([p[9]]))
        applyReply(.setTouchpadOption, Data([p[11] >> 4, p[11] & 15]))
        applyReply(.noiseControls, Data([p[12]]))
        applyReply(.setSeamlessConnection, Data([p[19]]))
        applyReply(.setTouchAndHoldNoiseControls, Data([p[21] >> 4, p[21] & 15]))
        status.ambientSoundVolume = min(connectedModel?.maxAmbientVolume ?? 0, Int(p[23]))
        status.ancLevel = min(4,Int(p[24]))
        status.detectConversations = connectedModel == .buds4Pro && p[26] == 1
        status.detectConversationsDuration = min(2,Int(p[27]))
        status.ncWithOneEarbud = p[28] == 1
        status.ambientCustomEnabled = connectedModel == .buds4Pro && p[29] == 1
        status.ambientCustomLeft = min(4,Int(p[30] >> 4))
        status.ambientCustomRight = min(4,Int(p[30] & 15))
        status.sidetone = p[33] == 1
        status.ambientDuringCalls = p[34] == 0
        if firstStatus { verifyCustomEqualizer() }
        if noiseHold == nil { syncSuspendedSettings() }
        if CommandLine.arguments.contains("--probe") {
            if firstStatus { requestHealth() }
            print("Placement", status.placementLeft, status.placementRight, "case", p[7], "flags", p[43])
            print("Decoded", settings.modelID, status.equalizerPreset, status.noiseControlMode, status.batteryLeft, status.batteryRight, status.batteryCase)
        }
    }

    private nonisolated func isGalaxyBudsName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return BudsModel.detect(from: lower)?.isSupported == true
    }

    private nonisolated func uuidStringToBytes(_ uuidString: String) -> [UInt8] {
        let hex = uuidString.replacingOccurrences(of: "-", with: "")
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let nextIndex = hex.index(index, offsetBy: 2)
            let byteString = hex[index..<nextIndex]
            if let byte = UInt8(byteString, radix: 16) {
                bytes.append(byte)
            }
            index = nextIndex
        }
        return bytes
    }
}

// MARK: - CBCentralManagerDelegate

extension BluetoothManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor in
            DiagnosticsLog.shared.log("CoreBluetooth state: \(state.rawValue)")
            switch state {
            case .poweredOn:
                self.access = .ready
                self.connectionError = nil
                self.bluetoothReady = true
                if self.pendingScan {
                    self.pendingScan = false
                    self.performScan()
                }
                if self.autoConnectArmed {
                    self.armConnectNotifications()
                }
            case .unauthorized:
                self.access = .denied
                self.bluetoothReady = false
                if self.rfcommChannel != nil || self.isConnecting { self.dropLink("Bluetooth access removed") }
                self.isScanning = false
                self.pendingScan = false
                self.connectionError = String(
                    localized: "Bluetooth permission denied. Allow MyBuds under System Settings → Privacy & Security → Bluetooth.")
            case .poweredOff:
                self.access = .poweredOff
                self.bluetoothReady = false
                if self.rfcommChannel != nil || self.isConnecting { self.dropLink("Bluetooth turned off") }
                self.isScanning = false
                self.connectionError = String(localized: "Bluetooth is off. Please turn it on.")
            default:
                self.access = state == .unsupported ? .unavailable : .checking
                self.bluetoothReady = false
            }
        }
    }
}

// MARK: - IOBluetoothRFCOMMChannelDelegate

extension BluetoothManager: IOBluetoothRFCOMMChannelDelegate {
    nonisolated func rfcommChannelOpenComplete(
        _ rfcommChannel: IOBluetoothRFCOMMChannel!,
        status error: IOReturn
    ) {
        Task { @MainActor in
            guard self.rfcommChannel === rfcommChannel, self.isConnecting else { return }
            // The status is unreliable on macOS, so trust isOpen() too.
            if error == kIOReturnSuccess || rfcommChannel?.isOpen() == true {
                self.rfcommChannel = rfcommChannel
                self.markConnected()
            }
            // On a genuine failure, the isOpen poll/timeout in connectViaRFCOMM
            // surfaces the error; don't fail here on a lying status.
        }
    }

    nonisolated func rfcommChannelData(
        _ rfcommChannel: IOBluetoothRFCOMMChannel!,
        data dataPointer: UnsafeMutableRawPointer!,
        length dataLength: Int
    ) {
        guard let rfcommChannel, let dataPointer, dataLength > 0,
              dataLength <= Int(UInt16.max) else { return }
        let receivedData = Data(bytes: dataPointer, count: dataLength)
        Task { @MainActor in
            guard self.rfcommChannel === rfcommChannel else { return }
            self.handleReceivedData(receivedData)
        }
    }

    nonisolated func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        DiagnosticsLog.shared.log("rfcomm channel closed")
        Task { @MainActor in
            guard self.rfcommChannel === rfcommChannel else { return }
            self.isConnected = false
            self.rfcommChannel = nil
            self.endSession()
            self.preferFreshSDP = true
        }
    }
}

// MARK: - IOBluetoothDeviceInquiryDelegate

extension BluetoothManager: IOBluetoothDeviceInquiryDelegate {
    nonisolated func deviceInquiryDeviceFound(
        _ sender: IOBluetoothDeviceInquiry!,
        device: IOBluetoothDevice!
    ) {
        guard let device else { return }
        let name = device.name ?? ""
        guard isGalaxyBudsName(name) else { return }

        let discovered = DiscoveredDevice(device: device)
        Task { @MainActor in
            if !self.discoveredDevices.contains(where: { $0.address == discovered.address }) {
                self.discoveredDevices.append(discovered)
            }
        }
    }

    nonisolated func deviceInquiryComplete(
        _ sender: IOBluetoothDeviceInquiry!,
        error: IOReturn,
        aborted: Bool
    ) {
        Task { @MainActor in
            self.isScanning = false
        }
    }
}
