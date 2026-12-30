/// The Buds4 Pro can drop the custom curve when they power off or change noise
/// mode, and then report it as flat. With recovery switched on, decides when the
/// saved curve goes back. That can also replace a flat curve set on a phone.
/// A curve that isn't flat was chosen on another device and always wins.
struct CustomEQGuard {
    static let settle: Duration = .milliseconds(900)
    /// Bounded, so earbuds that keep refusing the curve are left alone.
    private var attempts = 2

    static func isFlat(_ bands: [Int]) -> Bool { !bands.contains { $0 != 0 } }

    /// The earbuds may have dropped the curve again.
    mutating func reset() { attempts = 2 }

    mutating func restores(reported: [Int], saved: [Int]?, customActive: Bool) -> Bool {
        guard customActive, attempts > 0, let saved, !Self.isFlat(saved), Self.isFlat(reported) else { return false }
        attempts -= 1
        return true
    }
}
