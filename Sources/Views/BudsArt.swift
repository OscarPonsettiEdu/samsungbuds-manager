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
    enum Side: String { case outer, inner, docked = "case", open, empty }
    @Environment(\.budsPresentation) private var presentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let id = model == 0 ? 360 : model
        Group {
            if let scene {
                LiveCase(model: id, side: side, scene: scene, start: reduceMotion || !opensCase ? nil : presentation)
                    .id(presentation)
            } else {
                BudsPhoto(model: id, side: side)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: side)
        .accessibilityHidden(true)
    }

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
    let start: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lid: Double
    @State private var left: Double
    @State private var right: Double
    @State private var settled: Bool

    init(model: Int, side: BudsArt.Side, scene: CaseScene, start: Date?) {
        self.model = model
        self.side = side
        self.scene = scene
        self.start = start
        // A new connection starts from the case. Anything else shows the
        // current scene at once.
        let opening = start.map { $0.timeIntervalSinceNow > -0.5 } ?? false
        _lid = State(initialValue: opening ? (scene == .out ? 1 : 0) : scene.lid)
        _left = State(initialValue: opening ? 0 : scene.leftOut)
        _right = State(initialValue: opening ? 0 : scene.rightOut)
        _settled = State(initialValue: !opening)
    }

    var body: some View {
        let still = settled && scene == .out
        ZStack {
            // Always in place, so a move can start from both earbuds out.
            BudsLiftFrame(model: model, side: side, lid: lid, left: left, right: right)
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
        settled = false
        withAnimation(.easeInOut(duration: 0.5)) { lid = next.lid }
        withAnimation(.linear(duration: 1.2)) {
            left = next.leftOut
            right = next.rightOut
        } completion: {
            // A newer move may have started from here.
            if left == scene.leftOut && right == scene.rightOut { settled = true }
        }
    }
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

/// The case stays anchored while each bud clears its well, then falls away once
/// both are out. The two photo halves travel independently, without changing
/// the panel size. A bud taken out alone lifts off and leaves the other in place.
struct BudsLiftFrame: View, Animatable {
    let model: Int
    let side: BudsArt.Side
    var lid: Double
    var left: Double
    var right: Double
    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { .init(lid, .init(left, right)) }
        set { (lid, left, right) = (newValue.first, newValue.second.first, newValue.second.second) }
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
                ZStack {
                    BudsPhoto(model: model, side: .empty)
                    BudsPhoto(model: model, side: .open)
                        .mask { WellHalf(left: true) }
                        .opacity(1 - step(left, 0.10, 0.32))
                    BudsPhoto(model: model, side: .open)
                        .mask { WellHalf(left: false) }
                        .opacity(1 - step(right, 0.10, 0.32))
                }
                .scaleEffect(0.92 - 0.28 * exit)
                .offset(y: h * (0.04 + 0.36 * exit))
                .opacity((1 - exit) * step(lid, 0.1, 0.45))

                BudsPhoto(model: model, side: .docked)
                    .rotation3DEffect(.degrees(38 * lid), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.5)
                    .opacity(1 - step(lid, 0.35, 0.85))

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
