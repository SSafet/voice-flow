import Cocoa
import AVFoundation
import CoreAudio
import AudioToolbox
import CoreGraphics
import Accelerate
import Security
import ApplicationServices

func vflog(_ msg: String) {
    let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(msg)\n"
    print(line, terminator: "")
    let logURL = VoiceFlowPaths.shared.file("app.log")
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: logURL.path) {
            if let fh = try? FileHandle(forWritingTo: logURL) {
                fh.seekToEndOfFile(); fh.write(data); fh.closeFile()
            }
        } else {
            try? data.write(to: logURL)
        }
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Hotkey Spec (keyCode + optional modifier combo)
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

struct HotkeySpec {
    let keyCode: CGKeyCode
    let modifiers: CGEventFlags
    let label: String

    private static let modifierKeyCodes: Set<Int> = [54, 55, 56, 58, 59, 60, 61, 62, 63]

    var isModifierOnly: Bool { Self.modifierKeyCodes.contains(Int(keyCode)) }
    var triggerModifierFlag: CGEventFlags? { Self.modifierFlag(for: keyCode) }

    static func buildLabel(keyCode: CGKeyCode, modifiers: CGEventFlags) -> String {
        modifierLabel(for: modifiers) + keyCodeName(keyCode)
    }

    static func modifierFlag(for keyCode: CGKeyCode) -> CGEventFlags? {
        switch keyCode {
        case 54, 55:
            return .maskCommand
        case 56, 60:
            return .maskShift
        case 58, 61:
            return .maskAlternate
        case 59, 62:
            return .maskControl
        case 63:
            return .maskSecondaryFn
        default:
            return nil
        }
    }

    static func modifierLabel(for modifiers: CGEventFlags) -> String {
        var parts: [String] = []
        if modifiers.contains(.maskControl) { parts.append("⌃") }
        if modifiers.contains(.maskAlternate) { parts.append("⌥") }
        if modifiers.contains(.maskShift) { parts.append("⇧") }
        if modifiers.contains(.maskCommand) { parts.append("⌘") }
        if modifiers.contains(.maskSecondaryFn) { parts.append("Fn") }
        return parts.joined()
    }

    static func keyCodeName(_ kc: CGKeyCode) -> String {
        let names: [CGKeyCode: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
            8: "C", 9: "V", 10: "§", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
            16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
            23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "Return",
            37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",",
            44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space",
            50: "`", 51: "Delete", 53: "Escape",
            96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12",
            105: "F13", 107: "F14", 113: "F15",
            122: "F1", 120: "F2", 118: "F4",
            54: "Right ⌘", 55: "Left ⌘",
            56: "Left ⇧", 57: "Caps Lock",
            58: "Left ⌥", 59: "Left ⌃",
            60: "Right ⇧", 61: "Right ⌥",
            62: "Right ⌃", 63: "Fn",
            123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        return names[kc] ?? "Key\(kc)"
    }

    func toDict() -> [String: Any] {
        ["key_code": Int(keyCode), "modifiers": modifiers.rawValue, "label": label]
    }

    static func fromDict(_ dict: [String: Any]) -> HotkeySpec? {
        guard let kc = dict["key_code"] as? Int,
              let mods = dict["modifiers"] as? UInt64 else { return nil }
        let label = dict["label"] as? String
            ?? buildLabel(keyCode: CGKeyCode(kc), modifiers: CGEventFlags(rawValue: mods))
        return HotkeySpec(keyCode: CGKeyCode(kc), modifiers: CGEventFlags(rawValue: mods), label: label)
    }

    /// Convert old string format ("alt_r", "f6", etc.) to HotkeySpec
    static func fromLegacy(_ name: String) -> HotkeySpec {
        let legacyMap: [String: CGKeyCode] = [
            "alt_r": 61, "alt_l": 58, "ctrl_r": 62, "ctrl_l": 59,
            "fn": 63, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
            "f9": 101,
        ]
        let kc = legacyMap[name] ?? 61
        return HotkeySpec(keyCode: kc, modifiers: [], label: keyCodeName(kc))
    }
}

/// Longest-match rule for overlapping hotkeys. A modifier-only binding is a
/// prefix when the candidate contains all of its effective modifiers and adds
/// either a regular key or another modifier.
enum HotkeyPrecedence {
    static func descendant(_ candidate: HotkeySpec, supersedes ancestor: HotkeySpec) -> Bool {
        guard ancestor.isModifierOnly else { return false }
        let ancestorModifiers = ancestor.modifiers.union(ancestor.triggerModifierFlag ?? [])
        let candidateModifiers = candidate.modifiers.union(candidate.triggerModifierFlag ?? [])
        guard contains(candidateModifiers, ancestorModifiers) else { return false }
        if !candidate.isModifierOnly { return true }
        return candidateModifiers != ancestorModifiers
    }

    private static func contains(_ flags: CGEventFlags, _ required: CGEventFlags) -> Bool {
        (flags.rawValue & required.rawValue) == required.rawValue
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Settings (JSON at ~/.config/voice-flow/settings.json)
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

class UserSettings {
    static var onPortableSave: (() -> Void)?

    static let shared = UserSettings()
    var dictationProvider: DictationProvider = .preferred
    var dictationModels: [String: String] = [:]
    var dictationLanguages: [String] = []
    var sonioxRegion: SonioxRegion = .us
    var dictationDropFillers = true
    /// 0 deletes the audio as soon as the words are delivered.
    var keepAudioDays = 30
    var speechProvider: SpeechProvider = .openai
    var geminiSpeechModel: String = OpenRouterSpeechCatalog.defaultModel
    var geminiSpeechVoice: String = SpeechProvider.gemini.defaultVoice
    var openRouterSpeechVoices: [String: String] = [:]
    var hotkey = HotkeySpec(keyCode: 63, modifiers: [], label: "Fn")
    var handsFreeHotkey = HotkeySpec(keyCode: 97, modifiers: [], label: "F6")
    var ttsHotkey = HotkeySpec(keyCode: 100, modifiers: [], label: "F8")
    var soundsEnabled: Bool = true
    var doubleTapMs: Int = 400
    var llmCleanupEnabled: Bool = true
    var ttsVoice: String = "alloy"
    var ttsSpeed: Double = 1.0
    var ttsInstructions: String = DefaultTTSInstructions
    var customVocabulary: [String] = []
    // CoreAudio device UID of the preferred dictation microphone
    // ("" = follow the system default input).
    var micDeviceUID: String = ""
    var micDeviceName: String = ""

    // Assistant (agent sessions)
    var captureIntervalSeconds: Int = 2
    var continuousCaptureHotkey = HotkeySpec(keyCode: 61, modifiers: [], label: "Right ⌥")
    var snapshotHotkey = HotkeySpec(keyCode: 101, modifiers: [], label: "F9")
    var annotateHotkey = HotkeySpec(keyCode: 96, modifiers: [], label: "F5")
    var agentModel: String = DefaultAgentModel
    // How hard the assistant's model should think by default. "" = let the
    // provider decide; automations pin their own alongside their model.
    var agentReasoningEffort: String = AgentReasoningEffort.unset
    var agentBaseURL: String = DefaultAgentBaseURL
    var agentDailyBudgetUSD: Double = 5.0
    // App-side OpenCode updates (the runtime never updates itself). Off means
    // Voice Flow stays on the version its installer vendored.
    var openCodeAutoUpdate: Bool = true
    // Default runtime for new Assistant conversations. Existing conversations
    // persist their own preferred runtime in assistant-sessions.json.
    var agentBackend: String = AgentBackendCodex
    // Model for the Claude Code runtime ("" = the CLI's own default). The
    // effort knob is the shared agent_reasoning_effort.
    var claudeCodeModel: String = ""
    // Model for the Codex runtime ("" = whatever the user's codex config says).
    var codexModel: String = ""
    var voiceRepliesEnabled: Bool = false
    var assistantWakeEnabled: Bool = true
    var assistantWakeWord: String = DefaultAssistantWakeWord
    // VF-43: chip-model rewrite of heavy agent text before manual read-aloud.
    // Off (or unavailable) still sanitizes deterministically.
    var speechCleanupLLMEnabled: Bool = true
    // Ambient workflow watcher: deduped screenshot + activity line into
    // ~/.config/voice-flow/watcher for the daily Claude review.
    var workflowWatcherEnabled: Bool = false
    // Next queue: the small on-screen "what's next" list (swift/Queue.swift).
    var queueEnabled: Bool = true
    // Assistant computer control (voiceflow_computer beyond screenshots).
    var assistantComputerUse: Bool = false
    // Live capability dial (VF-59). Defined here rather than next to
    // AgentPermissionPolicy so that contract stays compilable standalone.
    var agentCapabilityDial: AgentCapabilityDial {
        AgentCapabilityDial(runCommands: agentRunCommands,
                            reachNetwork: agentReachNetwork,
                            controlScreen: assistantComputerUse)
    }
    // Capability dial (VF-59). Each switch is backed by a sandbox rule, so
    // turning one off is enforced by the kernel rather than asked of the model.
    var agentRunCommands: Bool = true
    var agentReachNetwork: Bool = true
    // Roots the agent may WRITE to. Reads are open everywhere except secret
    // shapes; only writes and deletions are confined, which is the whole point.
    var agentWorkspaceRoots: [String] = DefaultAgentWorkspaceRoots
    // Egress hosts. Empty allowlist = log everything, block nothing.
    var agentEgressAllowedHosts: [String] = []
    var agentEgressBlockedHosts: [String] = []
    var watcherIntervalSeconds: Int = 5
    var watcherIdlePauseSeconds: Int = 90
    var watcherKeepDays: Int = 30
    // AVCaptureDevice uniqueID of the optional body camera ("" = off).
    var watcherCameraId: String = ""
    // Coalesced input actions (actions.jsonl) — what was DONE, alongside the
    // tick stream's what was ON SCREEN. Rides on the Accessibility grant the
    // hotkeys already use; passive, never consumes an event.
    var watcherActionsEnabled: Bool = true
    // Changed 64px blocks (of ~150) that make a frame worth keeping. Lower
    // keeps more frames — the point of the archive is having the picture, so
    // this is deliberately more sensitive than the old whole-screen mean.
    var watcherDiffBlocks: Int = 2
    // Longest gap without a frame while one of watcherDenseApps is frontmost,
    // however still the pixels look. 0 disables the floor.
    var watcherDenseSeconds: Int = 15
    // Apps whose window title says nothing ("Claude", "ChatGPT") and whose
    // pixels change too subtly to trip a diff — where the log goes blind.
    var watcherDenseApps: [String] = [
        "com.anthropic.claudefordesktop", "com.openai.chat", "notion.id",
    ]

    private let url = VoiceFlowPaths.shared.file("settings.json")

    private func loadHotkey(_ dict: [String: Any], key: String, fallback: HotkeySpec) -> HotkeySpec {
        if let d = dict[key] as? [String: Any], let spec = HotkeySpec.fromDict(d) { return spec }
        if let s = dict[key] as? String { return HotkeySpec.fromLegacy(s) }
        return fallback
    }

    private static func trimmed(_ value: String, fallback: String) -> String {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? fallback : normalized
    }

    func load() {
        guard let data = try? Data(contentsOf: url),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let hadTTSInstructions = dict.keys.contains("tts_instructions")
        if let raw = dict["dictation_provider"] as? String,
           let provider = DictationProvider(rawValue: raw) {
            dictationProvider = provider
        }
        if let v = dict["dictation_models"] as? [String: String] { dictationModels = v }
        if let v = dict["dictation_languages"] as? [String] { dictationLanguages = SpokenLanguages.codes(v) }
        if let v = (dict["soniox_region"] as? String).flatMap(SonioxRegion.init) { sonioxRegion = v }
        if let v = dict["dictation_drop_fillers"] as? Bool { dictationDropFillers = v }
        if let v = dict["keep_audio_days"] as? Int { keepAudioDays = max(0, v) }
        if let v = (dict["speech_provider"] as? String).flatMap(SpeechProvider.init) { speechProvider = v }
        if let v = dict["gemini_speech_model"] as? String { geminiSpeechModel = SpeechProvider.gemini.model(v).id }
        if let v = dict["openrouter_speech_voices"] as? [String: String] { openRouterSpeechVoices = v }
        if let v = dict["gemini_speech_voice"] as? String {
            geminiSpeechVoice = SpeechProvider.gemini.voice(v, forModel: geminiSpeechModel)
        }
        hotkey = loadHotkey(dict, key: "hotkey", fallback: hotkey)
        handsFreeHotkey = loadHotkey(dict, key: "hands_free_hotkey", fallback: handsFreeHotkey)
        ttsHotkey = loadHotkey(dict, key: "tts_hotkey", fallback: ttsHotkey)
        // "capture_*" are the pre-redesign key names — accept both.
        continuousCaptureHotkey = loadHotkey(
            dict, key: "continuous_capture_hotkey",
            fallback: loadHotkey(dict, key: "session_hotkey",
                                 fallback: loadHotkey(dict, key: "capture_hotkey",
                                                      fallback: continuousCaptureHotkey)))
        snapshotHotkey = loadHotkey(
            dict, key: "snapshot_hotkey",
            fallback: loadHotkey(dict, key: "snap_talk_hotkey", fallback: snapshotHotkey))
        annotateHotkey = loadHotkey(dict, key: "annotate_hotkey", fallback: annotateHotkey)
        if let v = dict["sounds_enabled"] as? Bool { soundsEnabled = v }
        if let v = dict["double_tap_ms"] as? Int { doubleTapMs = v }
        if let v = dict["llm_cleanup_enabled"] as? Bool { llmCleanupEnabled = v }
        if let v = dict["tts_voice"] as? String { ttsVoice = v }
        if let v = dict["tts_speed"] as? Double { ttsSpeed = v }
        if let v = dict["tts_speed"] as? Int { ttsSpeed = Double(v) }
        if let v = dict["tts_instructions"] as? String { ttsInstructions = v }
        if !hadTTSInstructions || ttsInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ttsInstructions = DefaultTTSInstructions
        }
        if let v = dict["capture_interval"] as? Int { captureIntervalSeconds = max(1, v) }
        if let v = dict["opencode_auto_update"] as? Bool { openCodeAutoUpdate = v }
        if let v = dict["agent_reasoning_effort"] as? String {
            agentReasoningEffort = AgentReasoningEffort.normalized(v) ?? AgentReasoningEffort.unset
        }
        if let v = dict["agent_model"] as? String {
            agentModel = Self.trimmed(v, fallback: DefaultAgentModel)
        }
        if let v = dict["agent_base_url"] as? String {
            agentBaseURL = Self.trimmed(v, fallback: DefaultAgentBaseURL)
        }
        if let v = dict["agent_daily_budget_usd"] as? Double {
            agentDailyBudgetUSD = min(max(v, 0.25), 500)
        } else if let v = dict["agent_daily_budget_usd"] as? Int {
            agentDailyBudgetUSD = min(max(Double(v), 0.25), 500)
        }
        if let v = dict["agent_backend"] as? String {
            // The old direct API choice expands to OpenCode. The direct loop
            // remains only as a hidden Codex failure fallback for one release.
            agentBackend = (v == AgentBackendOpenCode || v == AgentBackendAPI)
                ? AgentBackendOpenCode : (v == AgentBackendClaude ? AgentBackendClaude : AgentBackendCodex)
        }
        if let v = dict["claude_code_model"] as? String {
            claudeCodeModel = v.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let v = dict["codex_model"] as? String {
            codexModel = v.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let v = dict["voice_replies_enabled"] as? Bool { voiceRepliesEnabled = v }
        if let v = dict["assistant_wake_enabled"] as? Bool { assistantWakeEnabled = v }
        if let v = dict["assistant_wake_word"] as? String {
            assistantWakeWord = Self.trimmed(v, fallback: DefaultAssistantWakeWord)
        }
        if let v = dict["speech_cleanup_llm"] as? Bool { speechCleanupLLMEnabled = v }
        if let v = dict["workflow_watcher_enabled"] as? Bool { workflowWatcherEnabled = v }
        if let v = dict["queue_enabled"] as? Bool { queueEnabled = v }
        if let v = dict["assistant_computer_use"] as? Bool { assistantComputerUse = v }
        if let v = dict["agent_run_commands"] as? Bool { agentRunCommands = v }
        if let v = dict["agent_reach_network"] as? Bool { agentReachNetwork = v }
        if let v = dict["agent_workspace_roots"] as? [String] { agentWorkspaceRoots = v }
        if let v = dict["agent_egress_allowed_hosts"] as? [String] { agentEgressAllowedHosts = v }
        if let v = dict["agent_egress_blocked_hosts"] as? [String] { agentEgressBlockedHosts = v }
        if let v = dict["watcher_interval_seconds"] as? Int { watcherIntervalSeconds = max(2, v) }
        if let v = dict["watcher_idle_pause_seconds"] as? Int { watcherIdlePauseSeconds = max(30, v) }
        if let v = dict["watcher_keep_days"] as? Int { watcherKeepDays = max(3, v) }
        if let v = dict["watcher_camera_id"] as? String { watcherCameraId = v }
        if let v = dict["watcher_actions_enabled"] as? Bool { watcherActionsEnabled = v }
        if let v = dict["watcher_diff_blocks"] as? Int { watcherDiffBlocks = max(1, v) }
        if let v = dict["watcher_dense_seconds"] as? Int { watcherDenseSeconds = max(0, v) }
        if let v = dict["watcher_dense_apps"] as? [String] {
            watcherDenseApps = v.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        if let v = dict["mic_device_uid"] as? String { micDeviceUID = v }
        if let v = dict["mic_device_name"] as? String { micDeviceName = v }
        if let v = dict["custom_vocabulary"] as? [String] {
            customVocabulary = v.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
    }

    func dictationModel(for provider: DictationProvider) -> SpeechModel {
        provider.model(dictationModels[provider.rawValue])
    }

    func save() {
        Self.onPortableSave?()
        let dict: [String: Any] = [
            "dictation_provider": dictationProvider.rawValue,
            "dictation_models": dictationModels,
            "dictation_languages": dictationLanguages,
            "soniox_region": sonioxRegion.rawValue,
            "dictation_drop_fillers": dictationDropFillers,
            "keep_audio_days": keepAudioDays,
            "speech_provider": speechProvider.rawValue,
            "gemini_speech_model": geminiSpeechModel,
            "gemini_speech_voice": geminiSpeechVoice,
            "openrouter_speech_voices": openRouterSpeechVoices,
            "hotkey": hotkey.toDict(),
            "hands_free_hotkey": handsFreeHotkey.toDict(),
            "tts_hotkey": ttsHotkey.toDict(),
            "sounds_enabled": soundsEnabled,
            "double_tap_ms": doubleTapMs,
            "llm_cleanup_enabled": llmCleanupEnabled,
            "tts_voice": ttsVoice,
            "tts_speed": ttsSpeed,
            "tts_instructions": ttsInstructions,
            "capture_interval": captureIntervalSeconds,
            "continuous_capture_hotkey": continuousCaptureHotkey.toDict(),
            "snapshot_hotkey": snapshotHotkey.toDict(),
            "annotate_hotkey": annotateHotkey.toDict(),
            "agent_model": agentModel,
            "agent_reasoning_effort": agentReasoningEffort,
            "opencode_auto_update": openCodeAutoUpdate,
            "agent_base_url": agentBaseURL,
            "agent_daily_budget_usd": agentDailyBudgetUSD,
            "agent_backend": agentBackend,
            "claude_code_model": claudeCodeModel,
            "codex_model": codexModel,
            "voice_replies_enabled": voiceRepliesEnabled,
            "assistant_wake_enabled": assistantWakeEnabled,
            "assistant_wake_word": Self.trimmed(assistantWakeWord, fallback: DefaultAssistantWakeWord),
            "speech_cleanup_llm": speechCleanupLLMEnabled,
            "workflow_watcher_enabled": workflowWatcherEnabled,
            "queue_enabled": queueEnabled,
            "assistant_computer_use": assistantComputerUse,
            "agent_run_commands": agentRunCommands,
            "agent_reach_network": agentReachNetwork,
            "agent_workspace_roots": agentWorkspaceRoots,
            "agent_egress_allowed_hosts": agentEgressAllowedHosts,
            "agent_egress_blocked_hosts": agentEgressBlockedHosts,
            "watcher_interval_seconds": watcherIntervalSeconds,
            "watcher_idle_pause_seconds": watcherIdlePauseSeconds,
            "watcher_keep_days": watcherKeepDays,
            "watcher_camera_id": watcherCameraId,
            "watcher_actions_enabled": watcherActionsEnabled,
            "watcher_diff_blocks": watcherDiffBlocks,
            "watcher_dense_seconds": watcherDenseSeconds,
            "watcher_dense_apps": watcherDenseApps,
            "mic_device_uid": micDeviceUID,
            "mic_device_name": micDeviceName,
            "custom_vocabulary": customVocabulary,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: .prettyPrinted) {
            try? data.write(to: url)
        }
    }
}

class KeychainStore {
    static let shared = KeychainStore()

    private let service = "com.voiceflow.app"
    private let openAIAPIKeyAccount = APIKeyAccount.openAI.rawValue
    private let agentAPIKeyAccount = APIKeyAccount.openRouter.rawValue
#if VOICE_FLOW_QA
    private let qaLock = NSLock()
    private lazy var qaValues: [String: String] = {
        var values: [String: String] = [:]
        let environment = ProcessInfo.processInfo.environment
        for account in APIKeyAccount.allCases {
            if let value = environment[account.qaEnvironmentName], !value.isEmpty { values[account.rawValue] = value }
        }
        return values
    }()
#endif

    var hasOpenAIAPIKey: Bool {
        loadOpenAIAPIKey() != nil
    }

    var hasAgentAPIKey: Bool {
        loadAgentAPIKey() != nil
    }

    func has(_ account: APIKeyAccount) -> Bool { load(account) != nil }

    func load(_ account: APIKeyAccount) -> String? { load(account: account.rawValue) }

    @discardableResult
    func save(_ key: String, for account: APIKeyAccount) -> Bool { save(key, account: account.rawValue) }

    @discardableResult
    func remove(_ account: APIKeyAccount) -> Bool { remove(account: account.rawValue) }

    func loadOpenAIAPIKey() -> String? {
        load(account: openAIAPIKeyAccount)
    }

    @discardableResult
    func saveOpenAIAPIKey(_ key: String) -> Bool {
        save(key, account: openAIAPIKeyAccount)
    }

    @discardableResult
    func removeOpenAIAPIKey() -> Bool {
        remove(account: openAIAPIKeyAccount)
    }

    func loadAgentAPIKey() -> String? {
        load(account: agentAPIKeyAccount)
    }

    @discardableResult
    func saveAgentAPIKey(_ key: String) -> Bool {
        save(key, account: agentAPIKeyAccount)
    }

    @discardableResult
    func removeAgentAPIKey() -> Bool {
        remove(account: agentAPIKeyAccount)
    }

    private func load(account: String) -> String? {
#if VOICE_FLOW_QA
        return qaLock.withLock { qaValues[account] }
#else
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status != errSecItemNotFound else { return nil }
        guard status == errSecSuccess,
              let data = item as? Data,
              let key = String(data: data, encoding: .utf8),
              !key.isEmpty else {
            if status != errSecSuccess {
                vflog("keychain read failed: \(status)")
            }
            return nil
        }
        return key
#endif
    }

    @discardableResult
    private func save(_ key: String, account: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
#if VOICE_FLOW_QA
        qaLock.withLock { qaValues[account] = trimmed }
        return true
#else

        let deleteStatus = SecItemDelete(baseQuery(account: account) as CFDictionary)
        if deleteStatus != errSecSuccess && deleteStatus != errSecItemNotFound {
            vflog("keychain delete-before-save failed: \(deleteStatus)")
            return false
        }

        var query = baseQuery(account: account)
        query[kSecValueData as String] = Data(trimmed.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            vflog("keychain save failed: \(status)")
            return false
        }
        return true
#endif
    }

    @discardableResult
    private func remove(account: String) -> Bool {
#if VOICE_FLOW_QA
        qaLock.withLock { qaValues.removeValue(forKey: account) }
        return true
#else
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            vflog("keychain delete failed: \(status)")
            return false
        }
        return true
#endif
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Hotkey Manager (CGEventTap)
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

private final class WeakHotkeyManagerRef {
    weak var value: HotkeyManager?

    init(_ value: HotkeyManager) {
        self.value = value
    }
}

class HotkeyManager {
    var onArm: (() -> Void)?
    var onDisarm: (() -> Void)?
    var joinsHeldPrefix = false
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    /// Roll back a modifier-only prefix when a longer configured chord wins.
    var onCancel: (() -> Void)?
    var onHandsFree: ((Bool) -> Void)?
    var allowsHandsFreeDoublePress = false
    /// The hold is the whole gesture (the Dictate keys): any other key or an
    /// added modifier while it is down makes it a shortcut, so the hold is
    /// cancelled through `onCancel` however long it has run. Draw keys past
    /// the chord window still join it. Off while draw mode has the keyboard,
    /// because keys are drawing tools there.
    var cancelsOnOtherKeys = false

    private var keyCode: CGKeyCode
    private var requiredModifiers: CGEventFlags = []
    private var pressed = false
    private var handsFree = false

    /// The recording this toggle started was ended by something else (the
    /// dictation key committing a brain dump, an error) — resync so the
    /// NEXT double-tap starts fresh instead of silently toggling "off".
    func resetHandsFreeState() {
        handsFree = false
        resetDoubleTapWindow()
    }
    private var pressTime: TimeInterval = 0
    private var pendingRelease = false
    private var pendingTimer: Timer?
    private var pendingActivation = false
    private var pendingActivationTimer: Timer?
    private var runLoopSource: CFRunLoopSource?
    private var pressedModifierKeyCodes: Set<CGKeyCode> = []
    private var doubleTapWaitingForSecond = false
    private var doubleTapTimer: Timer?
    private var doubleTapPressedAt: TimeInterval?
    private var doubleTapSessionActive = false
    private var doubleTapContaminated = false
    /// A hold cancelled by another key stays spent until its keys are let go,
    /// so lifting ⌘ from ⌃⇧⌘4 does not start a new dictation.
    private var spentHold = false
    private var eventTap: CFMachPort?

    /// While the settings key recorder is capturing a new shortcut, hotkeys
    /// neither fire nor swallow events — the recorder must see every key.
    static var isCapturingHotkey = false

    private static let interestingModifiers: CGEventFlags = [
        .maskCommand, .maskShift, .maskAlternate, .maskControl, .maskSecondaryFn
    ]
    private static let chordResolutionDelay: TimeInterval = 0.12
    private static var registry: [WeakHotkeyManagerRef] = []
    private static let ownPID = Int64(ProcessInfo.processInfo.processIdentifier)
#if VOICE_FLOW_QA
    /// Desktop E2E runs beside the user's real session. In this mode only the
    /// explicitly tagged fixture events may reach Voice Flow's hotkey state;
    /// physical Shift/Control/Fn input must remain completely inert.
    private static let qaSyntheticInputOnly =
        ProcessInfo.processInfo.environment["VOICE_FLOW_QA_SYNTHETIC_INPUT_ONLY"] == "1"
    static var qaSyntheticInputIsolationEnabled: Bool { qaSyntheticInputOnly }
#endif

    // All taps live on one dedicated thread. Active taps make every keystroke
    // wait for the callback — if that ran on the main run loop, any busy or
    // sleeping moment on the main thread (paste()'s usleeps most of all)
    // would stall typing system-wide and deliver our own synthesized Cmd+V
    // only after paste() had already restored the old clipboard.
    private static let tapRunLoop: CFRunLoop = {
        let ready = DispatchSemaphore(value: 0)
        var runLoop: CFRunLoop!
        let thread = Thread {
            runLoop = CFRunLoopGetCurrent()
            // Park a far-future timer so the loop always has a source to run.
            let keepAlive = Timer(timeInterval: .greatestFiniteMagnitude, repeats: true) { _ in }
            RunLoop.current.add(keepAlive, forMode: .default)
            ready.signal()
            while true {
                CFRunLoopRun()
            }
        }
        thread.name = "vf-hotkey-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return runLoop
    }()

    init(spec: HotkeySpec) {
        self.keyCode = spec.keyCode
        self.requiredModifiers = spec.modifiers
        Self.registry = Self.registry.filter { $0.value != nil }
        Self.registry.append(WeakHotkeyManagerRef(self))
    }

    func updateSpec(_ spec: HotkeySpec) {
        // All hotkey state (and its timers) lives on the tap thread.
        CFRunLoopPerformBlock(Self.tapRunLoop, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            guard let self else { return }
            self.keyCode = spec.keyCode
            self.requiredModifiers = spec.modifiers
            self.pressed = false
            self.handsFree = false
            self.pendingRelease = false
            self.pendingTimer?.invalidate()
            self.pendingTimer = nil
            self.cancelPendingActivation()
            self.pressedModifierKeyCodes.removeAll()
            self.spentHold = false
            self.resetDoubleTapState()
        }
        CFRunLoopWakeUp(Self.tapRunLoop)
    }

    func start() {
#if VOICE_FLOW_QA
        if Self.qaSyntheticInputOnly { return }
#endif
        let eventMask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)

        // An active (.defaultTap) tap so matched hotkey presses — including
        // their autorepeats while held — are swallowed instead of hammering
        // the frontmost app (which beeps on every unhandled repeat).
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                let mgr = Unmanaged<HotkeyManager>.fromOpaque(refcon!).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    mgr.reenableTap()
                    return Unmanaged.passUnretained(event)
                }
                // Never touch events we synthesized ourselves — the paste
                // Cmd+V and read-aloud Cmd+C must sail through untouched.
                if event.getIntegerValueField(.eventSourceUnixProcessID) == HotkeyManager.ownPID {
                    return Unmanaged.passUnretained(event)
                }
                if mgr.handleEvent(event) {
                    return nil  // consumed by the hotkey
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            vflog("CGEventTap failed — accessibility not granted?")
            return
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(Self.tapRunLoop, runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        vflog("hotkey listener started (keyCode=\(keyCode), mods=\(requiredModifiers.rawValue))")
    }

#if VOICE_FLOW_QA
    /// Post a tagged HID event through the actual global event taps. The tag
    /// is accepted only by QA builds; production keeps ignoring every event
    /// synthesized by Voice Flow itself.
    static func qaPost(keyCode: CGKeyCode, action: String, flags: CGEventFlags? = nil) -> Bool {
        guard ["press", "release", "tap", "double_tap"].contains(action) else {
            return false
        }
        let source = CGEventSource(stateID: .hidSystemState)
        func post(_ down: Bool) {
            guard let event = CGEvent(
                keyboardEventSource: source, virtualKey: keyCode, keyDown: down)
            else { return }
            let modifier = HotkeySpec.modifierFlag(for: keyCode)
            if let modifier {
                event.type = .flagsChanged
                event.flags = down ? modifier : []
            }
            if let flags { event.flags = flags }
            if modifier != nil || flags != nil {
                CFRunLoopPerformBlock(tapRunLoop, CFRunLoopMode.defaultMode.rawValue) {
                    activeManagers.forEach { _ = $0.handleEvent(event) }
                }
                CFRunLoopWakeUp(tapRunLoop)
            } else {
                Desktop.post(event, to: getpid())
            }
        }
        func tap() {
            post(true)
            usleep(30_000)
            post(false)
        }
        switch action {
        case "press": post(true)
        case "release": post(false)
        case "tap": tap()
        case "double_tap":
            tap()
            usleep(80_000)
            tap()
        default: return false
        }
        return true
    }
#endif

    private func reenableTap() {
        guard let eventTap else { return }
        CGEvent.tapEnable(tap: eventTap, enable: true)
        vflog("hotkey tap re-enabled after system disable")
    }

    /// Returns true when the event belongs to this hotkey and must not
    /// reach other apps. Modifier-only triggers ride on flagsChanged, which
    /// is never consumed.
    func handleEvent(_ event: CGEvent) -> Bool {
        if Self.isCapturingHotkey { return false }
        if allowsHandsFreeDoublePress {
            return handleDoublePressEvent(event)
        }

        let kc = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let type = event.type

        if type == .flagsChanged {
            updateModifierState(for: kc, flags: event.flags)

            guard let triggerModifier = HotkeySpec.modifierFlag(for: keyCode) else { return false }
            let expected = normalizeModifiers(requiredModifiers).union(triggerModifier)
            let held = normalizeModifiers(event.flags)
            let primaryDown = pressedModifierKeyCodes.contains(keyCode)
            if spentHold {
                if !primaryDown || !containsAllModifiers(held, expected) { spentHold = false }
                return false
            }
            if primaryDown && held == expected {
                armOrHandleModifierPress()
            } else if primaryDown && hasExactModifierDescendant(for: held) {
                // Keep the prefix alive until the descendant manager handles
                // this same event and cancels it with discard semantics.
            } else if cancelsOnOtherKeys && primaryDown && containsAllModifiers(held, expected) {
                // An added modifier (⌃⇧ then ⌘ for ⌃⇧⌘4): a shortcut, not a talk.
                cancelForDescendantChord()
            } else {
                cancelPendingActivation()
                handleRelease()
            }
            return false
        } else if type == .keyDown || type == .keyUp {
            guard HotkeySpec.modifierFlag(for: keyCode) == nil else {
                if type == .keyDown { yieldToShortcut(kc, flags: event.flags) }
                return false
            }
            guard kc == keyCode else { return false }
            let held = normalizeModifiers(event.flags)
            let required = normalizeModifiers(requiredModifiers)
            if type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                return held == required  // swallow held-key repeats
            }
            if type == .keyUp {
                // A release counts even when the modifiers were let go
                // before the key (fn up a beat before the 1) — otherwise
                // the hold never ends and the hotkey wedges "pressed".
                guard pressed || held == required else { return false }
                cancelPendingActivation()
                handleRelease()
                return true
            }
            guard held == required else { return false }
            supersedeModifierPrefixes()
            cancelPendingActivation()
            handlePress()
            return true
        }
        return false
    }

    private func handlePress() {
        if !allowsHandsFreeDoublePress {
            guard !pressed else { return }
            pressed = true
            DispatchQueue.main.async { self.onPress?() }
            return
        }

        if handsFree {
            handsFree = false
            DispatchQueue.main.async { self.onHandsFree?(false) }
            DispatchQueue.main.async { self.onRelease?() }
            return
        }
        if pendingRelease {
            pendingRelease = false
            pendingTimer?.invalidate()
            pendingTimer = nil
            handsFree = true
            DispatchQueue.main.async { self.onHandsFree?(true) }
            return
        }
        if !pressed {
            pressed = true
            pressTime = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async { self.onPress?() }
        }
    }

    private func handleRelease() {
        if pendingActivation {
            cancelPendingActivation()
            if allowsHandsFreeDoublePress {
                if handsFree {
                    handsFree = false
                    DispatchQueue.main.async { self.onHandsFree?(false) }
                } else if pendingRelease {
                    pendingRelease = false
                    pendingTimer?.invalidate()
                    pendingTimer = nil
                    handsFree = true
                    DispatchQueue.main.async { self.onHandsFree?(true) }
                } else {
                    armDoublePressFromAmbiguousTap()
                }
            }
            return
        }
        guard pressed else { return }
        if !allowsHandsFreeDoublePress {
            pressed = false
            DispatchQueue.main.async { self.onRelease?() }
            return
        }

        if handsFree { pressed = false; return }

        let holdMs = (ProcessInfo.processInfo.systemUptime - pressTime) * 1000
        pressed = false
        let threshold = Double(UserSettings.shared.doubleTapMs)

        if holdMs < threshold * 0.6 {
            pendingRelease = true
            pendingTimer = Timer.scheduledTimer(withTimeInterval: threshold / 1000.0, repeats: false) { [weak self] _ in
                guard let self, self.pendingRelease else { return }
                self.pendingRelease = false
                DispatchQueue.main.async { self.onRelease?() }
            }
        } else {
            DispatchQueue.main.async { self.onRelease?() }
        }
    }

    private func updateModifierState(for keyCode: CGKeyCode, flags: CGEventFlags) {
        guard HotkeySpec.modifierFlag(for: keyCode) != nil else { return }
        if isModifierKeyDown(keyCode, flags: flags) {
            pressedModifierKeyCodes.insert(keyCode)
        } else {
            pressedModifierKeyCodes.remove(keyCode)
        }
    }

    private func normalizeModifiers(_ flags: CGEventFlags) -> CGEventFlags {
        flags.intersection(Self.interestingModifiers)
    }

    private func armOrHandleModifierPress() {
        supersedeModifierPrefixes()
        if !pressed, !pendingActivation { pressTime = ProcessInfo.processInfo.systemUptime }
        guard shouldDelayModifierActivation() else {
            cancelPendingActivation()
            handlePress()
            return
        }
        guard !pressed, !pendingActivation else { return }
        pendingActivation = true
        DispatchQueue.main.async { self.onArm?() }
        pendingActivationTimer = Timer.scheduledTimer(withTimeInterval: Self.chordResolutionDelay, repeats: false) { [weak self] _ in
            guard let self, self.pendingActivation else { return }
            self.pendingActivation = false
            self.pendingActivationTimer = nil
            self.handlePress()
        }
    }

    private func cancelPendingActivation() {
        if pendingActivation { DispatchQueue.main.async { self.onDisarm?() } }
        pendingActivation = false
        pendingActivationTimer?.invalidate()
        pendingActivationTimer = nil
    }

    private func armDoublePressFromAmbiguousTap() {
        DispatchQueue.main.async { self.onPress?() }
        let threshold = Double(UserSettings.shared.doubleTapMs)
        pendingRelease = true
        pendingTimer?.invalidate()
        pendingTimer = Timer.scheduledTimer(withTimeInterval: threshold / 1000.0, repeats: false) { [weak self] _ in
            guard let self, self.pendingRelease else { return }
            self.pendingRelease = false
            DispatchQueue.main.async { self.onRelease?() }
        }
    }

    private func shouldDelayModifierActivation() -> Bool {
        let ancestor = precedenceSpec
        return Self.activeManagers.contains { other in
            other !== self
                && !other.allowsHandsFreeDoublePress
                && HotkeyPrecedence.descendant(other.precedenceSpec, supersedes: ancestor)
        }
    }

    private func hasExactModifierDescendant(for held: CGEventFlags) -> Bool {
        let ancestor = precedenceSpec
        return Self.activeManagers.contains { other in
            guard other !== self, !other.allowsHandsFreeDoublePress,
                  other.precedenceSpec.isModifierOnly,
                  HotkeyPrecedence.descendant(other.precedenceSpec, supersedes: ancestor)
            else { return false }
            let effective = other.normalizeModifiers(other.requiredModifiers)
                .union(HotkeySpec.modifierFlag(for: other.keyCode) ?? [])
            return effective == held
        }
    }

    private func containsAllModifiers(_ flags: CGEventFlags, _ required: CGEventFlags) -> Bool {
        (flags.rawValue & required.rawValue) == required.rawValue
    }

    private var precedenceSpec: HotkeySpec {
        HotkeySpec(
            keyCode: keyCode,
            modifiers: normalizeModifiers(requiredModifiers),
            label: HotkeySpec.buildLabel(keyCode: keyCode, modifiers: requiredModifiers))
    }

    /// Runs on the shared hotkey thread before this manager enqueues onPress.
    /// That guarantees main-queue order: cancel prefix, then start descendant.
    private func supersedeModifierPrefixes() {
        guard !joinsHeldPrefix else { return }
        let candidate = precedenceSpec
        for other in Self.activeManagers where other !== self {
            guard HotkeyPrecedence.descendant(candidate, supersedes: other.precedenceSpec) else { continue }
            other.cancelForDescendantChord()
        }
    }

    private func yieldToShortcut(_ pressedKey: CGKeyCode, flags: CGEventFlags) {
        guard pendingActivation || pressed, !isTriggerAliasKeyCode(pressedKey) else { return }
        let heldFor = ProcessInfo.processInfo.systemUptime - pressTime
        let withinChordWindow = pendingActivation || heldFor < CaptureHoldPolicy.longestChord
        // Past the chord window the draw keys join the hold; with
        // cancelsOnOtherKeys every other key still makes it a shortcut.
        guard withinChordWindow || (cancelsOnOtherKeys && !isJoiningKey(pressedKey, flags: flags))
        else { return }
        cancelForDescendantChord()
    }

    private func isJoiningKey(_ pressedKey: CGKeyCode, flags: CGEventFlags) -> Bool {
        let held = normalizeModifiers(flags)
        return Self.activeManagers.contains { other in
            other.joinsHeldPrefix && other.keyCode == pressedKey
                && other.normalizeModifiers(other.requiredModifiers) == held
        }
    }

    private func cancelForDescendantChord() {
        guard !allowsHandsFreeDoublePress else {
            resetDoubleTapState()
            return
        }
        let wasActive = pressed
        if cancelsOnOtherKeys && (wasActive || pendingActivation) { spentHold = true }
        cancelPendingActivation()
        pressed = false
        pendingRelease = false
        pendingTimer?.invalidate()
        pendingTimer = nil
        guard wasActive else { return }
        vflog("hotkey: modifier prefix superseded by longer chord")
        DispatchQueue.main.async { self.onCancel?() }
    }

    private static var activeManagers: [HotkeyManager] {
        registry = registry.filter { $0.value != nil }
        return registry.compactMap(\.value)
    }

    private func isModifierKeyDown(_ keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        switch keyCode {
        case 54, 55:
            return flags.contains(.maskCommand)
        case 56, 60:
            return flags.contains(.maskShift)
        case 58, 61:
            return flags.contains(.maskAlternate)
        case 59, 62:
            return flags.contains(.maskControl)
        case 63:
            return flags.contains(.maskSecondaryFn)
        default:
            return false
        }
    }

    private func handleDoublePressEvent(_ event: CGEvent) -> Bool {
        if HotkeySpec.modifierFlag(for: keyCode) != nil {
            handleModifierDoublePressEvent(event)
            return false
        }
        return handleKeyDoublePressEvent(event)
    }

    private func handleModifierDoublePressEvent(_ event: CGEvent) {
        // A regular key pressed while the trigger modifier is down means the
        // modifier is being used as a CHORD (Fn+1 talk, FnLeft⌘ TTS, …) —
        // that press must never count toward a double-tap of the bare
        // modifier, and typing between taps cancels a pending window.
        // Without this, two Fn-chords within the window silently started a
        // hands-free/brain-dump recording (Safet QA, ticket #15).
        if event.type == .keyDown {
            // Only OTHER keys contaminate — some keyboards emit a keyDown
            // for the trigger modifier itself, which must never cancel its
            // own double-tap (that killed bare-Fn double-tap entirely).
            let kc = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            if !isTriggerAliasKeyCode(kc) {
                if doubleTapSessionActive {
                    doubleTapContaminated = true
                    doubleTapPressedAt = nil
                    vflog("double-tap: chord keyDown \(kc) contaminated the tap")
                }
                if doubleTapWaitingForSecond {
                    vflog("double-tap: keyDown \(kc) cancelled the waiting window")
                    resetDoubleTapWindow()
                }
            }
            return
        }
        guard event.type == .flagsChanged else { return }

        let kc = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        updateModifierState(for: kc, flags: event.flags)

        guard let triggerModifier = HotkeySpec.modifierFlag(for: keyCode) else { return }
        let held = normalizeModifiers(event.flags)
        let expected = normalizeModifiers(requiredModifiers).union(triggerModifier)
        let triggerDown = pressedModifierKeyCodes.contains(keyCode)
        let exact = triggerDown && held == expected
        let contaminated = triggerDown && containsAllModifiers(held, expected) && held != expected

        if !doubleTapSessionActive && triggerDown {
            doubleTapSessionActive = true
            doubleTapContaminated = false
        }
        if contaminated {
            doubleTapContaminated = true
            if doubleTapWaitingForSecond {
                resetDoubleTapWindow()
            }
        }

        if exact && doubleTapPressedAt == nil {
            doubleTapPressedAt = ProcessInfo.processInfo.systemUptime
        }

        if let pressedAt = doubleTapPressedAt, !exact {
            if !contaminated && !doubleTapContaminated {
                completePress(since: pressedAt)
            }
            doubleTapPressedAt = nil
        }

        if !triggerDown {
            doubleTapSessionActive = false
            doubleTapContaminated = false
            doubleTapPressedAt = nil
        }
    }

    /// The Fn/Globe key is TWO events per physical press: a flagsChanged
    /// with keycode 63 (the trigger we track) and a regular keyDown/keyUp
    /// with keycode 179 (the Globe key). That 179 keyDown is the trigger
    /// itself, not a chord — counting it as "another key" cancelled the
    /// double-tap window on every bare-Fn tap (Safet QA, ticket #2).
    private func isTriggerAliasKeyCode(_ kc: CGKeyCode) -> Bool {
        if kc == keyCode { return true }
        if keyCode == 63 && kc == 179 { return true }
        return false
    }

    private func handleKeyDoublePressEvent(_ event: CGEvent) -> Bool {
        guard event.type == .keyDown || event.type == .keyUp else { return false }
        let kc = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        guard kc == keyCode else { return false }

        let held = normalizeModifiers(event.flags)
        let required = normalizeModifiers(requiredModifiers)

        if event.type == .keyDown {
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                return held == required  // swallow held-key repeats
            }
            guard held == required else { return false }
            doubleTapPressedAt = ProcessInfo.processInfo.systemUptime
            return true
        }

        if let pressedAt = doubleTapPressedAt {
            // The down matched exactly — count the tap even if the
            // modifiers were released a beat before the key.
            completePress(since: pressedAt)
            doubleTapPressedAt = nil
            return true
        }
        return held == required
    }

    private func completePress(since pressedAt: TimeInterval) {
        if handsFree {
            vflog("double-tap: toggling hands-free OFF")
            handsFree = false
            resetDoubleTapWindow()
            DispatchQueue.main.async { self.onHandsFree?(false) }
            return
        }

        guard ProcessInfo.processInfo.systemUptime - pressedAt < CaptureHoldPolicy.longestTap else {
            resetDoubleTapWindow()
            return
        }

        if doubleTapWaitingForSecond {
            vflog("double-tap: second tap — hands-free ON")
            doubleTapWaitingForSecond = false
            doubleTapTimer?.invalidate()
            doubleTapTimer = nil
            handsFree = true
            DispatchQueue.main.async { self.onHandsFree?(true) }
            return
        }
        vflog("double-tap: first tap — window open")

        let threshold = Double(UserSettings.shared.doubleTapMs)
        doubleTapWaitingForSecond = true
        doubleTapTimer?.invalidate()
        doubleTapTimer = Timer.scheduledTimer(withTimeInterval: threshold / 1000.0, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.resetDoubleTapWindow()
        }
    }

    private func resetDoubleTapWindow() {
        doubleTapWaitingForSecond = false
        doubleTapTimer?.invalidate()
        doubleTapTimer = nil
    }

    private func resetDoubleTapState() {
        resetDoubleTapWindow()
        doubleTapPressedAt = nil
        doubleTapSessionActive = false
        doubleTapContaminated = false
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Backend Bridge (Python subprocess)
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

class BackendBridge {
    var onResult: ((String?, String, String) -> Void)?
    var onError: ((String?, String) -> Void)?
    var onStatus: ((String) -> Void)?

    private let writeQueue = DispatchQueue(label: "com.voiceflow.backendWrite")
    private var process: Process?
    private var stdin: FileHandle?
    private var unanswered: Set<String> = []

    private func startIfNeeded() throws -> FileHandle {
        if let stdin, process?.isRunning == true { return stdin }
        let projectDir = Self.projectDir()
        let python = projectDir + "/.venv/bin/python"
        let resourcesDir = Bundle.main.resourcePath ?? projectDir
        let bundledModule = resourcesDir + "/voice_flow"
        let moduleDir = FileManager.default.fileExists(atPath: bundledModule) ? resourcesDir : projectDir
        vflog("backend python=\(python) modules=\(moduleDir)")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: python)
        proc.arguments = ["-m", "voice_flow.backend"]
        proc.currentDirectoryURL = URL(fileURLWithPath: moduleDir)
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        proc.environment = environment
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        Self.readLines(from: errPipe) { vflog("[backend-err] \($0)") }
        Self.readLines(from: outPipe) { [weak self] in self?.handleLine($0) }
        proc.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.failUnanswered() }
        }
        try proc.run()
        process = proc
        stdin = inPipe.fileHandleForWriting
        return inPipe.fileHandleForWriting
    }

    static func readLines(from pipe: Pipe, handler: @escaping (String) -> Void) {
        var pending = Data()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            pending.append(chunk)
            while let end = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[pending.startIndex..<end], as: UTF8.self)
                pending = Data(pending[(end + 1)...])
                if !line.isEmpty { handler(line) }
            }
        }
    }

    func transcribe(pcmData: Data, sampleRate: Int, requestId: String, skipCleanup: Bool,
                    vocabulary: [String], wakeWord: String?) {
        var message: [String: Any] = [
            "cmd": "transcribe",
            "audio_b64": pcmData.base64EncodedString(),
            "sample_rate": sampleRate,
            "request_id": requestId,
            "skip_cleanup": skipCleanup,
            "vocabulary": vocabulary,
        ]
        message["wake_word"] = wakeWord
        unanswered.insert(requestId)
        writeQueue.async { [self] in
            do {
                let line = try JSONSerialization.data(withJSONObject: message) + Data([0x0A])
                try startIfNeeded().write(contentsOf: line)
            } catch {
                vflog("backend write failed: \(error)")
                DispatchQueue.main.async { self.failUnanswered() }
            }
        }
    }

    private func failUnanswered() {
        let requests = unanswered
        unanswered = []
        requests.forEach { onError?($0, "On-device transcription stopped working") }
    }

    private func handleLine(_ line: String) {
        guard let data = line.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = dict["event"] as? String else { return }

        DispatchQueue.main.async { [self] in
            if event == "result" || event == "error", let requestId = dict["request_id"] as? String {
                unanswered.remove(requestId)
            }
            switch event {
            case "loaded":
                onStatus?("Models preloaded")
            case "result":
                let requestId = dict["request_id"] as? String
                let raw = dict["raw"] as? String ?? ""
                let cleaned = dict["cleaned"] as? String ?? ""
                onResult?(requestId, raw, cleaned)
            case "error":
                let requestId = dict["request_id"] as? String
                let msg = dict["message"] as? String ?? "unknown"
                onError?(requestId, msg)
            case "status":
                let msg = dict["message"] as? String ?? ""
                onStatus?(msg)
            default:
                break
            }
        }
    }

    static func projectDir() -> String {
        // Read from bundled config, or fall back to parent of bundle
        let bundle = Bundle.main
        if let path = bundle.path(forResource: "project_dir", ofType: "txt"),
           let content = try? String(contentsOfFile: path, encoding: .utf8) {
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Fallback: infer from bundle location during development
        let bundlePath = bundle.bundlePath
        return (bundlePath as NSString).deletingLastPathComponent
    }
}

