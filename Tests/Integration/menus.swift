import AppKit
import SwiftUI

// Presses the real buttons, switches, sliders and menus of every page through
// accessibility, the way VoiceOver does, and looks at what reaches the earbuds.
//
// Left out because they act outside the test: links, Open Shortcuts, Copy
// diagnostics (clipboard), both update controls (network), Battery alerts
// (notification permission) and Launch at login.

@MainActor
struct Control {
    let node: NSObject
    private func read(_ key: String) -> Any? {
        node.responds(to: Selector(key)) ? node.perform(Selector(key))?.takeUnretainedValue() : nil
    }
    var role: String { read("accessibilityRole") as? String ?? "" }
    var label: String { read("accessibilityLabel") as? String ?? "" }
    var value: String { read("accessibilityValue").map { "\($0)" } ?? "" }
    /// Where a plain element, such as a battery cell, keeps its spoken value.
    var spoken: String { [read("accessibilityValue"), read("accessibilityValueDescription")].compactMap { $0 }.map { "\($0)" }.joined(separator: " ") }
    var enabled: Bool { node.value(forKey: "accessibilityEnabled") as? Bool ?? true }
    var children: [Control] { (read("accessibilityChildren") as? [NSObject] ?? []).map { Control(node: $0) } }
    var all: [Control] { children.flatMap { [$0] + $0.all } }
}

/// One page in a window nobody sees.
@MainActor
final class Screen {
    private let window: NSWindow
    private let view: NSView

    init(_ content: some View) async {
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        view = NSHostingView(rootView: content)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 1400), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        window.orderFrontRegardless()
        await pause(0.35)
    }

    func close() { window.close() }
    var controls: [Control] { Control(node: view).all.filter { !$0.label.isEmpty } }
    var switches: [Control] { controls.filter { $0.role == "AXCheckBox" } }
    func find(_ label: String) -> Control? { controls.first { $0.label == label } ?? controls.first { $0.label.hasPrefix(label + ",") } }
    /// Answers a confirmation dialog, which is a sheet of its own.
    func confirm(_ label: String, line: Int = #line) async {
        await pause(0.5)
        guard let sheet = window.attachedSheet, let root = sheet.contentView else { return check(false, "a dialog asks first", line: line) }
        func buttons(_ v: NSView) -> [NSButton] { (v as? NSButton).map { [$0] } ?? v.subviews.flatMap(buttons) }
        guard let button = buttons(root).first(where: { $0.title == label }) else { return check(false, "“\(label)” is in the dialog: \(buttons(root).map(\.title))", line: line) }
        button.performClick(nil)
        await pause(0.5)
    }
    func has(_ label: String) -> Bool { find(label) != nil }

    func act(_ label: String, _ action: String = "accessibilityPerformPress", line: Int = #line) async {
        guard let control = find(label) else { return check(false, "“\(label)” is on the page. Found: \(controls.map(\.label))", line: line) }
        check(control.enabled, "“\(label)” can be used", line: line)
        control.node.perform(Selector(action))
        await pause(0.12)
    }

    /// A real mouse click inside a button. (0, 0) is its top left corner, (1, 1) the bottom right one.
    func click(_ label: String, x: CGFloat, y: CGFloat, line: Int = #line) async {
        guard let control = find(label) else { return check(false, "“\(label)” is on the page. Found: \(controls.map(\.label))", line: line) }
        let frame = control.node.value(forKey: "accessibilityFrame") as? NSRect ?? .zero
        check(frame.width >= 20 && frame.height >= 20, "“\(label)” is big enough to hit: \(frame.size)", line: line)
        let point = window.convertPoint(fromScreen: NSPoint(x: frame.minX + frame.width * x, y: frame.maxY - frame.height * y))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            window.sendEvent(event)
            await pause(0.03)
        }
        await pause(0.08)
    }

    /// Opens a pop-up menu, picks an item by position and returns all titles.
    @discardableResult
    func pick(_ label: String, _ index: Int?, line: Int = #line) async -> [String] {
        guard let cell = find(label)?.node as? NSPopUpButtonCell, let menu = cell.menu else {
            check(false, "“\(label)” is a menu", line: line); return []
        }
        // SwiftUI fills a menu only as it opens.
        let willShow = Selector(("popUpButtonCell:willShowMenu:"))
        if let delegate = menu.delegate as? NSObject, delegate.responds(to: willShow) { delegate.perform(willShow, with: cell, with: menu) }
        let items = menu.items.enumerated().filter { !$0.element.title.isEmpty && !$0.element.isSeparatorItem && $0.element.action != nil }
        if let index {
            check(items.indices.contains(index), "“\(label)” has item \(index): \(menu.items.map(\.title))", line: line)
            menu.performActionForItem(at: items[index].offset)
            await pause(0.12)
        }
        return items.map(\.element.title)
    }
}

/// Turns every switch of a page on and off again, with those that appear meanwhile.
@MainActor func flip(_ screen: Screen, _ page: String, buds: FakeBuds, except: Set<String> = [], local: Set<String> = []) async -> [String] {
    var done: [String] = []
    func turn(_ label: String, depth: Int) async {
        guard !done.contains(label), !except.contains(label), let before = screen.find(label), before.enabled else { return }
        done.append(label)
        let old = before.value, others = Set(screen.switches.filter(\.enabled).map(\.label))
        for (step, expected) in [(1, old == "1" ? "0" : "1"), (2, old)] {
            let sent = buds.sent.count
            await screen.act(label)
            check(screen.find(label)?.value == expected, "\(page): “\(label)” moves to \(expected) (press \(step))")
            check(local.contains(label) || buds.sent.count > sent, "\(page): “\(label)” reaches the earbuds (press \(step))")
            if depth < 2 {
                for new in screen.switches.filter({ $0.enabled && !others.contains($0.label) }).map(\.label) { await turn(new, depth: depth + 1) }
            }
        }
    }
    for label in screen.switches.map(\.label) { await turn(label, depth: 0) }
    return done
}

@MainActor func quickPanel() async {
    let (app, buds) = setUp()
    app.setExtraFeatures(true)
    var opened = 0
    let s = await Screen(MenuPopoverView(bluetooth: app) { opened += 1 })
    for (label, wire) in [("Off", UInt8(0)), ("Ambient Sound", 2), ("Adaptive", 3), ("Noise Cancelling", 1)] {
        await s.act(label)
        check(buds.mode == wire, "\(label) selects its mode (\(buds.mode))")
    }
    for direction in ["accessibilityPerformIncrement", "accessibilityPerformDecrement"] {
        let sent = buds.sent.count
        await s.act("ANC strength", direction)
        check(buds.sent.count > sent, "ANC strength moves both ways")
    }
    for battery in ["Left battery", "Right battery", "Case battery"] { check(s.has(battery), "VoiceOver names the \(battery)") }
    _ = await flip(s, "Panel", buds: buds)
    let presets = await s.pick("Equalizer preset", nil)
    check(presets.count == EqualizerPreset.allCases.count, "every preset is in the panel: \(presets)")
    for (i, preset) in EqualizerPreset.allCases.enumerated() {
        await s.pick("Equalizer preset", i)
        check(app.status.equalizerPreset == preset, "\(preset) is selected from the panel")
    }
    let sent = buds.sent.count
    await s.act("Refresh battery and settings once")
    check(buds.sent.count > sent, "refresh asks the earbuds")
    for (button, inside) in [("Equalizer", "Next preset"), ("Sound", "Ambient volume"), ("Controls", "Pinch and hold"),
                             ("Motion", "Start preview"), ("Find", "Play sound")] {
        await s.act(button)
        await pause(0.2)
        check(s.has(inside), "\(button) opens its page: \(s.controls.map(\.label))")
        await s.act("Back")
        await pause(0.2)
        check(s.has("All Settings"), "Back from \(button) returns to the panel")
    }
    await s.act("All Settings")
    check(opened == 1, "Settings opens")
    await s.act("Disconnect")
    check(!app.isConnected && app.handedOffToPhone, "Disconnect hands the earbuds over")
    s.close()

    let (simple, _) = setUp()
    let t = await Screen(MenuPopoverView(bluetooth: simple) {})
    check(!t.has("Motion") && t.has("Equalizer"), "without extras the panel is short")
    t.close()
    print("PASS · panel: modes, strength, presets, all pages and back, All Settings, Disconnect")
}

@MainActor func settingsPages() async {
    let (app, buds) = setUp()
    app.setExtraFeatures(true)
    var back = 0
    let s = await Screen(DashboardView(bluetooth: app) { back += 1 })
    var count = 0
    func open(_ row: String, expects inside: String) async {
        await s.act(row); await pause(0.2)
        check(s.has(inside), "\(row) opens its page: \(s.controls.map(\.label))")
    }
    func goBack(to row: String) async {
        await s.act("Back"); await pause(0.2)
        check(s.has(row), "Back returns to the page with \(row)")
    }
    await open("Sound & ANC", expects: "Ambient volume")
    count += await flip(s, "Sound & ANC", buds: buds).count
    for level in ["ANC strength", "Ambient volume"] {
        let sent = buds.sent.count
        await s.act(level, "accessibilityPerformIncrement"); await s.act(level, "accessibilityPerformDecrement")
        check(buds.sent.count > sent, "\(level) reaches the earbuds")
    }
    await goBack(to: "Earbud controls")

    await open("Earbud controls", expects: "Pinch and hold")
    count += await flip(s, "Earbud controls", buds: buds).count
    await goBack(to: "Equalizer")
    await open("Equalizer", expects: "Next preset"); await goBack(to: "Motion & gaming")
    await open("Motion & gaming", expects: "Start preview"); await goBack(to: "Find earbuds")
    await open("Battery", expects: "Details")
    for battery in ["Left battery", "Right battery", "Case battery"] { check(s.has(battery), "VoiceOver names the \(battery) on its page") }
    check(buds.count(.batteryCycles) == 1 && buds.count(.caseInfo) == 1, "battery details are asked for only on this page")
    await s.act("Details"); check(s.find("Details")?.value != "Collapsed", "battery details open")
    await goBack(to: "Find earbuds")
    await open("Find earbuds", expects: "Play sound"); await goBack(to: "Mac & Galaxy phone")
    await open("Mac & Galaxy phone", expects: "Keep both connected"); await goBack(to: "Mac preferences")

    await open("Mac preferences", expects: "Hide icon while disconnected")
    let mic = MicPause.shared.enabled, hides = MenuBarPreferences.hidesWhenDisconnected
    await s.act("Hide icon while disconnected"); check(MenuBarPreferences.hidesWhenDisconnected != hides, "hide icon is stored")
    await s.act("Hide icon while disconnected"); check(MenuBarPreferences.hidesWhenDisconnected == hides, "and undone")
    await s.act("Pause audio while the Buds mic is on"); check(MicPause.shared.enabled != mic, "microphone pause switches")
    if !mic {
        let sound = await Screen(SoundAncView(bluetooth: app) {})
        check(sound.find("Ambient sound during calls")?.enabled == false, "it holds ambient sound during calls off, and shows it")
        sound.close()
    }
    await s.act("Pause audio while the Buds mic is on"); check(MicPause.shared.enabled == mic, "and back")
    check(s.find("Battery alerts")?.enabled == true && s.find("Launch at login")?.enabled == true, "alerts and launch at login are offered")
    await open("Open on connection", expects: "Open Shortcuts"); await goBack(to: "Launch at login")
    await goBack(to: "About")

    await s.act("Extra features"); check(!app.extraFeatures && !s.has("Motion & gaming"), "extras turn off")
    await s.act("Extra features"); check(app.extraFeatures && s.has("Motion & gaming"), "and on")
    await open("About", expects: "Check earbud fit")
    await s.act("Check earbud fit"); check(buds.payloads(.checkFitOfEarbuds).last == [1], "the fit test starts")
    await s.act("Stop"); check(buds.payloads(.checkFitOfEarbuds).last == [0], "and stops")
    check(s.has("Check for updates") && s.has("Copy diagnostics") && s.has("Open source credits and license"), "About is complete: \(s.controls.map(\.label))")
    await goBack(to: "Mac preferences")
    await s.act("Back to quick controls"); check(back == 1, "Settings go back to the panel")
    s.close()
    print("PASS · settings: every page opens and returns, \(count) switches reach the earbuds and turn back")
}

@MainActor func equalizerPage() async {
    let (app, buds) = setUp()
    let s = await Screen(EqualizerView(bluetooth: app) {})
    let first = app.status.equalizerPreset
    await s.act("Next preset"); check(app.status.equalizerPreset != first, "next preset")
    await s.act("Previous preset"); check(app.status.equalizerPreset == first, "previous preset")
    await s.act("Edit a copy")
    check(app.status.equalizerPreset == first, "nothing changes before confirming")
    await s.confirm("Replace custom EQ"); check(app.status.equalizerPreset == .custom, "a copy becomes Custom")
    for band in ["63 Hz", "125 Hz", "250 Hz", "500 Hz", "1 kHz", "2 kHz", "4 kHz", "8 kHz", "16 kHz"] {
        let before = app.status.customEqualizerBands
        await s.act(band, "accessibilityPerformDecrement")
        await pause(0.2)
        check(app.status.customEqualizerBands != before, "\(band) moves")
    }
    await pause(0.4)
    check(buds.table == app.status.customEqualizerBands && savedCurve() == buds.table, "the bands are on the earbuds and saved")
    let sent = buds.sent.count
    await s.act("Stereo balance", "accessibilityPerformIncrement"); await pause(0.3)
    check(buds.sent.count > sent, "balance reaches the earbuds")
    _ = await flip(s, "Equalizer", buds: buds, local: ["Restore my custom EQ"])
    s.close()
    print("PASS · equalizer: presets, a copy, nine bands and balance")
}

@MainActor func motionAndFind() async {
    let (app, buds) = setUp()
    app.setExtraFeatures(true)
    let m = await Screen(MotionView(bluetooth: app) {})
    await m.act("Start preview"); check(app.motionActive, "the motion preview starts")
    await m.act("Recenter"); await m.act("Stop"); check(!app.motionActive, "and stops")
    _ = await flip(m, "Motion", buds: buds)
    m.close()
    let f = await Screen(FindMyEarbudsView(bluetooth: app) {})
    check(f.find("Play sound")?.enabled == false, "no ringing while worn")
    buds.move(0x22); await pause(0.2)
    await f.act("Play sound"); check(buds.count(.findMyEarbudsStart) == 1 && f.has("Stop"), "Play sound rings")
    await f.act("Left"); check(f.find("Left")?.value == "1", "one side can be silenced")
    await f.act("Stop"); check(buds.count(.findMyEarbudsStop) == 1 && f.has("Play sound"), "Stop stops")
    f.close()
    print("PASS · motion, gaming, find and mute")
}
