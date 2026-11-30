// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import Foundation
import Testing
@testable import MaterialLabSounds

/// Records what would have played; never touches an audio device.
@MainActor
final class RecordingSoundOutput: SoundOutput {
    var prepared: [AppSoundCue] = []
    var played: [(AppSoundCue, Float)] = []
    func prepare(_ cue: AppSoundCue, url: URL) { prepared.append(cue) }
    func play(_ cue: AppSoundCue, volume: Float) { played.append((cue, volume)) }
}

@MainActor
struct AppSoundsTests {
    let fixtures = Bundle.module

    @Test func cuesResolveToBundledFilesOrAreReportedMissing() {
        let output = RecordingSoundOutput()
        let sounds = AppSounds(cues: [.deriveComplete, .exportComplete], bundle: fixtures, subdirectory: "Fixtures/Sounds",
                               output: output, preferences: { .init(explicitlyEnabled: nil, volume: 0.6, systemEnabled: true) })
        #expect(sounds.url(for: .deriveComplete)?.lastPathComponent == "deriveComplete.caf")
        #expect(sounds.missingCues == [.exportComplete])
        #expect(output.prepared == [.deriveComplete])
        // A missing file is a silent no-op.
        #expect(sounds.play(.exportComplete) == false)
        #expect(output.played.isEmpty)
    }

    @Test func burstsAreDebouncedTo80Milliseconds() {
        let output = RecordingSoundOutput()
        var now: TimeInterval = 100
        let sounds = AppSounds(cues: [.deriveComplete], bundle: fixtures, subdirectory: "Fixtures/Sounds", output: output,
                               preferences: { .init(explicitlyEnabled: true, volume: 0.6, systemEnabled: true) },
                               clock: { now })
        #expect(sounds.play(.deriveComplete))
        now += 0.05
        #expect(!sounds.play(.deriveComplete))
        now += 0.031
        #expect(sounds.play(.deriveComplete))
        #expect(output.played.count == 2)
        #expect(output.played.first?.1 == Float(0.6))
    }

    @Test func settingsGatePlayback() {
        let output = RecordingSoundOutput()
        var prefs = AppSoundPreferences(explicitlyEnabled: nil, volume: 0.6, systemEnabled: false)
        var now: TimeInterval = 0
        let sounds = AppSounds(cues: [.deriveComplete], bundle: fixtures, subdirectory: "Fixtures/Sounds", output: output,
                               preferences: { prefs }, clock: { now })
        // System UI sounds off and no in-app choice: silent.
        #expect(!sounds.play(.deriveComplete))
        // The user turned sounds on in the app: they play although the system preference is off.
        prefs.explicitlyEnabled = true
        now += 1
        #expect(sounds.play(.deriveComplete))
        // Turned off in the app: silent even with the system preference on.
        prefs = .init(explicitlyEnabled: false, volume: 0.6, systemEnabled: true)
        now += 1
        #expect(!sounds.play(.deriveComplete))
        // Volume zero is silent too.
        prefs = .init(explicitlyEnabled: true, volume: 0, systemEnabled: true)
        now += 1
        #expect(!sounds.play(.deriveComplete))
        #expect(output.played.count == 1)
    }

    @Test func testsAndPreviewsGetASilentOutput() {
        #expect(AppSounds.standardOutput(environment: ["XCTestConfigurationFilePath": "/x"]) is SilentSoundOutput)
        #expect(AppSounds.standardOutput(environment: ["XCODE_RUNNING_FOR_PREVIEWS": "1"]) is SilentSoundOutput)
    }

    @Test func shutterCueNeverDoublesTheSystemShutterSound() {
        #expect(!ShutterCuePolicy.playsAppCue(systemPlaysShutterSound: true))
        #expect(ShutterCuePolicy.playsAppCue(systemPlaysShutterSound: false))
    }

    @Test func defaultsAreOnAtSixtyPercent() {
        let defaults = UserDefaults(suiteName: "AppSoundsTests-\(UUID().uuidString)")!
        let prefs = AppSoundPreferences.load(defaults)
        #expect(prefs.explicitlyEnabled == nil)
        #expect(prefs.volume == 0.6)
    }
}
