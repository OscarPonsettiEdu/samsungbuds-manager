import SwiftUI

/// Checks the seal of both ear tips. Buds4 Pro only.
struct FitTestView: View {
    @Bindable var bluetooth: BluetoothManager
    var title: LocalizedStringKey? = "Earbud fit test"

    private var status: BudsStatus { bluetooth.status }
    private var active: Bool { bluetooth.fitTestActive }

    var body: some View {
        GlassSection(title: title) {
            GlassFootnote(text: "Put both earbuds in and start the test to check the seal.")
            HStack(spacing: 24) {
                result("Left", status.fitLeft)
                result("Right", status.fitRight)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            if status.fitLeft == .bad || status.fitRight == .bad {
                GlassFootnote(text: "Try another ear tip size, or turn the earbud slightly.")
            }
            GlassActionButton(
                title: active ? "Stop" : "Check earbud fit", prominent: !active,
                enabled: active || (status.isLeftWearing && status.isRightWearing)
            ) { bluetooth.setFitTest(active: !active) }
        }
        .onDisappear { if active { bluetooth.setFitTest(active: false) } }
    }

    private func result(_ label: LocalizedStringKey, _ result: BudsStatus.FitResult) -> some View {
        let (icon, color, text): (String, Color, LocalizedStringKey) = switch result {
        case .good: ("checkmark.circle.fill", .green, "Good seal")
        case .bad: ("exclamationmark.triangle.fill", .orange, "Adjust fit")
        case .failed: ("xmark.circle.fill", .red, "Test failed")
        case .unknown: ("circle.dashed", .secondary, active ? "Checking…" : "—")
        }
        return VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 26)).foregroundStyle(color)
            Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(color)
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
