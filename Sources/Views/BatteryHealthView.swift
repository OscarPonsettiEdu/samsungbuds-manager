import SwiftUI

/// Three rings and one plain sentence. The sensor numbers wait under Details.
/// Asks for fresh readings only while it is open.
struct BatteryHealthView: View {
    @Bindable var bluetooth: BluetoothManager
    let onBack: () -> Void
    @State var showsDetails = false

    private var status: BudsStatus { bluetooth.status }

    var body: some View {
        DetailPage(title: "Battery", onBack: onBack) {
            GlassSection {
                HStack(alignment: .top, spacing: 0) {
                    ring("Left", spoken: "Left battery", level: status.displayedLevel(left: true), charging: status.isLeftCharging,
                         note: place(status.placement(left: true)))
                    ring("Right", spoken: "Right battery", level: status.displayedLevel(left: false), charging: status.isRightCharging,
                         note: place(status.placement(left: false)))
                    TimelineView(.everyMinute) { _ in
                        ring("Case", spoken: "Case battery", level: (status.displayedCaseLevel, status.caseLive), charging: status.caseCharging,
                             note: status.caseLabel)
                    }
                }.padding(.vertical, 6)
                if let time = bluetooth.timeLeft {
                    Text(time).font(.callout.weight(.medium)).frame(maxWidth: .infinity).padding(.bottom, 4)
                }
            }
            if let summary = status.health.summary {
                GlassDivider()
                HStack(spacing: 10) {
                    Image(systemName: summary.good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.title2).foregroundStyle(summary.good ? .green : .orange).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary.title).font(.system(size: 13, weight: .semibold))
                        Text(summary.detail).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 15).padding(.vertical, 12).groupedSettings()
            }
            GlassDivider()
            GlassSection {
                Button { showsDetails.toggle() } label: {
                    GlassRow(title: "Details") {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.tertiary).rotationEffect(.degrees(showsDetails ? 90 : 0))
                    }
                }
                .buttonStyle(GlassRowButtonStyle())
                .accessibilityValue(showsDetails ? "Expanded" : "Collapsed")
                if showsDetails { details }
            }
        }
        .task {
            while !Task.isCancelled {
                bluetooth.requestHealth()
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    private func ring(_ title: LocalizedStringKey, spoken: LocalizedStringKey, level: (percent: Int, live: Bool), charging: Bool,
                      note: EarbudPlace) -> some View {
        ring(title, spoken: spoken, level: level, charging: charging, note: note.text, place: note)
    }

    private func ring(_ title: LocalizedStringKey, spoken: LocalizedStringKey, level: (percent: Int, live: Bool), charging: Bool,
                      note: String, place: EarbudPlace? = nil) -> some View {
        let power = String(localized: "Charging")
        let known = (1...100).contains(level.percent)
        let low = known && level.percent <= LowBatteryAlertPolicy.lowLevel && !charging && level.live
        let color: Color = !level.live ? .secondary : low ? .orange : .green
        return VStack(spacing: 8) {
            ZStack {
                Circle().stroke(.secondary.opacity(0.18), lineWidth: 7)
                if known {
                    Circle().trim(from: 0, to: Double(level.percent) / 100)
                        .stroke(color.gradient, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                VStack(spacing: 0) {
                    Text(known ? "\(level.percent)%" : "—")
                        .font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
                    if charging { Image(systemName: "bolt.fill").font(.caption2).foregroundStyle(.green) }
                }
            }.frame(width: 78, height: 78)
            VStack(spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let place { place }
                else { Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(height: 14) }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(spoken))
        .accessibilityValue(Text(verbatim: [known ? "\(level.percent)%" : String(localized: "Level unavailable"),
                                                charging && note != power ? power : nil, note]
                                                .compactMap { $0 }.joined(separator: ", ")))
    }

    @ViewBuilder private var details: some View {
        value("Left temperature", status.health.left.temperature.map(Self.temperature),
              warning: (status.health.left.temperature ?? 0) >= BudsHealth.maximumTemperature)
        value("Right temperature", status.health.right.temperature.map(Self.temperature),
              warning: (status.health.right.temperature ?? 0) >= BudsHealth.maximumTemperature)
        value("Left charge cycles", status.health.left.cycles.map { $0.formatted() },
              warning: (status.health.left.cycles ?? 0) >= BudsHealth.cycleLimit)
        value("Right charge cycles", status.health.right.cycles.map { $0.formatted() },
              warning: (status.health.right.cycles ?? 0) >= BudsHealth.cycleLimit)
        if status.isCoupled {
            value("Main earbud", status.mainConnection == .left ? String(localized: "Left") : String(localized: "Right"))
        }
        if bluetooth.connectedModel == .buds4Pro { value("Case software", status.health.caseFirmware) }
        GlassFootnote(text: "The main earbud holds the Bluetooth link, so it can drain faster. The case level updates while an earbud is inside.")
    }

    private func value(_ title: LocalizedStringKey, _ text: String?, warning: Bool = false) -> some View {
        GlassRow(title: title) {
            HStack(spacing: 5) {
                if warning { Image(systemName: "exclamationmark.triangle.fill").accessibilityLabel("Needs attention") }
                Text(verbatim: text ?? "—").monospacedDigit()
            }.foregroundStyle(warning ? Color.orange : Color.secondary)
        }
    }

    private static func temperature(_ celsius: Double) -> String {
        Measurement(value: celsius, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .abbreviated, usage: .person,
                                    numberFormatStyle: .number.precision(.fractionLength(1))))
    }

    private func place(_ placement: BudsStatus.Placement) -> EarbudPlace { EarbudPlace(placement: placement) }
}
