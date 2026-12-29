import Foundation

/// What the artwork shows: the case closed over both earbuds or over just one, the
/// open case with the earbuds that are still inside, or both earbuds out.
enum CaseScene: Equatable, Hashable {
    case closed
    /// One earbud is inside and the other is in use.
    case shut(left: Bool, right: Bool)
    case open(left: Bool, right: Bool)
    case out

    init(left: Bool, right: Bool, lidClosed: Bool, connected: Bool) {
        switch (left, right) {
        case (true, true):
            // Closing the lid ends the link, so docked earbuds that went away are in a closed case.
            self = lidClosed || !connected ? .closed : .open(left: true, right: true)
        case (false, false):
            self = .out
        default:
            self = !connected ? .out : lidClosed ? .shut(left: left, right: right) : .open(left: left, right: right)
        }
    }

    /// 0 in the case, 1 taken out.
    var leftOut: Double { inside.left ? 0 : 1 }
    var rightOut: Double { inside.right ? 0 : 1 }
    var lid: Double {
        switch self {
        case .closed, .shut: 0
        case .open, .out: 1
        }
    }
    private var inside: (left: Bool, right: Bool) {
        switch self {
        case .closed: (true, true)
        case .open(let left, let right), .shut(let left, let right): (left, right)
        case .out: (false, false)
        }
    }
}

extension BudsStatus {
    func scene(connected: Bool) -> CaseScene {
        // An earbud that went quiet in the case is still there. Any other one that
        // lost its link is drawn with its partner.
        let known = (left: placement(left: true), right: placement(left: false))
        let left = known.left == .unknown ? known.right : known.left
        let right = known.right == .unknown ? known.left : known.right
        // With both inside, one can go quiet while the lid is still open.
        let lidOpen = placementLeft == .inCase || placementRight == .inCase
        return CaseScene(left: left.isInCase, right: right.isInCase,
                         lidClosed: lidClosed || (!lidOpen && (left == .inClosedCase || right == .inClosedCase)), connected: connected)
    }
}

/// What the open panel drew last. Opening the lid connects the earbuds and closing
/// it ends the link, and either one swaps the whole card. The new card continues
/// from here, so the lid is seen moving.
final class ShownCase {
    private var panel: Date?
    private var connected = false
    private var scene = CaseScene.out
    private var before = CaseScene.out
    private var changed = Date.distantPast

    func show(_ next: CaseScene, connected: Bool, panel: Date?, now: Date = Date()) {
        if panel != self.panel { before = next } else if next != scene { (before, changed) = (scene, now) }
        (scene, self.connected, self.panel) = (next, connected, panel)
    }

    /// Where a new card starts, or nil to show its scene at once.
    func start(for next: CaseScene, connected: Bool, panel: Date?, now: Date = Date()) -> CaseScene? {
        guard let panel, panel == self.panel, connected != self.connected else { return nil }
        if connected { return .closed }
        guard next == .closed else { return nil }
        // The earbuds can report the closed lid just before they go: let it finish.
        return scene == .closed ? (now.timeIntervalSince(changed) < 0.8 ? before : nil) : scene
    }

    /// Connecting clears the last status. Keep the closed case until the new one.
    func waiting(_ next: CaseScene, known: Bool, panel: Date?) -> CaseScene {
        !known && panel != nil && panel == self.panel && !connected && scene == .closed ? .closed : next
    }
}
