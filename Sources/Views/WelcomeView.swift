import SwiftUI

/// Two short steps for someone who opens MyBuds for the first time. The second one,
/// the ear tip fit test, is only for the Buds4 Pro.
/// Anyone who has already connected earbuds with MyBuds never sees them.
@Observable
@MainActor
final class Welcome {
    enum Step: Int, CaseIterable { case connect, fit }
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
        if step == .connect, bluetooth.connectedModel == .buds4Pro, bluetooth.canControl { step = .fit } else { finish() }
    }
}

struct WelcomeView: View {
    @Bindable var bluetooth: BluetoothManager
    let welcome: Welcome
    let connect: () -> Void

    var body: some View {
        if welcome.step == .fit && bluetooth.connectedModel != .buds4 { fit } else { connection }
    }

    private var ready: Bool { bluetooth.isConnected && bluetooth.status.settings.hasStatus }
    private var busy: Bool {
        !ready && (bluetooth.isConnecting || bluetooth.isConnected || [.checking, .awaiting].contains(bluetooth.access))
    }

    /// Nothing follows the connection on earbuds without a fit test.
    private var isLast: Bool { bluetooth.connectedModel != .buds4Pro }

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
                GlassActionButton(title: ready ? "Continue" : Self.connectTitle(bluetooth.access)) {
                    if ready { welcome.advance(from: bluetooth) } else { connect() }
                }
            }
            if !(ready && isLast) { skipButton }
        }
        .padding(24).frame(width: 374)
    }

    /// Says so when the button opens System Settings, like the connection screen.
    static func connectTitle(_ access: BluetoothManager.Access) -> LocalizedStringKey {
        switch access {
        case .ask: "Allow Bluetooth"
        case .denied: "Open Privacy Settings"
        case .poweredOff, .unavailable: "Bluetooth Settings"
        case .checking, .awaiting, .ready: "Connect"
        }
    }

    private var skipButton: some View {
        Button(action: welcome.finish) {
            Text("Skip setup").padding(.horizontal, 12).padding(.vertical, 5).contentShape(Rectangle())
        }.buttonStyle(.plain).font(.callout).foregroundStyle(.secondary).padding(.vertical, -5)
    }

    private var message: String {
        if ready {
            let name = bluetooth.connectedModel?.rawValue ?? "Galaxy Buds"
            return isLast ? String(localized: "Your \(name) are connected and ready.")
                : String(localized: "Your \(name) are connected. Let’s set them up in a minute.")
        }
        switch bluetooth.access {
        case .ask: return String(localized: "Batteries, noise control and sound, right in your menu bar. Allow Bluetooth to begin.")
        case .awaiting: return String(localized: "Choose Allow in the macOS dialog.")
        case .denied: return String(localized: "Bluetooth access is off. Turn on MyBuds in Privacy & Security → Bluetooth.")
        case .poweredOff: return String(localized: "Turn on Bluetooth to connect your earbuds.")
        default: return bluetooth.connectionError ?? String(localized: "Pair your earbuds in Bluetooth settings, then open the case.")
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
            skipButton
        }
        .padding(20).frame(width: 374)
    }
}
