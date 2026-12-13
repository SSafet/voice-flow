import Cocoa
import Combine
import SwiftUI

func runSettingsTests() {
    expect(PanelSettingsGroup.allCases.map(\.title) == ["Voice", "FLORA", "Shortcuts", "Advanced"],
           "Settings opens with one row of four sections")
    let state = PanelSettingsState()
    expect(state.group == .voice, "Settings opens on Voice")

    let kinds: [SettingsStore.HotkeyKind] = ShortcutAction.all.map(\.hotkey)
    expect(ShortcutAction.all.map(\.title) == ["Dictate", "Dictate to Inbox", "Dictate + snapshot",
                                               "Record voice + frames", "Read aloud", "Draw on the screen"],
           "Shortcuts lists all six actions, got \(ShortcutAction.all.map(\.title))")
    expect(Set(kinds.map { "\($0)" }).count == 6, "each shortcut row edits a different hotkey")
    expect(ShortcutAction.all.allSatisfy { !$0.detail.isEmpty && $0.detail.count < 120 },
           "every shortcut explains what it does in one line")

    let settings = SettingsPanelController(liveProbes: false)
    let store = settings.store
    let custom = HotkeySpec(keyCode: 19, modifiers: [.maskControl, .maskShift], label: "⌃⇧2")
    store.setHotkey(.continuousCapture, custom)
    expect(store.hotkeySpec(.continuousCapture).label == "⌃⇧2", "the Shortcuts row shows the configured keys")

    var throttle = MicLevelThrottle()
    var published: [Int] = []
    for frame in 0..<50 {
        let level: Float = frame % 2 == 0 ? 0.9 : 0.1
        if let bars = throttle.accept(level, at: Double(frame) / 50) { published.append(bars) }
    }
    expect(published.count <= 16, "a 50 Hz mic publishes at most 15 times a second, got \(published.count)")
    var steady = MicLevelThrottle()
    let steadyPublishes = (0..<50).compactMap { steady.accept(0.5, at: Double($0) / 50) }
    expect(steadyPublishes == [4], "a steady voice publishes the meter once, got \(steadyPublishes)")
    expect(MicLevelThrottle.bars(for: 0) == 0 && MicLevelThrottle.bars(for: 1) == 8,
           "the meter runs from no bars to all eight")

    let mic = MicLevelMonitor()
    var changes = 0
    let watch = mic.objectWillChange.sink { changes += 1 }
    mic.show(3); mic.show(3); mic.show(5)
    expect(changes == 2 && mic.bars == 5, "the mic meter redraws only when its bar count changes")
    watch.cancel()

    let view = PanelSettingsView(store: store, mic: mic, state: state, onOpenAdvanced: { _ in }, onPairPhone: {})
    let observed = Mirror(reflecting: view).children.first { $0.label == "mic" }.map { "\(type(of: $0.value))" }
    expect(observed == "MicLevelMonitor",
           "the Settings form must not observe the mic level, so mic ticks never rebuild it (got \(observed ?? "nil"))")

    let toolbar = AnnotationToolbar()
    var recordTaps = 0
    toolbar.onRecord = { recordTaps += 1 }
    toolbar.recordShortcutLabel = "⌃⇧2"
    toolbar.prepare()
    expect(toolbar.recordTitle == "● Record" && toolbar.recordEnabled, "the draw toolbar offers Record when idle")
    toolbar.setRecording(badge: RecordingStatus.voiceAndFrames(3).badge, stoppable: true)
    expect(toolbar.recordTitle == "■ REC · 3 frames" && toolbar.recordEnabled,
           "the draw toolbar shows live frames and stops on click (got \(toolbar.recordTitle))")
    toolbar.setRecording(badge: RecordingStatus.voice.badge, stoppable: false)
    expect(toolbar.recordTitle == "● REC · voice" && !toolbar.recordEnabled,
           "a held dictation shows on the toolbar and cannot be stopped from it")
    toolbar.setRecording(badge: nil, stoppable: true)
    if let button = descendantButtons(of: toolbar.contentView).first(where: { $0.title == "● Record" }) {
        button.performClick(nil)
    }
    expect(recordTaps == 1, "Record on the toolbar reaches the continuous capture toggle")
    runSettingsScrollTest()
    runModelSearchTests(store: store)
    print("PASS: settings sections, shortcuts, mic meter isolation, draw toolbar recording status, "
          + "scrolling, model search")
}

/// Hosts the real Settings view in the panel's 440x440 frame and drives it
/// with scroll-wheel events, down to the bottom and back up to the top.
private func runSettingsScrollTest() {
    let settings = SettingsPanelController(liveProbes: false)
    let size = PanelGeometry.size(for: .settings)
    expect(size == CGSize(width: 440, height: 440), "Settings opens in a 440x440 panel (got \(size))")
    // SwiftUI applies wheel scrolling on the display's refresh, so the window
    // sits on a real display, fully transparent and click-through.
    let origin = NSScreen.screens.first?.visibleFrame.origin ?? .zero
    let window = NSWindow(contentRect: NSRect(origin: origin, size: size),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    let container = NSView(frame: NSRect(origin: .zero, size: size))
    window.contentView = container
    let host = settings.view
    host.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(host)
    NSLayoutConstraint.activate([
        host.topAnchor.constraint(equalTo: container.topAnchor),
        host.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
    ])
    expect((host as? NSHostingView<PanelSettingsView>)?.sizingOptions == [],
           "the Settings hosting view fills the panel instead of sizing itself to its content")
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    let displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0

    for group in PanelSettingsGroup.allCases {
        settings.state.group = group
        pump(0.15)
        container.layoutSubtreeIfNeeded()
        expect(host.frame.size == size, "the \(group.title) page keeps the panel's fixed size (got \(host.frame.size))")
        guard group == .voice || group == .shortcuts else { continue }
        guard let scroll = descendants(of: host).compactMap({ $0 as? NSScrollView }).first,
              let document = scroll.documentView else {
            expect(false, "the \(group.title) page scrolls in a real scroll view")
            return
        }
        expect(!descendants(of: host).contains { "\(type(of: $0))".contains("CollectionView")
                                                 || "\(type(of: $0))".contains("TableView") },
               "the \(group.title) page is a plain scroll view, not a grouped Form list")
        let clip = scroll.contentView
        let visible = clip.bounds.height
        let height = document.frame.height
        expect(height > visible + 40,
               "the \(group.title) page is taller than the panel, so the test really scrolls (\(height) vs \(visible))")
        let bottom = height - visible
        func spin(_ lines: Int32) -> [CGFloat] {
            (0..<40).map { _ in
                if displayAsleep {
                    // No display refresh while the display sleeps: move the clip
                    // view by the same step through its own bounds clamp, which
                    // the wheel path uses too.
                    var target = clip.bounds
                    target.origin.y -= CGFloat(lines) * 10
                    clip.scroll(to: clip.constrainBoundsRect(target).origin)
                    scroll.reflectScrolledClipView(clip)
                } else {
                    scroll.scrollWheel(with: wheel(lines))
                }
                pump(0.01)
                return clip.bounds.origin.y
            }
        }
        if displayAsleep { print("note: display asleep, Settings scroll test moves the clip view directly") }
        var offsets = spin(-3)
        expect(offsets.allSatisfy { $0 >= -0.5 && $0 <= bottom + 0.5 },
               "scrolling down never passes the last row (max \(offsets.max() ?? 0), bottom \(bottom))")
        expect(abs(clip.bounds.origin.y - bottom) < 1,
               "scrolling down reaches the last row of \(group.title) (at \(clip.bounds.origin.y), bottom \(bottom))")
        offsets = spin(3)
        expect(offsets.allSatisfy { $0 >= -0.5 && $0 <= bottom + 0.5 },
               "scrolling up stays inside the page (min \(offsets.min() ?? 0))")
        expect(abs(clip.bounds.origin.y) < 1,
               "scrolling up reaches the top of \(group.title) again (at \(clip.bounds.origin.y))")
        expect(abs(document.frame.height - height) < 1,
               "scrolling does not grow the \(group.title) page (\(height) then \(document.frame.height))")
    }
    window.contentView = nil
}

private func runModelSearchTests(store: SettingsStore) {
    let catalog = [
        ("openai/gpt-transcribe", "OpenAI: GPT Transcribe", 0.0045),
        ("nvidia/nemotron-3.5-asr-streaming-multilingual-0.6b", "NVIDIA: Nemotron 3.5 ASR Streaming Multilingual 0.6B", 0.0001995),
        ("fish-audio/transcribe-2-pro:free", "Fish Audio: Transcribe 2 Pro (free)", 0),
        ("deepgram/nova-3", "Deepgram: Nova-3", 0.0043),
        ("google/chirp-3", "Google: Chirp 3", 0.016),
    ].map { SpeechModel(id: $0.0, label: $0.1, streams: true, dollarsPerMinute: $0.2) }
    let choices = SearchableChoice.models(catalog, provider: .openRouter)
    expect(choices.first?.id == OpenRouterTranscriptionCatalog.defaultModel, "the default model stays first")
    expect(SearchableChoice.filter(choices, query: "").count == catalog.count, "an empty search shows every model")
    expect(SearchableChoice.filter(choices, query: "streaming").map(\.id)
              == ["nvidia/nemotron-3.5-asr-streaming-multilingual-0.6b"],
           "searching streaming finds the Nemotron streaming model")
    expect(SearchableChoice.filter(choices, query: "free").map(\.id) == ["fish-audio/transcribe-2-pro:free"],
           "searching free finds the free model, got \(SearchableChoice.filter(choices, query: "free").map(\.id))")
    expect(SearchableChoice.filter(choices, query: "  NOVA  ").map(\.id) == ["deepgram/nova-3"],
           "search ignores case and surrounding spaces")
    expect(SearchableChoice.filter(choices, query: "google chirp").map(\.id) == ["google/chirp-3"],
           "every search word must match")
    expect(SearchableChoice.filter(choices, query: "deepgram/").count == 1, "search matches the model id")
    expect(SearchableChoice.filter(choices, query: "zzz").isEmpty, "an unknown word finds nothing")
    expect(choices.allSatisfy { $0.tag == "live" }, "OpenRouter rows carry the live tag")
    expect(SearchableChoice.models(DictationProvider.soniox.models, provider: .soniox).first?.tag == "WebSocket",
           "the Soniox row carries the WebSocket tag")
    expect(SearchableChoice.models(DictationProvider.openai.models, provider: .openai).allSatisfy { $0.tag == nil },
           "OpenAI rows carry no live tag")

    expect(DictationProvider.openRouter.liveCaption(modelCount: 37)
              == "Sends pieces live while you speak · 37 models (WebSocket streaming is under Soniox)",
           "the OpenRouter caption says words are sent live")
    expect(DictationProvider.soniox.liveCaption(modelCount: 1) == "Real-time WebSocket streaming (Real-time v6)",
           "the Soniox caption names the WebSocket stream")
    expect(DictationProvider.openai.liveCaption(modelCount: 2) == "Uploads whole recording on release",
           "the OpenAI caption says the recording uploads on release")
    expect(DictationProvider.local.liveCaption(modelCount: 1) == "Runs on this Mac (no network)",
           "the on-device caption says no network")

    let gemini = SearchableChoice.voices(SpeechProvider.gemini.voices)
    expect(SpeechProvider.gemini.voices.count > PanelSettingsView.searchableVoiceThreshold,
           "Gemini's long voice list uses the searchable list")
    expect(SpeechProvider.openai.voices.count <= PanelSettingsView.searchableVoiceThreshold,
           "OpenAI's short voice list keeps the native menu")
    expect(SearchableChoice.filter(gemini, query: "breezy").map(\.id) == ["Aoede"],
           "voice search matches the voice character")

    let speechChoices = SearchableChoice.speechModels(OpenRouterSpeechCatalog.models(OpenRouterSpeechCatalog.builtIn))
    expect(speechChoices.first?.id == OpenRouterSpeechCatalog.defaultModel,
           "the default read-aloud model stays first")
    expect(SearchableChoice.filter(speechChoices, query: "fast").contains { $0.id == "elevenlabs/eleven-flash-v2.5" },
           "searching fast finds low-latency OpenRouter speech models")
    expect(SearchableChoice.filter(speechChoices, query: "kokoro").map(\.id) == ["hexgrad/kokoro-82m"],
           "searching speech models matches Kokoro")

    let previousSpeechProvider = store.speechProvider
    let previousSpeechModel = store.geminiSpeechModel
    let previousSpeechVoice = store.geminiSpeechVoice
    let previousSpeechVoices = store.openRouterSpeechVoices
    store.speechProvider = .gemini
    store.openRouterSpeechVoices = [:]
    store.geminiSpeechModel = "google/gemini-3.8-flash-tts"
    store.geminiSpeechVoice = "Puck"
    store.setSpeechModel("elevenlabs/eleven-flash-v2.5")
    expect(store.speechVoices.contains { $0.id == "george" } && !store.speechVoices.contains { $0.id == "Puck" },
           "switching read-aloud model updates the voice list to that model's voices")
    expect(store.speechVoice == "george", "switching to ElevenLabs selects its default voice")
    expect(!store.speechModelSupportsInstructions, "ElevenLabs hides speaking style")
    store.speechVoice = "sarah"
    store.setSpeechModel("google/gemini-3.8-flash-tts")
    expect(store.speechVoice == "Puck", "switching back to Gemini preserves a pre-existing Gemini voice")
    expect(store.speechModelSupportsInstructions, "Gemini supports speaking style")
    store.setSpeechModel("elevenlabs/eleven-flash-v2.5")
    expect(store.speechVoice == "sarah", "switching back to ElevenLabs remembers the ElevenLabs voice")
    store.speechProvider = previousSpeechProvider
    store.openRouterSpeechVoices = previousSpeechVoices
    store.geminiSpeechModel = previousSpeechModel
    store.geminiSpeechVoice = previousSpeechVoice

    expect(TTSRequest.formatSpeed(1.0) == "1.0×" && TTSRequest.formatSpeed(0.95000000000000007) == "0.95×",
           "0.95 never displays misleadingly as 1.0×")
    expect(TTSRequest.snapSpeed(0.99999999) == 1.0 && TTSRequest.snapSpeed(1.05) == 1.05,
           "speed snaps cleanly to exact 0.05 steps including 1.0")
    expect(PanelSettingsView.readAloudModelCaption(modelCount: 46, supportsInstructions: true).contains("46 OpenRouter models"),
           "read-aloud model caption shows the catalog count")

    var picked: String?
    let list = SearchablePickerList(prompt: "Search models…", choices: choices, selection: choices[0].id,
                                    query: "streaming") { picked = $0 }
    let host = NSHostingView(rootView: list)
    host.frame = NSRect(origin: .zero, size: CGSize(width: 600, height: 900))
    host.layoutSubtreeIfNeeded()
    expect(host.fittingSize == SearchablePicker.popoverSize,
           "the model list keeps its fixed 330x300 size whatever the room (got \(host.fittingSize))")
    let all = NSHostingView(rootView: SearchablePickerList(prompt: "", choices: choices + choices.map {
        SearchableChoice(id: $0.id + "-copy", title: $0.title, detail: $0.detail, tag: $0.tag)
    } + (0..<30).map { SearchableChoice(id: "extra-\($0)", title: "Extra model \($0)") },
        selection: "", onPick: { _ in }))
    all.layoutSubtreeIfNeeded()
    expect(all.fittingSize == SearchablePicker.popoverSize, "a 40-model list keeps the same fixed size")
    let before = store.dictationModel.id
    let binding = Binding(get: { store.dictationModel.id }, set: store.setDictationModel)
    store.provider = .openRouter
    binding.wrappedValue = "nvidia/nemotron-3.5-asr-streaming-multilingual-0.6b"
    expect(store.dictationModels[DictationProvider.openRouter.rawValue]
              == "nvidia/nemotron-3.5-asr-streaming-multilingual-0.6b",
           "picking a row stores the model for the provider")
    list.onPick("nvidia/nemotron-3.5-asr-streaming-multilingual-0.6b")
    expect(picked == "nvidia/nemotron-3.5-asr-streaming-multilingual-0.6b", "a row click reports its model id")
    binding.wrappedValue = before
}

private func wheel(_ lines: Int32) -> NSEvent {
    let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)!
    return NSEvent(cgEvent: event)!
}

private func pump(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

private func descendants(of view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap { descendants(of: $0) }
}

private func descendantButtons(of view: NSView?) -> [NSButton] {
    guard let view else { return [] }
    return ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { descendantButtons(of: $0) }
}
