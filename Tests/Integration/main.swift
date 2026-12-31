import AppKit
import SwiftUI

// Runs the real app code against simulated earbuds. No Bluetooth, no hardware.
// The process has its own preferences, cleared at the start and at the end.

/// Behaves like Buds4 Pro as far as the app can tell, including their bad habits.
@MainActor
final class FakeBuds {
    var modelID = 359
    var preset: UInt8 = 1
    var table = [Int](repeating: 0, count: 9)
    var mode: UInt8 = 1
    var placement: UInt8 = 0x11
    var seamless: UInt8 = 0
    var levels: (left: UInt8, right: UInt8, box: UInt8) = (80, 78, 60)
    /// Lost link: nothing arrives.
    var unreachable = false
    /// Buds4 Pro can forget the custom table when the noise mode changes.
    var dropsTable = false
    /// Or answer with an empty table while playing the right one.
    var reportsFlat = false
    private(set) var sent: [SppMessage] = []
    private weak var app: BluetoothManager?

    func connect(_ app: BluetoothManager, as model: BudsModel = .buds4Pro) {
        self.app = app
        unreachable = false
        app.connectSimulated(model) { [unowned self] in self.receive($0) }
        sendStatus()
    }

    func disconnect() {
        unreachable = true
        app?.endSession()
        app?.isConnected = false
    }

    func count(_ id: MessageId) -> Int { sent.filter { $0.messageId == id }.count }
    func payloads(_ id: MessageId) -> [[UInt8]] { sent.filter { $0.messageId == id }.map { [UInt8]($0.payload) } }
    func forget() { sent = [] }

    private func receive(_ message: SppMessage) -> Bool {
        guard !unreachable else { return false }
        sent.append(message)
        let p = [UInt8](message.payload)
        switch message.messageId {
        case .customEqualize: table = p.dropFirst().map { Int(Int8(bitPattern: $0)) }
        case .equalizer: preset = p[0]
        case .noiseControls: change(mode: p[0], echo: false)
        case .customEqualizeRecv:
            let bass: [Int] = [5, 5, 4, 1, 0, 0, 0, 0, 0]
            let custom = reportsFlat ? [Int](repeating: 0, count: 9) : table
            reply(.customEqualizeRecv, [2, 9] + (bass + custom).map { UInt8(bitPattern: Int8($0)) })
        case .setSeamlessConnection: seamless = p[0]
        case .extendedStatusUpdated: sendStatus()
        default: break
        }
        // Options come back in an acknowledgement a moment later. The app shows
        // some of them only then. This firmware never confirms the adaptive EQ.
        if !p.isEmpty, ![.resp, .adaptiveEQ, .customEqualize].contains(message.messageId) {
            Task { @MainActor [weak self] in
                guard let self, !self.unreachable else { return }
                self.reply(.acknowledgement, [message.messageId.rawValue] + p)
            }
        }
        return true
    }

    func reply(_ id: MessageId, _ payload: [UInt8]) {
        app?.handleReceivedData(SppMessage(messageId: id, payload: Data(payload), isResponse: true).encode(legacy: false))
    }

    /// Someone pinched an earbud.
    func change(mode: UInt8, echo: Bool = true) {
        self.mode = mode
        if dropsTable { table = [Int](repeating: 0, count: 9) }
        if echo { reply(.noiseControlsUpdate, [mode]) }
    }

    func move(_ placement: UInt8) {
        self.placement = placement
        reply(.statusUpdated, [4, levels.left, levels.right, 1, 0, placement, levels.box, 0])
    }

    func sendStatus() {
        var p = [UInt8](repeating: 0, count: 62)
        (p[0], p[1], p[2], p[3], p[4]) = (4, modelID < 359 ? 14 : 13, levels.left, levels.right, 1)
        (p[6], p[7], p[9], p[10], p[12]) = (placement, levels.box, preset, 255, mode)
        for i in [14, 16] { p[i] = UInt8(modelID & 255); p[i + 1] = UInt8(modelID >> 8) }
        (p[19], p[25]) = (seamless, 16)
        reply(.extendedStatusUpdated, p)
    }
}

@MainActor var checks = 0
@MainActor func check(_ condition: Bool, _ what: String, line: Int = #line) {
    checks += 1
    if !condition { print("FAIL · line \(line): \(what)"); clean(); exit(1) }
}
@MainActor func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
let curveKey = "local.ryanfernandes.budspanel.customEqualizerBands"
func clean() { UserDefaults.standard.removePersistentDomain(forName: domain) }
@MainActor func savedCurve() -> [Int]? { UserDefaults.standard.array(forKey: curveKey) as? [Int] }
let flat = [Int](repeating: 0, count: 9)

/// The pair in use. Kept alive for the whole part.
@MainActor var current: (app: BluetoothManager, buds: FakeBuds)?

/// Fresh earbuds and app. `saved` is the person's own custom EQ.
@MainActor func setUp(saved: [Int] = flat, preset: UInt8 = 1) -> (BluetoothManager, FakeBuds) {
    current?.buds.unreachable = true // nothing late from the previous pair
    clean()
    UserDefaults.standard.set(saved, forKey: curveKey)
    let app = BluetoothManager(), buds = FakeBuds()
    buds.preset = preset
    buds.table = saved
    current = (app, buds)
    buds.connect(app)
    check(app.canControl, "the simulated earbuds accept controls")
    return (app, buds)
}

@MainActor func packets() async {
    let (app, buds) = setUp()
    check(app.status.batteryLeft == 80 && app.status.batteryRight == 78 && app.status.isLeftWearing, "levels and placement arrive")
    check(app.status.deviceColor == .black && app.artworkID == 359, "the finish is recognised")
    buds.move(0x33); check(app.status.bothDocked, "both back in the case")
    buds.change(mode: 2); check(app.status.noiseControlMode == .ambient, "a mode chosen on an earbud shows in the app")
    app.setEqualizer(.dynamic); check(buds.preset == 3, "a preset reaches the earbuds")
    let mine = [4, 3, 2, 0, 0, 0, 0, -1, -2]
    app.setCustomEqualizer(bands: mine)
    check(buds.table == mine && buds.preset == 7 && savedCurve() == mine, "so does a custom curve, which is also saved")
    buds.disconnect(); buds.connect(app)
    check(app.status.customEqualizerBands == mine, "and is back after a reconnection")
    print("PASS · live packets, presets and the custom curve")
}

@MainActor func customEqualizer() async {
    let mine = [4, 3, 2, 0, 0, 0, 0, -1, -2]
    do { // Off unless asked for.
        let (app, buds) = setUp(saved: mine, preset: 7)
        check(!app.restoresCustomEqualizer, "recovery starts off")
        buds.table = flat // chosen on the phone
        app.requestPresetCurves()
        buds.change(mode: 2)
        await pause(1.1)
        check(buds.count(.customEqualize) == 0 && buds.table == flat, "a flat curve set on the phone is left alone")
        check(app.status.customEqualizerBands == flat && savedCurve() == mine, "and shown, without losing the saved one")
        app.setRestoresCustomEqualizer(true)
        await pause(1.1)
        check(buds.table == mine, "switching recovery on brings the saved curve back")
        check(BluetoothManager().restoresCustomEqualizer, "and the choice is remembered")
    }
    do {
        let (app, buds) = setUp(saved: mine, preset: 7)
        app.setRestoresCustomEqualizer(true)
        await pause(1.1)
        buds.dropsTable = true
        app.setNoiseControl(.ambient)
        buds.change(mode: 2)
        check(buds.table == flat, "the simulated earbuds forgot the curve")
        await pause(1.1)
        check(buds.table == mine && buds.preset == 7, "the curve is back after a mode change")
        buds.dropsTable = false
        buds.disconnect()
        buds.table = flat // forgotten while powered off
        buds.connect(app)
        await pause(1.1)
        check(buds.table == mine, "the curve is back after a reconnection")
    }
    do { // Earbuds that always answer flat.
        let (app, buds) = setUp(saved: mine, preset: 7)
        buds.reportsFlat = true
        app.setRestoresCustomEqualizer(true)
        for _ in 0..<6 { app.requestPresetCurves() }
        check(buds.count(.customEqualize) <= 2, "no endless resending")
        check(app.status.customEqualizerBands == mine && savedCurve() == mine, "a false flat answer never empties the EQ on screen")
    }
    do { // Changed on the phone.
        let (app, buds) = setUp(saved: mine, preset: 7)
        let phone = [0, 0, 1, 2, 3, 2, 1, 0, 0]
        app.setRestoresCustomEqualizer(true)
        buds.table = phone
        app.requestPresetCurves()
        check(savedCurve() == phone && buds.count(.customEqualize) == 0, "a curve set on the phone wins")
    }
    do { // Presets aren't touched.
        let (app, buds) = setUp(saved: mine, preset: 3)
        app.setRestoresCustomEqualizer(true)
        buds.change(mode: 2)
        await pause(1.1)
        check(buds.preset == 3 && buds.count(.customEqualize) == 0 && app.status.equalizerPreset == .dynamic, "other presets are left alone")
    }
    print("PASS · custom EQ survives mode changes, power off and false flat answers")
}

@MainActor func caseAndPlacement() async {
    let (app, buds) = setUp()
    func scene() -> CaseScene { app.status.scene(connected: app.isConnected) }
    check(scene() == .out && app.status.isLeftWearing, "worn")
    buds.move(0x31); check(scene() == .open(left: true, right: false), "left one back in the case")
    buds.move(0x33); check(scene() == .open(left: true, right: true), "both in, lid open")
    buds.move(0x44); check(scene() == .closed, "lid closed")
    buds.move(0x33); buds.disconnect(); check(scene() == .closed, "closing the lid ends the link")
    buds.connect(app)
    buds.move(0x13); check(scene() == .open(left: false, right: true), "left one taken out alone")
    buds.move(0x14); check(scene() == .shut(left: false, right: true), "lid closed over the other one")
    buds.move(0x13); check(scene() == .open(left: false, right: true), "and opened again")
    buds.move(0x10); check(scene() == .shut(left: false, right: true), "the one inside goes quiet as the lid closes")
    buds.move(0x10); check(scene() == .shut(left: false, right: true), "and stays there")
    buds.move(0x13); check(scene() == .open(left: false, right: true), "until the lid opens")
    buds.move(0x11); buds.move(0x10); check(scene() == .out, "an earbud lost while worn is not in the case")
    buds.move(0x33); buds.move(0x30); check(scene() == .open(left: true, right: true), "one of two going quiet leaves the lid open")
    buds.move(0x31); buds.move(0x01); check(scene() == .shut(left: true, right: false), "the same on the left")
    let rim = CaseHinge.outline.map { CaseHinge.point(CaseHinge.lid($0.x, $0.y, 0, angle: 0)) }
    check(rim.allSatisfy { CaseHinge.bodyPath.boundingRect.insetBy(dx: -4, dy: -4).contains($0) }, "a closed lid sits on the case")
    let front = [0.0, 0.4, 0.9, CaseHinge.openAngle].map { CaseHinge.point(CaseHinge.lid(0, 1, 0, angle: $0)).y }
    check(front == front.sorted(by: >), "the front of the lid only rises while it opens: \(front)")
    let still = CaseHinge.lid(0.4, -0.94, 0, angle: 1.7), start = CaseHinge.lid(0.4, -0.94, 0, angle: 0.6)
    check(abs(still.y - start.y) < 0.001 && abs(still.z - start.z) < 0.001, "the hinge itself stays put")
    let shown = ShownCase(), open = CaseScene.open(left: true, right: true), panel = Date(), t = Date()
    shown.show(.closed, connected: false, panel: panel, now: t)
    check(shown.waiting(.out, known: false, panel: panel) == .closed, "the case stays closed while connecting")
    check(shown.start(for: open, connected: true, panel: panel, now: t) == .closed, "with the panel open, a new connection opens the lid")
    shown.show(open, connected: true, panel: panel, now: t)
    check(shown.start(for: open, connected: true, panel: panel, now: t) == nil, "but only once")
    check(shown.start(for: .closed, connected: false, panel: panel, now: t) == open, "a lost link closes it")
    shown.show(.closed, connected: true, panel: panel, now: t + 1)
    check(shown.start(for: .closed, connected: false, panel: panel, now: t + 1.3) == open, "a lid still closing finishes")
    check(shown.start(for: .closed, connected: false, panel: panel, now: t + 3) == nil, "a closed one stays")
    check(shown.start(for: open, connected: false, panel: nil) == nil && shown.start(for: .closed, connected: false, panel: panel + 9) == nil, "reopening the panel plays nothing")
    check(BudsArt.glow(for: 359) != BudsArt.glow(for: 360), "black and white have their own light")
    for (id, color) in [(359, BudsStatus.DeviceColor.black), (360, .white), (355, .black), (356, .white)] {
        let app = BluetoothManager(), buds = FakeBuds()
        buds.modelID = id
        guard id >= 359 else { continue }
        buds.connect(app)
        check(app.status.deviceColor == color && app.artworkID == id, "finish \(id) is recognised")
    }
    print("PASS · case, single earbuds and black or white from live packets")
}

@MainActor func finder() async {
    let (app, buds) = setUp()
    app.findMyBuds(start: true)
    check(!app.isRinging && buds.count(.findMyEarbudsStart) == 0, "never rings in the ears")
    buds.move(0x33); app.findMyBuds(start: true)
    check(!app.isRinging && buds.count(.findMyEarbudsStart) == 0, "nor with both in the case")
    for (placement, left, right) in [(0x32, true, false), (0x23, false, true), (0x22, false, false)] as [(UInt8, Bool, Bool)] {
        buds.move(placement); app.findMyBuds(start: true)
        check(app.isRinging && app.muted == (left, right), "only the earbuds outside the case ring (\(placement))")
        if left || right { check(buds.payloads(.muteEarbud).last == [left ? 1 : 0, right ? 1 : 0], "and the earbuds are told") }
        app.findMyBuds(start: false)
        check(!app.isRinging && buds.payloads(.findMyEarbudsStop).count == buds.count(.findMyEarbudsStart), "stops once")
    }
    app.findMyBuds(start: true); await pause(1.1)
    buds.reply(.muteEarbudUpdated, [1, 0]); check(app.muted == (true, false), "a mute the earbuds report is shown")
    buds.reply(.findMyEarbudsStop, []); check(!app.isRinging, "a tone the earbuds end is over here too")
    app.findMyBuds(start: true)
    let stops = buds.count(.findMyEarbudsStop)
    app.endSession(); check(buds.count(.findMyEarbudsStop) == stops + 1 && !app.isRinging, "leaving stops the tone")
    print("PASS · find: only the missing earbud rings, never in the ears")
}

@MainActor func caseAge() async {
    let (app, _) = setUp()
    // The age of the case reading is right each time the panel opens.
    app.status.restoreCaseReading(percent: 60, date: Date().addingTimeInterval(-57))
    let opening = Opening()
    let panel = await Screen(OpeningView(app: app, opening: opening))
    func age() -> Bool { panel.controls.contains { $0.spoken.contains(String(localized: "\(1) min ago")) } }
    check(panel.find("Case battery")?.spoken.contains("60%") == true && !age(), "less than a minute old")
    await pause(3.2)
    opening.at = .now; await pause(0.3)
    check(age(), "a minute old by the time the panel opens: \(panel.controls.map { $0.label + " " + $0.spoken })")
    panel.close()
    print("PASS · the age of the case reading is current when the panel opens")
}
@MainActor func microphone() async {
    let mine = [4, 3, 2, 0, 0, 0, 0, -1, -2]
    let (app, buds) = setUp(saved: mine, preset: 7)
    app.setRestoresCustomEqualizer(true)
    await pause(1.1)
    buds.dropsTable = true
    app.microphoneChanged(active: true)
    buds.change(mode: 2) // opening the microphone switches to ambient
    check(buds.mode == 1, "the mode is put back during dictation")
    app.microphoneChanged(active: false)
    await pause(1.2)
    check(buds.table == mine && buds.preset == 7, "dictation doesn't cost the custom EQ")
    print("PASS · dictation keeps the listening mode and the custom EQ")
}

/// Stands in for Spotify or Music.
final class FakePlayer: @unchecked Sendable {
    private let lock = NSLock()
    private var state = true
    /// False while macOS doesn't tell what is playing.
    var readable = true
    /// How long the player takes to answer.
    var delay: Duration = .zero
    var playing: Bool { get { lock.withLock { state } } set { lock.withLock { state = newValue } } }
    var session: MicPauseSession {
        MicPauseSession(current: { try? await Task.sleep(for: self.delay); return self.readable ? .init(app: "music#1", playing: self.playing) : nil },
                        send: { self.playing = $0 == .play; return true })
    }
}

@MainActor func pausedMusic() async {
    let player = FakePlayer()
    var session = player.session
    await session.handle(.on); await pause(0.2)
    check(!player.playing, "music pauses for the microphone")
    await session.finish()
    check(player.playing, "switching the option off during a recording gives the music back")
    session = player.session
    await session.handle(.on); await pause(0.2); await session.handle(.off); await pause(0.2)
    check(player.playing, "so does the end of the recording")
    player.playing = false // paused by hand
    await session.finish()
    check(!player.playing, "music paused by hand stays paused")
    session = player.session
    await session.handle(.on); await pause(0.2); await session.finish()
    check(!player.playing, "even when a recording was on")
    player.playing = true; player.readable = false
    session = player.session
    await session.handle(.on); await pause(1.1)
    check(player.playing, "music that couldn't be resumed is never paused")
    await session.finish()
    session = player.session
    await session.handle(.on); await pause(0.2); player.readable = true; await pause(0.5)
    check(!player.playing, "a late answer still pauses it")
    await session.finish(); check(player.playing, "and it comes back")
    // Quitting. The main thread is blocked meanwhile, like in the real app.
    func quit(_ session: MicPauseSession, _ delegate: AppDelegate? = nil) {
        let app = delegate ?? AppDelegate()
        MicPause.shared.session = session
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        MicPause.shared.session = nil
    }
    player.playing = true; player.delay = .milliseconds(150)
    session = player.session
    await session.handle(.on); await pause(0.3)
    check(!player.playing, "paused again")
    quit(session); check(player.playing, "quitting during a recording gives the music back")
    session = player.session
    await session.handle(.on); await pause(0.3); await session.handle(.off)
    check(!player.playing, "the recording has just ended")
    quit(session); check(player.playing, "quitting while the music is coming back doesn't lose it")
    session = player.session
    await session.handle(.on); await pause(0.3); await session.handle(.disconnected)
    quit(session); check(!player.playing, "music stays paused once the Buds are gone")
    player.delay = .seconds(30)
    session = player.session
    await session.handle(.on)
    let start = Date()
    quit(session); check(Date().timeIntervalSince(start) < 4, "a player that doesn't answer can't hold up quitting")

    let delegate = AppDelegate(), buds = FakeBuds()
    buds.connect(delegate.bluetooth)
    delegate.bluetooth.setDetectConversations(true); await pause(0.1)
    delegate.bluetooth.microphoneChanged(active: true); await pause(0.1)
    check(buds.payloads(.setDetectConversations).last == [0], "voice detect is suspended during a recording")
    quit(player.session, delegate)
    check(buds.payloads(.setDetectConversations).last == [1], "and back on when MyBuds quits")
    buds.unreachable = true
    print("PASS · paused music comes back when the option is switched off or MyBuds quits")
}

/// What the app may skip, and what it must not.
@MainActor func quietWork() async {
    let (app, buds) = setUp()
    final class Count: @unchecked Sendable { var value = 0 }
    let redraws = Count()
    func watch() {
        withObservationTracking { _ = (app.status.settings, app.timeLeft, app.status.batteryLeft, app.status.caseLabel) } onChange: { redraws.value += 1 }
    }
    watch(); buds.sendStatus(); check(redraws.value == 0, "the same status again redraws nothing")
    buds.levels.left = 79; buds.sendStatus(); check(redraws.value == 1, "a new level does")

    // The menu bar follows the earbuds without the two-second timer.
    clean()
    UserDefaults.standard.set("lowest", forKey: "menuBarDisplay")
    let delegate = AppDelegate(), pair = FakeBuds()
    delegate.bluetooth.bluetoothReady = true
    delegate.statusBarController = StatusBarController(bluetooth: delegate.bluetooth)
    delegate.startObservingStatus()
    func title() -> String { delegate.statusBarController?.statusItem?.button?.title ?? "" }
    check(delegate.pollTimer != nil && title().isEmpty, "looks for earbuds while disconnected")
    pair.connect(delegate.bluetooth); await pause(0.1)
    check(delegate.pollTimer == nil, "and stops once they are connected")
    check(title().contains("78%"), "the menu bar shows the lower earbud: \(title())")
    pair.levels.right = 41; pair.sendStatus(); await pause(0.1)
    check(title().contains("41%"), "and follows it at once: \(title())")
    pair.change(mode: 2); await pause(0.1)
    check(delegate.statusBarController?.statusItem?.button?.toolTip?.contains(NoiseControlMode.ambient.displayName) == true, "the tooltip follows the mode")
    delegate.bluetooth.setExtraFeatures(true)
    delegate.bluetooth.assignPreset(.bassBoost, to: "com.apple.finder"); await pause(0.1)
    check(delegate.pollTimer != nil, "apps with their own preset need the timer")
    delegate.bluetooth.assignPreset(nil, to: "com.apple.finder"); await pause(0.1)
    check(delegate.pollTimer == nil, "and no longer without them")
    pair.disconnect(); await pause(0.1)
    check(delegate.pollTimer != nil && title().isEmpty, "a lost link starts looking again")
    pair.connect(delegate.bluetooth); await pause(0.1)
    check(delegate.pollTimer == nil && title().contains("41%"), "and a new one stops it")
    print("PASS · no work for unchanged status, menu bar without polling")
}
@MainActor func fitTest() async {
    let (app, buds) = setUp()
    app.setFitTest(active: true)
    check(app.fitTestActive && buds.payloads(.checkFitOfEarbuds).last == [1], "the fit test runs")
    buds.reply(.checkFitResult, [1, 0])
    check(app.fitTestActive && app.status.fitLeft != .unknown, "and shows each result until it is stopped")
    app.endSession()
    check(!app.fitTestActive && buds.payloads(.checkFitOfEarbuds).last == [0], "leaving stops it")
    print("PASS · fit test")
}

@MainActor func firstLaunch() async {
    clean()
    let suite = "MyBuds.Integration." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let welcome = Welcome(defaults: defaults)
    check(welcome.isShowing && welcome.step == .connect, "a new Mac sees the welcome")
    let (app, _) = setUp()
    welcome.advance(from: app); check(welcome.step == .fit, "then the fit test")
    welcome.advance(from: app); check(!welcome.isShowing, "then it ends")
    check(!Welcome(defaults: defaults).isShowing, "and never comes back")
    check(!Welcome(defaults: .standard).isShowing, "people who already use MyBuds don't see it")
    for (access, title) in [(.ask, "Allow Bluetooth"), (.denied, "Open Privacy Settings"), (.poweredOff, "Bluetooth Settings"),
                            (.unavailable, "Bluetooth Settings"), (.ready, "Connect")] as [(BluetoothManager.Access, LocalizedStringKey)] {
        check(WelcomeView.connectTitle(access) == title, "the button says what it opens (\(access))")
    }
    // The standard Buds4 have no fit test, with or without their experimental controls.
    for controls in [false, true] {
        let plain = BluetoothManager(), buds4 = FakeBuds()
        buds4.modelID = 355
        buds4.connect(plain, as: .buds4)
        if controls { plain.enableBuds4Controls(); check(plain.canControl, "the Buds4 controls are on") }
        let short = Welcome(step: .connect), page = await Screen(WelcomeView(bluetooth: plain, welcome: short) {})
        check(page.has("Continue") && !page.has("Skip setup"), "one step on the Buds4: \(page.controls.map(\.label))")
        await page.act("Continue"); check(!short.isShowing, "and it ends without a fit test")
        page.close()
        let other = await Screen(WelcomeView(bluetooth: plain, welcome: Welcome(step: .fit)) {})
        check(!other.has("Check earbud fit"), "not even after swapping earbuds halfway")
        other.close()
    }
    let pro = await Screen(WelcomeView(bluetooth: app, welcome: Welcome(step: .fit)) {})
    check(pro.has("Check earbud fit") && pro.has("Skip setup"), "the Buds4 Pro get the test")
    pro.close()
    print("PASS · welcome only once, only for new people, with the fit test on the Buds4 Pro only")
}

@Observable @MainActor final class Opening { var at: Date? }
struct OpeningView: View {
    let app: BluetoothManager, opening: Opening
    var body: some View { MenuPopoverView(bluetooth: app, welcome: Welcome(defaults: nil)) {}.environment(\.budsPresentation, opening.at) }
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
Task { @MainActor in
    let start = Date()
    // test.sh runs the parts side by side, each under its own name and preferences.
    let parts: [String: @MainActor () async -> Void] = [
        "welcome": { await fitTest(); await firstLaunch() },
        "panel": { await packets(); await quickPanel() },
        "eq": { await customEqualizer() },
        "mic": { await microphone(); await pausedMusic() },
        "case": { await caseAndPlacement(); await caseAge(); await finder(); await quietWork() },
        "mouse": { await clickAreas() },
        "settings": { await settingsPages() },
        "pages": { await equalizerPage(); await motionAndFind() }
    ]
    guard let run = CommandLine.arguments.dropFirst().first.flatMap({ parts[$0] }) else { fatalError("say which part") }
    await run()
    clean()
    print("PASS · \(checks) integration checks in \(Int(Date().timeIntervalSince(start))) s")
    exit(0)
}
application.run()
