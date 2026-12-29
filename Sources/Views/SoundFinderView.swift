import SwiftUI

/// "Find your sound": listen to A and B with your own music and pick one.
/// Nothing is saved before the end, and leaving puts the previous sound back.
struct SoundFinderView: View {
    @Bindable var bluetooth: BluetoothManager
    var onSkip: (() -> Void)?
    let onDone: () -> Void
    @State var finder = SoundFinder()
    @State var started = false
    @State private var playing: SoundFinder.Choice?
    @State private var heard: Set<Int> = []
    @State private var confirmsReplacing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(bluetooth: BluetoothManager, finder: SoundFinder = SoundFinder(), started: Bool = false,
         onSkip: (() -> Void)? = nil, onDone: @escaping () -> Void) {
        self.bluetooth = bluetooth
        self.onSkip = onSkip
        self.onDone = onDone
        _finder = State(initialValue: finder)
        _started = State(initialValue: started)
    }

    private var worn: Bool { bluetooth.status.isLeftWearing || bluetooth.status.isRightWearing }
    /// The earbuds go back to the old sound when the panel closes, so show that too.
    private var active: SoundFinder.Choice? { bluetooth.isAuditioning ? playing : nil }

    var body: some View {
        DetailPage(title: "Find your sound", onBack: onDone) {
            VStack(spacing: 16) {
                if let outcome = finder.outcome, !confirmsReplacing { result(outcome) }
                else if started { comparison }
                else { introduction }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10).padding(.vertical, 18)
            .groupedSettings()
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: finder.question)
        }
        .onDisappear { bluetooth.endAudition() }
        .confirmationDialog("Replace your custom EQ?", isPresented: $confirmsReplacing, titleVisibility: .visible) {
            Button("Use the new sound") { save() }
            Button("Keep the old one", role: .cancel) { bluetooth.endAudition(); onDone() }
        }
    }

    private var introduction: some View {
        VStack(spacing: 14) {
            Image(systemName: "headphones").font(.system(size: 40)).foregroundStyle(Color.buds)
            Text("Play a song you know well").font(.system(size: 17, weight: .semibold, design: .rounded))
            Text("You’ll hear it in two ways, five times. Pick the one you like more.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            GlassActionButton(title: worn ? "Start" : "Put in your earbuds first", enabled: worn) { started = true }
            if let onSkip { Button("Not now", action: onSkip).buttonStyle(.plain).foregroundStyle(.secondary) }
        }
    }

    private var comparison: some View {
        VStack(spacing: 16) {
            HStack(spacing: 6) {
                ForEach(SoundFinder.Question.allCases, id: \.self) { step in
                    Capsule().fill(step.rawValue <= finder.question.rawValue ? Color.budsFill : Color.secondary.opacity(0.25))
                        .frame(width: step == finder.question ? 22 : 8, height: 8)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(finder.question.rawValue + 1) of \(SoundFinder.Question.allCases.count)")
            VStack(spacing: 4) {
                Text(finder.question.title).font(.system(size: 17, weight: .semibold, design: .rounded))
                Text(finder.question.hint).font(.callout).foregroundStyle(.secondary)
            }.multilineTextAlignment(.center)
            HStack(spacing: 12) {
                option(.a, finder.question == .result ? "Your new sound" : "A")
                option(.b, finder.question == .result ? "Normal" : "B")
            }
            GlassActionButton(title: active == nil ? "Tap both to listen" : "I like this one",
                              enabled: active != nil && heard.count == 2) { if let active { choose(active) } }
            Button("No difference") { choose(.same) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
        }
    }

    private func option(_ choice: SoundFinder.Choice, _ title: String) -> some View {
        let selected = active == choice
        return Button {
            guard bluetooth.audition(finder.curve(for: choice)) else { return }
            playing = choice
            heard.insert(choice == .a ? 0 : 1)
        } label: {
            VStack(spacing: 10) {
                Image(systemName: selected ? "speaker.wave.2.fill" : "play.fill")
                    .font(.system(size: 22, weight: .semibold)).frame(height: 28)
                    .symbolEffect(.variableColor.iterative, isActive: selected && !reduceMotion)
                Text(title).font(.system(size: title.count > 1 ? 13 : 20, weight: .bold, design: .rounded))
            }
            .foregroundStyle(selected ? Color.white : Color.primary)
            .frame(maxWidth: .infinity).frame(height: 104)
            .background {
                let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                if selected { shape.fill(Color.budsFill.gradient) } else { shape.fill(Color.primary.opacity(0.07)) }
            }
        }
        .buttonStyle(GlassRowButtonStyle(radius: 18, selected: selected))
        .accessibilityLabel("Listen to \(title)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func choose(_ choice: SoundFinder.Choice) {
        finder.choose(choice)
        playing = nil
        heard = []
        guard let outcome = finder.outcome else { return }
        if case .custom = outcome, bluetooth.hasCustomEqualizer { confirmsReplacing = true } else { save() }
    }

    private func save() {
        guard let outcome = finder.outcome else { return }
        bluetooth.finishAudition(outcome)
    }

    private func result(_ outcome: SoundFinder.Outcome) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundStyle(.green)
            Text(outcome.title).font(.system(size: 17, weight: .semibold, design: .rounded))
            if case .custom(let bands) = outcome {
                EQLine(bands: bands).stroke(Color.buds, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .frame(width: 190, height: 64).accessibilityHidden(true)
            }
            Text(outcome.detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            GlassActionButton(title: "Done", action: onDone)
            Button("Start over") { finder = SoundFinder() }
                .buttonStyle(.plain).foregroundStyle(.secondary)
        }
    }
}

private extension SoundFinder.Question {
    var title: String {
        switch self {
        case .bass: "Which bass do you prefer?"
        case .warmth: "Which one feels more natural?"
        case .voices: "Which voice do you like more?"
        case .treble: "Which detail do you prefer?"
        case .result: "Last one. Which do you prefer?"
        }
    }

    var hint: String {
        switch self {
        case .bass: "Listen to the drums and the bass."
        case .warmth: "Listen to guitars, piano or low voices."
        case .voices: "Listen to the singer."
        case .treble: "Listen to cymbals and breath."
        case .result: "Your new sound against the original."
        }
    }
}

private extension SoundFinder.Outcome {
    var title: String {
        switch self {
        case .custom: "This is your sound"
        case .normal: "You like the original sound"
        case .unchanged: "Nothing changed"
        }
    }

    var detail: String {
        switch self {
        case .custom: "It’s saved as Custom. You can switch presets at any time."
        case .normal: "Your earbuds are set to Normal."
        case .unchanged: "Your earbuds sound the same as before."
        }
    }
}
