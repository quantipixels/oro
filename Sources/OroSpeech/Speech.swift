import FluidAudio
import Foundation
import OroCore

/// Errors thrown by `Speech` when used before a model is loaded.
public enum SpeechError: LocalizedError, Equatable, Sendable {
    case modelNotLoaded

    public var errorDescription: String? {
        switch self {
        case .modelNotLoaded: "No speech model is loaded."
        }
    }
}

/// Turns recorded audio into the text Oro pastes: the speech model, then the
/// word spotter when listening for words is on, then the fixes from words.txt.
/// Batch callers (`--transcribe`, `--bench`) go through `write`, and streaming
/// callers (`--bench-stream`, live dictation) go through `startStream`; both
/// apply the same words.txt fixes and context terms so they never drift apart.
/// The models run off the actor, so it stays free while one works: each `await`
/// lets other calls in, and whatever a call needs after one is taken before it.
public actor Speech {
    /// The timed steps of a write.
    public enum Step: Sendable { case model, wordSpotter, wordFixes }
    /// Told as a step begins (`true`) and ends; called from any thread.
    public typealias Mark = @Sendable (Step, Bool) -> Void
    /// Builds a word spotter; tests stand in for it.
    typealias Build = @Sendable (Speech, Words) async throws -> Spotter?

    private var backend: Backend?
    private var words = Words()
    private var wordsLoaded: Date?
    private var spotter: Spotter?
    private var building: Task<Spotter?, Never>?
    private var listening: Bool
    private var nextStreamID: UInt64 = 0
    let spotterModels = SharedLoad<[String], CtcModels>()  // a changed word list only needs a new session
    private let wordsFile: URL
    private let endSilence: Int
    private let warmUpSilence: Int
    private let log: @Sendable (String) -> Void
    private let loadBackend: @Sendable (SpeechModel) async throws -> Backend
    private let buildSpotter: Build

    /// `listening` is whether to listen for the user's words; the silences are in samples.
    public init(words: URL, tinyAsr: URL? = nil, tinyAsrQueueLabel: String = "OroSpeech.tinyAsr",
                listening: Bool, endSilence: Int, warmUpSilence: Int,
                log: @escaping @Sendable (String) -> Void) {
        self.init(words: words, listening: listening, endSilence: endSilence, warmUpSilence: warmUpSilence,
                  log: log, load: { try await $0.loadBackend(tinyAsrDirectory: tinyAsr, tinyAsrQueueLabel: tinyAsrQueueLabel) })
    }

    init(words: URL, listening: Bool, endSilence: Int = 0, warmUpSilence: Int = 0,
         log: @escaping @Sendable (String) -> Void = { _ in },
         load: @escaping @Sendable (SpeechModel) async throws -> Backend,
         build: @escaping Build = { speech, words in
             try await speech.session(for: words).map { session -> Spotter in
                 { @Sendable text, timings, audio, mark in
                     await session.boost(text, timings: timings, audio: audio, mark: mark)
                 }
             }
         }) {
        wordsFile = words
        self.listening = listening
        self.endSilence = endSilence
        self.warmUpSilence = warmUpSilence
        self.log = log
        loadBackend = load
        buildSpotter = build
    }

    /// The samples of the recording at `path`, as the models hear them.
    public static func samples(inFile path: String) throws -> [Float] {
        try AudioConverter().resampleAudioFile(path: path)
    }

    /// Loads `model` and writes with it from then on. A write already under way finishes
    /// on the model it started with. A cancelled load throws and changes nothing, so it
    /// never replaces a newer one.
    public func load(_ model: SpeechModel) async throws {
        let loaded = try await loadBackend(model)
        try Task.checkCancellation()
        backend = loaded
    }

    /// One silent pass, which compiles and loads the model so the next real dictation isn't slow.
    public func warmUp() async throws {
        guard let backend else { throw SpeechError.modelNotLoaded }
        try await backend.warmUp([Float](repeating: 0, count: warmUpSilence))
    }

    /// The final text for `recorded`, trimmed, with the word fixes applied; empty when nothing was said.
    public func write(_ recorded: [Float], languages: [SpokenLanguage] = [],
                      mark: @escaping Mark = { _, _ in }) async throws -> String {
        guard let backend else { throw SpeechError.modelNotLoaded }
        // The model tends to drop a last word that ends with the audio, so it gets silence to end on.
        var audio: [Float] = []
        audio.reserveCapacity(recorded.count + endSilence)
        audio.append(contentsOf: recorded)
        audio.append(contentsOf: repeatElement(Float(0), count: endSilence))
        let spotter = await currentSpotter(spots: backend.spots)
        let contextTerms = words.terms.keys.sorted()
        let text = try await backend.write(audio, languages, spotter, contextTerms, mark)
        mark(.wordFixes, true)
        defer { mark(.wordFixes, false) }
        return words.apply(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Starts a live streaming recognition session if the loaded backend supports it.
    /// Returns `nil` when the active backend only supports batch transcription.
    public func startStream(languages: [SpokenLanguage] = []) async throws -> StreamSession? {
        guard let backend, let streaming = backend.stream else { return nil }
        if reloadWordsIfChanged(), !backend.spots || !listening || words.terms.isEmpty {
            spotterModels.drop()
        }
        let snapshotWords = words
        let contextTerms = snapshotWords.terms.keys.sorted()
        nextStreamID &+= 1
        let id = nextStreamID
        let language = languages.first?.rawValue ?? "en"
        let trailingSilence = endSilence
        try await streaming.start(id, language, contextTerms)
        return StreamSession(
            id: id,
            push: { samples in streaming.push(id, samples) },
            flush: streaming.flush,
            finish: { mark in
                let text = try await streaming.finish(id, trailingSilence, mark)
                mark(.wordFixes, true)
                defer { mark(.wordFixes, false) }
                return snapshotWords.apply(text.trimmingCharacters(in: .whitespacesAndNewlines))
            },
            cancel: { streaming.cancel(id) }
        )
    }

    /// Rereads words.txt if it changed and, when `model` can use one, builds the
    /// word spotter, so it's ready before the next write.
    public func readWords(for model: SpeechModel) async {
        _ = await currentSpotter(spots: model.supportsWordSpotter)
    }

    /// Switches listening for words. The word spotter and its models are forgotten either way.
    public func listen(_ on: Bool) {
        listening = on
        spotterModels.drop()
        forgetSpotter()
    }

    private func forgetSpotter() {
        spotter = nil
        building?.cancel()
        building = nil
    }

    private func reloadWordsIfChanged() -> Bool {
        let modified = try? FileManager.default.attributesOfItem(atPath: wordsFile.path)[.modificationDate] as? Date
        let changed = modified != wordsLoaded
        if changed {
            words = (try? String(contentsOf: wordsFile, encoding: .utf8)).map(Words.init) ?? Words()
            wordsLoaded = modified
            forgetSpotter()
        }
        return changed
    }

    /// Rereads words.txt when it has changed, and builds the word spotter when
    /// `spots` and listening for words is on. A spotter that fails to build is
    /// skipped: dictation still works, only without the boost.
    /// Concurrent callers share one build instead of loading the helper model twice.
    private func currentSpotter(spots: Bool) async -> Spotter? {
        let changed = reloadWordsIfChanged()
        guard spots, listening, !words.terms.isEmpty else {
            if changed { spotterModels.drop() }
            return nil
        }
        if let spotter { return spotter }
        if let building { return await building.value }
        let list = words
        let build = Task { await self.build(list) }
        building = build
        return await build.value
    }

    private func build(_ list: Words) async -> Spotter? {
        var built: Spotter?
        do {
            built = try await buildSpotter(self, list)
        } catch {
            log("word spotter unavailable: \(error.localizedDescription)")
        }
        // A build can load the models after listening was switched off or the list emptied: don't keep them.
        if !listening || words.terms.isEmpty { spotterModels.drop() }
        // Forgotten meanwhile: the list or the switch changed, so this one isn't kept or used.
        if Task.isCancelled { return spotter }
        building = nil
        spotter = built
        return built
    }
}
