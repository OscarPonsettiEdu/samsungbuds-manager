import SwiftUI

/// "About" / diagnostics page: software version and the earbud
/// fit (seal) test, as titled runs of rows straight on the panel's glass with
/// a hairline between them. Requests the info on appear.
struct AboutView: View {
    @Bindable var bluetooth: BluetoothManager
    var updates: AppUpdates = .shared
    let onBack: () -> Void

    @State private var diagnosticsCopied = false

    private var status: BudsStatus { bluetooth.status }

    private var supportsFitTest: Bool { bluetooth.connectedModel == .buds4Pro }

    var body: some View {
        DetailPage(title: "About", onBack: onBack) {
            appSection
            GlassDivider()
            infoSection
            if supportsFitTest {
                GlassDivider()
                FitTestView(bluetooth: bluetooth)
            }
            if bluetooth.extraFeatures {
                GlassDivider()
                diagnosticsSection
            }
        }
        .onAppear { bluetooth.requestAboutInfo() }
    }

    private var infoSection: some View {
        GlassSection(title: "Device") {
            infoRow("Model", value: bluetooth.connectedModel?.rawValue ?? "Galaxy Buds")
            infoRow("Software version", value: status.softwareVersion.isEmpty ? "—" : status.softwareVersion)
            GlassFootnote(text: "Use your Galaxy phone to check for and install earbud updates.")
            if let guide = URL(string: "https://www.samsung.com/in/support/mobile-devices/update-samsung-galaxy-buds-software/") {
                Link("Samsung’s firmware update guide", destination: guide)
                    .font(.system(size: 12))
                    .padding(.horizontal, 10)
                    .padding(.bottom, 5)
                    .help("Open Samsung Support in your browser")
            }
            infoRow("Model number", value: bluetooth.connectedModel?.modelNumber ?? "—")
            infoRow("Finish", value: status.deviceColor.displayName)
            if bluetooth.connectedModel != .buds4Pro {
                GlassToggleRow(title: "Seamless earbud connection", subtitle: "Allow other paired devices to connect", isOn: status.seamlessConnectionEnabled) {
                    bluetooth.setSeamlessConnection($0)
                }
            }
        }
    }

    /// Everyone whose work is in MyBuds, in the order they joined.
    private static let contributors = ["Oscar Ponsetti"].formatted()

    private var appSection: some View {
        GlassSection(title: "MyBuds") {
            VStack(alignment: .leading, spacing: 4) {
                Text("Created by Ryan Fernandes").font(.system(size: 13, weight: .semibold))
                Text("Thanks to contributors: \(Self.contributors)").font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Not affiliated with Samsung.").font(.callout).foregroundStyle(.secondary)
                if let credits = URL(string: "https://github.com/ryanfer123/samsungbuds-manager#credits-and-license") {
                    Link("Open source credits and license", destination: credits).font(.caption)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
            HStack {
                Text("Version \(updates.installed)")
                Spacer()
                Button(updates.checking ? "Checking…" : "Check for updates") { updates.check(manual: true) }
                    .disabled(updates.checking)
            }.padding(.horizontal, 10).padding(.vertical, 5)
            if let version = updates.available {
                Link("View MyBuds \(version) on GitHub", destination: MyBudsRelease.page)
                    .padding(.horizontal, 10)
            }
            if updates.failed {
                GlassFootnote(text: "Couldn’t check for updates. Try again later.")
            } else if updates.checked && updates.available == nil && !updates.checking {
                GlassFootnote(text: "MyBuds is up to date.")
            }
            GlassToggleRow(title: "Automatically check for updates", subtitle: "Once a day on GitHub", isOn: updates.automatic) {
                updates.setAutomatic($0)
            }
        }
    }

    /// Puts the connection log on the clipboard so it can be pasted straight
    /// into a bug report — the app keeps no log files, and connection problems
    /// are otherwise undiagnosable on hardware we can't reproduce.
    private var diagnosticsSection: some View {
        GlassSection(title: "Diagnostics") {
            GlassFootnote(text: "Copies the model, software versions and connection events. Review before sharing.")
            GlassActionButton(
                title: diagnosticsCopied ? "Copied" : "Copy diagnostics",
                prominent: false,
                action: copyDiagnostics
            )
        }
    }

    private func copyDiagnostics() {
        let report = DiagnosticsLog.shared.export(model: bluetooth.connectedModel,
                                                  firmware: status.softwareVersion,
                                                  connected: bluetooth.isConnected)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)

        diagnosticsCopied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            diagnosticsCopied = false
        }
    }

    // MARK: - Building blocks

    /// A label/value row. The value is monospaced so details can
    /// be selected for a bug report.
    private func infoRow(_ title: LocalizedStringKey, value: String) -> some View {
        GlassRow(title: title) {
            Text(verbatim: value)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }
}
