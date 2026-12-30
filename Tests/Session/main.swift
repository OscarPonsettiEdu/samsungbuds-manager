import Foundation

// Runs the real session code without Bluetooth. The stand-in device reads as
// connected but has no channel, so every write fails.
@MainActor
func testFailedWrites() {
    let manager = BluetoothManager()
    manager.enterDemoMode()
    let status = manager.status
    precondition(manager.canControl)
    precondition(!manager.sendMessage(SppMessage(messageId: .setSidetone, payload: Data([1]))))

    func unchanged<T: Equatable>(_ name: String, _ read: () -> T, _ write: () -> Void) {
        let before = read()
        write()
        precondition(read() == before, "\(name) changed after a failed write")
    }
    unchanged("ANC strength", { status.ancLevel }) { manager.setAncLevel(1) }
    unchanged("Ambient volume", { status.ambientSoundVolume }) { manager.setAmbientVolume(3) }
    unchanged("One earbud", { status.ncWithOneEarbud }) { manager.setNoiseControlWithOneEarbud(true) }
    unchanged("Balance", { status.settings.balance }) { manager.setBalance(3) }
    unchanged("Adaptive EQ", { status.settings.adaptiveEQ }) { manager.setOption(.adaptiveEQ, false) }
    unchanged("Voice detect", { status.detectConversations }) { manager.setDetectConversations(false) }
    unchanged("Voice detect time", { status.detectConversationsDuration }) { manager.setDetectConversationsDuration(2) }
    unchanged("Sidetone", { status.sidetone }) { manager.setSidetone(true) }
    unchanged("Ambient in calls", { status.ambientDuringCalls }) { manager.setAmbientDuringCalls(true) }
    unchanged("Hold action", { [status.touchHoldLeft, status.touchHoldRight] }) {
        manager.setTouchHoldActions(left: .volume, right: .volume)
    }
    unchanged("Noise cycle", { [status.noiseCycleLeft, status.noiseCycleRight] }) {
        manager.setNoiseControlCycle(left: .ancAdaptive, right: .ancAdaptive)
    }
    unchanged("Custom ambient", { [status.ambientCustomLeft, status.ambientCustomRight, status.ambientCustomEnabled ? 1 : 0] }) {
        manager.setCustomAmbient(enabled: true, left: 4, right: 4)
    }
    unchanged("Boost voices", { status.settings.boost }) { manager.updateAmbient(boost: true) }
    unchanged("Noise reduction", { status.settings.reduction }) { manager.updateAmbient(reduction: 9) }
    unchanged("EQ preset", { status.equalizerPreset }) { manager.setEqualizer(.soft) }
}
MainActor.assumeIsolated { testFailedWrites() }
print("PASS · settings keep their real value when a write fails")
