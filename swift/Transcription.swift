import Foundation

struct TranscriptionFailure: Error, Equatable {
    enum Kind: Equatable {
        case missingKey
        case rejectedKey
        case outOfCredits
        case offline
        case timedOut
        case busy
        case connectionLost
        case cannotSendAgain
        case rejected(String)
    }

    let provider: DictationProvider
    let kind: Kind

    init(_ provider: DictationProvider, _ kind: Kind) {
        self.provider = provider
        self.kind = kind
    }

    var message: String {
        let name = provider.service
        switch kind {
        case .missingKey: return "Add your \(name) key in Settings"
        case .rejectedKey: return "\(name) rejected the API key"
        case .outOfCredits: return "The \(name) account is out of credits"
        case .offline: return "No connection to \(name)"
        case .timedOut: return "\(name) took too long to answer"
        case .busy: return "\(name) is not available right now"
        case .connectionLost: return "The connection to \(name) dropped"
        case .cannotSendAgain: return "Choose a cloud transcription service in Settings to send this again"
        case .rejected(let reason): return "\(name) refused the recording: \(reason.prefix(160))"
        }
    }

    var allowsRetry: Bool { ![.missingKey, .rejectedKey, .outOfCredits].contains(kind) }

    var refusesSpecialWords: Bool {
        if case .rejected(let reason) = kind { return reason.localizedCaseInsensitiveContains("keyterms") }
        return false
    }

    static func message(of error: Error) -> String {
        (error as? TranscriptionFailure)?.message ?? error.localizedDescription
    }

    init(_ provider: DictationProvider, status: Int, body: Data) {
        let error = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? [String: Any]
        let code = error?["code"] as? String
        let type = (error?["type"] ?? error?["status"]) as? String
        let message = error?["message"] as? String
        self.provider = provider
        switch status {
        case _ where OpenAIBilling.isExhausted(code: code, type: type): kind = .outOfCredits
        case 402: kind = .outOfCredits
        case 401, 403: kind = .rejectedKey
        case 400 where message?.localizedCaseInsensitiveContains("API key not valid") == true: kind = .rejectedKey
        case 408, 429, 500...: kind = .busy
        default: kind = .rejected(message ?? "HTTP \(status)")
        }
    }

    init(_ provider: DictationProvider, _ error: URLError) {
        self.provider = provider
        switch error.code {
        case .timedOut: kind = .timedOut
        case .networkConnectionLost: kind = .busy
        default: kind = .offline
        }
    }
}

extension DictationProvider {
    var models: [SpeechModel] {
        switch self {
        case .soniox:
            return [SpeechModel(id: "stt-rt-v6", label: "Real-time v6", streams: true, dollarsPerMinute: 0.002)]
        case .openai:
            return [
                SpeechModel(id: "gpt-transcribe", label: "GPT Transcribe", streams: false, dollarsPerMinute: 0.0045),
                SpeechModel(id: "gpt-4o-mini-transcribe", label: "GPT-4o mini Transcribe", streams: false,
                            dollarsPerMinute: 0.003),
            ]
        case .openRouter:
            return OpenRouterTranscriptionCatalog.shared.models
        case .local:
            return [SpeechModel(id: "on-device", label: "On-device", streams: false, dollarsPerMinute: 0)]
        }
    }

    func model(_ id: String?) -> SpeechModel {
        if let known = models.first(where: { $0.id == id }) { return known }
        if self == .openRouter, let id, id.contains("/") { return OpenRouterTranscriptionCatalog.custom(id) }
        return models[0]
    }

    func choices(including chosen: SpeechModel) -> [SpeechModel] {
        models.contains(chosen) ? models : models + [chosen]
    }

    /// One line under the Settings model row that says how words arrive.
    /// OpenRouter has no streaming endpoint, but Voice Flow sends each piece
    /// cut at a pause while the user speaks, so the words are back almost at
    /// release. Soniox is the only true WebSocket stream.
    func liveCaption(modelCount: Int) -> String {
        switch self {
        case .openRouter:
            return "Sends pieces live while you speak · \(modelCount) models (WebSocket streaming is under Soniox)"
        case .soniox: return "Real-time WebSocket streaming (Real-time v6)"
        case .openai: return "Uploads whole recording on release"
        case .local: return "Runs on this Mac (no network)"
        }
    }

    /// The short tag each model row carries in the model search list.
    var liveTag: String? {
        switch self {
        case .openRouter: return "live"
        case .soniox: return "WebSocket"
        case .openai, .local: return nil
        }
    }

    var service: String {
        switch self {
        case .soniox: return "Soniox"
        case .openai: return "OpenAI"
        case .openRouter: return "OpenRouter"
        case .local: return "On-device transcription"
        }
    }

    var transcriber: Transcriber? {
        switch self {
        case .soniox: return SonioxTranscriber()
        case .openai: return OpenAITranscriber()
        case .openRouter: return OpenRouterTranscriber()
        case .local: return nil
        }
    }
}

struct TranscriptionRequest {
    let provider: DictationProvider
    let transcriber: Transcriber
    let model: SpeechModel
    let key: String
    let languages: [String]
    let vocabulary: [String]
    let sonioxRegion: SonioxRegion
    let dropFillers: Bool

    static func current(_ settings: UserSettings = .shared, keys: KeychainStore = .shared) throws
        -> TranscriptionRequest {
        let provider = settings.dictationProvider
        guard let transcriber = provider.transcriber, let account = provider.keyAccount else {
            throw TranscriptionFailure(provider, .cannotSendAgain)
        }
        guard let key = keys.load(account) else { throw TranscriptionFailure(provider, .missingKey) }
        let languages = settings.dictationLanguages.isEmpty
            ? SpokenLanguages.codes(Locale.preferredLanguages) : settings.dictationLanguages
        let wakeWord = settings.assistantWakeEnabled ? [settings.assistantWakeWord] : []
        return TranscriptionRequest(
            provider: provider, transcriber: transcriber, model: settings.dictationModel(for: provider), key: key,
            languages: languages, vocabulary: settings.customVocabulary + wakeWord,
            sonioxRegion: settings.sonioxRegion, dropFillers: settings.dictationDropFillers)
    }

    func failure(_ kind: TranscriptionFailure.Kind) -> TranscriptionFailure { TranscriptionFailure(provider, kind) }

    func finished(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return dropFillers ? FillerWords.removed(from: text) : text
    }
}

protocol LiveTranscription: AnyObject {
    var resendsFailedAudio: Bool { get }
    func append(_ pcm: Data)
    func finish(_ recording: Data) async throws -> String
    func cancel()
}

extension LiveTranscription {
    var resendsFailedAudio: Bool { false }
}

protocol Transcriber {
    func transcribe(pcm: Data, _ request: TranscriptionRequest) async throws -> String
    func startLive(_ request: TranscriptionRequest) -> LiveTranscription?
    func warm(_ request: TranscriptionRequest)
}

extension Transcriber {
    func startLive(_ request: TranscriptionRequest) -> LiveTranscription? { nil }
    func warm(_ request: TranscriptionRequest) {}
}

final class Transcription {
    let request: TranscriptionRequest
    private let live: LiveTranscription?

    init(_ request: TranscriptionRequest, live: Bool) {
        self.request = request
        self.live = live && request.model.streams ? request.transcriber.startLive(request) : nil
        if self.live == nil { request.transcriber.warm(request) }
    }

    var isLive: Bool { live != nil }

    func append(_ pcm: Data) { live?.append(pcm) }

    func cancel() { live?.cancel() }

    func text(of pcm: Data) async throws -> String {
        guard let live else { return try await wholeRecording(pcm) }
        let started = Date()
        do {
            let text = try await withTaskCancellationHandler { try await live.finish(pcm) } onCancel: { live.cancel() }
            vflog("transcription: \(request.provider.service) live text ready \(Int(Date().timeIntervalSince(started) * 1000)) ms after release, \(String(format: "%.1f", TranscriptionNetwork.seconds(pcm))) s of audio")
            return request.finished(text)
        } catch let failure as TranscriptionFailure where failure.allowsRetry && !live.resendsFailedAudio && !Task.isCancelled {
            vflog("transcription: live \(request.provider.service) failed (\(failure.message)), sending the whole recording")
            return try await wholeRecording(pcm)
        }
    }

    private func wholeRecording(_ pcm: Data) async throws -> String {
        let started = Date()
        let name = "\(request.provider.service) \(request.provider == .soniox ? SonioxTranscriber.wholeRecordingModel : request.model.id)"
        func elapsed() -> Int { Int(Date().timeIntervalSince(started) * 1000) }
        do {
            let text = request.finished(try await request.transcriber.transcribe(pcm: pcm, request))
            vflog("transcription: \(name) answered in \(elapsed()) ms, \(text.count) characters for \(String(format: "%.1f", TranscriptionNetwork.seconds(pcm))) s of audio")
            return text
        } catch {
            vflog("transcription: \(name) failed after \(elapsed()) ms: \((error as? TranscriptionFailure)?.message ?? error.localizedDescription)")
            throw error
        }
    }
}

final class TranscriptionsInFlight {
    enum Outcome: Equatable {
        case text(String)
        case failed(String)
    }

    static let stoppedMessage = "Sending stopped"

    private var tasks: [UUID: Task<Void, Never>] = [:]

    var count: Int { tasks.count }

    func start(_ id: UUID, _ work: @escaping () async throws -> String,
               finished: @escaping @MainActor (Outcome) -> Void) {
        tasks[id] = Task { @MainActor in
            let outcome: Outcome
            do {
                let text = try await work()
                try Task.checkCancellation()
                outcome = .text(text)
            } catch {
                outcome = .failed(Task.isCancelled ? Self.stoppedMessage : TranscriptionFailure.message(of: error))
            }
            tasks[id] = nil
            finished(outcome)
        }
    }

    func stopAll() -> Int {
        let active = Array(tasks.values)
        tasks.removeAll()
        active.forEach { $0.cancel() }
        return active.count
    }
}

enum TranscriptionNetwork {
    static var session = URLSession(configuration: .ephemeral)
    static var socketSession = URLSession(configuration: .ephemeral)

    static func qaURL(_ name: String) -> URL? {
#if VOICE_FLOW_QA
        return ProcessInfo.processInfo.environment[name].flatMap(URL.init(string:))
#else
        return nil
#endif
    }

    static func send(_ request: URLRequest, body: Data? = nil, for provider: DictationProvider) async throws -> Data {
        do {
            return try await sendOnce(request, body: body, for: provider)
        } catch let failure as TranscriptionFailure where [.busy, .timedOut].contains(failure.kind) {
            vflog("transcription: \(failure.message), trying once more")
            try await Task.sleep(for: .milliseconds(400))
            return try await sendOnce(request, body: body, for: provider)
        }
    }

    private static func sendOnce(_ request: URLRequest, body: Data?, for provider: DictationProvider) async throws
        -> Data {
        try await withThrowingTaskGroup(of: Data?.self) { group in
            group.addTask { try await exchange(request, body: body, for: provider) }
            group.addTask {
                try await Task.sleep(for: .seconds(request.timeoutInterval))
                return nil
            }
            defer { group.cancelAll() }
            guard let data = try await group.next() ?? nil else { throw TranscriptionFailure(provider, .timedOut) }
            return data
        }
    }

    private static func exchange(_ request: URLRequest, body: Data?, for provider: DictationProvider) async throws
        -> Data {
        do {
            let (data, response) = if let body {
                try await session.upload(for: request, from: body)
            } else {
                try await session.data(for: request)
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw TranscriptionFailure(provider, status: status, body: data) }
            return data
        } catch let error as URLError {
            if error.code == .cancelled, Task.isCancelled { throw CancellationError() }
            throw TranscriptionFailure(provider, error)
        }
    }

    static func json(_ data: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func wav(pcm: Data) -> Data {
        func le<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let rate = UInt32(AudioRecorder.sampleRate)
        var header = Data("RIFF".utf8) + le(UInt32(36 + pcm.count)) + Data("WAVEfmt ".utf8)
        header += le(UInt32(16)) + le(UInt16(1)) + le(UInt16(1)) + le(rate) + le(rate * 2) + le(UInt16(2)) + le(UInt16(16))
        return header + Data("data".utf8) + le(UInt32(pcm.count)) + pcm
    }

    static func seconds(_ pcm: Data) -> Double { Double(pcm.count) / Double(2 * AudioRecorder.sampleRate) }
}

enum FillerWords {
    static let words: Set<String> = ["um", "uh", "erm", "hmm", "ъъ", "ъ", "ммм", "мм"]

    private struct Word {
        var lead: Substring
        var core: Substring
        var trail: Substring

        init(_ token: Substring) {
            let start = token.firstIndex { $0.isLetter || $0.isNumber } ?? token.endIndex
            let end = token.lastIndex { $0.isLetter || $0.isNumber }.map(token.index(after:)) ?? start
            lead = token[..<start]
            core = token[start..<end]
            trail = token[end...]
        }

        var text: String { String(lead + core + trail) }
        var isFiller: Bool { lead.isEmpty && words.contains(core.lowercased()) }
        var endsSentence: Bool { trail.last.map { ".!?".contains($0) } ?? false && !trail.hasSuffix("..") }
        var endsClause: Bool { trail.last.map { ",;:".contains($0) } ?? false }
    }

    static func removed(from text: String) -> String {
        text.components(separatedBy: "\n").map(removedFromLine).joined(separator: "\n")
    }

    private static func removedFromLine(_ line: String) -> String {
        var kept: [Word] = []
        var capitalizeNext = false
        for token in line.split(whereSeparator: \.isWhitespace) {
            var word = Word(token)
            guard word.isFiller else {
                if capitalizeNext, let first = word.core.first {
                    word.core = Substring(first.uppercased() + word.core.dropFirst())
                }
                capitalizeNext = false
                kept.append(word)
                continue
            }
            let startsSentence = kept.last.map(\.endsSentence) ?? true
            if var previous = kept.popLast() {
                if word.endsSentence, !previous.endsSentence {
                    while let last = previous.trail.last, ",;:".contains(last) { previous.trail.removeLast() }
                    previous.trail += String(word.trail.last!)
                } else if word.endsClause, previous.endsClause {
                    previous.trail = previous.trail.dropLast()
                }
                kept.append(previous)
            }
            capitalizeNext = capitalizeNext || startsSentence
        }
        return kept.map(\.text).joined(separator: " ")
    }
}
