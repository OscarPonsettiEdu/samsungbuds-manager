import AppKit
import SwiftUI

// The menu panel and toast are reused. A timestamp distinguishes a real
// presentation from an offscreen layout pass or a return from settings.
private struct BudsPresentation: EnvironmentKey {
    static let defaultValue: Date? = nil
}

extension EnvironmentValues {
    var budsPresentation: Date? {
        get { self[BudsPresentation.self] }
        set { self[BudsPresentation.self] = newValue }
    }
}

struct BudsArt: View {
    var model: Int
    var side: Side = .outer
    /// Follows the real case when set. Without it the art is a still photo.
    var scene: CaseScene?
    /// Plays the earbuds leaving the case. Only for the moment they connect:
    /// reopening the panel is not a new connection.
    var opensCase = false
    /// The scene to move from, when this replaces art already on screen.
    var from: CaseScene?
    enum Side: String { case outer, inner, docked = "case", open, empty }
    @Environment(\.budsPresentation) private var presentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let id = model == 0 ? 360 : model
        Group {
            if let scene {
                LiveCase(model: id, side: side, scene: scene, from: reduceMotion ? nil : opensCase && isNew ? .closed : from)
                    .id(presentation)
            } else {
                BudsPhoto(model: id, side: side)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: side)
        .accessibilityHidden(true)
    }

    private var isNew: Bool { presentation.map { $0.timeIntervalSinceNow > -0.5 } ?? false }

    /// The light behind the art picks up the finish.
    static func glow(for model: Int) -> Color {
        switch model {
        case 355, 359: Color(red: 0.55, green: 0.62, blue: 0.72)
        case 361: Color(red: 0.95, green: 0.70, blue: 0.58)
        default: Color(red: 0.86, green: 0.92, blue: 1)
        }
    }
}

/// Shows the current scene, then keeps up with the lid and each earbud.
private struct LiveCase: View {
    let model: Int
    let side: BudsArt.Side
    let scene: CaseScene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lid: Double
    @State private var left: Double
    @State private var right: Double
    @State private var settled: Bool
    /// When the last earbud movement ends.
    @State private var arrival = Date.distantPast

    init(model: Int, side: BudsArt.Side, scene: CaseScene, from: CaseScene?) {
        self.model = model
        self.side = side
        self.scene = scene
        // A new connection starts from the case. Anything else shows the
        // current scene at once.
        let first = from ?? scene
        _lid = State(initialValue: first.lid)
        _left = State(initialValue: first.leftOut)
        _right = State(initialValue: first.rightOut)
        _settled = State(initialValue: first == scene)
    }

    var body: some View {
        let still = settled && scene == .out
        ZStack {
            // Always in place, so a move can start from both earbuds out.
            LidMotion(lid: lid) { BudsLiftFrame(model: model, side: side, lid: $0, left: left, right: right) }
                .opacity(still ? 0 : 1)
            if still {
                BudsPhoto(model: model, side: side)
                    .id(side)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .onAppear { if !settled { move(to: scene) } }
        .onChange(of: scene) { _, next in move(to: next) }
    }

    private func move(to next: CaseScene) {
        guard !reduceMotion else {
            (lid, left, right, settled) = (next.lid, next.leftOut, next.rightOut, true)
            return
        }
        // Nothing passes through a closed lid.
        guard lid > 0.01 || next.lid > 0 else {
            (left, right, settled) = (next.leftOut, next.rightOut, true)
            return
        }
        settled = false
        // The lid opens before an earbud leaves and closes once none is on its way.
        let opens = next.lid > lid, returns = max(left - next.leftOut, right - next.rightOut) > 0.01
        let leaves = max(next.leftOut - left, next.rightOut - right) > 0.01
        // An earbud may still be on its way from the move before this one.
        let travelling = max(0, arrival.timeIntervalSinceNow - 0.25)
        if returns || leaves { arrival = Date().addingTimeInterval(opens ? 1.62 : 1.2) }
        withAnimation(opens ? .spring(duration: 0.75, bounce: 0.18) : .spring(duration: 0.65, bounce: 0).delay(returns ? 0.95 : leaves ? 0.75 : travelling)) { lid = next.lid }
        withAnimation(.linear(duration: 1.2).delay(opens ? 0.42 : 0)) {
            left = next.leftOut
            right = next.rightOut
        } completion: {
            // A newer move may have started from here.
            if left == scene.leftOut && right == scene.rightOut { settled = true }
        }
    }
}

/// Animates the lid apart from the earbuds, so one can wait for the other.
private struct LidMotion<Content: View>: View, Animatable {
    var lid: Double
    @ViewBuilder let content: (Double) -> Content
    var animatableData: Double {
        get { lid }
        set { lid = newValue }
    }
    var body: some View { content(lid) }
}

private struct BudsPhoto: View {
    let model: Int
    let side: BudsArt.Side

    var body: some View {
        if let photo = NSImage(named: "Buds-\(model)-\(side.rawValue)") {
            Image(nsImage: photo).resizable().scaledToFit()
                .scaleEffect(scale)
        } else if side == .open || side == .empty || side == .docked {
            Image(systemName: "airpods.chargingcase.fill").resizable().scaledToFit()
                .foregroundStyle(.secondary).padding(8)
        } else if let art = NSImage(named: "BudsPair") {
            Image(nsImage: art).resizable().scaledToFit()
        }
    }

    /// Samsung crops each finish differently. Bring every case and pair to one size.
    private var scale: CGFloat {
        switch (side, model) {
        case (.docked, 359): 0.99
        case (.docked, 361): 1.05
        case (.docked, _): 1.23
        case (.open, 359), (.empty, 359): 1.10
        case (.open, 361), (.empty, 361): 1.16
        case (.inner, 359): 1.21
        case (.inner, 361): 1.28
        default: 1.36
        }
    }
}

/// Half of the open case photo. One slanted line separates the two earbuds in
/// every finish once the case is brought to the same size.
private struct WellHalf: Shape {
    let left: Bool
    func path(in rect: CGRect) -> Path {
        // The case is 0.9 of the frame height and centred.
        let h = min(rect.height, rect.width * 0.75) * 0.9
        func y(_ x: CGFloat) -> CGFloat { rect.midY + 0.083 * h + 0.5625 * (x - rect.midX) }
        let edge = left ? rect.maxY + h : rect.minY - h
        let (x0, x1) = (rect.minX - h, rect.maxX + h)
        return Path { path in
            path.move(to: CGPoint(x: x0, y: y(x0)))
            path.addLine(to: CGPoint(x: x1, y: y(x1)))
            path.addLine(to: CGPoint(x: x1, y: edge + (left ? h * 2 : -h * 2)))
            path.addLine(to: CGPoint(x: x0, y: edge + (left ? h * 2 : -h * 2)))
            path.closeSubpath()
        }
    }
}

/// The lid turns on its hinge and the case stays anchored while each bud clears its well, then falls away once
/// both are out. The two photo halves travel independently, without changing
/// the panel size. A bud taken out alone lifts off and leaves the other in place.
struct BudsLiftFrame: View, Animatable {
    let model: Int
    let side: BudsArt.Side
    var lid: Double
    var left: Double
    var right: Double
    // The lid keeps its own time, see `LidMotion`.
    var animatableData: AnimatablePair<Double, Double> {
        get { .init(left, right) }
        set { (left, right) = (newValue.first, newValue.second) }
    }

    init(model: Int, side: BudsArt.Side, lid: Double = 1, left: Double, right: Double) {
        (self.model, self.side, self.lid, self.left, self.right) = (model, side, lid, left, right)
    }

    private func step(_ value: Double, _ start: Double, _ end: Double) -> Double {
        UnitCurve.easeInOut.value(at: min(1, max(0, (value - start) / (end - start))))
    }

    var body: some View {
        GeometryReader { proxy in
            let h = proxy.size.height
            let w = proxy.size.width
            let both = min(left, right)
            let exit = step(both, 0.42, 0.84)
            ZStack {
                HingedCase(model: model, lid: lid) { ZStack {
                    BudsPhoto(model: model, side: .empty)
                    // Without the photos one symbol stands in for the case, full or empty.
                    if NSImage(named: "Buds-\(model)-\(BudsArt.Side.open.rawValue)") != nil {
                        BudsPhoto(model: model, side: .open)
                            .mask { WellHalf(left: true) }
                            .opacity(1 - step(left, 0.10, 0.32))
                        BudsPhoto(model: model, side: .open)
                            .mask { WellHalf(left: false) }
                            .opacity(1 - step(right, 0.10, 0.32))
                    }
                } }
                // Closed, the case is lower. Bring it to the middle and a little closer.
                .scaleEffect(0.92 - 0.28 * exit + 0.16 * (1 - lid))
                .offset(y: h * (0.04 + 0.36 * exit - 0.16 * (1 - lid)))
                .opacity(1 - exit)

                ForEach([-1.0, 1.0], id: \.self) { direction in
                    let phase = direction < 0 ? left : right
                    let delay = direction < 0 ? 0.0 : 0.06
                    let lift = step(phase, 0.12 + delay, 0.62 + delay)
                    let settle = step(both, 0.56 + delay, 0.94 + delay)
                    let spread = lift - settle
                    // Taken out alone, it leaves the picture and returns with the other one.
                    let alone = step(phase - both, 0.55, 1)
                    BudsPhoto(model: model, side: side)
                        .frame(width: w, height: h)
                        .mask(alignment: direction < 0 ? .leading : .trailing) {
                            Rectangle().frame(width: w / 2)
                        }
                        .scaleEffect(0.34 + lift * 0.34 + settle * 0.32)
                        .rotationEffect(.degrees(direction * 13 * spread))
                        .offset(x: w * (0.09 * (1 - lift) + direction * 0.07 * spread),
                                y: h * (0.18 * (1 - lift) - 0.17 * spread))
                        .opacity(step(phase, 0.10 + delay, 0.29 + delay) * (1 - alone))
                }
            }.frame(width: w, height: h)
        }
    }
}
