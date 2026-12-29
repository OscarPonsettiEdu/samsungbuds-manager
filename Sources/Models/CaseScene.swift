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
