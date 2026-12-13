import Foundation

enum APIKeyAccount: String, CaseIterable {
    case openAI = "openai_api_key"
    case soniox = "soniox_api_key"
    case openRouter = "agent_api_key"

    var service: String {
        switch self {
        case .openAI: return "OpenAI"
        case .soniox: return "Soniox"
        case .openRouter: return "OpenRouter"
        }
    }

    var placeholder: String {
        switch self {
        case .openAI: return "sk-…"
        case .soniox: return "Soniox API key"
        case .openRouter: return "sk-or-…"
        }
    }

    var qaEnvironmentName: String { "VOICE_FLOW_QA_\(rawValue.uppercased())" }
}

struct SpeechModel: Equatable, Identifiable {
    let id: String
    let label: String
    let streams: Bool
    let dollarsPerMinute: Double?
    var takesSpecialWords = true
    var supportsInstructions = true
    var lowLatency = false

    var priceLabel: String {
        guard let dollarsPerMinute else { return "price not published" }
        if dollarsPerMinute == 0 { return "free" }
        let cents = dollarsPerMinute * 100
        return cents < 0.1 ? String(format: "%.2f¢ a minute", cents) : String(format: "%.1f¢ a minute", cents)
    }
}

enum DictationProvider: String, CaseIterable {
    case soniox
    case openai
    case openRouter = "openrouter"
    case local

    static let preferred = DictationProvider.openRouter

    var label: String {
        switch self {
        case .soniox: return "Soniox"
        case .openai: return "OpenAI"
        case .openRouter: return "OpenRouter"
        case .local: return "On this Mac"
        }
    }

    var keyAccount: APIKeyAccount? {
        switch self {
        case .soniox: return .soniox
        case .openai: return .openAI
        case .openRouter: return .openRouter
        case .local: return nil
        }
    }
}

enum SonioxRegion: String, CaseIterable {
    case us, eu, jp, `in`

    var label: String {
        switch self {
        case .us: return "United States"
        case .eu: return "European Union"
        case .jp: return "Japan"
        case .in: return "India"
        }
    }

    var realtimeHost: String { self == .us ? "stt-rt.soniox.com" : "stt-rt.\(rawValue).soniox.com" }
    var apiHost: String { self == .us ? "api.soniox.com" : "api.\(rawValue).soniox.com" }
}

enum SpeechProvider: String, CaseIterable {
    case openai
    case gemini

    var label: String {
        switch self {
        case .openai: return "OpenAI"
        case .gemini: return "OpenRouter"
        }
    }

    var keyAccount: APIKeyAccount {
        switch self {
        case .openai: return .openAI
        case .gemini: return .openRouter
        }
    }

    /// How many sentences may generate at once. The Realtime socket answers one
    /// response at a time; OpenRouter takes separate requests, so the next
    /// sentences generate while the current one plays and no sentence waits
    /// for a whole first-byte delay of its own.
    var parallelLines: Int {
        switch self {
        case .openai: return 1
        case .gemini: return 3
        }
    }

    var models: [SpeechModel] {
        switch self {
        case .openai:
            return [SpeechModel(id: "gpt-realtime-2.1-mini", label: "Realtime 2.1 mini", streams: true,
                                dollarsPerMinute: 0.024)]
        case .gemini:
            return OpenRouterSpeechCatalog.shared.models
        }
    }

    var voices: [SpeechVoice] {
        switch self {
        case .openai:
            return ["alloy", "ash", "ballad", "coral", "echo", "sage", "shimmer", "verse", "marin", "cedar"]
                .map { SpeechVoice(id: $0, character: nil) }
        case .gemini:
            return GeminiVoices
        }
    }

    func voices(forModel modelID: String?) -> [SpeechVoice] {
        switch self {
        case .openai: return voices
        case .gemini: return OpenRouterSpeechCatalog.shared.voices(for: model(modelID).id)
        }
    }

    var defaultVoice: String {
        switch self {
        case .openai: return "marin"
        case .gemini: return "Kore"
        }
    }

    func defaultVoice(forModel modelID: String?) -> String {
        switch self {
        case .openai: return defaultVoice
        case .gemini: return OpenRouterSpeechCatalog.shared.defaultVoice(for: model(modelID).id)
        }
    }

    func model(_ id: String?) -> SpeechModel {
        if let id, let known = models.first(where: { $0.id == id }) { return known }
        if self == .gemini, let id, id.contains("/") { return OpenRouterSpeechCatalog.custom(id) }
        return models[0]
    }

    func choices(including selected: SpeechModel) -> [SpeechModel] {
        let catalog = models
        return catalog.contains(where: { $0.id == selected.id }) ? catalog : [selected] + catalog
    }

    func voice(_ id: String?, forModel modelID: String? = nil) -> String {
        switch self {
        case .openai:
            return voices.contains { $0.id == id } ? id! : defaultVoice
        case .gemini:
            return OpenRouterSpeechCatalog.shared.resolveVoice(id, for: model(modelID).id)
        }
    }

    func supportsInstructions(forModel modelID: String?) -> Bool {
        switch self {
        case .openai: return true
        case .gemini: return OpenRouterSpeechCatalog.shared.supportsInstructions(for: model(modelID).id)
        }
    }
}

struct SpeechVoice: Equatable, Identifiable {
    let id: String
    let character: String?

    var displayName: String {
        let hasDelimiters = id.contains("-") || id.contains("_") || id.contains(":")
        return hasDelimiters ? id : id.capitalized
    }

    var label: String { character.map { "\(displayName) · \($0)" } ?? displayName }
}

let GeminiVoices: [SpeechVoice] = [
    ("Zephyr", "Bright"), ("Puck", "Upbeat"), ("Charon", "Informative"), ("Kore", "Firm"),
    ("Fenrir", "Excitable"), ("Leda", "Youthful"), ("Orus", "Firm"), ("Aoede", "Breezy"),
    ("Callirrhoe", "Easy-going"), ("Autonoe", "Bright"), ("Enceladus", "Breathy"), ("Iapetus", "Clear"),
    ("Umbriel", "Easy-going"), ("Algieba", "Smooth"), ("Despina", "Smooth"), ("Erinome", "Clear"),
    ("Algenib", "Gravelly"), ("Rasalgethi", "Informative"), ("Laomedeia", "Upbeat"), ("Achernar", "Soft"),
    ("Alnilam", "Firm"), ("Schedar", "Even"), ("Gacrux", "Mature"), ("Pulcherrima", "Forward"),
    ("Achird", "Friendly"), ("Zubenelgenubi", "Casual"), ("Vindemiatrix", "Gentle"), ("Sadachbia", "Lively"),
    ("Sadaltager", "Knowledgeable"), ("Sulafat", "Warm"),
].map { SpeechVoice(id: $0.0, character: $0.1) }

enum SpokenLanguages {
    static func codes(_ preferred: [String]) -> [String] {
        preferred.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    static func parse(_ text: String) -> [String] {
        codes(text.components(separatedBy: CharacterSet(charactersIn: ", ")).filter { !$0.isEmpty })
    }
}
