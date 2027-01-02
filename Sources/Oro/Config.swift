import Foundation
import OroCore
import os

/// Audio sample rate expected by the speech models (16 kHz mono).
let sampleRate = 16_000

/// Where Oro keeps things and what it names them. Change a path, settings key or name here.
/// How Oro looks and sounds lives in `Brand.swift` and `Design.swift`.
enum Config {
    /// Where releases and their notes are published.
    static let repo = "quantipixels/oro"
    static let bundleID = "com.quantipixels.oro"

    /// Where updates come from and what one must be signed with.
    enum Update {
        /// The Developer ID team that signs Oro.
        static let teamID = "Y5BT2M29PF"
        static let latestReleaseURL = releasesURL.appendingPathComponent("latest")
        static func releaseTagURL(version: String) -> URL {
            releasesURL.appendingPathComponent("tags/v\(version)")
        }
        private static let releasesURL = URL(string: "https://api.github.com/repos/\(Config.repo)/releases")!
        static let apiVersion = "2022-11-28"
        static let apiTimeout: TimeInterval = 30
        static let downloadTimeout: TimeInterval = 300
        /// The only hosts an update request may go to, over HTTPS, redirects included.
        static let allowedDownloadHosts: Set<String> = [
            "github.com", "api.github.com", "release-assets.githubusercontent.com",
            "objects.githubusercontent.com", "github-releases.githubusercontent.com"
        ]
        static let maxRedirects = 5
    }

    enum Paths {
        /// Application Support/Oro: history and anything else Oro keeps for itself.
        static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Oro")
        static let history = support.appendingPathComponent("history.json")
        /// Where a history file that can't be read is kept, next to the original; `copy` counts from 1.
        static func unreadable(_ file: URL, copy: Int) -> URL {
            file.deletingLastPathComponent().appendingPathComponent(
                "\(file.deletingPathExtension().lastPathComponent)-unreadable-\(copy).\(file.pathExtension)")
        }
        /// Whether `name`, in the folder of `file`, is one `unreadable` makes for it.
        static func isUnreadable(_ name: String, of file: URL) -> Bool {
            let prefix = "\(file.deletingPathExtension().lastPathComponent)-unreadable-"
            guard name.hasPrefix(prefix), let copy = Int(name.dropFirst(prefix.count).prefix { $0.isNumber }), copy > 0 else { return false }
            return name == unreadable(file, copy: copy).lastPathComponent
        }
        /// The one file the user edits. ORO_WORDS points `--transcribe` checks at a test list.
        static let words = ProcessInfo.processInfo.environment["ORO_WORDS"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/oro/words.txt")
        /// A fresh folder for downloading one update.
        static func update() -> URL {
            FileManager.default.temporaryDirectory.appendingPathComponent("oro-update-\(UUID().uuidString)")
        }
    }

    /// UserDefaults keys.
    enum Key {
        static let mode = "mode"
        static let hotkey = "hotkey"
        static let model = "model"
        static let holdDelay = "holdDelay"
        static let languages = "languages"
        static let listenForWords = "listenForWords"
        static let whatsNewShown = "whatsNewShown"
        static let pasteOnLateClick = "pasteOnLateClick"
        static let showPill = "showPill"
        static let microphone = "microphone"
    }

    /// Audio kept around the words, so the last one isn't cut and the model sees where it ends.
    enum Recording {
        /// The longest the microphone stays open after the hotkey is let go.
        static let releaseTail: TimeInterval = 0.2
        /// The least the tail's timer runs when the main thread was late, for the audio up to the release
        /// to arrive: one buffer of 4800 frames at 48 kHz.
        static let releaseTailFloor: TimeInterval = 0.1
        /// When the tail ends early: 120 ms of quiet cut words, 150 ms did not.
        static let tailRule = ReleaseTail.Rule(quiet: 0.15, belowPeak: 35, ceiling: -45)
        /// The longest written text waits for the box it started in to be read.
        static let targetWait: TimeInterval = 0.25
        /// Silence added after the audio before the model hears it.
        static let endSilence: TimeInterval = 0.3
        /// Minimum time between pill waveform updates; matches the bar animation duration.
        static let meterInterval: TimeInterval = 0.08
        /// Minimum time between menu-bar wave step updates while listening.
        static let menuMeterInterval: TimeInterval = 0.04
        /// Highest step of the menu-bar wave animation (9 cached frames: 0...8).
        static let menuWaveMaxStep = 8
        /// What a chunk's RMS is multiplied by for the level meters.
        static let levelGain: Float = 15
        /// How long the Settings level test runs before it stops by itself.
        static let levelTest: TimeInterval = 30
    }

    /// Adaptive polling cadences so idle Oro avoids unnecessary wakeups.
    enum Watchdog {
        /// How often Oro retries creating a dead hotkey tap (e.g. while waiting for Accessibility).
        static let hotkeyRetry: TimeInterval = 2
        /// How often Oro verifies an already-running hotkey tap while idle.
        static let hotkeyHealthy: TimeInterval = 30
        static let hotkeyTolerance: TimeInterval = 5
    }

    /// Text that found no box waits for the next click in one.
    enum LateClick {
        /// How long a take waits for a click.
        static let window: TimeInterval = 15
        /// The start of the outcome that begins a wait; Paster uses the same words.
        static let trigger = "No text field"
        static let message = "Click a text field to paste"
        /// Pause after a click so focus has moved before it is read.
        static let settle: TimeInterval = 0.15
    }

    /// Waiting on the other app around a paste.
    enum Paste {
        /// Early looks at the cursor, for quick apps, in time since the text went in.
        static let early: [TimeInterval] = [0.02, 0.05, 0.1]
        /// Synchronous native AX inserts check the cursor immediately before falling back to `early`.
        static let directEarly: [TimeInterval] = [0] + early
        /// Then the wait before each further look, and how many there are before giving up.
        static let step: TimeInterval = 0.15
        static let times = 4
        /// How long an unchecked paste keeps the clipboard before the next take may use it.
        static let unchecked = step * Double(times)
        /// How often held modifier keys are looked at, and how long before giving up.
        static let keysEvery: TimeInterval = 0.012
        static let keysWait: TimeInterval = 1
        /// Cap for waiting on fn to release, since some keyboards report it late.
        static let fnKeysWait: TimeInterval = 0.15
        /// Pacing for synthetic ⌘V events.
        static let postCopyDelay: TimeInterval = 0.025
        static let cmdDownToVDown: TimeInterval = 0.005
        static let vDownToVUp: TimeInterval = 0.010
        static let vUpToCmdUp: TimeInterval = 0.005
        /// Wait after confirmed landing before putting the old clipboard back.
        static let restoreCushion: TimeInterval = 0.080
    }

    /// Giving the clipboard back after a paste.
    enum Clipboard {
        /// How long saving it may go on before only its plain text is kept. It is saved on the main thread.
        static let budget: TimeInterval = 0.1
        /// How often saving starts again when something is copied meanwhile.
        static let tries = 3
        /// An item with more data than this isn't saved.
        static let itemLimit = 10_000_000
    }

    /// Paste Again, from the panel or History: how often it looks for the box to paste into, and for how long.
    enum PasteAgain {
        static let every: TimeInterval = 0.02
        static let wait: TimeInterval = 1
        /// How long Paste Again waits on nil or fallback reads for a cold Electron box to settle.
        static let settled: TimeInterval = 0.75
    }

    /// Keeping the speech model fast.
    enum Warmup {
        /// Length of the silent audio in one warm-up pass.
        static let silence: TimeInterval = 1
        /// How long after the Mac wakes before the model is warmed, so the hardware is back.
        static let wakeDelay: TimeInterval = 1
    }

    /// Background queue names, as they appear in crash reports.
    enum Queue {
        static let focus = "Oro.focus"
        static let history = "Oro.history"
        static let microphone = "Oro.microphone"
        static let levelTest = "Oro.levelTest"
        static let tinyAsr = "Oro.tinyAsr"
    }
}

private let logger = Logger(subsystem: Config.bundleID, category: "app")

/// Writes to the system log, prefixed so `log show --predicate 'eventMessage CONTAINS "Oro:"'` finds it,
/// and to stderr for the command line. The words are public: never pass dictated or copied text, a window
/// title or an app's name.
func log(_ message: String) {
    logger.notice("Oro: \(message, privacy: .public)")
    note(message)
}

/// Writes a line to stderr for the command line, so stdout holds only the result.
func note(_ message: String) {
    fputs("Oro: \(message)\n", stderr)  // never raises, even when stderr has gone
}

/// The timed steps of a dictation. Their signposts never carry dictated text, app names or window titles.
enum Stage {
    case keyToAudio, microphoneStart, releaseTail, microphoneClose
    case trim, model, wordSpotter, wordFixes
    case targetRead, paste, pasteConfirm

    var name: StaticString {
        switch self {
        case .keyToAudio: return "key to audio"
        case .microphoneStart: return "microphone start"
        case .releaseTail: return "release tail"
        case .microphoneClose: return "microphone close"
        case .trim: return "trim"
        case .model: return "model"
        case .wordSpotter: return "word spotter"
        case .wordFixes: return "word fixes"
        case .targetRead: return "target read"
        case .paste: return "paste"
        case .pasteConfirm: return "paste confirm"
        }
    }
}

/// One take's signpost intervals, under its own ID so overlapping takes stay apart,
/// and how long each lasted, for `--bench`. Used from any thread.
final class Stages: @unchecked Sendable {
    private static let signposter = OSSignposter(subsystem: Config.bundleID, category: "take")
    private let id = Stages.signposter.makeSignpostID()
    private let lock = NSLock()
    private var open: [Stage: (state: OSSignpostIntervalState, begun: ContinuousClock.Instant)] = [:]
    private var spent: [Stage: Duration] = [:]

    /// Does nothing when the stage is already open.
    func begin(_ stage: Stage) {
        lock.withLock {
            guard open[stage] == nil else { return }
            open[stage] = (Self.signposter.beginInterval(stage.name, id: id), .now)
        }
    }

    /// Does nothing when the stage isn't open, so failure and cancel paths can always call it.
    func end(_ stage: Stage) {
        lock.withLock {
            guard let interval = open.removeValue(forKey: stage) else { return }
            Self.signposter.endInterval(stage.name, interval.state)
            spent[stage, default: .zero] += .now - interval.begun
        }
    }

    func time<T>(_ stage: Stage, _ work: () throws -> T) rethrows -> T {
        begin(stage)
        defer { end(stage) }
        return try work()
    }

    /// Time spent in `stage` so far; zero when it never ran.
    func milliseconds(_ stage: Stage) -> Double {
        lock.withLock { (spent[stage] ?? .zero) / .milliseconds(1) }
    }
}
