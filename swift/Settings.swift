import Cocoa
import SwiftUI
import AVFoundation

final class SettingsStore: ObservableObject {
    var onHotkeyChanged: ((HotkeySpec) -> Void)?
    var onHandsFreeHotkeyChanged: ((HotkeySpec) -> Void)?
    var onTTSHotkeyChanged: ((HotkeySpec) -> Void)?
    var onContinuousCaptureHotkeyChanged: ((HotkeySpec) -> Void)?
    var onSnapshotHotkeyChanged: ((HotkeySpec) -> Void)?
    var onAnnotateHotkeyChanged: ((HotkeySpec) -> Void)?
    var onSettingsChanged: (() -> Void)?
    var onPreviewVoice: ((String) -> Void)?
    var onKeptAudioChanged: (() -> Void)?

    @Published var provider: DictationProvider { didSet { commit() } }
    @Published var dictationModels: [String: String] { didSet { commit() } }
    @Published var sonioxRegion: SonioxRegion { didSet { commit() } }
    @Published var dictationLanguagesText: String { didSet { commit() } }
    @Published var dropFillers: Bool { didSet { commit() } }
    @Published private(set) var keepAudioDays: Int { didSet { commit() } }
    @Published private(set) var keptAudio: [KeptRecording] = []
    @Published var micDeviceUID: String { didSet { commit() } }
    @Published var micDeviceName: String { didSet { commit() } }
    @Published var soundsEnabled: Bool { didSet { commit() } }
    @Published var llmCleanupEnabled: Bool { didSet { commit() } }
    @Published var vocabularyText: String { didSet { commit() } }
    @Published var doubleTapMs: Double { didSet { commit() } }
    @Published var ttsVoice: String { didSet { commit() } }
    @Published var ttsSpeed: Double { didSet { commit() } }
    @Published var speechProvider: SpeechProvider { didSet { commit() } }
    @Published var geminiSpeechModel: String { didSet { commit() } }
    @Published var geminiSpeechVoice: String { didSet { commit() } }
    @Published var openRouterSpeechVoices: [String: String] { didSet { commit() } }
    @Published var ttsInstructions: String { didSet { commitStyle() } }
    @Published var agentModel: String { didSet { commit() } }
    @Published var agentReasoningEffort: String { didSet { commit() } }
    @Published var openCodeAutoUpdate: Bool { didSet { commit() } }
    @Published var agentBaseURL: String { didSet { commit() } }
    @Published var agentDailyBudgetUSD: Double { didSet { commit() } }
    @Published var agentBackend: String { didSet { commit() } }
    @Published var claudeCodeModel: String { didSet { commit() } }
    @Published var codexModel: String { didSet { commit() } }
    @Published var assistantWakeEnabled: Bool { didSet { commit() } }
    @Published var assistantWakeWord: String { didSet { commit() } }
    @Published var queueEnabled: Bool { didSet { commit() } }
    @Published var assistantComputerUse: Bool { didSet { commit() } }
    @Published var agentRunCommands: Bool { didSet { commit() } }
    @Published var agentReachNetwork: Bool { didSet { commit() } }
    @Published var agentWorkspaceRoots: [String] { didSet { commit() } }
    @Published var workflowWatcherEnabled: Bool { didSet { commit() } }
    @Published var watcherInterval: Double { didSet { commit() } }
    @Published var watcherIdlePause: Double { didSet { commit() } }
    @Published var watcherKeepDays: Double { didSet { commit() } }
    @Published var watcherActionsEnabled: Bool { didSet { commit() } }
    @Published var watcherCameraId: String { didSet { commit() } }
    @Published var voiceReplies: Bool { didSet { commit() } }
    let liveProbes: Bool

    // Keychain state
    @Published private(set) var savedKeys: Set<APIKeyAccount>
    @Published var keyDrafts: [APIKeyAccount: String] = [:]
    @Published var keyMessages: [APIKeyAccount: String] = [:]

    // Hotkeys (display state; commits happen via setHotkey)
    @Published var hotkey: HotkeySpec
    @Published var handsFreeHotkey: HotkeySpec
    @Published var ttsHotkey: HotkeySpec
    @Published var continuousCaptureHotkey: HotkeySpec
    @Published var snapshotHotkey: HotkeySpec
    @Published var annotateHotkey: HotkeySpec

    private var loaded = false

    init(liveProbes: Bool = true) {
        self.liveProbes = liveProbes
        let s = UserSettings.shared
        voiceReplies = s.voiceRepliesEnabled
        provider = s.dictationProvider
        dictationModels = s.dictationModels
        sonioxRegion = s.sonioxRegion
        dictationLanguagesText = s.dictationLanguages.joined(separator: ", ")
        dropFillers = s.dictationDropFillers
        keepAudioDays = s.keepAudioDays
        micDeviceUID = s.micDeviceUID
        micDeviceName = s.micDeviceName
        soundsEnabled = s.soundsEnabled
        llmCleanupEnabled = s.llmCleanupEnabled
        vocabularyText = s.customVocabulary.joined(separator: ", ")
        doubleTapMs = Double(s.doubleTapMs)
        ttsVoice = s.ttsVoice
        ttsSpeed = s.ttsSpeed
        speechProvider = s.speechProvider
        geminiSpeechModel = s.geminiSpeechModel
        geminiSpeechVoice = s.geminiSpeechVoice
        openRouterSpeechVoices = s.openRouterSpeechVoices
        ttsInstructions = s.ttsInstructions
        agentModel = s.agentModel
        agentReasoningEffort = s.agentReasoningEffort
        openCodeAutoUpdate = s.openCodeAutoUpdate
        agentBaseURL = s.agentBaseURL
        agentDailyBudgetUSD = s.agentDailyBudgetUSD
        agentBackend = s.agentBackend
        claudeCodeModel = s.claudeCodeModel
        codexModel = s.codexModel
        assistantWakeEnabled = s.assistantWakeEnabled
        assistantWakeWord = s.assistantWakeWord
        queueEnabled = s.queueEnabled
        assistantComputerUse = s.assistantComputerUse
        agentRunCommands = s.agentRunCommands
        agentReachNetwork = s.agentReachNetwork
        agentWorkspaceRoots = s.agentWorkspaceRoots
        workflowWatcherEnabled = s.workflowWatcherEnabled
        watcherInterval = Double(s.watcherIntervalSeconds)
        watcherIdlePause = Double(s.watcherIdlePauseSeconds)
        watcherKeepDays = Double(s.watcherKeepDays)
        watcherActionsEnabled = s.watcherActionsEnabled
        watcherCameraId = s.watcherCameraId
        savedKeys = Set(APIKeyAccount.allCases.filter(KeychainStore.shared.has))
        hotkey = s.hotkey
        handsFreeHotkey = s.handsFreeHotkey
        ttsHotkey = s.ttsHotkey
        continuousCaptureHotkey = s.continuousCaptureHotkey
        snapshotHotkey = s.snapshotHotkey
        annotateHotkey = s.annotateHotkey
        loaded = true
    }

    var missingDictationKey: APIKeyAccount? {
        provider.keyAccount.flatMap { savedKeys.contains($0) ? nil : $0 }
    }

    var dictationModel: SpeechModel { provider.model(dictationModels[provider.rawValue]) }

    func setDictationModel(_ id: String) { dictationModels[provider.rawValue] = id }

    func reloadAssistantSettings() {
        loaded = false
        let settings = UserSettings.shared
        agentModel = settings.agentModel
        agentReasoningEffort = settings.agentReasoningEffort
        openCodeAutoUpdate = settings.openCodeAutoUpdate
        agentBaseURL = settings.agentBaseURL
        agentDailyBudgetUSD = settings.agentDailyBudgetUSD
        agentBackend = settings.agentBackend
        claudeCodeModel = settings.claudeCodeModel
        codexModel = settings.codexModel
        agentRunCommands = settings.agentRunCommands
        assistantComputerUse = settings.assistantComputerUse
        voiceReplies = settings.voiceRepliesEnabled
        savedKeys = Set(APIKeyAccount.allCases.filter(KeychainStore.shared.has))
        loaded = true
    }

    /// VF-56: voice/speed change outside this window too (the pill's speed
    /// chip, the Speech drawer) — re-read them on every presentation so the
    /// form never shows, then silently re-commits, stale values.
    func reloadVoiceSettings() {
        loaded = false
        let settings = UserSettings.shared
        ttsVoice = settings.ttsVoice
        ttsSpeed = settings.ttsSpeed
        speechProvider = settings.speechProvider
        geminiSpeechModel = settings.geminiSpeechModel
        geminiSpeechVoice = settings.geminiSpeechVoice
        openRouterSpeechVoices = settings.openRouterSpeechVoices
        ttsInstructions = settings.ttsInstructions
        savedKeys = Set(APIKeyAccount.allCases.filter(KeychainStore.shared.has))
        loaded = true
    }

    func reloadKeptAudio() { keptAudio = KeptAudioStore.recordings() }

    func setKeepAudioDays(_ days: Int) {
        keepAudioDays = days
        KeptAudioStore.expire(days: days)
        reloadKeptAudio()
        onKeptAudioChanged?()
    }

    func deleteKeptAudio() {
        KeptAudioStore.remove(KeptAudioStore.recordings().map(\.id))
        reloadKeptAudio()
        onKeptAudioChanged?()
    }

    var speechModel: SpeechModel { speechProvider.model(geminiSpeechModel) }

    var speechVoices: [SpeechVoice] { speechProvider.voices(forModel: geminiSpeechModel) }

    var speechModelSupportsInstructions: Bool {
        speechProvider.supportsInstructions(forModel: geminiSpeechModel)
    }

    func setSpeechModel(_ id: String) {
        let previousModel = speechModel.id
        let previousVoice = speechVoice
        let normalized = SpeechProvider.gemini.model(id).id
        var voices = openRouterSpeechVoices
        if !previousVoice.isEmpty, voices[previousModel] == nil {
            voices[previousModel] = previousVoice
        }
        let resolvedVoice = SpeechProvider.gemini.voice(voices[normalized] ?? geminiSpeechVoice,
                                                        forModel: normalized)
        if !resolvedVoice.isEmpty { voices[normalized] = resolvedVoice }
        loaded = false
        openRouterSpeechVoices = voices
        geminiSpeechModel = normalized
        geminiSpeechVoice = resolvedVoice
        loaded = true
        commit()
    }

    var speechVoice: String {
        get {
            guard speechProvider == .gemini else { return ttsVoice }
            let modelID = speechModel.id
            return SpeechProvider.gemini.voice(openRouterSpeechVoices[modelID] ?? geminiSpeechVoice, forModel: modelID)
        }
        set {
            if speechProvider == .gemini {
                let modelID = speechModel.id
                loaded = false
                openRouterSpeechVoices[modelID] = newValue
                geminiSpeechVoice = newValue
                loaded = true
                commit()
            } else {
                ttsVoice = newValue
            }
        }
    }

    func previewVoice() {
        let languages = UserSettings.shared.dictationLanguages
        let first = (languages.isEmpty ? SpokenLanguages.codes(Locale.preferredLanguages) : languages).first
        onPreviewVoice?(Self.previewSentence(language: first))
    }

    static func previewSentence(language: String?) -> String {
        language == "bg"
            ? "Здравей! Така звучи гласът, който избра за четене на глас."
            : "Hi! This is how the voice you picked sounds when it reads aloud."
    }

    private func commitStyle() {
        guard loaded else { return }
        let trimmed = ttsInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        UserSettings.shared.ttsInstructions = trimmed.isEmpty ? DefaultTTSInstructions : trimmed
        UserSettings.shared.save()
        onSettingsChanged?()
    }

    private func commit() {
        guard loaded else { return }
        let s = UserSettings.shared
        s.dictationProvider = provider
        s.dictationModels = dictationModels
        s.sonioxRegion = sonioxRegion
        s.dictationLanguages = SpokenLanguages.parse(dictationLanguagesText)
        s.dictationDropFillers = dropFillers
        s.keepAudioDays = keepAudioDays
        s.micDeviceUID = micDeviceUID
        s.micDeviceName = micDeviceName
        s.soundsEnabled = soundsEnabled
        s.llmCleanupEnabled = llmCleanupEnabled
        s.customVocabulary = vocabularyText
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        s.doubleTapMs = Int(doubleTapMs)
        s.ttsVoice = ttsVoice
        s.ttsSpeed = ttsSpeed
        s.speechProvider = speechProvider
        let activeSpeechModel = SpeechProvider.gemini.model(geminiSpeechModel).id
        let activeSpeechVoice = SpeechProvider.gemini.voice(openRouterSpeechVoices[activeSpeechModel] ?? geminiSpeechVoice,
                                                            forModel: activeSpeechModel)
        s.geminiSpeechModel = activeSpeechModel
        s.openRouterSpeechVoices = openRouterSpeechVoices
        s.geminiSpeechVoice = activeSpeechVoice
        let model = agentModel.trimmingCharacters(in: .whitespacesAndNewlines)
        s.agentModel = model.isEmpty ? DefaultAgentModel : model
        s.agentReasoningEffort =
            AgentReasoningEffort.normalized(agentReasoningEffort) ?? AgentReasoningEffort.unset
        s.openCodeAutoUpdate = openCodeAutoUpdate
        let url = agentBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        s.agentBaseURL = url.isEmpty ? DefaultAgentBaseURL : url
        s.agentDailyBudgetUSD = min(max(agentDailyBudgetUSD, 0.25), 500)
        s.agentBackend = [AgentBackendOpenCode, AgentBackendClaude].contains(agentBackend)
            ? agentBackend : AgentBackendCodex
        s.claudeCodeModel = claudeCodeModel.trimmingCharacters(in: .whitespacesAndNewlines)
        s.codexModel = codexModel.trimmingCharacters(in: .whitespacesAndNewlines)
        s.assistantWakeEnabled = assistantWakeEnabled
        let wakeWord = assistantWakeWord.trimmingCharacters(in: .whitespacesAndNewlines)
        s.assistantWakeWord = wakeWord.isEmpty ? DefaultAssistantWakeWord : wakeWord
        s.queueEnabled = queueEnabled
        s.assistantComputerUse = assistantComputerUse
        s.agentRunCommands = agentRunCommands
        s.agentReachNetwork = agentReachNetwork
        s.agentWorkspaceRoots = agentWorkspaceRoots
        s.workflowWatcherEnabled = workflowWatcherEnabled
        s.watcherIntervalSeconds = Int(watcherInterval)
        s.watcherIdlePauseSeconds = Int(watcherIdlePause)
        s.watcherKeepDays = Int(watcherKeepDays)
        s.watcherActionsEnabled = watcherActionsEnabled
        s.watcherCameraId = watcherCameraId
        s.voiceRepliesEnabled = voiceReplies
        s.save()
        onSettingsChanged?()
    }

    enum HotkeyKind { case dictate, handsFree, tts, continuousCapture, snapshot, annotate }

    func hotkeySpec(_ kind: HotkeyKind) -> HotkeySpec {
        switch kind {
        case .dictate: return hotkey
        case .handsFree: return handsFreeHotkey
        case .tts: return ttsHotkey
        case .continuousCapture: return continuousCaptureHotkey
        case .snapshot: return snapshotHotkey
        case .annotate: return annotateHotkey
        }
    }

    func setHotkey(_ kind: HotkeyKind, _ spec: HotkeySpec) {
        let s = UserSettings.shared
        switch kind {
        case .dictate:
            guard spec.keyCode != s.hotkey.keyCode || spec.modifiers != s.hotkey.modifiers else { return }
            s.hotkey = spec; hotkey = spec; onHotkeyChanged?(spec)
        case .handsFree:
            guard spec.keyCode != s.handsFreeHotkey.keyCode || spec.modifiers != s.handsFreeHotkey.modifiers else { return }
            s.handsFreeHotkey = spec; handsFreeHotkey = spec; onHandsFreeHotkeyChanged?(spec)
        case .tts:
            guard spec.keyCode != s.ttsHotkey.keyCode || spec.modifiers != s.ttsHotkey.modifiers else { return }
            s.ttsHotkey = spec; ttsHotkey = spec; onTTSHotkeyChanged?(spec)
        case .continuousCapture:
            guard spec.keyCode != s.continuousCaptureHotkey.keyCode || spec.modifiers != s.continuousCaptureHotkey.modifiers else { return }
            s.continuousCaptureHotkey = spec; continuousCaptureHotkey = spec; onContinuousCaptureHotkeyChanged?(spec)
        case .snapshot:
            guard spec.keyCode != s.snapshotHotkey.keyCode || spec.modifiers != s.snapshotHotkey.modifiers else { return }
            s.snapshotHotkey = spec; snapshotHotkey = spec; onSnapshotHotkeyChanged?(spec)
        case .annotate:
            guard spec.keyCode != s.annotateHotkey.keyCode || spec.modifiers != s.annotateHotkey.modifiers else { return }
            s.annotateHotkey = spec; annotateHotkey = spec; onAnnotateHotkeyChanged?(spec)
        }
        s.save()
        onSettingsChanged?()
    }

    // ── Keychain actions ──

    func saveKey(_ account: APIKeyAccount) {
        let key = (keyDrafts[account] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if KeychainStore.shared.save(key, for: account) {
            keyDrafts[account] = nil
            savedKeys.insert(account)
            keyMessages[account] = nil
        } else {
            Desktop.beep()
            keyMessages[account] = "Couldn't save the key to your Keychain. Please try again."
        }
    }

    func removeKey(_ account: APIKeyAccount) {
        if KeychainStore.shared.remove(account) {
            savedKeys.remove(account)
            keyMessages[account] = nil
        } else {
            Desktop.beep()
            keyMessages[account] = "Couldn't remove the saved key."
        }
    }

    func keyDraft(_ account: APIKeyAccount) -> Binding<String> {
        Binding(get: { self.keyDrafts[account] ?? "" }, set: { self.keyDrafts[account] = $0 })
    }
}

// ── SwiftUI wrapper for the AppKit hotkey recorder ──

struct KeyRecorderView: NSViewRepresentable {
    let spec: HotkeySpec
    let onChange: (HotkeySpec) -> Void

    func makeNSView(context: Context) -> KeyRecorderButton {
        let button = KeyRecorderButton(spec: spec)
        button.onRecorded = onChange
        return button
    }

    func updateNSView(_ button: KeyRecorderButton, context: Context) {
        button.onRecorded = onChange
    }
}

// ── Shared row helpers ──

private struct SettingRowLabel: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct APIKeyRow: View {
    let account: APIKeyAccount
    @ObservedObject var store: SettingsStore
    var note: String? = nil

    var body: some View {
        let label = "\(account.service) API key"
        let draft = store.keyDraft(account)
        if store.savedKeys.contains(account) {
            LabeledContent {
                Button("Remove…", role: .destructive) { store.removeKey(account) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    SettingRowLabel(title: label,
                                    subtitle: ["Saved securely in your Mac's Keychain", note].compactMap { $0 }
                                        .joined(separator: ". "))
                }
            }
        } else {
            LabeledContent {
                HStack(spacing: 8) {
                    SecureField("", text: draft, prompt: Text(account.placeholder))
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 200)
                        .onSubmit { store.saveKey(account) }
                    Button("Save") { store.saveKey(account) }
                        .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } label: {
                SettingRowLabel(title: label, subtitle: note)
            }
        }
        if let message = store.keyMessages[account] {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }
}

// ── Dictation tab ──

private extension DictationProvider {
    var cheapestPriceLabel: String {
        guard let cheapest = models.min(by: { ($0.dollarsPerMinute ?? .infinity) < ($1.dollarsPerMinute ?? .infinity) })
        else { return "" }
        if cheapest.dollarsPerMinute == 0 { return "free" }
        return Set(models.map(\.dollarsPerMinute)).count > 1 ? "from \(cheapest.priceLabel)" : cheapest.priceLabel
    }

    var takesLanguages: Bool { self == .soniox || self == .openai }

    var privacyNote: String {
        switch self {
        case .local: return "Everything stays on your Mac. Slightly less accurate than the cloud services."
        case .openRouter: return "Audio goes to OpenRouter, which passes it to the model's maker. It is billed on your OpenRouter account."
        default: return "Audio goes to \(service) for transcription. It is billed on your own \(service) account."
        }
    }
}

private struct DictationSettingsView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject private var transcriptionModels = OpenRouterTranscriptionCatalog.shared
    @State private var mics: [(id: String, name: String)] = []
    // Display selection is decoupled from the stored UID: when the saved mic is
    // gone the picker shows what will actually record (system default) while the
    // UID stays saved so the mic is reclaimed on reconnect.
    @State private var micSelection: String = ""
    @State private var syncingSelection = false

    private var savedMicConnected: Bool {
        mics.contains(where: { $0.id == store.micDeviceUID })
    }

    private func syncMicSelection() {
        syncingSelection = true
        micSelection = savedMicConnected ? store.micDeviceUID : ""
        DispatchQueue.main.async { syncingSelection = false }
    }

    var body: some View {
        Form {
            Section {
                Picker(selection: $micSelection) {
                    Text("System default").tag("")
                    ForEach(mics, id: \.id) { mic in
                        Text(mic.name).tag(mic.id)
                    }
                    if !store.micDeviceUID.isEmpty, !savedMicConnected {
                        Text("\(store.micDeviceName.isEmpty ? "Saved microphone" : store.micDeviceName) — disconnected")
                            .tag("saved-disconnected")
                    }
                } label: {
                    SettingRowLabel(title: "Record with",
                                    subtitle: "The mic used whenever you dictate or talk")
                }
                .onChange(of: micSelection) { picked in
                    guard !syncingSelection else { return }
                    if picked == "saved-disconnected" {
                        // Informational row: keep showing the actual recorder.
                        syncMicSelection()
                        return
                    }
                    store.micDeviceUID = picked
                    store.micDeviceName = mics.first(where: { $0.id == picked })?.name ?? ""
                }
                .onAppear {
                    AudioRecorder.monitorMicList()
                    mics = AudioRecorder.availableMicrophones()
                    syncMicSelection()
                }
                .onReceive(NotificationCenter.default.publisher(for: AudioRecorder.micListChanged)) { _ in
                    mics = AudioRecorder.availableMicrophones()
                    syncMicSelection()
                }
            } header: {
                Text("Microphone")
            } footer: {
                Text("Pick the Mac's built-in mic to keep Bluetooth earbuds from taking over recording when they connect. If the chosen mic isn't available, the system default is used.")
            }

            Section {
                Picker(selection: $store.provider) {
                    ForEach(DictationProvider.allCases, id: \.self) { provider in
                        Text("\(provider.label) · \(provider.cheapestPriceLabel)").tag(provider)
                    }
                } label: {
                    SettingRowLabel(title: "Transcribe speech using")
                }
                .pickerStyle(.menu)

                if store.provider != .local {
                    LabeledContent {
                        SearchablePicker(label: "Model", prompt: "Search models…",
                                         choices: SearchableChoice.models(
                                            store.provider.choices(including: store.dictationModel),
                                            provider: store.provider),
                                         selection: Binding(get: { store.dictationModel.id },
                                                            set: store.setDictationModel),
                                         width: 260)
                    } label: {
                        SettingRowLabel(title: "Model", subtitle: store.provider.liveCaption(
                                            modelCount: store.provider.choices(including: store.dictationModel).count)
                                        + (store.dictationModel.takesSpecialWords
                                           ? "" : ". Special words are not used with this model"))
                    }
                    .task(id: store.provider) {
                        guard store.liveProbes, store.provider == .openRouter else { return }
                        await transcriptionModels.refreshIfStale()
                    }
                }

                if let account = store.provider.keyAccount {
                    APIKeyRow(account: account, store: store,
                              note: account == .openRouter ? "Shared with the Assistant" : nil)
                    if let missing = store.missingDictationKey {
                        Label("Add your \(missing.service) key to start dictating, or choose another service.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                if store.provider == .soniox {
                    Picker(selection: $store.sonioxRegion) {
                        ForEach(SonioxRegion.allCases, id: \.self) { region in
                            Text(region.label).tag(region)
                        }
                    } label: {
                        SettingRowLabel(title: "Region", subtitle: "Where Soniox processes your audio")
                    }
                    .pickerStyle(.menu)
                }

                if store.provider.takesLanguages {
                    LabeledContent {
                        TextField("", text: $store.dictationLanguagesText,
                                  prompt: Text(SpokenLanguages.codes(Locale.preferredLanguages).joined(separator: ", ")))
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 200)
                    } label: {
                        SettingRowLabel(title: "Languages",
                                        subtitle: "Codes such as en, bg. Leave empty to follow your Mac's languages")
                    }
                }

                if store.provider != .local {
                    Toggle(isOn: $store.dropFillers) {
                        SettingRowLabel(title: "Drop fillers",
                                        subtitle: "Removes um, uh and similar sounds from the text")
                    }
                }
            } header: {
                Text("Transcription")
            } footer: {
                Text(store.provider.privacyNote)
            }

            Section("Accuracy") {
                LabeledContent {
                    TextField("", text: $store.vocabularyText, prompt: Text("Claude, Anthropic, Figma…"), axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...3)
                        .frame(minWidth: 260)
                } label: {
                    SettingRowLabel(title: "Special words",
                                    subtitle: "Names and jargon it should spell correctly, separated by commas")
                }
                if store.provider == .local {
                    Toggle(isOn: $store.llmCleanupEnabled) {
                        SettingRowLabel(title: "Polish transcripts with AI",
                                        subtitle: "Fixes punctuation and small errors after on-device transcription")
                    }
                }
            }

            Section("Feedback") {
                Toggle(isOn: $store.soundsEnabled) {
                    SettingRowLabel(title: "Play sounds",
                                    subtitle: "A soft chime when recording starts and stops")
                }
            }

            Section("Advanced") {
                LabeledContent {
                    HStack(spacing: 10) {
                        Slider(value: $store.doubleTapMs, in: 200...800, step: 50)
                            .frame(width: 180)
                        Text("\(Int(store.doubleTapMs)) ms")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                    }
                } label: {
                    SettingRowLabel(title: "Double-press speed",
                                    subtitle: "How quickly you must press twice for hands-free mode")
                }
            }
        }
        .formStyle(.grouped)
    }
}

// ── Voice tab ──

private struct VoiceSettingsView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject private var speechModels = OpenRouterSpeechCatalog.shared

    private var provider: SpeechProvider { store.speechProvider }
    private var hasKey: Bool { store.savedKeys.contains(provider.keyAccount) }
    private var modelChoices: [SpeechModel] { provider.choices(including: store.speechModel) }

    var body: some View {
        Form {
            Section {
                Picker(selection: $store.speechProvider) {
                    ForEach(SpeechProvider.allCases, id: \.self) { Text($0.label).tag($0) }
                } label: {
                    SettingRowLabel(title: "Read aloud with")
                }
                .pickerStyle(.menu)

                APIKeyRow(account: provider.keyAccount, store: store,
                          note: provider == .gemini ? "Shared with the Assistant and dictation" : "Also used for OpenAI dictation")

                modelRow

                LabeledContent {
                    HStack(spacing: 8) {
                        let voices = store.speechVoices
                        if voices.isEmpty {
                            Text("Model default")
                                .foregroundStyle(.secondary)
                                .frame(width: 200, alignment: .trailing)
                        } else if voices.count > PanelSettingsView.searchableVoiceThreshold {
                            SearchablePicker(label: "Voice", prompt: "Search voices…",
                                             choices: SearchableChoice.voices(voices),
                                             selection: Binding(get: { store.speechVoice },
                                                                set: { store.speechVoice = $0 }),
                                             width: 200)
                        } else {
                            Picker("Voice", selection: Binding(get: { store.speechVoice },
                                                               set: { store.speechVoice = $0 })) {
                                ForEach(voices) { Text($0.label).tag($0.id) }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 200)
                        }
                        Button("Preview") { store.previewVoice() }
                            .disabled(!hasKey)
                    }
                } label: {
                    SettingRowLabel(title: "Voice", subtitle: hasKey ? nil : "Add the key above to preview")
                }

                LabeledContent {
                    HStack(spacing: 10) {
                        Slider(value: Binding(
                            get: { store.ttsSpeed },
                            set: { store.ttsSpeed = TTSRequest.snapSpeed($0) }
                        ), in: TTSRequest.speedRange, step: 0.05)
                            .frame(width: 180)
                        Button {
                            store.ttsSpeed = 1.0
                        } label: {
                            Text(TTSRequest.formatSpeed(store.ttsSpeed))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(SpeechOutput.isUnityRate(store.ttsSpeed) ? .secondary : .primary)
                                .frame(width: 52, alignment: .trailing)
                        }
                        .buttonStyle(.plain)
                        .help("Click to reset to 1.0×")
                    }
                } label: {
                    SettingRowLabel(title: "Speaking speed", subtitle: "1.0× bypasses time-stretching for the cleanest audio")
                }
            } header: {
                Text("Read aloud")
            } footer: {
                Text("Used when Voice Flow reads text aloud — with the Read Aloud shortcut or when the assistant speaks its replies.")
            }

            Section {
                Picker(selection: Binding(
                    get: { TTSStylePresets.first { $0.instructions == store.ttsInstructions }?.title ?? "" },
                    set: { title in
                        if let preset = TTSStylePresets.first(where: { $0.title == title }) {
                            store.ttsInstructions = preset.instructions
                        }
                    })) {
                    Text("Your own").tag("")
                    ForEach(TTSStylePresets, id: \.title) { Text($0.title).tag($0.title) }
                } label: {
                    SettingRowLabel(title: "Style")
                }
                .pickerStyle(.menu)
                .disabled(!store.speechModelSupportsInstructions)

                TextField("Speaking style", text: $store.ttsInstructions, prompt: Text(DefaultTTSInstructions),
                          axis: .vertical)
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(3...6)
                    .disabled(!store.speechModelSupportsInstructions)
            } header: {
                Text("Speaking style")
            } footer: {
                Text(store.speechModelSupportsInstructions
                     ? "Describe the tone and pace you want. It shapes how the text sounds and is never read aloud. The same style is shown on the Speech system agent."
                     : "The selected model does not take speaking-style instructions. Switch to a Gemini, Qwen, or OpenAI model to steer tone and delivery.")
            }
        }
        .formStyle(.grouped)
        .task(id: store.speechProvider) {
            guard store.liveProbes, store.speechProvider == .gemini else { return }
            await speechModels.refreshIfStale()
        }
    }

    @ViewBuilder private var modelRow: some View {
        if provider == .gemini {
            LabeledContent {
                SearchablePicker(label: "Read aloud model", prompt: "Search speech models…",
                                 choices: SearchableChoice.speechModels(modelChoices),
                                 selection: Binding(get: { store.speechModel.id }, set: store.setSpeechModel),
                                 width: 260)
            } label: {
                SettingRowLabel(
                    title: "Model",
                    subtitle: PanelSettingsView.readAloudModelCaption(
                        modelCount: modelChoices.count,
                        supportsInstructions: store.speechModelSupportsInstructions))
            }
        } else {
            let model = provider.models.first { $0.id == CurrentTTSModel }
            LabeledContent {
                Text(model.map { "\($0.label) · \($0.priceLabel)" } ?? CurrentTTSModel)
                    .foregroundStyle(.secondary)
            } label: {
                SettingRowLabel(title: "Model", subtitle: "Change it on the Speech system agent under Assistants")
            }
        }
    }
}

// ── Assistant tab ──

private struct AssistantSettingsView: View {
    @State private var claudeStatus = "Checking…"
    @ObservedObject var store: SettingsStore
    @State private var openCodeStatus = "Starts on demand"
    @State private var modelCatalog = OpenRouterModelCatalogResult(
        models: [], source: .fallback, fetchedAt: nil, warning: nil)
    @State private var refreshingModels = false

    /// The kill switch says what it is actually doing, including the version
    /// waiting to take over on the next idle roll (surface-invisible-systems).
    private var openCodeUpdateSubtitle: String {
        guard store.openCodeAutoUpdate else {
            return "Off — Voice Flow stays on the version it shipped with"
        }
        if let staged = OpenCodeUpdater.stagedVersion() {
            return "Checked daily · \(staged) staged, applies when the runtime is idle"
        }
        return "Checked daily · verified against the publisher's checksum before use"
    }

    private var codexStatus: String {
        guard store.liveProbes else { return "Not checked" }
        guard let binary = CodexCLI.findBinary() else { return "Not installed" }
        guard CodexCLI.isLoggedIn else { return "Installed — not signed in" }
        guard CodexACPRuntimeFiles.findNode() != nil else { return "Signed in · needs Node.js (brew install node)" }
        return "Signed in with ChatGPT · runs over ACP with \(binary)"
    }

    /// `claude auth status` spawns a process, so it runs off the main
    /// thread once per appearance and per backend change, never per body pass.
    @MainActor
    private func refreshClaudeStatus() async {
        let text = await Task.detached(priority: .utility) { () -> String in
            guard let binary = ClaudeCodeAgentRuntime.findBinary() else { return "Not installed" }
            switch ClaudeCodeAgentRuntime.isLoggedIn(binary: binary) {
            case true?: return "Signed in"
            case false?: return "Installed — not signed in"
            case nil: return "Installed"
            }
        }.value
        claudeStatus = text
    }

    private var displayedWakeWord: String {
        let word = store.assistantWakeWord.trimmingCharacters(in: .whitespacesAndNewlines)
        return word.isEmpty ? DefaultAssistantWakeWord : word
    }

    private var pickerModels: [OpenRouterModel] {
        if modelCatalog.models.contains(where: { $0.id == store.agentModel }) {
            return modelCatalog.models
        }
        return modelCatalog.models + [.fallback(id: store.agentModel)]
    }

    private var selectedModelDetail: String {
        pickerModels.first(where: { $0.id == store.agentModel })?.detail ?? ""
    }

    var body: some View {
        Form {
            Section {
                Picker(selection: $store.agentBackend) {
                    Text("ChatGPT subscription (Codex)").tag(AgentBackendCodex)
                    Text("Claude subscription (Claude Code)").tag(AgentBackendClaude)
                    Text("OpenCode harness (OpenRouter)").tag(AgentBackendOpenCode)
                } label: {
                    SettingRowLabel(title: "Backend",
                                    subtitle: "What powers the assistant's replies")
                }
                .pickerStyle(.menu)
                if store.agentBackend == AgentBackendCodex {
                    LabeledContent {
                        Text(codexStatus).foregroundStyle(.secondary)
                    } label: {
                        SettingRowLabel(title: "Codex CLI",
                                        subtitle: "Sign in once with “codex login” in Terminal — no API billing")
                    }
                } else if store.agentBackend == AgentBackendClaude {
                    LabeledContent {
                        Text(claudeStatus).foregroundStyle(.secondary)
                    } label: {
                        SettingRowLabel(title: "Claude Code CLI",
                                        subtitle: "Sign in once with “claude” → /login in Terminal — no API billing")
                    }
                    LabeledContent {
                        TextField("", text: $store.claudeCodeModel, prompt: Text("CLI default"))
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 220)
                            .accessibilityLabel("Claude Code model")
                    } label: {
                        SettingRowLabel(title: "Model",
                                        subtitle: "sonnet, opus, haiku, or a full model id; blank keeps the CLI's default")
                    }
                } else {
                    LabeledContent {
                        HStack(spacing: 8) {
                            Text(openCodeStatus).foregroundStyle(.secondary)
                            Button("Refresh") {
                                Task { await refreshOpenCodeStatus() }
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Refresh OpenCode runtime health")
                        }
                    } label: {
                        SettingRowLabel(title: "OpenCode",
                                        subtitle: "Supervised by Voice Flow; model requests use your key below")
                    }
                    Toggle(isOn: $store.openCodeAutoUpdate) {
                        SettingRowLabel(
                            title: "Keep OpenCode updated",
                            subtitle: openCodeUpdateSubtitle)
                    }
                }
            } header: {
                Text("Backend")
            } footer: {
                Text("This is the default for new conversations. Each Assistant conversation can switch between Codex and OpenCode from its own header.")
            }

            Section {
                APIKeyRow(account: .openRouter, store: store)
            } header: {
                Text("Account")
            } footer: {
                Text(store.agentBackend != AgentBackendOpenCode
                     ? "Not used by the subscription backends — needed only if you switch to the OpenCode harness, or for automations pinned to it."
                     : "The assistant needs an OpenRouter key (openrouter.ai) to answer questions, see your screen, and help you work.")
            }

            Section {
                LabeledContent {
                    VStack(alignment: .trailing, spacing: 5) {
                        HStack(spacing: 8) {
                            OpenRouterModelPicker(
                                selection: $store.agentModel,
                                models: pickerModels)
                                .frame(minWidth: 260, minHeight: 26)
                            Picker(selection: $store.agentReasoningEffort) {
                                ForEach(AgentReasoningEffort.choices, id: \.value) { choice in
                                    Text(choice.label).tag(choice.value)
                                }
                            } label: {
                                Text("Effort")
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 130)
                            .help("How hard the model should think. Provider-specific; ignored by models without the knob.")
                            .accessibilityLabel("Reasoning effort")
                        }
                        .frame(minWidth: 360)
                        HStack(spacing: 8) {
                            Text(selectedModelDetail)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            if refreshingModels {
                                ProgressView().controlSize(.small)
                            } else {
                                Button {
                                    Task { await refreshOpenRouterModels() }
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                }
                                .buttonStyle(.borderless)
                                .help("Refresh OpenRouter models")
                                .accessibilityLabel("Refresh OpenRouter models")
                            }
                        }
                        .font(.caption)
                        Text(modelCatalog.statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } label: {
                    SettingRowLabel(title: "OpenCode model",
                                    subtitle: "Default for new OpenCode conversations")
                }
                LabeledContent {
                    TextField("", value: $store.agentDailyBudgetUSD,
                              format: .number.precision(.fractionLength(2)))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .multilineTextAlignment(.trailing)
                        .accessibilityLabel("Agent daily budget in US dollars")
                } label: {
                    SettingRowLabel(title: "Daily budget",
                                    subtitle: "Voice Flow stops new OpenCode requests at this total")
                }
            } header: {
                Text("Intelligence")
            } footer: {
                Text("Voice Flow reads context and output limits from OpenRouter and supplies them to OpenCode automatically. Automations pin their own model; the daily budget remains your cost guardrail.")
            }

            Section {
                Toggle(isOn: $store.assistantWakeEnabled) {
                    SettingRowLabel(title: "Wake the Assistant by voice",
                                    subtitle: "Start a normal dictation with the wake word to send it to the Assistant")
                }
                LabeledContent {
                    TextField("", text: $store.assistantWakeWord,
                              prompt: Text(DefaultAssistantWakeWord))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)
                        .multilineTextAlignment(.trailing)
                        .disabled(!store.assistantWakeEnabled)
                } label: {
                    SettingRowLabel(title: "Wake word")
                }
            } header: {
                Text("Voice wake")
            } footer: {
                Text("Say “\(displayedWakeWord), …” anywhere. Voice Flow strips the wake word and sends the rest to your active Assistant conversation instead of pasting it.")
            }

            Section {
                Toggle(isOn: $store.queueEnabled) {
                    SettingRowLabel(title: "Show the next queue",
                                    subtitle: "A small on-screen list of what you planned next. It resurfaces briefly at transition moments; when it's empty during active hours it stays up until you fill it.")
                }
            } header: {
                Text("Next queue")
            } footer: {
                Text("Tell your Assistant what to queue (“FLORA, add … to my queue”), or edit ~/.config/voice-flow/queue/queue.json directly — the file is the queue.")
            }

            Section {
                Toggle(isOn: $store.agentRunCommands) {
                    SettingRowLabel(title: "Run commands",
                                    subtitle: "Shell commands, scripts, and build tools. Off is enforced by the sandbox — the system refuses to start any program, rather than trusting the model not to try.")
                }
                Toggle(isOn: $store.agentReachNetwork) {
                    SettingRowLabel(title: "Reach the network",
                                    subtitle: "Web pages, search, and connected services. All traffic goes through Voice Flow, which records every destination. Off leaves no route out at all.")
                }
                Toggle(isOn: $store.assistantComputerUse) {
                    SettingRowLabel(title: "Control this Mac",
                                    subtitle: "Move the mouse, click, and type during a turn. Off keeps the Assistant to screenshots only.")
                }
            } header: {
                Text("What the Assistant can do")
            } footer: {
                Text("Turn these down when you're running a smaller model you trust less. Each one is enforced by the operating system, not by instructions the model could talk itself out of.")
            }

            Section {
                WorkspaceRootsEditor(roots: $store.agentWorkspaceRoots)
            } header: {
                Text("Folders the Assistant can change")
            } footer: {
                Text("The Assistant can read almost anywhere, but it can only create, edit, or delete inside these folders — enforced by the system, so a script it writes cannot reach past them either. Passwords, keys, and .env files stay unreadable even here.")
            }

            Section {
                ClaudeConnectionRow()
            } header: {
                Text("Claude Code")
            } footer: {
                Text("Capture shortcuts route from the conversation visibly open in the panel or pill. With no conversation open, Dictate pastes its text, Snapshot pastes a saved-image reference, and Continuous pastes its bundle prompt.")
            }

            Section("Advanced") {
                LabeledContent {
                    TextField("", text: $store.agentBaseURL, prompt: Text(DefaultAgentBaseURL))
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 260)
                        .multilineTextAlignment(.trailing)
                } label: {
                    SettingRowLabel(title: "API address",
                                    subtitle: "Only change this to use an OpenRouter-compatible server")
                }
            }
        }
        .formStyle(.grouped)
        .task {
            guard store.liveProbes else { return }
            await refreshOpenCodeStatus()
            await refreshClaudeStatus()
            await loadOpenRouterModels()
        }
        .onChange(of: store.agentBackend) { _ in
            guard store.liveProbes else { return }
            Task { await refreshClaudeStatus() }
        }
    }

    @MainActor
    private func refreshOpenCodeStatus() async {
        let status = await OpenCodeAgentRuntime().status()
        let version = status.version.map { " · v\($0)" } ?? ""
        switch status.health {
        case .healthy: openCodeStatus = "Healthy\(version)"
        case .starting: openCodeStatus = "Starting\(version)"
        case .degraded: openCodeStatus = "Degraded\(version)"
        case .crashed: openCodeStatus = "Crashed\(version)"
        case .versionMismatch: openCodeStatus = "Version mismatch\(version)"
        case .stopped: openCodeStatus = "Ready · starts on demand"
        }
    }

    private var catalogBaseURL: URL {
        let configured = store.agentBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(string: configured.isEmpty ? DefaultAgentBaseURL : configured)
            ?? URL(string: DefaultAgentBaseURL)!
    }

    /// Opening the tab: refetch when the snapshot has aged out, otherwise show
    /// what we already have. This view is built once at launch, so it cannot be
    /// the only thing keeping the catalog current.
    @MainActor
    private func loadOpenRouterModels() async {
        refreshingModels = true
        defer { refreshingModels = false }
        let fallbackIDs: Set<String> = [store.agentModel]
        if let refreshed = await OpenRouterModelCatalog.shared.refreshIfStale(
            baseURL: catalogBaseURL,
            apiKey: KeychainStore.shared.loadAgentAPIKey(),
            fallbackIDs: fallbackIDs) {
            modelCatalog = refreshed
        } else {
            modelCatalog = OpenRouterModelCatalog.shared.cachedResult(including: fallbackIDs)
        }
    }

    /// The ↻ button is the user saying "I know a model just dropped" — always
    /// go to the network, never to a cache.
    @MainActor
    private func refreshOpenRouterModels() async {
        refreshingModels = true
        defer { refreshingModels = false }
        modelCatalog = await OpenRouterModelCatalog.shared.refresh(
            baseURL: catalogBaseURL,
            apiKey: KeychainStore.shared.loadAgentAPIKey(),
            fallbackIDs: [store.agentModel])
    }
}

private struct WatcherSettingsView: View {
    @ObservedObject var store: SettingsStore
    @State private var cameras: [(id: String, name: String)] = []

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $store.workflowWatcherEnabled) {
                    SettingRowLabel(title: "Watch my workflow",
                                    subtitle: "An amber ring on the pill shows whenever it's recording")
                }
            } header: {
                Text("Screen Watcher")
            } footer: {
                Text("Logs the frontmost app, window title, and browser page every few seconds, plus a screenshot when the screen changed. Pauses while you're idle or the screen is locked. Everything stays on this Mac in ~/.config/voice-flow/watcher.")
            }

            Section {
                DailyFocusEditor()
            } header: {
                Text("Daily context")
            } footer: {
                Text("Shared with assistants and subsequent Watcher reviews. Save replaces the previous briefing; it expires at local midnight. Older context stays historical. This changes analysis guidance, not what the recorder captures.")
            }

            Section {
                Toggle(isOn: $store.watcherActionsEnabled) {
                    SettingRowLabel(title: "Record what I do, not just what's on screen",
                                    subtitle: "Typing, clicks, scrolls and shortcuts, as readable actions")
                }
            } footer: {
                Text("Turns raw input into one line per action \u{2014} \u{201C}typed \u{2026}\u{201D}, \u{201C}clicked\u{201D}, \u{201C}scrolled\u{201D} \u{2014} which is what tells reading a reply apart from writing one. Typed text is saved as written, except in terminals, password fields, password managers and short number entries, which are recorded as a length only. Takes effect immediately; turning it off stops the capture at once.")
            }

            Section("Capture") {
                HStack {
                    SettingRowLabel(title: "Tick interval",
                                    subtitle: "How often to sample the screen")
                    Spacer()
                    Slider(value: $store.watcherInterval, in: 2...15, step: 1)
                        .frame(width: 170)
                    Text("\(Int(store.watcherInterval)) s")
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
                HStack {
                    SettingRowLabel(title: "Pause when idle",
                                    subtitle: "Stop capturing after this much inactivity")
                    Spacer()
                    Slider(value: $store.watcherIdlePause, in: 30...300, step: 15)
                        .frame(width: 170)
                    Text("\(Int(store.watcherIdlePause)) s")
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
                HStack {
                    SettingRowLabel(title: "Keep history",
                                    subtitle: "Day folders older than this are deleted; reviews and the ledger are kept forever")
                    Spacer()
                    Slider(value: $store.watcherKeepDays, in: 7...90, step: 1)
                        .frame(width: 170)
                    Text("\(Int(store.watcherKeepDays)) d")
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
            }

            Section {
                Picker(selection: $store.watcherCameraId) {
                    Text("Off").tag("")
                    ForEach(cameras, id: \.id) { cam in
                        Text(cam.name).tag(cam.id)
                    }
                    if !store.watcherCameraId.isEmpty,
                       !cameras.contains(where: { $0.id == store.watcherCameraId }) {
                        Text("Disconnected camera").tag(store.watcherCameraId)
                    }
                } label: {
                    SettingRowLabel(title: "Body camera",
                                    subtitle: "One frame per tick from a camera pointed at you — posture, lighting, environment")
                }
                .onAppear { cameras = CameraGrabber.availableCameras() }
            } header: {
                Text("Camera")
            } footer: {
                Text("Connect any camera the Mac can see (a mirrorless over an HDMI capture dongle works best) and pick it here. Frames are deduped on motion, stored as cam-*.jpg next to the screen captures, and never leave this Mac. First use asks for camera permission.")
            }

            Section {
                LabeledContent {
                    Button("Run Now") { WatcherActions.runReviewNow() }
                } label: {
                    SettingRowLabel(title: "Nightly review",
                                    subtitle: "Claude Code reads the day's activity at 21:37 each night and suggests workflow optimizations (LaunchAgent com.voiceflow.watcher-analyze)")
                }
                LabeledContent {
                    HStack {
                        Button("Latest Review") { WatcherActions.openLatestReview() }
                        Button("Data Folder") { WatcherActions.openDataFolder() }
                    }
                } label: {
                    SettingRowLabel(title: "Files",
                                    subtitle: "Reviews, the observations ledger, and captured frames")
                }
            } header: {
                Text("Analysis")
            } footer: {
                Text("To stop the nightly review entirely: launchctl bootout gui/$UID ~/Library/LaunchAgents/com.voiceflow.watcher-analyze.plist")
            }
        }
        .formStyle(.grouped)
    }
}

private enum WatcherActions {
    static func runReviewNow() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["kickstart", "gui/\(getuid())/com.voiceflow.watcher-analyze"]
        try? proc.run()
    }

    static func openLatestReview() {
        let dir = WorkflowWatcher.baseDir.appendingPathComponent("reviews")
        let newest = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "md" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .first
        NSWorkspace.shared.open(newest ?? dir)
    }

    static func openDataFolder() {
        NSWorkspace.shared.open(WorkflowWatcher.baseDir)
    }
}

// Whether Claude Code has actually talked to the MCP server, plus the
// one-time registration command (the server is useless until it's run).
/// The granted-workspace list (VF-59). Paths are stored tilde-relative so the
/// list stays readable and portable; the sandbox expands them at launch.
private struct WorkspaceRootsEditor: View {
    @Binding var roots: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(roots.enumerated()), id: \.offset) { index, root in
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                    Text(root)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.head)
                    Spacer()
                    Button {
                        roots.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Stop letting the Assistant change this folder")
                }
            }
            if roots.isEmpty {
                Text("No folders granted — the Assistant can read, but cannot change anything.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Button {
                addRoot()
            } label: {
                Label("Add a folder…", systemImage: "plus")
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
    }

    private func addRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Grant"
        panel.message = "Choose a folder the Assistant may create, edit, and delete files in."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.standardizedFileURL.path
        let stored = path == home ? "~"
            : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count)
            : path
        guard !roots.contains(stored) else { return }
        roots.append(stored)
    }
}

private struct ClaudeConnectionRow: View {
    @State private var lastActivity: Date? = MCPServer.lastActivity
    @State private var copied = false
    private let refresh = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        LabeledContent {
            Button(copied ? "Copied" : "Copy Setup Command") {
                Desktop.pasteboard.clearContents()
                Desktop.pasteboard.setString(MCPServer.registerCommand, forType: .string)
                copied = true
            }
        } label: {
            SettingRowLabel(title: "Connection", subtitle: subtitle)
        }
        .onReceive(refresh) { _ in
            lastActivity = MCPServer.lastActivity
            copied = false
        }
    }

    private var subtitle: String {
        guard let lastActivity else {
            return "No requests from Claude Code since Voice Flow started. Register it once: copy the setup command and run it in Terminal."
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return "Connected — last request \(formatter.localizedString(for: lastActivity, relativeTo: Date()))"
    }
}

struct MicLevelThrottle {
    static let barCount = 8
    static let interval: TimeInterval = 1.0 / 15

    private(set) var bars = 0
    private var lastPublish: TimeInterval = -.infinity

    static func bars(for level: Float) -> Int {
        Int((min(1, max(0, level)) * Float(barCount)).rounded(.up))
    }

    mutating func accept(_ level: Float, at time: TimeInterval) -> Int? {
        let next = Self.bars(for: level)
        guard next != bars, time - lastPublish >= Self.interval else { return nil }
        bars = next
        lastPublish = time
        return next
    }
}

final class MicLevelMonitor: ObservableObject {
    @Published private(set) var bars = 0
    private var recorder: AudioRecorder?
    private var restart: Timer?
    var isRunning: Bool { recorder != nil }

    func start(microphone: String) {
        stop()
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        let recorder = AudioRecorder()
        self.recorder = recorder
        recorder.start(microphone: microphone)
        var throttle = MicLevelThrottle()
        recorder.tap { [weak self] chunk in
            let tail = chunk.suffix(3_200)
            let level = min(1, Float(AudioRecorder.peak(Data(tail))) / 12_000)
            guard let bars = throttle.accept(level, at: ProcessInfo.processInfo.systemUptime) else { return }
            DispatchQueue.main.async { self?.show(bars) }
        }
        restart = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            self?.start(microphone: microphone)
        }
    }

    func stop() {
        restart?.invalidate()
        restart = nil
        recorder?.cancel()
        recorder = nil
        show(0)
    }

    func show(_ next: Int) {
        guard next != bars else { return }
        bars = next
    }
}

struct MicLevelMeter: View {
    @ObservedObject var mic: MicLevelMonitor

    var body: some View { MicLevelBars(bars: mic.bars) }
}

struct MicLevelBars: View {
    let bars: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<MicLevelThrottle.barCount, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(nsColor: index < bars ? Theme.accent : Theme.text3.withAlphaComponent(0.5)))
                    .frame(width: 2.5, height: 4 + CGFloat(index) * 1.6)
            }
        }
        .frame(height: 16)
        .accessibilityElement()
        .accessibilityLabel("Microphone level")
        .accessibilityValue("\(bars * 100 / MicLevelThrottle.barCount) percent")
    }
}

enum PanelSettingsGroup: String, CaseIterable {
    case voice, flora, shortcuts, advanced

    var title: String {
        switch self {
        case .voice: return "Voice"
        case .flora: return "FLORA"
        case .shortcuts: return "Shortcuts"
        case .advanced: return "Advanced"
        }
    }
}

final class PanelSettingsState: ObservableObject {
    @Published var group: PanelSettingsGroup = .voice
    @Published var shown = 0
}

struct ShortcutAction: Equatable {
    let hotkey: SettingsStore.HotkeyKind
    let title: String
    let detail: String

    static let all: [ShortcutAction] = [
        ShortcutAction(hotkey: .dictate, title: "Dictate",
                       detail: "Hold and talk. Release pastes the words."),
        ShortcutAction(hotkey: .handsFree, title: "Dictate to Inbox",
                       detail: "Double-press to talk. The words stay in the Inbox."),
        ShortcutAction(hotkey: .snapshot, title: "Dictate + snapshot",
                       detail: "Hold and talk. The words arrive with a screenshot."),
        ShortcutAction(hotkey: .continuousCapture, title: "Record voice + frames",
                       detail: "Press to record your voice and a frame whenever the screen or a drawing changes. Press again to send."),
        ShortcutAction(hotkey: .tts, title: "Read aloud",
                       detail: "Reads the selected text. Press to pause, hold to stop."),
        ShortcutAction(hotkey: .annotate, title: "Draw on the screen",
                       detail: "Press to draw. Hold Dictate while drawing to talk, or press Record on the toolbar."),
    ]
}

private struct PanelSettingsRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 12) {
            Text(title).foregroundStyle(Color(nsColor: Theme.text))
            Spacer(minLength: 8)
            control
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
    }
}

/// A dark grouped card: an optional small caps title over rounded rows.
private struct SettingsCard<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(Color(nsColor: Theme.text3))
                    .padding(.leading, 4)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: Theme.surface)))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: Theme.border)))
        }
    }
}

private struct CardDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color(nsColor: Theme.border))
            .frame(height: 1)
            .padding(.leading, 12)
    }
}

private struct CardCaption: View {
    let text: String
    var color = Theme.text3

    var body: some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(Color(nsColor: color))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// How long the audio of finished dictations stays, the space it takes, and Delete all.
struct KeptAudioRows: View {
    enum Deletion: Equatable {
        case all
        case olderThan(days: Int)
    }

    @ObservedObject var store: SettingsStore
    @State var asking: Deletion?

    static func title(days: Int) -> String { days == 0 ? "Don't keep" : "\(days) days" }

    static func summary(_ recordings: [KeptRecording]) -> String {
        guard !recordings.isEmpty else { return "No recordings kept" }
        let size = ByteCountFormatter.string(fromByteCount: Int64(recordings.reduce(0) { $0 + $1.bytes }), countStyle: .file)
        return "\(count(recordings.count)) · \(size)"
    }

    private static func count(_ recordings: Int) -> String { recordings == 1 ? "1 recording" : "\(recordings) recordings" }

    private var question: String {
        guard case .olderThan(let days) = asking else {
            return "Delete \(Self.count(store.keptAudio.count))? The words stay."
        }
        return "Delete \(Self.count(KeptAudioStore.expired(days: days).count)) now? The words stay."
    }

    var body: some View {
        PanelSettingsRow(title: "Keep audio") {
            Picker("Keep audio", selection: Binding(get: { store.keepAudioDays }, set: pick)) {
                ForEach(Set(KeptAudioStore.dayChoices + [store.keepAudioDays]).sorted(), id: \.self) {
                    Text(Self.title(days: $0)).tag($0)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
        HStack(spacing: 8) {
            Text(asking == nil ? Self.summary(store.keptAudio) : question)
                .font(.system(size: 10.5))
                .foregroundStyle(Color(nsColor: asking == nil ? Theme.text3 : Theme.text))
            Spacer(minLength: 8)
            if asking != nil {
                Button("Cancel") { asking = nil }
                Button("Delete", role: .destructive, action: delete).tint(Color(nsColor: Theme.coral))
            } else if !store.keptAudio.isEmpty {
                Button("Delete all…") { asking = .all }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .onAppear { store.reloadKeptAudio() }
    }

    private func pick(_ days: Int) {
        if KeptAudioStore.expired(days: days).isEmpty { store.setKeepAudioDays(days) } else { asking = .olderThan(days: days) }
    }

    private func delete() {
        if case .olderThan(let days) = asking { store.setKeepAudioDays(days) } else { store.deleteKeptAudio() }
        asking = nil
    }
}

struct PanelSettingsView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject private var transcriptionModels = OpenRouterTranscriptionCatalog.shared
    @ObservedObject private var speechModels = OpenRouterSpeechCatalog.shared
    let mic: MicLevelMonitor
    @ObservedObject var state: PanelSettingsState
    let onOpenAdvanced: (AdvancedSurface) -> Void
    let onPairPhone: () -> Void
    @State private var mics: [(id: String, name: String)] = []
    @State private var codexModels: [String] = []
    @State private var claudeModels: [(value: String, label: String)] = []
    @State private var openRouterModels: [OpenRouterModel] = []

    /// Above this many voices the native menu becomes a tall scrolling menu, so
    /// the Voice row switches to the searchable list.
    static let searchableVoiceThreshold = 10

    private var dictationProviders: [DictationProvider] {
        store.provider == .local ? DictationProvider.allCases : [.openRouter, .soniox, .openai]
    }

    private var floraRuntime: AgentRuntimeKind { AgentRuntimeKind.fromBackendSetting(store.agentBackend) }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings section", selection: $state.group) {
                ForEach(PanelSettingsGroup.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 8)
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 16) {
                    switch state.group {
                    case .voice:
                        dictation
                        readAloud
                    case .flora: flora
                    case .shortcuts: shortcuts
                    case .advanced: advanced
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .id(state.group)
        }
        .font(.system(size: 12))
        .controlSize(.small)
        .tint(Color(nsColor: Theme.accent))
        .preferredColorScheme(.dark)
        .onAppear {
            mics = store.liveProbes ? AudioRecorder.availableMicrophones() : []
            loadModelChoices()
        }
        .onChange(of: store.agentBackend) { _ in loadModelChoices() }
        .onChange(of: store.agentModel) { _ in loadModelChoices() }
        .onChange(of: state.group) { _ in loadModelChoices() }
        .onChange(of: state.shown) { _ in loadModelChoices() }
        .onReceive(NotificationCenter.default.publisher(for: ClaudeModelCatalog.didChange)) { _ in
            loadModelChoices()
        }
        .onReceive(NotificationCenter.default.publisher(for: AudioRecorder.micListChanged)) { _ in
            mics = AudioRecorder.availableMicrophones()
        }
    }

    private func loadModelChoices() {
        switch floraRuntime {
        case .codex: codexModels = CodexModelCatalog.installedSlugs()
        case .claude: claudeModels = ClaudeModelCatalog.choices()
        case .opencode:
            openRouterModels = OpenRouterModelCatalog.shared.cachedResult(including: [store.agentModel]).models
        }
    }

    private var dictationChoices: [SpeechModel] { store.provider.choices(including: store.dictationModel) }

    private var dictation: some View {
        SettingsCard(title: "Dictation") {
            PanelSettingsRow(title: "Microphone") {
                MicLevelMeter(mic: mic)
                Picker("Microphone", selection: Binding(
                    get: { mics.contains(where: { $0.id == store.micDeviceUID }) ? store.micDeviceUID : "" },
                    set: { picked in
                        store.micDeviceUID = picked
                        store.micDeviceName = mics.first(where: { $0.id == picked })?.name ?? ""
                        if mic.isRunning { mic.start(microphone: picked) }
                    })) {
                    Text("System default").tag("")
                    ForEach(mics, id: \.id) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .frame(maxWidth: 190)
            }
            CardDivider()
            PanelSettingsRow(title: "Provider") {
                Picker("Provider", selection: $store.provider) {
                    ForEach(dictationProviders, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            if store.provider != .local {
                CardDivider()
                PanelSettingsRow(title: "Model") {
                    SearchablePicker(label: "Model", prompt: "Search models…",
                                     choices: SearchableChoice.models(dictationChoices, provider: store.provider),
                                     selection: Binding(get: { store.dictationModel.id }, set: store.setDictationModel),
                                     width: 240)
                        .task(id: store.provider) {
                            guard store.liveProbes, store.provider == .openRouter else { return }
                            await transcriptionModels.refreshIfStale()
                        }
                }
            }
            CardCaption(text: store.provider.liveCaption(modelCount: dictationChoices.count))
            CardDivider()
            PanelSettingsRow(title: "Vocabulary") {
                TextField("Vocabulary", text: $store.vocabularyText, prompt: Text("Names, jargon…"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
            }
            CardDivider()
            KeptAudioRows(store: store)
            if let missing = store.missingDictationKey {
                CardDivider()
                PanelKeyRow(account: missing, store: store)
            }
        }
    }

    static func readAloudModelCaption(modelCount: Int, supportsInstructions: Bool) -> String {
        let models = modelCount == 1 ? "1 OpenRouter model" : "\(modelCount) OpenRouter models"
        return supportsInstructions
            ? "\(models) · search “fast” for quicker starts"
            : "\(models) · speaking style isn't used by this model"
    }

    private var speechModelChoices: [SpeechModel] { store.speechProvider.choices(including: store.speechModel) }

    private var readAloud: some View {
        SettingsCard(title: "Read aloud") {
            PanelSettingsRow(title: "Provider") {
                Picker("Read aloud provider", selection: $store.speechProvider) {
                    ForEach(SpeechProvider.allCases, id: \.self) {
                        Text($0.label).tag($0)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            if store.speechProvider == .gemini {
                CardDivider()
                PanelSettingsRow(title: "Model") {
                    SearchablePicker(label: "Read aloud model", prompt: "Search speech models…",
                                     choices: SearchableChoice.speechModels(speechModelChoices),
                                     selection: Binding(get: { store.speechModel.id }, set: store.setSpeechModel),
                                     width: 240)
                        .task(id: store.speechProvider) {
                            guard store.liveProbes, store.speechProvider == .gemini else { return }
                            await speechModels.refreshIfStale()
                        }
                }
                CardCaption(text: Self.readAloudModelCaption(
                    modelCount: speechModelChoices.count,
                    supportsInstructions: store.speechModelSupportsInstructions))
            }
            CardDivider()
            PanelSettingsRow(title: "Voice") {
                let voices = store.speechVoices
                if voices.isEmpty {
                    Text("Model default")
                        .foregroundStyle(Color(nsColor: Theme.text3))
                } else if voices.count > Self.searchableVoiceThreshold {
                    SearchablePicker(label: "Voice", prompt: "Search voices…", choices: SearchableChoice.voices(voices),
                                     selection: Binding(get: { store.speechVoice }, set: { store.speechVoice = $0 }),
                                     width: 160)
                } else {
                    Picker("Voice", selection: Binding(get: { store.speechVoice }, set: { store.speechVoice = $0 })) {
                        ForEach(voices) { Text($0.label).tag($0.id) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 150)
                }
                Button("▶ Preview") { store.previewVoice() }
                    .disabled(!store.savedKeys.contains(store.speechProvider.keyAccount))
            }
            CardDivider()
            PanelSettingsRow(title: "Speed") {
                Slider(value: Binding(
                    get: { store.ttsSpeed },
                    set: { store.ttsSpeed = TTSRequest.snapSpeed($0) }
                ), in: TTSRequest.speedRange, step: 0.05)
                    .frame(maxWidth: 150)
                    .accessibilityLabel("Speaking speed")
                Button {
                    store.ttsSpeed = 1.0
                } label: {
                    Text(TTSRequest.formatSpeed(store.ttsSpeed))
                        .monospacedDigit()
                        .foregroundStyle(Color(nsColor: SpeechOutput.isUnityRate(store.ttsSpeed) ? Theme.text2 : Theme.accent))
                        .frame(width: 40, alignment: .trailing)
                }
                .buttonStyle(.plain)
                .help("Click to reset to 1.0× (cleanest audio)")
                .accessibilityLabel("Speaking speed \(TTSRequest.formatSpeed(store.ttsSpeed))")
            }
            if store.speechModelSupportsInstructions {
                CardDivider()
                PanelSettingsRow(title: "Style") {
                    Picker("Style", selection: Binding(
                        get: { TTSStylePresets.first { $0.instructions == store.ttsInstructions }?.title ?? "" },
                        set: { title in
                            if let preset = TTSStylePresets.first(where: { $0.title == title }) {
                                store.ttsInstructions = preset.instructions
                            }
                        })) {
                        Text("Your own").tag("")
                        ForEach(TTSStylePresets, id: \.title) { Text($0.title).tag($0.title) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 190)
                }
            }
            if !store.savedKeys.contains(store.speechProvider.keyAccount) {
                CardDivider()
                PanelKeyRow(account: store.speechProvider.keyAccount, store: store)
            }
        }
    }

    private var flora: some View {
        SettingsCard(title: "FLORA") {
            PanelSettingsRow(title: "Runtime") {
                Picker("Default runtime", selection: $store.agentBackend) {
                    Text("Codex").tag(AgentBackendCodex)
                    Text("Claude Code").tag(AgentBackendClaude)
                    Text("OpenCode").tag(AgentBackendOpenCode)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            CardDivider()
            PanelSettingsRow(title: "Model") { floraModel }
            CardDivider()
            PanelSettingsRow(title: "Effort") {
                Picker("Reasoning effort", selection: $store.agentReasoningEffort) {
                    ForEach(AgentReasoningEffort.choices, id: \.value) { Text($0.label).tag($0.value) }
                }
                .labelsHidden()
                .frame(maxWidth: 160)
            }
            CardDivider()
            PanelSettingsRow(title: "Voice replies") {
                Toggle("Voice replies", isOn: $store.voiceReplies).labelsHidden().toggleStyle(.switch)
            }
            CardDivider()
            PanelSettingsRow(title: "Wake by voice") {
                Toggle("Wake by voice", isOn: $store.assistantWakeEnabled).labelsHidden().toggleStyle(.switch)
            }
            CardDivider()
            PanelSettingsRow(title: "Wake word") {
                TextField("Wake word", text: $store.assistantWakeWord, prompt: Text(DefaultAssistantWakeWord))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 140)
                    .disabled(!store.assistantWakeEnabled)
            }
        }
    }

    @ViewBuilder private var floraModel: some View {
        switch floraRuntime {
        case .codex:
            Picker("FLORA model", selection: $store.codexModel) {
                Text("Codex default").tag("")
                ForEach(codexModels, id: \.self) { Text($0).tag($0) }
                if !store.codexModel.isEmpty, !codexModels.contains(store.codexModel) {
                    Text(store.codexModel).tag(store.codexModel)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 190)
        case .claude:
            Picker("FLORA model", selection: $store.claudeCodeModel) {
                Text("Claude default").tag("")
                ForEach(claudeModels, id: \.value) { Text($0.label).tag($0.value) }
                if !store.claudeCodeModel.isEmpty,
                   !claudeModels.contains(where: { $0.value == store.claudeCodeModel }) {
                    Text(store.claudeCodeModel).tag(store.claudeCodeModel)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 190)
        case .opencode:
            OpenRouterModelPicker(
                selection: $store.agentModel,
                models: openRouterModels)
                .frame(maxWidth: 220, minHeight: 22)
        }
    }

    private var shortcuts: some View {
        Group {
            SettingsCard(title: "Keyboard shortcuts") {
                ForEach(Array(ShortcutAction.all.enumerated()), id: \.element.title) { index, action in
                    if index > 0 { CardDivider() }
                    PanelShortcutRow(action: action, spec: store.hotkeySpec(action.hotkey)) {
                        store.setHotkey(action.hotkey, $0)
                    }
                }
            }
            SettingsCard(title: "Phone") {
                PanelSettingsRow(title: "Phone Sync") {
                    Button("Pair Phone") { onPairPhone() }
                }
            }
        }
    }

    private var advanced: some View {
        SettingsCard {
            ForEach(Array(AdvancedSurface.allCases.enumerated()), id: \.element) { index, surface in
                if index > 0 { CardDivider() }
                Button {
                    onOpenAdvanced(surface)
                } label: {
                    HStack {
                        Text(surface.title).foregroundStyle(Color(nsColor: Theme.text))
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Color(nsColor: Theme.text3))
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(surface.title)")
            }
        }
    }
}

private struct PanelKeyRow: View {
    let account: APIKeyAccount
    @ObservedObject var store: SettingsStore

    var body: some View {
        let draft = store.keyDraft(account)
        PanelSettingsRow(title: "\(account.service) key") {
            SecureField("\(account.service) API key", text: draft, prompt: Text(account.placeholder))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 190)
                .onSubmit { store.saveKey(account) }
            Button("Save") { store.saveKey(account) }
                .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        if let message = store.keyMessages[account] {
            CardCaption(text: message, color: Theme.coral)
        }
    }
}

private struct PanelShortcutRow: View {
    let action: ShortcutAction
    let spec: HotkeySpec
    let onChange: (HotkeySpec) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title).foregroundStyle(Color(nsColor: Theme.text))
                Text(action.detail)
                    .font(.caption)
                    .foregroundStyle(Color(nsColor: Theme.text3))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            KeyRecorderView(spec: spec, onChange: onChange).frame(width: 120)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct AdvancedSettingsPage<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        content
            .scrollContentBackground(.hidden)
            .tint(Color(nsColor: Theme.accent))
            .preferredColorScheme(.dark)
    }
}

final class SettingsPanelController {
    var onHotkeyChanged: ((HotkeySpec) -> Void)? { didSet { store.onHotkeyChanged = onHotkeyChanged } }
    var onHandsFreeHotkeyChanged: ((HotkeySpec) -> Void)? { didSet { store.onHandsFreeHotkeyChanged = onHandsFreeHotkeyChanged } }
    var onTTSHotkeyChanged: ((HotkeySpec) -> Void)? { didSet { store.onTTSHotkeyChanged = onTTSHotkeyChanged } }
    var onContinuousCaptureHotkeyChanged: ((HotkeySpec) -> Void)? { didSet { store.onContinuousCaptureHotkeyChanged = onContinuousCaptureHotkeyChanged } }
    var onSnapshotHotkeyChanged: ((HotkeySpec) -> Void)? { didSet { store.onSnapshotHotkeyChanged = onSnapshotHotkeyChanged } }
    var onAnnotateHotkeyChanged: ((HotkeySpec) -> Void)? { didSet { store.onAnnotateHotkeyChanged = onAnnotateHotkeyChanged } }
    var onSettingsChanged: (() -> Void)? { didSet { store.onSettingsChanged = onSettingsChanged } }
    var onPreviewVoice: ((String) -> Void)? { didSet { store.onPreviewVoice = onPreviewVoice } }
    var onKeptAudioChanged: (() -> Void)? { didSet { store.onKeptAudioChanged = onKeptAudioChanged } }
    var onOpenAdvanced: ((AdvancedSurface) -> Void)?
    var onPairPhone: (() -> Void)?

    let store: SettingsStore
    let mic = MicLevelMonitor()
    let state = PanelSettingsState()
    private let liveMicLevel: Bool
    private(set) lazy var view: NSView = Self.host(PanelSettingsView(
        store: store, mic: mic, state: state,
        onOpenAdvanced: { [weak self] in self?.onOpenAdvanced?($0) },
        onPairPhone: { [weak self] in self?.onPairPhone?() }))

    /// The panel pins every page to its fixed size with constraints. A hosting
    /// view that also sizes itself to its SwiftUI content fights those
    /// constraints, so it only fills the frame it is given.
    static func host<Content: View>(_ root: Content) -> NSHostingView<Content> {
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        return host
    }

    init(liveProbes: Bool = true) {
        store = SettingsStore(liveProbes: liveProbes)
        liveMicLevel = liveProbes
    }

    func setVisible(_ visible: Bool) {
        if visible {
            store.reloadAssistantSettings()
            store.reloadVoiceSettings()
            store.reloadKeptAudio()
            state.shown += 1
            if liveMicLevel { mic.start(microphone: store.micDeviceUID) }
        } else {
            mic.stop()
        }
    }

    func page(_ surface: AdvancedSurface) -> NSView? {
        switch surface {
        case .runtimes: return Self.host(AdvancedSettingsPage { AssistantSettingsView(store: store) })
        case .dictation: return Self.host(AdvancedSettingsPage { DictationSettingsView(store: store) })
        case .readAloud: return Self.host(AdvancedSettingsPage { VoiceSettingsView(store: store) })
        case .watcher: return Self.host(AdvancedSettingsPage { WatcherSettingsView(store: store) })
        case .sync: return Self.host(AdvancedSettingsPage { CloudSyncSettingsView() })
        case .assistants, .automations, .sources, .queue: return nil
        }
    }

#if VOICE_FLOW_QA
    func qaSelectModel(id: String, in root: NSView) -> Bool {
        guard let combo = qaDescendants(of: root).compactMap({ $0 as? OpenRouterModelComboBox }).first else { return false }
        return combo.selectModel(id: id)
    }

    func qaAssistantState(in root: NSView) -> [String: Any] {
        let views = qaDescendants(of: root)
        let combo = views.compactMap { $0 as? OpenRouterModelComboBox }.first
        return [
            "model_accessibility_label": combo?.accessibilityLabel() ?? "",
            "model_text": combo?.stringValue ?? "",
            "model_count": combo?.allModels.count ?? 0,
            "model_width": Int(combo?.bounds.width ?? 0),
            "default_model": UserSettings.shared.agentModel,
            "visible_text": views.compactMap { ($0 as? NSTextField)?.stringValue },
        ]
    }

    private func qaDescendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(qaDescendants(of:))
    }
#endif
}


// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Permissions Window — friendly onboarding checklist
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

struct PermissionViewState {
    let statusText: String
    let statusColor: NSColor
    let actionTitle: String
    let actionEnabled: Bool

    var isGranted: Bool { !actionEnabled && actionTitle == "Granted" }
}

final class PermissionsStore: ObservableObject {
    @Published var microphone: PermissionViewState?
    @Published var screenCapture: PermissionViewState?
    @Published var accessibility: PermissionViewState?
    @Published var allGranted = false

    var onRequestMicrophone: (() -> Void)?
    var onRequestScreenCapture: (() -> Void)?
    var onRequestAccessibility: (() -> Void)?
    var onDone: (() -> Void)?
}

private struct PermissionRowView: View {
    let symbol: String
    let title: String
    let detail: String
    let state: PermissionViewState?
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 34, height: 34)
                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let state, !state.isGranted, state.statusText.count > 24 {
                    Text(state.statusText)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 12)

            if let state {
                if state.isGranted {
                    Label("Allowed", systemImage: "checkmark.circle.fill")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.green)
                        .labelStyle(.titleAndIcon)
                } else {
                    Button(state.actionTitle == "Request" ? "Allow…" : state.actionTitle, action: action)
                        .disabled(!state.actionEnabled)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct PermissionsView: View {
    @ObservedObject var store: PermissionsStore

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                Text(store.allGranted ? "You're all set" : "Let Voice Flow work with your Mac")
                    .font(.title2.weight(.semibold))
                Text(store.allGranted
                     ? "Voice Flow has everything it needs. You can close this window."
                     : "Voice Flow needs three macOS permissions. Click Allow for each one and confirm in the system dialog — this only happens once.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 400)
            }
            .padding(.top, 28)
            .padding(.bottom, 20)

            VStack(spacing: 0) {
                PermissionRowView(
                    symbol: "mic.fill",
                    title: "Microphone",
                    detail: "Hear you when you dictate or talk to the assistant",
                    state: store.microphone,
                    action: { store.onRequestMicrophone?() }
                )
                Divider()
                PermissionRowView(
                    symbol: "rectangle.inset.filled.badge.record",
                    title: "Screen Recording",
                    detail: "Let the assistant see your screen when you ask about it",
                    state: store.screenCapture,
                    action: { store.onRequestScreenCapture?() }
                )
                Divider()
                PermissionRowView(
                    symbol: "accessibility",
                    title: "Accessibility",
                    detail: "Enables keyboard shortcuts and lets dictation type for you",
                    state: store.accessibility,
                    action: { store.onRequestAccessibility?() }
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 24)

            Spacer(minLength: 16)

            HStack {
                Text("Statuses update automatically.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
                if store.allGranted {
                    Button("Done") { store.onDone?() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 18)
        }
        .frame(width: 560)
    }
}

class PermissionsWindowController: NSWindowController, NSWindowDelegate {
    var onRequestMicrophone: (() -> Void)? { didSet { store.onRequestMicrophone = onRequestMicrophone } }
    var onRequestScreenCapture: (() -> Void)? { didSet { store.onRequestScreenCapture = onRequestScreenCapture } }
    var onRequestAccessibility: (() -> Void)? { didSet { store.onRequestAccessibility = onRequestAccessibility } }
    var onRefresh: (() -> Void)?
    var onWindowClosed: (() -> Void)?

    private let store = PermissionsStore()
    private var refreshTimer: Timer?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 460),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Permissions"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        store.onDone = { [weak self] in self?.window?.performClose(nil) }
        window.contentViewController = NSHostingController(rootView: PermissionsView(store: store))
        window.center()
    }
    required init?(coder: NSCoder) { fatalError() }

    func present() {
        window?.orderFront(nil)
        Desktop.focus(window)
        startAutoRefresh()
    }

    func update(
        microphone: PermissionViewState,
        screenCapture: PermissionViewState,
        accessibility: PermissionViewState,
        allGranted: Bool
    ) {
        store.microphone = microphone
        store.screenCapture = screenCapture
        store.accessibility = accessibility
        store.allGranted = allGranted
    }

    private func startAutoRefresh() {
        guard refreshTimer == nil else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.onRefresh?()
        }
    }

    private func stopAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        stopAutoRefresh()
        sender.orderOut(nil)
        onWindowClosed?()
        return false
    }
}
