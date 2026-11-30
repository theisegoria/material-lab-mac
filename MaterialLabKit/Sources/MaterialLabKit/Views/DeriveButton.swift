// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import SwiftUI

/// The primary action of a material screen: "Derive" (prominent glass) while idle; a determinate progress ring,
/// percentage, time left and a Cancel button while deriving.
public struct DeriveButton: View {
    public enum Phase: Equatable, Sendable {
        case idle
        /// `progress` 0...1; `remaining` seconds when an estimate exists.
        case deriving(progress: Double, remaining: TimeInterval?)
    }

    let phase: Phase
    let title: LocalizedStringKey
    let derive: () -> Void
    let cancel: () -> Void

    public init(phase: Phase, title: LocalizedStringKey = "Derive", derive: @escaping () -> Void, cancel: @escaping () -> Void) {
        self.phase = phase
        self.title = title
        self.derive = derive
        self.cancel = cancel
    }

    public var body: some View {
        Group {
            switch phase {
            case .idle:
                Button(action: derive) {
                    Label(title, systemImage: "wand.and.sparkles")
                        .frame(minWidth: MLTheme.Size.deriveButtonMinWidth - MLTheme.Spacing.l)
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Derive every map from the source (⌘↩)")
            case .deriving(let progress, let remaining):
                HStack(spacing: MLTheme.Spacing.xs) {
                    ProgressView(value: min(max(progress, 0), 1))
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(progress.formatted(.percent.precision(.fractionLength(0))))
                            .font(.callout.weight(.medium))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        if let remaining, remaining.isFinite, remaining >= 1 {
                            Text("About \(Duration.seconds(remaining.rounded()).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))) left")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    Button("Cancel", role: .cancel, action: cancel)
                        .buttonStyle(.glass)
                        .keyboardShortcut(.cancelAction)
                }
                .frame(minWidth: MLTheme.Size.deriveButtonMinWidth, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Deriving")
                .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
                .accessibilityAction(named: "Cancel", cancel)
            }
        }
        .animation(MLTheme.Motion.state, value: phase == .idle)
    }
}

/// Estimates the time left of a job from its progress so far (linear in elapsed time, once 5 % is done).
public struct RemainingTimeEstimator: Sendable {
    private var start: Date?

    public init() {}

    public mutating func reset(at date: Date = Date()) { start = date }

    public func remaining(progress: Double, now: Date = Date()) -> TimeInterval? {
        guard let start, progress >= 0.05, progress < 1 else { return nil }
        let elapsed = now.timeIntervalSince(start)
        return elapsed / progress * (1 - progress)
    }
}
