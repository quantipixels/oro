import Foundation
import OroSpeech

/// The set-up `--transcribe` and `--bench` share: the chosen model, with no app,
/// microphone, History or clipboard.
struct HeadlessOro {
    let settings: Settings
    let speech: Speech

    /// What follows `option` when Oro is run with it. Settings can come after, such as `-model v2`.
    static func path(after option: String, in arguments: [String]) -> String? {
        arguments.count >= 3 && arguments[1] == option ? arguments[2] : nil
    }

    init(defaults: UserDefaults = .standard) {
        let settings = Settings(defaults: defaults, saving: false)
        self.settings = settings
        speech = Speech(listening: settings.listenForWords)
    }

    func loadModel() async throws {
        if !settings.model.isDownloaded { try await settings.model.download() }
        try await speech.load(settings.model)
    }

    func downloadSpotterIfWanted() async throws {
        if settings.listenForWords, settings.model.supportsWordSpotter, !WordSpotter.isDownloaded {
            try await WordSpotter.download()
        }
    }
}

/// Times dictation's path from recorded audio to text over a folder of recordings,
/// and counts the words it got wrong. Each recording has a `.txt` beside it holding what was said.
enum Bench {
    static let trials = 5
    private static let audioExtensions: Set<String> = ["wav", "m4a", "caf"]

    struct Clip: Equatable {
        let audio: URL
        let expected: String
    }

    enum Failure: LocalizedError {
        case noClips(String)

        var errorDescription: String? {
            switch self {
            case .noClips(let folder):
                return "no usable clips in \(folder): each .wav, .m4a or .caf needs a .txt of the same name"
            }
        }
    }

    struct Times: Codable, Equatable {
        var trim, model, wordSpotter, wordFixes, total: Double
    }

    struct ClipReport: Codable {
        let name: String
        let audioSeconds: Double
        let medianMs: Times
        let text: String
        let expected: String
        let wordErrors: Int
        let referenceWords: Int
        let sameTextEveryTrial: Bool
    }

    struct Report: Codable {
        let model: String
        let listenForWords: Bool
        /// Codes of the chosen languages.
        let languages: [String]
        let oroVersion: String
        let macOSVersion: String
        let clipCount: Int
        let trials: Int
        /// Over every timed trial of every clip.
        let medianTotalMs: Double
        let p95TotalMs: Double
        /// Word errors over reference words, across all clips.
        let wer: Double
        let clips: [ClipReport]
    }

    /// The recordings in `folder` whose text can be read, in filename order, and why each other one can't be used.
    static func clips(in folder: URL) throws -> (clips: [Clip], skipped: [String]) {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { audioExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var clips: [Clip] = []
        var skipped: [String] = []
        for audio in files {
            let text = audio.deletingPathExtension().appendingPathExtension("txt")
            if let expected = try? String(contentsOf: text, encoding: .utf8) {
                clips.append(Clip(audio: audio, expected: expected.trimmingCharacters(in: .whitespacesAndNewlines)))
            } else {
                let why = FileManager.default.fileExists(atPath: text.path)
                    ? "its .txt can't be read (save it as UTF-8)" : "no .txt beside it"
                skipped.append("\(audio.lastPathComponent): \(why)")
            }
        }
        return (clips, skipped)
    }

    /// Words for comparing: case, punctuation and Unicode composition are ignored;
    /// Yorùbá letters and tone marks count.
    static func words(_ text: String) -> [String] {
        text.precomposedStringWithCanonicalMapping.lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
            .split { !($0.isLetter || $0.isNumber) }
            .map(String.init)
    }

    /// Word-level edit distance: the substitutions, insertions and deletions that turn `expected` into `heard`.
    static func wordErrors(expected: String, heard: String) -> Int {
        let reference = words(expected), hypothesis = words(heard)
        var row = Array(0...hypothesis.count)
        for (i, word) in reference.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, other) in hypothesis.enumerated() {
                let substituted = diagonal + (word == other ? 0 : 1)
                diagonal = row[j + 1]
                row[j + 1] = min(substituted, row[j] + 1, row[j + 1] + 1)
            }
        }
        return row[hypothesis.count]
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    /// Nearest-rank 95th percentile.
    static func p95(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[Int((Double(sorted.count) * 0.95).rounded(.up)) - 1]
    }

    /// One pass over one clip, as dictation does it after release. Silence is written as nothing.
    private static func write(_ recorded: [Float], with oro: HeadlessOro) async throws -> (text: String, times: Times) {
        let stages = Stages()
        let begun = ContinuousClock.now
        let audio = stages.time(.trim) { trimSilence(recorded) }
        let text = audio.isEmpty ? "" : try await oro.speech.write(audio, languages: oro.settings.languages, mark: stages.mark)
        let total = (ContinuousClock.now - begun) / .milliseconds(1)
        return (text, Times(trim: stages.milliseconds(.trim), model: stages.milliseconds(.model),
                            wordSpotter: stages.milliseconds(.wordSpotter), wordFixes: stages.milliseconds(.wordFixes),
                            total: total))
    }

    /// Streams audio chunks while "speaking", flushes so only release work remains,
    /// then times the post-release `finish()` call.
    private static func writeStreaming(_ recorded: [Float], with oro: HeadlessOro) async throws -> (text: String, times: Times) {
        guard let session = try await oro.speech.startStream(languages: oro.settings.languages) else {
            return try await write(recorded, with: oro)
        }
        let chunkSize = sampleRate / 10  // 100 ms chunks
        var offset = 0
        while offset < recorded.count {
            let end = min(recorded.count, offset + chunkSize)
            session.push(Array(recorded[offset..<end]))
            offset = end
        }
        await session.flush()
        let stages = Stages()
        let begun = ContinuousClock.now
        let text = recorded.isEmpty ? { session.cancel(); return "" }() : try await session.finish(mark: stages.mark)
        let total = (ContinuousClock.now - begun) / .milliseconds(1)
        return (text, Times(trim: stages.milliseconds(.trim), model: stages.milliseconds(.model),
                            wordSpotter: stages.milliseconds(.wordSpotter), wordFixes: stages.milliseconds(.wordFixes),
                            total: total))
    }

    /// The report for `folder`, as JSON.
    static func run(folder: URL, streaming: Bool = false) async throws -> String {
        let found = try clips(in: folder)
        for reason in found.skipped { note("skipped \(reason)") }
        let oro = HeadlessOro()
        var loaded: [(clip: Clip, samples: [Float])] = []
        for clip in found.clips {
            do {
                loaded.append((clip, try Speech.samples(inFile: clip.audio.path)))
            } catch {
                note("skipped \(clip.audio.lastPathComponent): \(error.localizedDescription)")
            }
        }
        guard !loaded.isEmpty else { throw Failure.noClips(folder.lastPathComponent) }

        note("loading \(oro.settings.model.rawValue)\(streaming ? " (streaming)" : "")")
        try await oro.loadModel()
        try await oro.downloadSpotterIfWanted()
        let pass: ([Float], HeadlessOro) async throws -> (text: String, times: Times) = streaming ? writeStreaming : write
        note("warming up on \(loaded.count) clips")
        for item in loaded { _ = try await pass(item.samples, oro) }

        // Whole passes, so a slow spell is spread over every clip rather than falling on one.
        var results = [[(text: String, times: Times)]](repeating: [], count: loaded.count)
        for trial in 1...trials {
            note("trial \(trial) of \(trials)")
            for (index, item) in loaded.enumerated() {
                results[index].append(try await pass(item.samples, oro))
            }
        }

        let reports = zip(loaded, results).map { item, runs in
            let time = { (key: KeyPath<Times, Double>) in median(runs.map { $0.times[keyPath: key] }) }
            return ClipReport(
                name: item.clip.audio.lastPathComponent,
                audioSeconds: Double(item.samples.count) / Double(sampleRate),
                medianMs: Times(trim: time(\.trim), model: time(\.model), wordSpotter: time(\.wordSpotter),
                                wordFixes: time(\.wordFixes), total: time(\.total)),
                text: runs[0].text,
                expected: item.clip.expected,
                wordErrors: wordErrors(expected: item.clip.expected, heard: runs[0].text),
                referenceWords: words(item.clip.expected).count,
                sameTextEveryTrial: runs.allSatisfy { $0.text == runs[0].text })
        }
        return try json(report(reports, totals: results.flatMap { $0.map(\.times.total) }, settings: oro.settings))
    }

    static func report(_ reports: [ClipReport], totals: [Double], settings: Settings) -> Report {
        Report(
            model: settings.model.rawValue,
            listenForWords: settings.listenForWords,
            languages: settings.languages.map(\.rawValue),
            // A binary run straight from .build has no Info.plist to say which version it is.
            oroVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unbundled",
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            clipCount: reports.count,
            trials: trials,
            medianTotalMs: median(totals),
            p95TotalMs: p95(totals),
            wer: Double(reports.map(\.wordErrors).reduce(0, +)) / Double(max(1, reports.map(\.referenceWords).reduce(0, +))),
            clips: reports)
    }

    static func json(_ report: Report) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(report), as: UTF8.self)
    }
}
