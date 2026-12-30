import AppKit

// Hiding the menu bar icon saves a default, and that change asks the icon to
// refresh again. Runs under its own preferences, not those of MyBuds.
@MainActor
func testHiddenIcon() {
    let defaults = UserDefaults.standard
    let domain = ProcessInfo.processInfo.processName
    defaults.removePersistentDomain(forName: domain)
    defer { defaults.removePersistentDomain(forName: domain) }

    let manager = BluetoothManager()
    let bar = StatusBarController(bluetooth: manager)
    defaults.set(true, forKey: "hideMenuBarIconWhenDisconnected")
    precondition(MenuBarPreferences.hidesWhenDisconnected)
    // The icon always stays for the first seconds after launch.
    RunLoop.main.run(until: Date().addingTimeInterval(3.2))

    bar.updateIcon(connected: false, status: manager.status)
    precondition(bar.statusItem?.isVisible == false, "the icon hides while disconnected")
    bar.updateIcon(connected: true, status: manager.status)
    precondition(bar.statusItem?.isVisible == true, "and returns on connection")
}
_ = NSApplication.shared
NSApp.setActivationPolicy(.accessory)
MainActor.assumeIsolated { testHiddenIcon() }
print("PASS · the menu bar icon hides and returns")
