import Foundation

/// What the artwork shows: the closed case, the open case with the earbuds that
/// are still inside, or both earbuds out.
enum CaseScene: Equatable, Hashable {
    case closed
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
            self = connected ? .open(left: left, right: right) : .out
        }
    }

    /// 0 in the case, 1 taken out.
    var leftOut: Double { if case .open(true, _) = self { 0 } else { self == .closed ? 0 : 1 } }
    var rightOut: Double { if case .open(_, true) = self { 0 } else { self == .closed ? 0 : 1 } }
    var lid: Double { self == .closed ? 0 : 1 }
}

extension BudsStatus {
    func scene(connected: Bool) -> CaseScene {
        // An earbud that lost its link hasn't moved. Draw it with the other one.
        let left = placementLeft == .unknown ? placementRight : placementLeft
        let right = placementRight == .unknown ? placementLeft : placementRight
        return CaseScene(left: left.isInCase, right: right.isInCase,
                         lidClosed: lidClosed, connected: connected)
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
