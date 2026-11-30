// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import MaterialLabSounds
import SwiftUI

/// "Play sound effects" and volume. Until the switch is changed, sounds follow the system's "Play user interface sound
/// effects" setting; turning them on here plays them even when that setting is off.
public struct SoundSettingsForm: View {
    @AppStorage(AppSoundPreferences.enabledKey) private var explicitlyEnabled: Bool?
    @AppStorage(AppSoundPreferences.volumeKey) private var volume = AppSoundPreferences.defaultVolume
    private let systemEnabled = AppSoundPreferences.systemUISoundsEnabled()
    let appName: String

    public init(appName: String) { self.appName = appName }

    public var body: some View {
        Form {
            Section {
                Toggle("Play sound effects", isOn: Binding(
                    get: { explicitlyEnabled ?? systemEnabled },
                    set: { explicitlyEnabled = $0 }
                ))
                LabeledContent("Volume") {
                    HStack(spacing: MLTheme.Spacing.xs) {
                        Image(systemName: "speaker.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                        Slider(value: $volume, in: 0...1)
                            .accessibilityLabel("Sound effects volume")
                            .accessibilityValue(volume.formatted(.percent.precision(.fractionLength(0))))
                        Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                .disabled(!(explicitlyEnabled ?? systemEnabled))
            } footer: {
                Text(explicitlyEnabled == nil
                     ? (systemEnabled ? "Short cues confirm finished work (captures, derivations, exports) and errors. They follow the system's \u{201C}Play user interface sound effects\u{201D} setting."
                                      : "The system's \u{201C}Play user interface sound effects\u{201D} setting is off, so \(appName) is silent unless you turn sounds on here.")
                     : "Short cues confirm finished work (captures, derivations, exports) and errors. A batch or watch folder plays one cue when it finishes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
