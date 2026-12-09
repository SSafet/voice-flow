import Foundation

enum APIKeyAccount: String, CaseIterable {
    case openAI = "openai_api_key"
    case soniox = "soniox_api_key"
    case gemini = "gemini_api_key"
    case openRouter = "agent_api_key"

    var service: String {
        switch self {
        case .openAI: return "OpenAI"
        case .soniox: return "Soniox"
        case .gemini: return "Gemini"
        case .openRouter: return "OpenRouter"
        }
    }

    var placeholder: String {
        switch self {
        case .openAI: return "sk-…"
        case .soniox: return "Soniox API key"
        case .gemini: return "Google AI Studio key"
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

    var priceLabel: String {
        guard let dollarsPerMinute else { return "price not published" }
        let cents = dollarsPerMinute * 100
        return cents < 0.1 ? String(format: "%.2f¢ a minute", cents) : String(format: "%.1f¢ a minute", cents)
    }
}

enum DictationProvider: String, CaseIterable {
    case soniox
    case openai
    case gemini
    case openRouter = "openrouter"
    case local

    static let preferred = DictationProvider.soniox

    var label: String {
        switch self {
        case .soniox: return "Soniox"
        case .openai: return "OpenAI"
        case .gemini: return "Gemini"
        case .openRouter: return "Gemini through OpenRouter"
        case .local: return "On this Mac"
        }
    }

    var keyAccount: APIKeyAccount? {
        switch self {
        case .soniox: return .soniox
        case .openai: return .openAI
        case .gemini: return .gemini
        case .openRouter: return .openRouter
        case .local: return nil
        }
    }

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
        case .gemini:
            return [
                SpeechModel(id: "gemini-3.5-transcribe-live", label: "Transcribe Live", streams: true,
                            dollarsPerMinute: 0.009),
                SpeechModel(id: "gemini-3.5-transcribe", label: "Transcribe", streams: false, dollarsPerMinute: 0.005),
            ]
        case .openRouter:
            return [SpeechModel(id: "google/gemini-3.5-transcribe", label: "Gemini 3.5 Transcribe", streams: false,
                                dollarsPerMinute: 0.006)]
        case .local:
            return [SpeechModel(id: "on-device", label: "On-device", streams: false, dollarsPerMinute: 0)]
        }
    }

    func model(_ id: String?) -> SpeechModel {
        models.first { $0.id == id } ?? models[0]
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
}

enum GeminiTranscriptionMode: String, CaseIterable {
    case verbatim
    case smart

    var label: String {
        switch self {
        case .verbatim: return "Every word"
        case .smart: return "Drop fillers and false starts"
        }
    }
}

enum SpeechProvider: String, CaseIterable {
    case openai
    case gemini

    var label: String {
        switch self {
        case .openai: return "OpenAI"
        case .gemini: return "Gemini"
        }
    }

    var keyAccount: APIKeyAccount {
        switch self {
        case .openai: return .openAI
        case .gemini: return .gemini
        }
    }

    var models: [SpeechModel] {
        switch self {
        case .openai:
            return [SpeechModel(id: "gpt-realtime-2.1-mini", label: "Realtime 2.1 mini", streams: true,
                                dollarsPerMinute: 0.024)]
        case .gemini:
            return [
                SpeechModel(id: "gemini-3.8-flash-tts", label: "3.8 Flash TTS", streams: true,
                            dollarsPerMinute: 0.0135),
                SpeechModel(id: "gemini-3.8-flash-lite-tts", label: "3.8 Flash-Lite TTS", streams: true,
                            dollarsPerMinute: 0.009),
            ]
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

    var defaultVoice: String {
        switch self {
        case .openai: return "marin"
        case .gemini: return "Kore"
        }
    }

    func model(_ id: String?) -> SpeechModel {
        models.first { $0.id == id } ?? models[0]
    }

    func voice(_ id: String?) -> String {
        voices.contains { $0.id == id } ? id! : defaultVoice
    }
}

struct SpeechVoice: Equatable, Identifiable {
    let id: String
    let character: String?

    var label: String { character.map { "\(id) · \($0)" } ?? id.capitalized }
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
