import Foundation
import AppKit
import Darwin

var CurrentTTSModel: String { SystemAgentStore.shared.model(for: .speech) }

extension SpeechProvider {
    var chosenModel: String {
        switch self {
        case .openai: return CurrentTTSModel
        case .gemini: return model(UserSettings.shared.geminiSpeechModel).id
        }
    }

    var chosenVoices: [SpeechVoice] {
        voices(forModel: chosenModel)
    }

    var chosenVoice: String {
        let settings = UserSettings.shared
        switch self {
        case .openai:
            return voice(settings.ttsVoice)
        case .gemini:
            let modelID = chosenModel
            let saved = settings.openRouterSpeechVoices[modelID] ?? settings.geminiSpeechVoice
            return voice(saved, forModel: modelID)
        }
    }
}
let DefaultTTSInstructions = "Speak with bright, alert energy. Conversational and crisp. Keep a steady forward pace, clear emphasis, and short pauses. Avoid sleepy or drawn-out delivery."

struct TTSStylePreset {
    let title: String
    let instructions: String
}

let TTSStylePresets: [TTSStylePreset] = [
    TTSStylePreset(
        title: "Bright Narrator",
        instructions: DefaultTTSInstructions
    ),
    TTSStylePreset(
        title: "Crisp Explainer",
        instructions: "Speak like a sharp explainer. Clean diction, brisk pace, light emphasis on key words, and no sleepy trailing off."
    ),
    TTSStylePreset(
        title: "Confident Presenter",
        instructions: "Sound like a confident presenter. Energetic, clear, and engaged. Use assertive phrasing, firm cadence, and short pauses."
    ),
    TTSStylePreset(
        title: "Punchy Demo",
        instructions: "Deliver this like a product demo. Upbeat, focused, and easy to follow. Keep sentences moving and land each point cleanly."
    ),
    TTSStylePreset(
        title: "Warm But Awake",
        instructions: "Keep a warm tone, but stay alert and lively. Natural rhythm, clear emphasis, and no slow or dreamy pacing."
    ),
]

struct TTSRequest: Equatable {
    var text: String
    var voice: String
    var speed: Double
    var instructions: String

    static let speedRange = 0.25...4.0

    static func snapSpeed(_ speed: Double) -> Double {
        let clamped = min(max(speed, speedRange.lowerBound), speedRange.upperBound)
        return (clamped * 20).rounded() / 20
    }

    static func formatSpeed(_ speed: Double, suffix: String = "×") -> String {
        let hundredths = Int((speed * 100).rounded())
        return hundredths % 10 == 0
            ? String(format: "%.1f%@", Double(hundredths) / 100.0, suffix)
            : String(format: "%.2f%@", Double(hundredths) / 100.0, suffix)
    }

    func normalized() -> TTSRequest {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let provider = UserSettings.shared.speechProvider
        let activeVoices = provider.chosenVoices
        let normalizedVoice: String
        if activeVoices.isEmpty {
            normalizedVoice = provider.chosenVoice
        } else {
            normalizedVoice = activeVoices.contains { $0.id == voice } ? voice : provider.chosenVoice
        }
        let normalizedSpeed = min(max(speed, Self.speedRange.lowerBound), Self.speedRange.upperBound)
        let normalizedInstructions = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        return TTSRequest(
            text: trimmedText,
            voice: normalizedVoice,
            speed: normalizedSpeed,
            instructions: normalizedInstructions
        )
    }
}

struct TTSAPIUpdatePayload: Decodable {
    var text: String?
    var voice: String?
    var speed: Double?
    var instructions: String?
    var position: Double?
    var reveal: Bool?
}

enum TTSPlaybackPhase: String {
    case idle
    case generating
    case ready
    case playing
    case error
}

struct TTSStatusSnapshot {
    var phase: TTSPlaybackPhase
    var message: String
    var currentTime: Double
    var duration: Double
    var hasAudio: Bool
}

enum TTSError: LocalizedError {
    case emptyText
    case missingAPIKey(SpeechProvider)

    var errorDescription: String? {
        switch self {
        case .emptyText:
            return "Text is empty."
        case .missingAPIKey(let provider):
            return "\(provider.keyAccount.service) API key is not configured."
        }
    }
}

final class TTSController {
    enum Outcome: Equatable {
        case finished
        case stopped
        case failed(SpeechFailure)
    }

    /// One sentence on its way: requested, maybe already streaming, and held back
    /// until every sentence before it is in the tape.
    private final class Fetch {
        let chunk: Int
        let requestedAt = Date()
        var firstAudioAt: Date?
        var pending = Data()
        var playing = false
        var done = false
        var failure: SpeechFailure?

        init(chunk: Int) { self.chunk = chunk }
    }

    private final class Run {
        let id: Int
        let provider: SpeechProvider
        let model: String
        let voice: String
        let delivery: String
        let startedAt = Date()
        var speed: Double
        var sentences: [String]
        var feedOpen: Bool
        var take = 0
        var outputTake = 0
        var fetchRound = 0
        var requestedAudio = false
        var nextChunk: Int
        var boundaries: [(chunk: Int, frame: Int64)] = []
        var levels: [Float] = []
        var frames: Int64 = 0
        var frame: Int64 = 0
        var fetches: [Fetch] = []
        var pumping = false
        var failure: SpeechFailure?
        var paused = false
        var sounding = false
        var heard = false
        var announcedChunk: Int?
        var movedAt = Date()

        init(id: Int, provider: SpeechProvider, model: String, voice: String, delivery: String, speed: Double,
             sentences: [String], feedOpen: Bool, nextChunk: Int) {
            self.id = id
            self.provider = provider
            self.model = model
            self.voice = voice
            self.delivery = delivery
            self.speed = speed
            self.sentences = sentences
            self.feedOpen = feedOpen
            self.nextChunk = nextChunk
        }

        var fetchedEverything: Bool {
            fetches.isEmpty && (failure != nil || (!feedOpen && nextChunk >= sentences.count))
        }
    }

    private static let lookaheadFrames = Int64(30 * SpeechOutput.sampleRate)
    private static let levelBytes = 2_400
    private static var abandonedOutputs: [SpeechOutput] = []

    var onStatusChanged: ((TTSStatusSnapshot) -> Void)?
    var onQueuedChunkChanged: ((_ reading: Int, _ chunk: Int, _ count: Int) -> Void)?
    var onQueuedSpeechFinished: ((_ reading: Int) -> Void)?
    var onFailure: ((String) -> Void)?
    private(set) var lastOutcome: Outcome?
    private(set) var requests = 0

    private let stream: SpeechSource
    private let makeOutput: () -> SpeechOutput
    private let outputPatience: TimeInterval
    private let interruptionGrace: TimeInterval
    private var output: SpeechOutput
    private var run: Run?
    private var interrupted: Run?
    private var interruptionExpiry: DispatchWorkItem?
    private var takes = 0
    private var readings = 0
    private var watchdog: Timer?
    private var wakeObserver: NSObjectProtocol?
    private(set) var status = TTSStatusSnapshot(
        phase: .idle, message: "Idle", currentTime: 0, duration: 0, hasAudio: false)

    init(stream: SpeechSource = SpeechRouter(),
         makeOutput: @escaping () -> SpeechOutput = { SpeechOutput() },
         outputPatience: TimeInterval = 5,
         interruptionGrace: TimeInterval = 2) {
        self.stream = stream
        self.makeOutput = makeOutput
        self.outputPatience = outputPatience
        self.interruptionGrace = interruptionGrace
        output = makeOutput()
        listen(to: output)
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.run == nil else { return }
            self.stream.disconnect()
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.warm() }
        }
    }

    deinit {
        wakeObserver.map(NSWorkspace.shared.notificationCenter.removeObserver)
        watchdog?.invalidate()
    }

    func shutdown() {
        stop()
        stream.disconnect()
    }

    func warm() {
        guard run == nil, interrupted == nil else { return }
        stream.warm(model: UserSettings.shared.speechProvider.chosenModel)
    }

    var queuedSpeechActive: Bool { run != nil }
    var reading: Int? { run?.id }
    var queuedSpeed: Double? { run?.speed }
    var queuedSentences: [String] { run?.sentences ?? [] }
    var isPaused: Bool { run?.paused == true }
    var queuedChunkIndex: Int? { run.map(chunkUnderPlayhead) }

    var transportPlayback: TransportPlayback {
        guard let run else { return .idle }
        if run.paused { return .paused }
        return run.heard ? .playing : .starting
    }

    func beginQueuedSpeech(sentences: [String], voice: String, speed: Double,
                           instructions: String, startAt index: Int = 0) throws {
        guard sentences.contains(where: SpeechPrompt.isSpeakable) else { throw TTSError.emptyText }
        try begin(sentences: sentences, feedOpen: false, voice: voice, speed: speed,
                  instructions: instructions, startAt: max(0, min(index, sentences.count - 1)))
    }

    func beginLiveSpeech(voice: String, speed: Double, instructions: String) throws {
        try begin(sentences: [], feedOpen: true, voice: voice, speed: speed,
                  instructions: instructions, startAt: 0)
    }

    func feedLiveSpeech(_ text: String) {
        guard let run, run.feedOpen else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        run.sentences.append(trimmed)
        pump(run)
    }

    func endLiveSpeech() {
        guard let run, run.feedOpen else { return }
        run.feedOpen = false
        if run.sentences.isEmpty { return end(.stopped) }
        settleFetch(run)
    }

    func pause() {
        guard let run, !run.paused else { return }
        run.paused = true
        run.sounding = false
        output.setPaused(true, take: run.take)
        publish()
    }

    func togglePause() {
        guard let run else { return }
        guard run.paused else { return pause() }
        run.paused = false
        run.movedAt = Date()
        output.setPaused(false, take: run.take)
        // A reinstated reading asks for the rest only once it plays again.
        pump(run)
        if run === self.run { publish() }
    }

    func stop() {
        requests += 1
        discardInterrupted()
        end(.stopped)
    }

    func interrupt() {
        guard let run else { return }
        requests += 1
        discardInterrupted()
        output.setPaused(true, take: run.take)
        interrupted = run
        self.run = nil
        stopWatchdog()
        publish()
        let expiry = DispatchWorkItem { [weak self] in self?.discardInterrupted() }
        interruptionExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + interruptionGrace, execute: expiry)
    }

    func reinstateInterrupted() -> TransportPlayback? {
        guard run == nil, let returning = interrupted else { return nil }
        interruptionExpiry?.cancel()
        interrupted = nil
        run = returning
        let before = transportPlayback
        returning.paused = true
        returning.sounding = false
        startWatchdog()
        settleFetch(returning)
        if run === returning { publish() }
        return before
    }

    func seek(to seconds: Double) {
        guard let run else { return }
        let frame = Int64(max(0, seconds) * SpeechOutput.sampleRate)
        if let chunk = QueuedPlayback.chunk(atFrame: frame, boundaries: run.boundaries) {
            skipQueuedSpeech(to: chunk)
        }
    }

    func skipQueuedSpeech(to index: Int) {
        guard let run, run.sentences.indices.contains(index) else { return }
        run.paused = false
        run.movedAt = Date()
        if let boundary = run.boundaries.first(where: { $0.chunk == index }) {
            run.frame = boundary.frame
            takes += 1
            output.seek(to: boundary.frame, take: run.take, newTake: takes)
            run.take = takes
            announceChunk(run)
        } else {
            startTake(run, at: index)
        }
        publish()
    }

    func setQueuedSpeed(_ speed: Double) {
        guard let run else { return }
        run.speed = min(max(speed, TTSRequest.speedRange.lowerBound), TTSRequest.speedRange.upperBound)
        output.setRate(run.speed)
    }

    var playheadLevel: Float {
        guard let run, run.sounding, !run.levels.isEmpty else { return 0 }
        let index = Int(run.frame * Int64(SpeechOutput.bytesPerFrame) / Int64(Self.levelBytes))
        return run.levels[min(run.levels.count - 1, max(0, index))]
    }

    private func begin(sentences: [String], feedOpen: Bool, voice: String, speed: Double,
                       instructions: String, startAt index: Int) throws {
        let provider = UserSettings.shared.speechProvider
        guard stream.hasKey else { throw TTSError.missingAPIKey(provider) }
        stop()
        let request = TTSRequest(text: "", voice: voice, speed: speed, instructions: instructions).normalized()
        readings += 1
        let modelID = provider.chosenModel
        let delivery = provider.supportsInstructions(forModel: modelID) ? request.instructions : ""
        let next = Run(id: readings, provider: provider, model: modelID, voice: request.voice,
                       delivery: delivery, speed: request.speed,
                       sentences: sentences, feedOpen: feedOpen, nextChunk: index)
        run = next
        lastOutcome = nil
        startWatchdog()
        startTake(next, at: index)
        if run === next { publish() }
    }

    private func startTake(_ run: Run, at chunk: Int) {
        stream.cancel()
        takes += 1
        run.take = takes
        run.fetchRound += 1
        run.requestedAudio = false
        run.nextChunk = chunk
        run.boundaries = []
        run.levels = []
        run.frames = 0
        run.frame = 0
        run.fetches = []
        run.failure = nil
        run.sounding = false
        run.outputTake = run.take
        output.begin(take: run.take, rate: run.speed)
        pump(run)
    }

    /// Keeps up to `parallelLines` sentences generating ahead of the voice and
    /// moves each one into the tape, in order, once every earlier one is whole.
    /// The tape boundary of a sentence is set when its first sample can follow
    /// the previous sentence's last one, so the highlight moves with the voice.
    private func pump(_ run: Run) {
        guard !run.pumping else { return }
        run.pumping = true
        while true {
            promoteHead(run)
            // Only the current reading asks for more. A reading silenced by a
            // barge-in keeps the audio already coming, and asks again only if
            // it is reinstated.
            guard run === self.run, run.failure == nil, run.nextChunk < run.sentences.count,
                  run.fetches.count < run.provider.parallelLines,
                  run.frames - run.frame < Self.lookaheadFrames else { break }
            request(run, chunk: run.nextChunk)
        }
        run.pumping = false
        settleFetch(run)
    }

    private func promoteHead(_ run: Run) {
        let round = run.fetchRound
        // A status callback may stop this reading, start another, or skip.
        func unchanged() -> Bool { (run === self.run || run === interrupted) && run.fetchRound == round }
        while let head = run.fetches.first {
            if !head.playing {
                head.playing = true
                run.boundaries.append((chunk: head.chunk, frame: run.frames))
                announceChunk(run)
                guard unchanged() else { return }
                if !head.pending.isEmpty {
                    let pending = head.pending
                    head.pending = Data()
                    play(pending, run: run)
                    guard unchanged() else { return }
                }
            }
            if let failure = head.failure {
                run.failure = failure
                run.fetches = []
                run.fetchRound += 1
                stream.cancel()
                return
            }
            guard head.done else { return }
            run.fetches.removeFirst()
        }
    }

    private func request(_ run: Run, chunk: Int) {
        run.nextChunk += 1
        let fetch = Fetch(chunk: chunk)
        run.fetches.append(fetch)
        guard SpeechPrompt.isSpeakable(run.sentences[chunk]) else {
            fetch.done = true
            return
        }
        run.requestedAudio = true
        let round = run.fetchRound
        let line = SpeechLine(text: run.sentences[chunk], provider: run.provider, model: run.model,
                              voice: run.voice, delivery: run.delivery)
        stream.speak(line) { [weak self, weak run, weak fetch] event in
            guard let self, let run, let fetch, run.fetchRound == round else { return }
            self.receive(event, for: fetch, in: run)
        }
    }

    private func receive(_ event: SpeechEvent, for fetch: Fetch, in run: Run) {
        switch event {
        case .audio(let data):
            if fetch.firstAudioAt == nil { fetch.firstAudioAt = Date() }
            if fetch.playing { play(data, run: run) } else { fetch.pending.append(data) }
        case .finished:
            fetch.done = true
            logTiming(fetch, in: run)
            pump(run)
        case .failed(let failure):
            vflog("tts: \(failure)")
            fetch.done = true
            fetch.failure = failure
            pump(run)
        }
    }

    private func play(_ data: Data, run: Run) {
        if run.frames <= run.frame { run.movedAt = Date() }
        run.frames += Int64(data.count / SpeechOutput.bytesPerFrame)
        run.levels += Self.levels(of: data)
        output.append(data, take: run.take)
        if run === self.run { publish() }
    }

    private func logTiming(_ fetch: Fetch, in run: Run) {
        let ms = { (date: Date) in Int(date.timeIntervalSince(fetch.requestedAt) * 1_000) }
        let first = fetch.firstAudioAt.map { "\(ms($0)) ms" } ?? "none"
        vflog("tts: sentence \(fetch.chunk + 1)/\(run.sentences.count) (\(run.sentences[fetch.chunk].count) chars) "
              + "first audio \(first), whole after \(ms(Date())) ms")
    }

    private func settleFetch(_ run: Run) {
        guard run.fetchedEverything else { return }
        if run.frames == 0, run === self.run {
            let failure = run.failure ?? (run.requestedAudio ? .nothingSpoken : nil)
            end(failure.map(Outcome.failed) ?? .finished)
        } else {
            run.movedAt = Date()
            output.setComplete(true, take: run.take)
        }
    }

    private func listen(to output: SpeechOutput) {
        output.onEvent = { [weak self] take, event in
            guard let self else { return }
            if let run = self.run, run.take == take {
                switch event {
                case .progress(let frame, let sounding): self.advance(run, to: frame, sounding: sounding)
                case .drained: self.end(run.failure.map(Outcome.failed) ?? .finished)
                }
            } else if case .drained = event {
                self.outputDropped(take)
            }
        }
    }

    private func outputDropped(_ take: Int) {
        if let run, run.outputTake <= take, take < run.take {
            vflog("tts: output finished before a skip reached it; restarting at sentence \(chunkUnderPlayhead(run))")
            startTake(run, at: chunkUnderPlayhead(run))
            publish()
        } else if let held = interrupted, held.take == take {
            interruptionExpiry?.cancel()
            interrupted = nil
            stream.cancel()
            lastOutcome = held.failure.map(Outcome.failed) ?? .finished
            vflog("tts: finished during a recording")
        }
    }

    private func advance(_ run: Run, to frame: Int64, sounding: Bool) {
        guard !run.paused else { return }
        if frame > run.frame { run.movedAt = Date() }
        run.frame = frame
        run.sounding = sounding
        if sounding, !run.heard {
            run.heard = true
            vflog("tts: first sound after \(Int(Date().timeIntervalSince(run.startedAt) * 1_000)) ms")
        }
        announceChunk(run)
        pump(run)
        guard run === self.run else { return }
        publish()
    }

    private func chunkUnderPlayhead(_ run: Run) -> Int {
        QueuedPlayback.chunk(atFrame: run.frame, boundaries: run.boundaries) ?? run.nextChunk
    }

    private func announceChunk(_ run: Run) {
        let chunk = chunkUnderPlayhead(run)
        guard run === self.run, run.sentences.indices.contains(chunk), chunk != run.announcedChunk else { return }
        run.announcedChunk = chunk
        onQueuedChunkChanged?(run.id, chunk, run.sentences.count)
    }

    private func end(_ outcome: Outcome) {
        guard let ended = run else { return }
        run = nil
        stopWatchdog()
        stream.cancel()
        output.end(take: ended.take)
        lastOutcome = outcome
        vflog("tts: \(outcome)")
        switch outcome {
        case .finished:
            onQueuedSpeechFinished?(ended.id)
            publish()
        case .stopped:
            publish()
        case .failed(let failure):
            let message = failure.message(ended.provider)
            publish(failure: message)
            onFailure?(message)
        }
    }

    private func discardInterrupted() {
        interruptionExpiry?.cancel()
        guard let discarded = interrupted else { return }
        interrupted = nil
        stream.cancel()
        output.end(take: discarded.take)
        lastOutcome = .stopped
        vflog("tts: stopped by a recording")
    }

    private func startWatchdog() {
        stopWatchdog()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.checkOutput() }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
        run?.movedAt = Date()
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }

    private func checkOutput() {
        guard let run, !run.paused, run.frame < run.frames || run.fetchedEverything,
              Date().timeIntervalSince(run.movedAt) > outputPatience else { return }
        output.onEvent = nil
        output.end(take: run.take)
        Self.abandonedOutputs.append(output)
        output = makeOutput()
        listen(to: output)
        end(.failed(.soundOutput))
    }

    private func publish(failure: String? = nil) {
        let phase: TTSPlaybackPhase
        let message: String
        if let failure {
            (phase, message) = (.error, failure)
        } else if let run {
            if run.paused {
                (phase, message) = (.ready, "Paused")
            } else if run.sounding {
                (phase, message) = (.playing, "Speaking \(chunkUnderPlayhead(run) + 1)/\(run.sentences.count)")
            } else {
                (phase, message) = (.generating, run.sentences.isEmpty ? "Waiting for reply…" : "Preparing speech…")
            }
        } else {
            (phase, message) = (.idle, "Idle")
        }
        status = TTSStatusSnapshot(
            phase: phase,
            message: message,
            currentTime: Double(run?.frame ?? 0) / SpeechOutput.sampleRate,
            duration: Double(run?.frames ?? 0) / SpeechOutput.sampleRate,
            hasAudio: (run?.frames ?? 0) > 0)
        onStatusChanged?(status)
    }

    private static func levels(of data: Data) -> [Float] {
        stride(from: 0, to: data.count, by: levelBytes).map { start in
            let slice = data.dropFirst(start).prefix(levelBytes)
            let samples = slice.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
            let total = samples.reduce(Float(0)) { $0 + abs(Float($1)) }
            return min(1, total / Float(max(1, samples.count)) / 16_384)
        }
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Agent Reply Speaker — speaks a streaming reply as it arrives
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Buffers assistant deltas and cuts them at sentence boundaries so the
//  TTS engine can start talking long before the full reply exists.

final class AgentReplySpeaker {
    private let tts: TTSController
    private var buffer = ""
    /// VF-43: streamed chunks are sanitized before they reach the voice —
    /// stateful so a code fence opened in one chunk stays silent in the next.
    private var sanitizer = SpeechSanitizerStream()
    private(set) var isActive = false
    /// The active assistant's own voice (ticket VF-49); nil keeps the
    /// user's global TTS voice.
    var voiceOverride: String?

    // A chunk must be at least this long before we cut at a sentence end —
    // sub-clause fragments make the voice sound choppy.
    private let minChunkLength = 25
    // Without any sentence boundary, cut at the last space past this point.
    private let maxChunkLength = 360

    init(tts: TTSController) {
        self.tts = tts
    }

    func begin() {
        guard !isActive else { return }
        buffer = ""
        sanitizer = SpeechSanitizerStream()
        let settings = UserSettings.shared
        do {
            try tts.beginLiveSpeech(
                voice: voiceOverride ?? settings.speechProvider.chosenVoice,
                speed: settings.ttsSpeed,
                instructions: settings.ttsInstructions
            )
            isActive = true
        } catch {
            vflog("live reply speech unavailable: \(error.localizedDescription)")
        }
    }

    func append(_ delta: String) {
        guard isActive else { return }
        buffer += delta
        while let chunk = nextChunk() {
            let speakable = sanitizer.sanitize(chunk)
            if !speakable.isEmpty { tts.feedLiveSpeech(speakable) }
        }
    }

    func finish() {
        guard isActive else { return }
        let rest = sanitizer.sanitize(buffer.trimmingCharacters(in: .whitespacesAndNewlines))
        if !rest.isEmpty {
            tts.feedLiveSpeech(rest)
        }
        buffer = ""
        isActive = false
        tts.endLiveSpeech()
    }

    func cancel() {
        guard isActive else { return }
        buffer = ""
        isActive = false
        tts.stop()
    }

    /// Pop the next speakable chunk off the buffer, or nil to wait for more text.
    private func nextChunk() -> String? {
        var count = 0
        var index = buffer.startIndex
        while index < buffer.endIndex {
            let ch = buffer[index]
            let next = buffer.index(after: index)
            count += 1
            if ch == "\n", count >= minChunkLength {
                return popChunk(upTo: next)
            }
            if ".!?".contains(ch), count >= minChunkLength,
               next < buffer.endIndex, buffer[next] == " " || buffer[next] == "\n" {
                return popChunk(upTo: next)
            }
            index = next
        }

        if buffer.count >= maxChunkLength {
            if let lastSpace = buffer.lastIndex(of: " "), lastSpace > buffer.startIndex {
                return popChunk(upTo: lastSpace)
            }
            return popChunk(upTo: buffer.endIndex)
        }
        return nil
    }

    private func popChunk(upTo index: String.Index) -> String? {
        let chunk = String(buffer[..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
        buffer.removeSubrange(..<index)
        return chunk.isEmpty ? nil : chunk
    }
}

struct LocalAPIResponse {
    let statusCode: Int
    let body: [String: Any]

    static func ok(_ body: [String: Any]) -> LocalAPIResponse {
        LocalAPIResponse(statusCode: 200, body: body)
    }

    static func accepted(_ body: [String: Any]) -> LocalAPIResponse {
        LocalAPIResponse(statusCode: 202, body: body)
    }

    static func error(_ statusCode: Int, _ message: String) -> LocalAPIResponse {
        LocalAPIResponse(statusCode: statusCode, body: ["ok": false, "error": message])
    }
}

private struct LocalHTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
}

final class LocalAPIServer {
    static let host = "127.0.0.1"
    static let port: UInt16 = {
#if VOICE_FLOW_QA
        if let raw = ProcessInfo.processInfo.environment["VOICE_FLOW_QA_PORT"],
           let value = UInt16(raw), value > 0 { return value }
        return 18_792
#else
        return 8_792
#endif
    }()

    var onStatus: (() -> LocalAPIResponse)?
    var onSet: ((TTSAPIUpdatePayload) -> LocalAPIResponse)?
    var onSpeak: ((TTSAPIUpdatePayload) -> LocalAPIResponse)?
    var onSeek: ((TTSAPIUpdatePayload) -> LocalAPIResponse)?
    var onStop: (() -> LocalAPIResponse)?
    /// POST /api/panel/show {"tab": "inbox"|"agents"|"speech"} — open the
    /// ChatPanel for screenshot validation without a human click.
    var onPanelShow: ((String?) -> LocalAPIResponse)?
    /// Loopback-only equivalent of the menu bar's "Pair Phone" — opening the
    /// pair window from the Mac itself IS the consent (used by tests/automation).
    var onPairMode: (() -> LocalAPIResponse)?
    var onServerMessage: ((String) -> Void)?
    /// MCP endpoint: (raw JSON-RPC body, Mcp-Session-Id) in → (status,
    /// body, sessionIdToIssue) out. May block for minutes (ask_user),
    /// hence the concurrent client queue below.
    var onMCP: ((Data, String?) -> (status: Int, payload: Data?, sessionId: String?))?
    /// DELETE /mcp with a session id — Claude Code ending its session.
    var onMCPSessionEnd: ((String) -> Void)?
#if VOICE_FLOW_QA
    var qaToken: String?
    var onQA: ((_ method: String, _ path: String, _ body: Data) -> LocalAPIResponse)?
#endif

    private let queue = DispatchQueue(label: "voiceflow.local-api", qos: .userInitiated)
    // Each connection is served on its own thread so one long-running MCP
    // tool call can't block TTS control or other MCP requests.
    private let clientQueue = DispatchQueue(
        label: "voiceflow.local-api.clients", qos: .userInitiated, attributes: .concurrent)
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?

    var baseURL: String {
        "http://\(Self.host):\(Self.port)"
    }

    func start() {
        guard listenFD == -1 else { return }

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            onServerMessage?("Local API failed to create socket.")
            return
        }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(Self.port).bigEndian
        let hostCString = strdup(Self.host)
        inet_pton(AF_INET, hostCString, &addr.sin_addr)
        free(hostCString)

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        guard bindResult == 0 else {
            let message = String(cString: strerror(errno))
            Darwin.close(fd)
            onServerMessage?("Local API bind failed: \(message)")
            return
        }

        guard Darwin.listen(fd, SOMAXCONN) == 0 else {
            let message = String(cString: strerror(errno))
            Darwin.close(fd)
            onServerMessage?("Local API listen failed: \(message)")
            return
        }

        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptNextClient()
        }
        source.setCancelHandler { [weak self] in
            guard let self, self.listenFD >= 0 else { return }
            Darwin.close(self.listenFD)
            self.listenFD = -1
        }
        acceptSource = source
        source.resume()
        onServerMessage?("Local API ready at \(baseURL)")
    }

    func stop() {
        acceptSource?.cancel()
        acceptSource = nil
    }

    private func acceptNextClient() {
        var addr = sockaddr()
        var addrLen: socklen_t = socklen_t(MemoryLayout<sockaddr>.size)
        let clientFD = Darwin.accept(listenFD, &addr, &addrLen)
        guard clientFD >= 0 else { return }
        var noSigPipe: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        clientQueue.async { [weak self] in
            self?.handleClient(fd: clientFD)
        }
    }

    private func handleClient(fd: Int32) {
        defer {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }

        guard let request = readRequest(from: fd) else {
            writeResponse(LocalAPIResponse.error(400, "Invalid request."), to: fd)
            return
        }

        if request.path == "/mcp" {
            handleMCPRequest(request, fd: fd)
            return
        }

        let response = route(request)
        writeResponse(response, to: fd)
    }

    private func handleMCPRequest(_ request: LocalHTTPRequest, fd: Int32) {
        let sessionId = request.headers["mcp-session-id"]
        if request.method == "DELETE" {
            // Explicit session teardown from the client.
            if let sessionId {
                onMCPSessionEnd?(sessionId)
            }
            writeRawResponse(status: 200, payload: Data("{}".utf8), to: fd)
            return
        }
        guard request.method == "POST" else {
            // Streamable HTTP allows a server without an SSE listening
            // stream to reject GET.
            writeRawResponse(status: 405, payload: Data("{}".utf8), to: fd)
            return
        }
        guard let onMCP else {
            writeRawResponse(status: 503, payload: Data("{}".utf8), to: fd)
            return
        }
        let (status, payload, issued) = onMCP(request.body, sessionId)
        var extraHeaders: [String: String] = [:]
        if let issued {
            extraHeaders["Mcp-Session-Id"] = issued
        }
        writeRawResponse(status: status, payload: payload, extraHeaders: extraHeaders, to: fd)
    }

    private func route(_ request: LocalHTTPRequest) -> LocalAPIResponse {
#if VOICE_FLOW_QA
        if request.path.hasPrefix("/__qa/") {
            let prefix = "Bearer "
            let authorization = request.headers["authorization"] ?? ""
            let candidate = authorization.hasPrefix(prefix)
                ? String(authorization.dropFirst(prefix.count)) : ""
            guard let qaToken,
                  QAControlSecurity.matches(candidate, token: qaToken) else {
                return LocalAPIResponse.error(401, "QA capability required.")
            }
            return onQA?(request.method, request.path, request.body)
                ?? LocalAPIResponse.error(503, "QA control unavailable.")
        }
#endif
        switch (request.method, request.path) {
        case ("GET", "/api/tts/status"):
            return onStatus?() ?? LocalAPIResponse.error(503, "TTS status unavailable.")
        case ("POST", "/api/tts/set"):
            switch decodePayload(request.body) {
            case .success(let payload):
                return onSet?(payload) ?? LocalAPIResponse.error(503, "TTS controls unavailable.")
            case .failure(let error):
                return LocalAPIResponse.error(400, error.localizedDescription)
            }
        case ("POST", "/api/tts/speak"):
            switch decodePayload(request.body) {
            case .success(let payload):
                return onSpeak?(payload) ?? LocalAPIResponse.error(503, "TTS speak unavailable.")
            case .failure(let error):
                return LocalAPIResponse.error(400, error.localizedDescription)
            }
        case ("POST", "/api/tts/seek"):
            switch decodePayload(request.body) {
            case .success(let payload):
                return onSeek?(payload) ?? LocalAPIResponse.error(503, "TTS seek unavailable.")
            case .failure(let error):
                return LocalAPIResponse.error(400, error.localizedDescription)
            }
        case ("POST", "/api/tts/stop"):
            return onStop?() ?? LocalAPIResponse.error(503, "TTS stop unavailable.")
        case ("POST", "/api/pair-mode"):
            return onPairMode?() ?? LocalAPIResponse.error(503, "Pairing unavailable.")
        case ("POST", "/api/panel/show"):
            // Dev/validation hook: open the ChatPanel (optionally on a tab)
            // so agents can screenshot-verify the UI without a human click.
            let tab = (try? JSONDecoder().decode(PanelShowPayload.self, from: request.body))?.tab
            return onPanelShow?(tab) ?? LocalAPIResponse.error(503, "Panel unavailable.")
        default:
            return LocalAPIResponse.error(404, "Not found.")
        }
    }

    struct PanelShowPayload: Codable {
        var tab: String?
    }

    private func decodePayload(_ data: Data) -> Result<TTSAPIUpdatePayload, Error> {
        if data.isEmpty {
            return .success(TTSAPIUpdatePayload())
        }
        return Result {
            try JSONDecoder().decode(TTSAPIUpdatePayload.self, from: data)
        }
    }

    private func readRequest(from fd: Int32) -> LocalHTTPRequest? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let separator = Data("\r\n\r\n".utf8)
        var headersEnd: Data.Index?
        var contentLength = 0

        while true {
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count <= 0 { break }
            buffer.append(chunk, count: count)

            if headersEnd == nil, let range = buffer.range(of: separator) {
                headersEnd = range.upperBound
                let headerData = Data(buffer[..<range.lowerBound])
                guard let headerString = String(data: headerData, encoding: .utf8) else { return nil }
                let parsedHeaders = parseHeaders(headerString)
                contentLength = Int(parsedHeaders["content-length"] ?? "0") ?? 0
            }

            if let headersEnd, buffer.count >= headersEnd + contentLength {
                break
            }
        }

        guard let request = parseRequest(buffer, contentLength: contentLength) else {
            return nil
        }
        return request
    }

    private func parseRequest(_ buffer: Data, contentLength: Int) -> LocalHTTPRequest? {
        let separator = Data("\r\n\r\n".utf8)
        guard let range = buffer.range(of: separator) else { return nil }
        let headerData = Data(buffer[..<range.lowerBound])
        guard let headerString = String(data: headerData, encoding: .utf8) else { return nil }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        let headers = parseHeaders(headerString)
        let rawPath = String(parts[1])
        let path = rawPath.components(separatedBy: "?").first ?? rawPath
        let bodyStart = range.upperBound
        let bodyEnd = min(buffer.count, bodyStart + contentLength)
        let body = bodyStart < bodyEnd ? Data(buffer[bodyStart..<bodyEnd]) : Data()

        return LocalHTTPRequest(
            method: String(parts[0]),
            path: path,
            headers: headers,
            body: body
        )
    }

    private func parseHeaders(_ headerString: String) -> [String: String] {
        var headers: [String: String] = [:]
        for line in headerString.components(separatedBy: "\r\n").dropFirst() {
            guard let idx = line.firstIndex(of: ":") else { continue }
            let key = line[..<idx].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: idx)...].trimmingCharacters(in: .whitespacesAndNewlines)
            headers[key] = value
        }
        return headers
    }

    private func writeResponse(_ response: LocalAPIResponse, to fd: Int32) {
        let payloadData = (try? JSONSerialization.data(withJSONObject: response.body, options: [.prettyPrinted])) ?? Data("{}".utf8)
        writeRawResponse(status: response.statusCode, payload: payloadData, to: fd)
    }

    private func writeRawResponse(status: Int, payload: Data?, extraHeaders: [String: String] = [:], to fd: Int32) {
        let statusText: String
        switch status {
        case 200: statusText = "OK"
        case 202: statusText = "Accepted"
        case 401: statusText = "Unauthorized"
        case 403: statusText = "Forbidden"
        case 409: statusText = "Conflict"
        case 429: statusText = "Too Many Requests"
        case 400: statusText = "Bad Request"
        case 404: statusText = "Not Found"
        case 405: statusText = "Method Not Allowed"
        case 503: statusText = "Service Unavailable"
        default: statusText = "Error"
        }
        let payloadData = payload ?? Data()

        var lines = [
            "HTTP/1.1 \(status) \(statusText)",
            "Content-Type: application/json",
            "Content-Length: \(payloadData.count)",
            "Connection: close",
        ]
        for (key, value) in extraHeaders {
            lines.append("\(key): \(value)")
        }
        lines.append("")
        lines.append("")
        let header = lines.joined(separator: "\r\n")

        writeAll(fd: fd, data: Data(header.utf8))
        if !payloadData.isEmpty {
            writeAll(fd: fd, data: payloadData)
        }
    }

    private func writeAll(fd: Int32, data: Data) {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalSent = 0
            while totalSent < data.count {
                let sent = Darwin.write(fd, base.advanced(by: totalSent), data.count - totalSent)
                if sent <= 0 { return }
                totalSent += sent
            }
        }
    }
}
