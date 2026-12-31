import SwiftUI

/// "Find My Earbuds" detail page: rings both earbuds and lets you silence one
/// side while searching for the other. The speaker glyph and its line sit
/// straight on the glass above the full-width ring capsule; the Mute section
/// only appears while the tone plays.
struct FindMyEarbudsView: View {
    @Bindable var bluetooth: BluetoothManager
    let onBack: () -> Void

    private var isRinging: Bool { bluetooth.isRinging }

    private var tint: Color { .accentColor }

    var body: some View {
        DetailPage(title: "Find earbuds", onBack: { stopRinging(); onBack() }) {
            ringControl
            if isRinging {
                GlassDivider()
                muteSection
            }
        }
        .onDisappear { stopRinging() }
        .onChange(of: bluetooth.canRing) { _, allowed in if !allowed { stopRinging() } }
        .task(id: isRinging) {
            guard isRinging else { return }
            do { try await Task.sleep(for: .seconds(15)); stopRinging() } catch {}
        }
    }

    private var ringControl: some View {
        VStack(spacing: 14) {
            Image(systemName: isRinging ? "speaker.wave.3.fill" : "speaker.wave.2")
                .font(.system(size: 56))
                .foregroundStyle(isRinging ? tint : .secondary)
                .symbolEffect(.variableColor, isActive: isRinging)
                .padding(.top, 20)

            Text(isRinging
                 ? "Playing a sound on your earbuds."
                 : bluetooth.canRing ? "Play a sound for up to 15 seconds." : "Take both earbuds out of your ears. At least one must be outside the case.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 10)

            GlassActionButton(
                title: isRinging ? "Stop" : "Play sound",
                tint: tint, prominent: !isRinging,
                enabled: isRinging || bluetooth.canRing, action: toggleRinging
            )
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 4)
    }

    private var muteSection: some View {
        GlassSection(title: "Mute") {
            GlassToggleRow(title: "Left", isOn: bluetooth.muted.left) {
                bluetooth.setMuteEarbud(left: $0, right: bluetooth.muted.right)
            }
            GlassToggleRow(title: "Right", isOn: bluetooth.muted.right) {
                bluetooth.setMuteEarbud(left: bluetooth.muted.left, right: $0)
            }
        }
    }

    private func toggleRinging() {
        bluetooth.findMyBuds(start: !isRinging)
    }

    /// Used by Back / onDisappear to ensure the tone stops when leaving.
    private func stopRinging() {
        bluetooth.findMyBuds(start: false)
    }
}
