import Foundation

enum NoiseControlMode: Int, CaseIterable, Identifiable, Sendable {
    case off = 0
    case anc = 1
    case ambient = 2
    case adaptive = 3

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .off: String(localized: "Off")
        case .anc: String(localized: "Noise Cancelling")
        case .ambient: String(localized: "Ambient Sound")
        case .adaptive: String(localized: "Adaptive")
        }
    }

    /// One plain line under the active mode.
    var summary: String {
        switch self {
        case .off: String(localized: "Noise control is off")
        case .anc: String(localized: "Blocks outside sound")
        case .ambient: String(localized: "Lets outside sound in")
        case .adaptive: String(localized: "Adjusts to what’s around you")
        }
    }

    var iconName: String {
        switch self {
        case .off: "speaker.slash"
        case .anc: "ear.badge.waveform"
        case .ambient: "ear"
        case .adaptive: "waveform"
        }
    }

    var shortName: String {
        switch self {
        case .off: String(localized: "Off")
        case .anc: String(localized: "ANC")
        case .ambient: String(localized: "Ambient")
        case .adaptive: String(localized: "Adaptive")
        }
    }
}
