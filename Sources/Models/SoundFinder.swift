/// Five quick A or B choices that end in a custom curve. Every curve stays
/// within 4 dB and its gains add up to zero, so neither option wins by being louder.
struct SoundFinder {
    enum Choice: Equatable { case a, b, same }

    enum Question: Int, CaseIterable {
        case bass, warmth, voices, treble, result

        /// Gains from 63 Hz to 16 kHz.
        var options: (a: [Int], b: [Int])? {
            switch self {
            case .bass: ([3, 3, 1, -1, -1, -1, -2, -1, -1], [-2, -2, -1, 0, 1, 1, 1, 1, 1])
            case .warmth: ([0, 0, 2, 2, 0, -1, -1, -1, -1], [0, 1, -2, -2, 0, 1, 1, 1, 0])
            case .voices: ([-1, -1, -1, 0, 2, 2, 1, -1, -1], [1, 1, 0, 0, -1, -2, -1, 1, 1])
            case .treble: ([-1, -1, -1, -1, -1, 0, 1, 2, 2], [1, 0, 0, 0, 0, 1, 0, -1, -1])
            case .result: nil
            }
        }
    }

    enum Outcome: Equatable {
        case custom([Int])
        /// The person preferred the untouched sound.
        case normal
        /// No difference heard, so nothing should change.
        case unchanged
    }

    static let limit = 4
    static let flat = [Int](repeating: 0, count: 9)

    private(set) var question = Question.bass
    private(set) var curve = flat
    private(set) var outcome: Outcome?

    /// What to play for an option. In the last question A is the new sound, B is Normal.
    func curve(for choice: Choice) -> [Int] {
        guard let options = question.options else { return choice == .b ? Self.flat : curve }
        switch choice {
        case .a: return Self.add(curve, options.a)
        case .b: return Self.add(curve, options.b)
        case .same: return curve
        }
    }

    mutating func choose(_ choice: Choice) {
        guard outcome == nil else { return }
        if question == .result {
            outcome = choice == .a ? .custom(curve) : choice == .b ? .normal : .unchanged
            return
        }
        curve = curve(for: choice)
        question = Question(rawValue: question.rawValue + 1) ?? .result
        // Nothing was preferred, so there is no new sound to compare with Normal.
        if question == .result, curve == Self.flat { outcome = .unchanged }
    }

    private static func add(_ base: [Int], _ change: [Int]) -> [Int] {
        var sum = zip(base, change).map { max(-limit, min(limit, $0 + $1)) }
        // Clamping can leave a small offset. Take it from the most extreme bands.
        var offset = sum.reduce(0, +)
        while offset != 0, let peak = offset > 0 ? sum.max() : sum.min(), let index = sum.firstIndex(of: peak) {
            sum[index] -= offset.signum()
            offset -= offset.signum()
        }
        return sum
    }
}
