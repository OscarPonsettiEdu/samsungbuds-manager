import AppKit
import SwiftUI

// Runs the real app code against simulated earbuds. No Bluetooth, no hardware.
// The process has its own preferences, cleared at the start and at the end.

/// Behaves like Buds4 Pro as far as the app can tell.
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
    private(set) var sent: [SppMessage] = []
    private weak var app: BluetoothManager?

    func connect(_ app: BluetoothManager) {
        self.app = app
        unreachable = false
        app.connectSimulated(.buds4Pro) { [unowned self] in self.receive($0) }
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
            reply(.customEqualizeRecv, [2, 9] + (bass + table).map { UInt8(bitPattern: Int8($0)) })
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
        if echo { reply(.noiseControlsUpdate, [mode]) }
    }

    func move(_ placement: UInt8) {
        self.placement = placement
        reply(.statusUpdated, [4, levels.left, levels.right, 1, 0, placement, levels.box, 0])
    }

    func sendStatus() {
        var p = [UInt8](repeating: 0, count: 62)
        (p[0], p[1], p[2], p[3], p[4]) = (4, 13, levels.left, levels.right, 1)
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

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
Task { @MainActor in
    let start = Date()
    // test.sh runs the parts side by side, each under its own name and preferences.
    let parts: [String: @MainActor () async -> Void] = [
        "panel": { await packets(); await quickPanel() },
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
