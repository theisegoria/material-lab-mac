// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import Foundation
import os
#if canImport(AVFAudio)
import AVFAudio
#endif

/// A named UI sound cue. Each resolves to `Sounds/<name>.caf` (or `.wav`) in the host's bundle.
public struct AppSoundCue: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    // Material Lab (Mac).
    public static let importSource = AppSoundCue(rawValue: "import")
    public static let deriveComplete = AppSoundCue(rawValue: "deriveComplete")
    public static let exportComplete = AppSoundCue(rawValue: "exportComplete")
    public static let batchComplete = AppSoundCue(rawValue: "batchComplete")
    public static let variantCreated = AppSoundCue(rawValue: "variantCreated")
    public static let error = AppSoundCue(rawValue: "error")
    // Material Capture (iPhone).
    public static let shutter = AppSoundCue(rawValue: "shutter")
    public static let captureSaved = AppSoundCue(rawValue: "captureSaved")
}

/// Where cues are played. The app uses `AudioPlayerSoundOutput`; tests and previews use `SilentSoundOutput` or a
/// recording fake, so no test ever makes a sound.
@MainActor
public protocol SoundOutput: AnyObject {
    /// Called once per cue with its file, before the first play.
    func prepare(_ cue: AppSoundCue, url: URL)
    func play(_ cue: AppSoundCue, volume: Float)
}

/// Plays nothing (previews, tests, and hosts that want no sounds).
@MainActor
public final class SilentSoundOutput: SoundOutput {
    public init() {}
    public func prepare(_ cue: AppSoundCue, url: URL) {}
    public func play(_ cue: AppSoundCue, volume: Float) {}
}

#if canImport(AVFAudio)
/// One prepared `AVAudioPlayer` per cue on the system's default output (never a measurement or controller device).
/// `prepareToPlay()` preloads the buffers, so a cue starts with low latency.
@MainActor
public final class AudioPlayerSoundOutput: SoundOutput {
    private var players: [AppSoundCue: AVAudioPlayer] = [:]
    private var failed: Set<AppSoundCue> = []
    private static let log = Logger(subsystem: "io.materiallab.sounds", category: "AppSounds")
    #if os(iOS)
    private var sessionConfigured = false
    #endif

    public init() {}

    public func prepare(_ cue: AppSoundCue, url: URL) {
        guard players[cue] == nil, !failed.contains(cue) else { return }
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.prepareToPlay()
            players[cue] = player
        } catch {
            failed.insert(cue) // Logged once; the cue is then a silent no-op.
            Self.log.debug("UI sound \(cue.rawValue, privacy: .public) could not be loaded: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func play(_ cue: AppSoundCue, volume: Float) {
        guard let player = players[cue] else { return }
        #if os(iOS)
        if !sessionConfigured {
            // Ambient: mixes with other audio and follows the Ring/Silent switch, as UI sounds should.
            try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
            sessionConfigured = true
        }
        #endif
        player.volume = volume
        player.currentTime = 0
        player.play()
    }
}
#endif

/// The two user settings plus the system preference. Keys are shared with the apps' `@AppStorage` controls.
public struct AppSoundPreferences: Sendable {
    /// `nil` until the user changes the in-app switch: sounds then follow the system preference.
    public static let enabledKey = "playSoundEffects"
    public static let volumeKey = "soundEffectsVolume"
    public static let defaultVolume: Double = 0.6

    /// Whether the system's "Play user interface sound effects" is on (`com.apple.sound.uiaudio.enabled` in the
    /// global domain on macOS; iOS has no such switch, so it is on there).
    public static func systemUISoundsEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        #if os(macOS)
        let global = defaults.persistentDomain(forName: UserDefaults.globalDomain)
        if let value = global?["com.apple.sound.uiaudio.enabled"] as? NSNumber { return value.boolValue }
        return true
        #else
        return true
        #endif
    }

    public var explicitlyEnabled: Bool?
    public var volume: Double
    public var systemEnabled: Bool

    public init(explicitlyEnabled: Bool?, volume: Double, systemEnabled: Bool) {
        self.explicitlyEnabled = explicitlyEnabled
        self.volume = volume
        self.systemEnabled = systemEnabled
    }

    public static func load(_ defaults: UserDefaults = .standard) -> AppSoundPreferences {
        let explicit = defaults.object(forKey: enabledKey) as? Bool
        let volume = defaults.object(forKey: volumeKey) as? Double ?? defaultVolume
        return AppSoundPreferences(explicitlyEnabled: explicit, volume: volume, systemEnabled: systemUISoundsEnabled(defaults))
    }

    /// On by default; off when the system preference is off, unless the user turned sounds on in the app.
    public var isEnabled: Bool { explicitlyEnabled ?? systemEnabled }
}

public extension AppSounds {
    /// The output an app should use: silent under XCTest and in SwiftUI previews (tests never make a sound), the
    /// default audio output otherwise.
    static func standardOutput(environment: [String: String] = ProcessInfo.processInfo.environment) -> any SoundOutput {
        if environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil
            || environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" || NSClassFromString("XCTestCase") != nil {
            return SilentSoundOutput()
        }
        #if canImport(AVFAudio)
        return AudioPlayerSoundOutput()
        #else
        return SilentSoundOutput()
        #endif
    }
}

/// Whether Material Capture should play its own shutter cue. `AVCapturePhotoOutput` plays the system shutter sound
/// at the moment of capture unless `AVCapturePhotoSettings.isShutterSoundSuppressionEnabled` is set (and it cannot be
/// suppressed in some regions), so the app's cue plays only for a capture path without that sound; never both.
public enum ShutterCuePolicy {
    public static func playsAppCue(systemPlaysShutterSound: Bool) -> Bool { !systemPlaysShutterSound }
}

/// Plays named UI cues from bundled files, preloaded, debounced (a cue never plays twice within `minimumInterval`),
/// and gated by the user's settings. A missing file is a silent no-op.
@MainActor
public final class AppSounds {
    public static let minimumInterval: TimeInterval = 0.08

    public let cues: [AppSoundCue]
    private let output: any SoundOutput
    private let preferences: () -> AppSoundPreferences
    private let clock: () -> TimeInterval
    private var resolved: [AppSoundCue: URL] = [:]
    private var lastPlayed: [AppSoundCue: TimeInterval] = [:]

    /// - Parameters:
    ///   - cues: the cues this app plays; each is looked up as `Sounds/<cue>.caf`, then `.wav`, in `bundle`.
    ///   - preferences: read on every play, so settings changes apply at once.
    public init(
        cues: [AppSoundCue],
        bundle: Bundle = .main,
        subdirectory: String = "Sounds",
        output: any SoundOutput,
        preferences: @escaping () -> AppSoundPreferences = { AppSoundPreferences.load() },
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.cues = cues
        self.output = output
        self.preferences = preferences
        self.clock = clock
        for cue in cues {
            if let url = Self.url(for: cue, in: bundle, subdirectory: subdirectory) {
                resolved[cue] = url
                output.prepare(cue, url: url)
            }
        }
    }

    /// The bundled file of `cue`, or nil when it is missing.
    public static func url(for cue: AppSoundCue, in bundle: Bundle, subdirectory: String = "Sounds") -> URL? {
        for ext in ["caf", "wav"] {
            if let url = bundle.url(forResource: cue.rawValue, withExtension: ext, subdirectory: subdirectory) { return url }
        }
        return nil
    }

    public func url(for cue: AppSoundCue) -> URL? { resolved[cue] }
    /// Cues without a bundled file (they play nothing).
    public var missingCues: [AppSoundCue] { cues.filter { resolved[$0] == nil } }

    /// Plays `cue` if sounds are on, its file exists and it did not play in the last 80 ms. Returns whether it played.
    @discardableResult
    public func play(_ cue: AppSoundCue) -> Bool {
        let settings = preferences()
        guard settings.isEnabled, settings.volume > 0, resolved[cue] != nil else { return false }
        let now = clock()
        if let last = lastPlayed[cue], now - last < Self.minimumInterval { return false }
        lastPlayed[cue] = now
        output.play(cue, volume: Float(min(max(settings.volume, 0), 1)))
        return true
    }
}
