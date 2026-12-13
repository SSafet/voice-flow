import Combine
import Foundation
import os

final class OpenRouterSpeechCatalog: ObservableObject {
    static let shared = OpenRouterSpeechCatalog()
    static let endpoint = "/api/v1/audio/speech"
    static let maxAge: TimeInterval = 24 * 3600
    static let defaultModel = "google/gemini-3.8-flash-tts"

    struct Entry: Codable, Equatable {
        let id: String
        let name: String
        let dollarsPerMinute: Double?
        let voices: [String]
        let supportsInstructions: Bool
        let supportsSpeed: Bool
        let supportsSSE: Bool
    }

    private struct Cache: Codable {
        let fetchedAt: Date
        let entries: [Entry]
    }

    static let builtIn: [Entry] = [
        Entry(id: "google/gemini-3.8-flash-tts", name: "Google: Gemini 3.8 Flash TTS",
              dollarsPerMinute: 0.0135, voices: GeminiVoices.map(\.id),
              supportsInstructions: true, supportsSpeed: false, supportsSSE: false),
        Entry(id: "google/gemini-3.8-flash-lite-tts", name: "Google: Gemini 3.8 Flash Lite TTS",
              dollarsPerMinute: 0.009, voices: GeminiVoices.map(\.id),
              supportsInstructions: true, supportsSpeed: false, supportsSSE: false),
        Entry(id: "elevenlabs/eleven-flash-v2.5", name: "ElevenLabs: Eleven Flash v2.5",
              dollarsPerMinute: 0.036,
              voices: ["george", "sarah", "adam", "alice", "bella", "bill", "brian", "callum", "charlie", "chris",
                       "daniel", "eric", "harry", "jessica", "laura", "liam", "lily", "matilda", "river", "roger", "will"],
              supportsInstructions: false, supportsSpeed: true, supportsSSE: true),
        Entry(id: "deepgram/aura-2", name: "Deepgram: Aura-2",
              dollarsPerMinute: 0.027,
              voices: ["aura-2-thalia-en", "aura-2-apollo-en", "aura-2-asteria-en", "aura-2-athena-en",
                       "aura-2-aurora-en", "aura-2-cora-en", "aura-2-helena-en", "aura-2-luna-en", "aura-2-orion-en"],
              supportsInstructions: false, supportsSpeed: true, supportsSSE: false),
        Entry(id: "assemblyai/assemblyai-tts-1-1", name: "AssemblyAI: TTS 1.1",
              dollarsPerMinute: 0.0135,
              voices: ["aai-audrey", "aai-carrie", "aai-ernest", "aai-hailey", "aai-nancy", "aai-peter", "aai-sara", "aai-troy"],
              supportsInstructions: false, supportsSpeed: false, supportsSSE: true),
        Entry(id: "hexgrad/kokoro-82m", name: "hexgrad: Kokoro 82M",
              dollarsPerMinute: 0.00089,
              voices: ["af_heart", "af_bella", "af_alloy", "af_aoede", "af_nova", "af_sarah", "af_sky",
                       "am_adam", "am_michael", "am_puck", "bf_emma", "bm_george"],
              supportsInstructions: false, supportsSpeed: true, supportsSSE: false),
    ]

    private static let geminiVoiceByID = Dictionary(uniqueKeysWithValues: GeminiVoices.map { ($0.id, $0) })

    private let currentEntries: OSAllocatedUnfairLock<[Entry]>

    var entries: [Entry] { currentEntries.withLock { $0 } }
    var models: [SpeechModel] { Self.models(entries) }

    private let cacheURL: URL
    private let baseURL: URL
    private let session: () -> URLSession
    private var fetchedAt: Date?
    private var refreshing = false

    init(cacheURL: URL = VoiceFlowPaths.shared.file("openrouter-speech-models.json"),
         baseURL: URL = OpenRouterSpeechCatalog.defaultBaseURL,
         session: @escaping () -> URLSession = { OpenRouterSpeechCatalog.defaultSession }) {
        self.cacheURL = cacheURL
        self.baseURL = baseURL
        self.session = session
        let cache = (try? Data(contentsOf: cacheURL)).flatMap { try? Self.decoder.decode(Cache.self, from: $0) }
        fetchedAt = cache?.fetchedAt
        let initial = (cache?.entries.isEmpty == false) ? cache!.entries : Self.builtIn
        currentEntries = OSAllocatedUnfairLock(initialState: initial)
    }

    static var defaultBaseURL: URL {
#if VOICE_FLOW_QA
        if let raw = ProcessInfo.processInfo.environment["VOICE_FLOW_QA_OPENROUTER_SPEECH_URL"],
           let fixture = URL(string: raw) {
            return fixture
        }
#endif
        return URL(string: "https://openrouter.ai/api/v1")!
    }

    private static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        return URLSession(configuration: config)
    }()

    func refreshIfStale(now: Date = Date()) async {
        let due = await MainActor.run { () -> Bool in
            guard !refreshing, fetchedAt.map({ now.timeIntervalSince($0) >= Self.maxAge }) ?? true else { return false }
            refreshing = true
            return true
        }
        guard due else { return }
        let fetched = await fetch()
        await MainActor.run {
            refreshing = false
            guard let fetched, !Task.isCancelled else { return }
            fetchedAt = now
            objectWillChange.send()
            currentEntries.withLock { $0 = fetched }
            if let data = try? Self.encoder.encode(Cache(fetchedAt: now, entries: fetched)) {
                try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true)
                try? data.write(to: cacheURL, options: .atomic)
            }
        }
    }

    func entry(for id: String) -> Entry? {
        entries.first { $0.id == id } ?? Self.builtIn.first { $0.id == id }
    }

    func voices(for modelID: String) -> [SpeechVoice] {
        guard let entry = entry(for: modelID) else {
            return modelID.hasPrefix("google/gemini") ? GeminiVoices : []
        }
        return Self.voices(for: entry)
    }

    func defaultVoice(for modelID: String) -> String {
        let list = voices(for: modelID)
        if modelID.hasPrefix("google/gemini"), list.contains(where: { $0.id == "Kore" }) { return "Kore" }
        return list.first?.id ?? ""
    }

    func resolveVoice(_ voice: String?, for modelID: String) -> String {
        if let entry = entry(for: modelID) {
            let list = Self.voices(for: entry)
            guard !list.isEmpty else { return "" }
            if let voice, list.contains(where: { $0.id == voice }) { return voice }
            return defaultVoice(for: modelID)
        }
        if modelID.hasPrefix("google/gemini") {
            if let voice, GeminiVoices.contains(where: { $0.id == voice }) { return voice }
            return "Kore"
        }
        return voice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    func supportsInstructions(for modelID: String) -> Bool {
        entry(for: modelID)?.supportsInstructions ?? modelID.hasPrefix("google/gemini")
    }

    func supportsSpeed(for modelID: String) -> Bool {
        entry(for: modelID)?.supportsSpeed ?? false
    }

    private func fetch() async -> [Entry]? {
        async let catalog = get("audio/speech/models", query: nil)
        async let priced = get("models", query: [URLQueryItem(name: "output_modalities", value: "speech")])
        let (speech, general) = await (catalog, priced)
        guard let speech else {
            vflog("speech models: OpenRouter's catalog could not be reached, keeping the known models")
            return nil
        }
        let entries = Self.entries(speechCatalog: speech, modelList: general)
        return entries.isEmpty ? nil : entries
    }

    private func get(_ path: String, query: [URLQueryItem]?) async -> Data? {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = query
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session().data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    static func entries(speechCatalog: Data?, modelList: Data?) -> [Entry] {
        struct Listing: Decodable { let data: [Model] }
        struct Parameter: Decodable {
            let type: String?
            let values: [String]?
        }
        struct Output: Decodable {
            let type: String
            let supported_parameters: [String: Parameter]?
        }
        struct Pricing: Decodable {
            let prompt: String?
            let completion: String?
        }
        struct Model: Decodable {
            let id: String
            let name: String?
            let output_modalities: [Output]?
            let endpoints: [String]?
            let pricing: Pricing?

            enum CodingKeys: String, CodingKey {
                case id, name, output_modalities, endpoints, pricing
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                id = try c.decode(String.self, forKey: .id)
                name = try c.decodeIfPresent(String.self, forKey: .name)
                output_modalities = try? c.decodeIfPresent([Output].self, forKey: .output_modalities)
                endpoints = try? c.decodeIfPresent([String].self, forKey: .endpoints)
                pricing = try? c.decodeIfPresent(Pricing.self, forKey: .pricing)
            }
        }
        func decode(_ data: Data?) -> [Model] {
            data.flatMap { try? JSONDecoder().decode(Listing.self, from: $0).data } ?? []
        }

        let catalogModels = decode(speechCatalog)
        let listedModels = decode(modelList).filter {
            $0.endpoints == nil || $0.endpoints?.contains(endpoint) == true
        }
        let byID = Dictionary(catalogModels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let prices = Dictionary(listedModels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let known = Dictionary(builtIn.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func params(for modelID: String) -> [String: Parameter]? {
            if let direct = byID[modelID]?.output_modalities?.first(where: { $0.type == "speech" })?.supported_parameters {
                return direct
            }
            let stripped = modelID.replacingOccurrences(of: ":free", with: "")
                .replacingOccurrences(of: "-free", with: "")
            return byID[stripped]?.output_modalities?.first(where: { $0.type == "speech" })?.supported_parameters
        }

        var seen = Set<String>()
        return (catalogModels + listedModels).compactMap { model in
            guard seen.insert(model.id).inserted else { return nil }
            let sp = params(for: model.id)
            if let fmts = sp?["response_format"]?.values, !fmts.isEmpty, !fmts.contains("pcm") {
                return nil
            }
            let voices = sp?["voice"]?.values ?? known[model.id]?.voices ?? []
            let supportsInstructions = sp.map { $0["instructions"] != nil }
                ?? known[model.id]?.supportsInstructions ?? model.id.hasPrefix("google/gemini")
            let supportsSpeed = sp.map { $0["speed"] != nil } ?? known[model.id]?.supportsSpeed ?? false
            let supportsSSE = sp?["stream_format"]?.values?.contains("sse") ?? known[model.id]?.supportsSSE ?? false
            let pricing = prices[model.id]?.pricing ?? model.pricing
            let dpm = dollarsPerMinute(prompt: pricing?.prompt, completion: pricing?.completion)
                ?? known[model.id]?.dollarsPerMinute
            return Entry(
                id: model.id,
                name: model.name ?? prices[model.id]?.name ?? known[model.id]?.name ?? model.id,
                dollarsPerMinute: dpm,
                voices: voices,
                supportsInstructions: supportsInstructions,
                supportsSpeed: supportsSpeed,
                supportsSSE: supportsSSE)
        }
    }

    private static let secondsPerMinute = 60.0
    private static let audioTokensPerMinute = 25.0 * 60.0
    private static let charactersPerMinute = 900.0
    private static let perSecondBillingThreshold = 0.001

    static func dollarsPerMinute(prompt: String?, completion: String?) -> Double? {
        let p = prompt.flatMap(Double.init)
        let c = completion.flatMap(Double.init)
        guard p != nil || c != nil else { return nil }
        let promptVal = p ?? 0
        let completionVal = c ?? 0
        guard promptVal >= 0, completionVal >= 0 else { return nil }
        if promptVal == 0, completionVal == 0 { return 0 }
        if completionVal >= perSecondBillingThreshold { return completionVal * secondsPerMinute }
        if completionVal > 0 { return completionVal * audioTokensPerMinute }
        if promptVal > 0 { return promptVal * charactersPerMinute }
        return nil
    }

    static func isLowLatency(id: String) -> Bool {
        let lower = id.lowercased()
        let markers = ["flash-lite", "eleven-flash", "turbo", "aura-", "flux-tts", "kokoro",
                       "mai-voice-2-flash", "mai-voice-2.1-flash", "qwen-audio-3.1-tts-flash",
                       "qwen-audio-3.0-tts-flash", "assemblyai-tts"]
        return markers.contains { lower.contains($0) }
    }

    static func voices(for entry: Entry) -> [SpeechVoice] {
        if entry.id.hasPrefix("google/gemini") {
            return entry.voices.map { geminiVoiceByID[$0] ?? SpeechVoice(id: $0, character: nil) }
        }
        return entry.voices.map { SpeechVoice(id: $0, character: nil) }
    }

    static func models(_ entries: [Entry]) -> [SpeechModel] {
        let all = entries.isEmpty ? builtIn : entries
        let sorted = all.sorted { a, b in
            if a.id == defaultModel { return true }
            if b.id == defaultModel { return false }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        return sorted.map(model)
    }

    static func model(_ entry: Entry) -> SpeechModel {
        SpeechModel(id: entry.id, label: entry.name, streams: true,
                    dollarsPerMinute: entry.dollarsPerMinute,
                    supportsInstructions: entry.supportsInstructions,
                    lowLatency: isLowLatency(id: entry.id))
    }

    static func custom(_ id: String) -> SpeechModel {
        SpeechModel(id: id, label: id, streams: true, dollarsPerMinute: nil,
                    supportsInstructions: id.hasPrefix("google/gemini"),
                    lowLatency: isLowLatency(id: id))
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
