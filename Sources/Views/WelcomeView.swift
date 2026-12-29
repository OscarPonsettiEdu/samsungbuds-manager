import SwiftUI

/// Three short steps for someone who opens MyBuds for the first time.
/// Anyone who has already connected earbuds with MyBuds never sees them.
@Observable
@MainActor
final class Welcome {
    enum Step: Int, CaseIterable { case connect, fit, sound }
    static let shared = Welcome()
    private static let key = "welcomeDone.v1"

    private(set) var isShowing: Bool
    private(set) var step = Step.connect
    private let defaults: UserDefaults?

    /// Decided once at launch: connecting stores the finish and must not end the welcome.
    init(defaults: UserDefaults? = CommandLine.arguments.contains("--preview") || CommandLine.arguments.contains("--probe") ? nil : .standard) {
        self.defaults = defaults
        isShowing = defaults.map { !$0.bool(forKey: Self.key) && LastBuds.read(from: $0) == nil } ?? false
    }

    /// For previews.
    init(step: Step) {
        defaults = nil
        isShowing = true
        self.step = step
    }

    func finish() {
        isShowing = false
        defaults?.set(true, forKey: Self.key)
    }

    /// Skips what these earbuds can't do.
    func advance(from bluetooth: BluetoothManager) {
        var next = Step(rawValue: step.rawValue + 1)
        if next == .fit && bluetooth.connectedModel != .buds4Pro { next = .sound }
        if let next, bluetooth.canControl { step = next } else { finish() }
    }
}

struct WelcomeView: View {
    @Bindable var bluetooth: BluetoothManager
    let welcome: Welcome
    let connect: () -> Void

    var body: some View {
        switch welcome.step {
        case .connect: connection
        case .fit: fit
        case .sound:
            SoundFinderView(bluetooth: bluetooth, onSkip: welcome.finish, onDone: welcome.finish)
        }
    }

    private var ready: Bool { bluetooth.isConnected && bluetooth.status.settings.hasStatus }
    private var busy: Bool {
        !ready && (bluetooth.isConnecting || bluetooth.isConnected || [.checking, .awaiting].contains(bluetooth.access))
    }

    private var connection: some View {
        VStack(spacing: 14) {
            BudsArt(model: bluetooth.artworkID, side: .inner, scene: bluetooth.status.scene(connected: bluetooth.isConnected))
                .frame(width: 190, height: 140)
                .background {
                    RadialGradient(colors: [BudsArt.glow(for: bluetooth.artworkID).opacity(0.35), .clear],
                                   center: .center, startRadius: 4, endRadius: 130)
                        .frame(width: 260, height: 260)
                }
                .padding(.top, 14)
            Text("Welcome to MyBuds").font(.system(size: 22, weight: .bold, design: .rounded))
            Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if busy {
                ProgressView().controlSize(.small).frame(height: 40)
            } else {
                GlassActionButton(title: ready ? "Continue" : bluetooth.access == .ask ? "Allow Bluetooth" : "Connect") {
                    if ready { welcome.advance(from: bluetooth) } else { connect() }
                }
            }
            Button("Skip setup", action: welcome.finish).buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
        }
        .padding(24).frame(width: 374)
    }

    private var message: String {
        if ready { return "Your \(bluetooth.connectedModel?.rawValue ?? "Galaxy Buds") are connected. Let’s set them up in a minute." }
        switch bluetooth.access {
        case .ask: return "Batteries, noise control and sound, right in your menu bar. Allow Bluetooth to begin."
        case .awaiting: return "Choose Allow in the macOS dialog."
        case .denied: return "Bluetooth access is off. Turn on MyBuds in Privacy & Security → Bluetooth."
        case .poweredOff: return "Turn on Bluetooth to connect your earbuds."
        default: return bluetooth.connectionError ?? "Pair your earbuds in Bluetooth settings, then open the case."
        }
    }

    private var fit: some View {
        VStack(spacing: 14) {
            Text("Do they fit well?").font(.system(size: 22, weight: .bold, design: .rounded)).padding(.top, 8)
            Text("A good seal gives you better bass and less noise.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            FitTestView(bluetooth: bluetooth, title: nil)
            GlassActionButton(title: "Continue", prominent: bluetooth.status.fitLeft == .good && bluetooth.status.fitRight == .good) {
                welcome.advance(from: bluetooth)
            }
            Button("Skip setup", action: welcome.finish).buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
        }
        .padding(20).frame(width: 374)
    }
}
