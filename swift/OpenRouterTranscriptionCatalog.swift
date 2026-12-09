import Combine
import Foundation
import os

final class OpenRouterTranscriptionCatalog: ObservableObject {
    static let shared = OpenRouterTranscriptionCatalog()
    static let endpoint = "/api/v1/audio/transcriptions"
    static let maxAge: TimeInterval = 24 * 3600
    static let defaultModel = "openai/gpt-transcribe"

    struct Entry: Codable, Equatable {
        let id: String
        let name: String
        let dollarsPerMinute: Double?
        let keyterms: Bool
    }

    private struct Cache: Codable {
        let fetchedAt: Date
        let entries: [Entry]
    }

    static let builtIn: [Entry] = [
        Entry(id: "openai/gpt-transcribe", name: "OpenAI: GPT Transcribe", dollarsPerMinute: 0.0045, keyterms: true),
        Entry(id: "openai/gpt-4o-mini-transcribe", name: "OpenAI: GPT-4o mini Transcribe", dollarsPerMinute: 0.003,
              keyterms: false),
        Entry(id: "google/gemini-3.5-transcribe", name: "Google: Gemini 3.5 Transcribe", dollarsPerMinute: 0.006,
              keyterms: true),
    ]

    private let current: OSAllocatedUnfairLock<[SpeechModel]>

    var models: [SpeechModel] { current.withLock { $0 } }

    private let cacheURL: URL
    private let baseURL: URL
    private let session: () -> URLSession
    private var fetchedAt: Date?
    private var refreshing = false

    init(cacheURL: URL = VoiceFlowPaths.shared.file("openrouter-transcription-models.json"),
         baseURL: URL = TranscriptionNetwork.qaURL("VOICE_FLOW_QA_OPENROUTER_URL")
            ?? URL(string: "https://openrouter.ai/api/v1")!,
         session: @escaping () -> URLSession = { TranscriptionNetwork.session }) {
        self.cacheURL = cacheURL
        self.baseURL = baseURL
        self.session = session
        let cache = (try? Data(contentsOf: cacheURL)).flatMap { try? Self.decoder.decode(Cache.self, from: $0) }
        fetchedAt = cache?.fetchedAt
        current = OSAllocatedUnfairLock(initialState: Self.models(cache?.entries ?? []))
    }

    func refreshIfStale(now: Date = Date()) async {
        let due = await MainActor.run { () -> Bool in
            guard !refreshing, fetchedAt.map({ now.timeIntervalSince($0) >= Self.maxAge }) ?? true else { return false }
            refreshing = true
            return true
        }
        guard due else { return }
        let entries = await fetch()
        await MainActor.run {
            refreshing = false
            guard let entries, !Task.isCancelled else { return }
            fetchedAt = now
            objectWillChange.send()
            current.withLock { $0 = Self.models(entries) }
            if let data = try? Self.encoder.encode(Cache(fetchedAt: now, entries: entries)) {
                try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true)
                try? data.write(to: cacheURL, options: .atomic)
            }
        }
    }

    private func fetch() async -> [Entry]? {
        async let catalog = get("audio/transcriptions/models", query: nil)
        async let priced = get("models", query: [URLQueryItem(name: "output_modalities", value: "transcription")])
        let (transcription, general) = await (catalog, priced)
        guard let transcription, let general else {
            vflog("transcription models: OpenRouter's catalog is not complete, keeping the known models")
            return nil
        }
        let entries = Self.entries(transcriptionCatalog: transcription, modelList: general)
        return entries.isEmpty ? nil : entries
    }

    private func get(_ path: String, query: [URLQueryItem]?) async -> Data? {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = query
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session().data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    static func entries(transcriptionCatalog: Data?, modelList: Data?) -> [Entry] {
        struct Listing: Decodable { let data: [Model] }
        struct Model: Decodable {
            struct Output: Decodable {
                let type: String
                let supported_parameters: [String: AnyDecodable]?
            }
            struct Pricing: Decodable {
                let prompt: String?
                let completion: String?
            }
            let id: String
            let name: String?
            let output_modalities: [Output]?
            let endpoints: [AnyDecodable]?
            let pricing: Pricing?
        }
        func decode(_ data: Data?) -> [Model] {
            data.flatMap { try? JSONDecoder().decode(Listing.self, from: $0).data } ?? []
        }
        let transcribing = decode(transcriptionCatalog)
        let listed = decode(modelList).filter { $0.endpoints?.contains { $0.string == endpoint } == true }
        let prices = Dictionary(listed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let known = Dictionary(builtIn.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return (transcribing + listed).compactMap { model in
            guard seen.insert(model.id).inserted else { return nil }
            let declared = transcribing.first { $0.id == model.id }?.output_modalities?
                .first { $0.type == "transcription" }?.supported_parameters?["keyterms"] != nil
            let pricing = prices[model.id]?.pricing ?? model.pricing
            return Entry(id: model.id, name: model.name ?? prices[model.id]?.name ?? model.id,
                         dollarsPerMinute: dollarsPerMinute(prompt: pricing?.prompt, completion: pricing?.completion)
                            ?? known[model.id]?.dollarsPerMinute,
                         keyterms: declared && known[model.id]?.keyterms != false)
        }
    }

    static func dollarsPerMinute(prompt: String?, completion: String?) -> Double? {
        guard let perSecond = prompt.flatMap(Double.init), Double(completion ?? "0") == 0,
              (0...0.01).contains(perSecond) else { return nil }
        return perSecond * 60
    }

    static func models(_ entries: [Entry]) -> [SpeechModel] {
        let all = entries.isEmpty ? builtIn : entries
        let sorted = all.sorted { a, b in
            a.id == defaultModel || (b.id != defaultModel && a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending)
        }
        return sorted.map(model)
    }

    static func model(_ entry: Entry) -> SpeechModel {
        SpeechModel(id: entry.id, label: entry.name, streams: true, dollarsPerMinute: entry.dollarsPerMinute,
                    takesSpecialWords: entry.keyterms)
    }

    static func custom(_ id: String) -> SpeechModel {
        SpeechModel(id: id, label: id, streams: true, dollarsPerMinute: nil, takesSpecialWords: false)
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

private struct AnyDecodable: Decodable {
    let string: String?

    init(from decoder: Decoder) throws {
        string = try? decoder.singleValueContainer().decode(String.self)
    }
}
