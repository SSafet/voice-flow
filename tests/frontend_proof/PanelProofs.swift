import Cocoa
import SwiftUI

final class ProofAgentsSource: AgentsDataSource {
    var sessions: [AgentSessionRow] = []
    var threads: [String: AgentThreadDetail] = [:]

    func agentSessionRows() -> [AgentSessionRow] { sessions }
    func agentThreadDetail(for id: AgentsThreadID) -> AgentThreadDetail? { threads[id.value] }
    func activateThread(_ id: AgentsThreadID) -> Bool { true }
    func markThreadSeen(_ id: AgentsThreadID) {}
    func sendMessage(toThread id: AgentsThreadID, text: String, attachments: [String]) throws {}
    func speakThread(_ id: AgentsThreadID) {}
    func completeThread(_ id: AgentsThreadID) throws {}
    func reopenThread(_ id: AgentsThreadID) throws {}
    func deleteThread(_ id: AgentsThreadID) throws {}
    func agentAssistantRows() -> [AgentAssistantRow] { [] }
    func agentSystemAgentRows() -> [AgentSystemAgentRow] { [] }
    func updateAgentSystemAgent(kind: String, model: String, effort: String?, instructions: String?) throws {}
    func resetAgentSystemAgent(kind: String) throws {}
    func testAgentSystemAgent(kind: String, completion: @escaping (String) -> Void) {}
    func agentJobRows() -> [AgentJobRow] { [] }
    func agentAutomationModels() -> [OpenRouterModel] { [] }
    func refreshAgentAutomationModels(completion: @escaping ([OpenRouterModel]) -> Void) {}
    func agentAutomationDefaults() -> AgentAutomationDefaults { AgentAutomationDefaults(runtime: .codex, modelID: "") }
    func createAgentAutomation(_ draft: AgentAutomationDraft) throws -> String { throw ProofSourceError.unsupported }
    func updateAgentAutomation(id: String, draft: AgentAutomationDraft) throws {}
    func duplicateAgentAutomation(id: String) throws -> String { throw ProofSourceError.unsupported }
    func deleteAgentAutomation(id: String) throws {}
    func runAgentJob(_ jobId: String) {}
    func cancelAgentJob(_ jobId: String) {}
    func setAgentJob(_ jobId: String, enabled: Bool) {}
    func assistantWorkspace(slug: String) throws -> AssistantWorkspaceSnapshot { throw ProofSourceError.unsupported }
    func createAgentAssistant(_ draft: AssistantDraft) throws -> String { throw ProofSourceError.unsupported }
    func duplicateAgentAssistant(slug: String, name: String) throws -> String { throw ProofSourceError.unsupported }
    func updateAgentAssistant(slug: String, draft: AssistantDraft, expectedRevision: String) throws {}
    func updateAgentAssistantMemory(slug: String, kind: String, content: String,
                                    expectedRevision: String) throws -> AgentMemoryDocument {
        throw ProofSourceError.unsupported
    }
    func createAgentAssistantConversation(slug: String) throws -> String { throw ProofSourceError.unsupported }
    func deleteAgentAssistant(slug: String) throws -> AssistantDeletionOutcome { throw ProofSourceError.unsupported }

    func addChat(_ id: String, _ title: String, minutesAgo: Double, unread: Bool = false,
                 running: Bool = false, pendingAsk: Bool = false, kind: AgentSessionKind = .assistant) {
        sessions.append(AgentSessionRow(
            id: id, kind: kind, name: title, preview: "", time: "",
            updatedAt: Date().addingTimeInterval(-minutesAgo * 60), owner: kind == .assistant ? "FLORA" : "Claude",
            unread: unread, pendingAsk: pendingAsk, live: kind == .mcp, running: running,
            archived: false, completed: false, ghost: false))
    }
}

enum ProofSourceError: Error { case unsupported }

func sampleFloraSource() -> ProofAgentsSource {
    let source = ProofAgentsSource()
    source.addChat("plan-demo", "Plan the Thursday product demo", minutesAgo: 2, unread: true)
    source.addChat("groceries", "Weekly grocery list for the family", minutesAgo: 6, running: true)
    source.addChat("mcp-build", "Claude #3 build session", minutesAgo: 1, unread: true, kind: .mcp)
    source.addChat("onboarding", "Rewrite the onboarding email", minutesAgo: 75)
    source.addChat("desks", "Compare standing desks under 400 euro", minutesAgo: 190, pendingAsk: true)
    source.addChat("call-notes", "Notes from the supplier call", minutesAgo: 60 * 30)
    source.addChat("reading", "Summarise the chapter on habits", minutesAgo: 60 * 24 * 4)
    let start = Date().addingTimeInterval(-9 * 60)
    func message(_ index: Int, _ role: AgentThreadMessageRole, _ text: String) -> AgentThreadMessage {
        AgentThreadMessage(id: "m\(index)", at: start.addingTimeInterval(Double(index) * 60), role: role,
                           text: text, hint: nil)
    }
    source.threads["plan-demo"] = AgentThreadDetail(
        id: AgentsThreadID(source: .assistant, value: "plan-demo"), title: "Plan the Thursday product demo",
        owner: "FLORA", state: "idle",
        messages: [
            message(0, .user, "Help me plan the Thursday demo. Fifteen minutes, three people from the partner team."),
            message(1, .assistant, "Here is a shape that fits fifteen minutes:\n\n1. Two minutes on the problem, in their words.\n2. Eight minutes of live product, one path end to end.\n3. Five minutes for questions and the next step."),
            message(2, .user, "Which path should I show live?"),
            message(3, .assistant, "Show the shared shopping list. It is the path they asked about last week, and it works offline, so a weak conference Wi-Fi cannot break it."),
            message(4, .user, "Good. Draft the opening two sentences."),
            message(5, .assistant, "\"Families lose about an hour a week deciding what to buy. We built a list that plans itself from what you already cook.\""),
        ],
        archived: false, live: false, pendingAsk: false, canReply: true, canSpeak: true,
        canComplete: true, canDelete: true, claimsContextualFocus: true, readOnlyReason: nil,
        linkedAutomationCount: 0, runtime: .codex, model: "", runtimeSwitchable: true, activity: .idle, canSnap: true)
    return source
}

private func pumpRunLoop(_ seconds: TimeInterval = 0.25) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

private func panelView(_ chatPanel: ChatPanel) -> NSView {
    chatPanel.qaLayoutForProof()
    let content = chatPanel.qaContentView
    let stage = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: content.bounds.width, height: content.bounds.height),
                         styleMask: [.borderless], backing: .buffered, defer: true)
    stage.isReleasedWhenClosed = false
    stage.contentView = content
    content.layoutSubtreeIfNeeded()
    pumpRunLoop()
    content.layoutSubtreeIfNeeded()
    stage.contentView = nil
    return content
}

private var retainedProofSources: [ProofAgentsSource] = []

private func makePanel(_ source: ProofAgentsSource, settings: SettingsPanelController? = nil) -> ChatPanel {
    retainedProofSources.append(source)
    let chatPanel = ChatPanel()
    chatPanel.agentsDataSource = source
    if let settings {
        chatPanel.setSettingsView(settings.view)
        chatPanel.advancedPageProvider = { settings.page($0) }
    }
    return chatPanel
}

func seedSampleInbox(_ chatPanel: ChatPanel) {
    let samples: [(String, String, CaptureDestination)] = [
        ("Remember to send the revised quote to the print shop before Friday noon.", "09:12", .kept),
        ("Can you move the stand-up to half past ten tomorrow?", "09:40", .pasted),
        ("Idea for the landing page: lead with the weekly time saved, not the feature list.", "10:05", .kept),
        ("Thanks, the second draft reads much better. Ship it.", "11:18", .pasted),
        ("Book the dentist for the second week of January.", "12:02", .kept),
        ("Let's keep the pricing page to three plans and drop the enterprise tier for now.", "13:27", .assistant),
    ]
    for (text, time, destination) in samples {
        chatPanel.addDictation(text: text, time: time, destination: destination, seen: destination != .kept)
    }
    // Rows that carry a screenshot or a continuous capture read left to right
    // like the plain rows: icon, text, time.
    chatPanel.addDictation(text: "Does the chart on this page add up?", time: "13:41",
                           destination: .pasted, attachments: ["proof-shot.jpg"])
    chatPanel.addDictation(text: "Screen capture (11 frames)", time: "13:52", destination: .kept, seen: true,
                           attachments: (1...11).map { "frames/frame-\($0).jpg" }, captureId: "proof-capture")
    chatPanel.setUndeliveredRecordings([PendingRecording(
        id: UUID(uuidString: "6F1C2A4E-0000-4000-8000-00000000C0DE")!, recordedAt: Date().addingTimeInterval(-300),
        seconds: 47, status: .failed("OpenRouter timed out"), screenshot: nil)])
}

/// Three made-up recordings with audio: two have rows, and one had no speech.
private func keptAudioShots() -> [ProofShot] {
    func keepAudio(seconds: Int, daysAgo: Double) -> UUID {
        let id = UUID()
        PendingAudioStore.save(pcm: Data(count: seconds * 32_000), runId: id)
        try! FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-daysAgo * 86_400)],
            ofItemAtPath: PendingAudioStore.directory().appendingPathComponent("\(id.uuidString).wav").path)
        KeptAudioStore.keep(runId: id, days: 30)
        return id
    }
    let quote = keepAudio(seconds: 21, daysAgo: 0), standUp = keepAudio(seconds: 34, daysAgo: 0)
    for (seconds, days) in [(2, 0.1), (1, 1.3), (4, 6.2)] { _ = keepAudio(seconds: seconds, daysAgo: days) }

    let inbox = makePanel(sampleFloraSource())
    inbox.setUndeliveredRecordings([])
    inbox.addDictation(text: "Ask Martin whether the blew folder is the right one for the invoices.", time: "14:20",
                       destination: .pasted, audio: [quote])
    inbox.addDictation(text: "Summarise the notes from the planning call in five short bullets.", time: "14:31",
                       destination: .pasted, audio: [standUp])
    let source = DictationsView.recentEntries(limit: .max).first { $0.audio == [quote] }?.id
    inbox.addSentAgain(text: "Ask Martin whether the blue folder is the right one for the invoices.", audio: [quote], from: source)
    inbox.open(.inbox)
    let rows = panelView(inbox)
    descendants(of: rows).compactMap { $0 as? InboxCard }.dropFirst().first?.setHovered(true)
    rows.layoutSubtreeIfNeeded()

    let wordless = makePanel(sampleFloraSource())
    wordless.open(.inbox)
    wordless.qaInboxView.select(.wordless)
    return [
        ProofShot(name: "panel-inbox-kept-audio", caption: "Inbox: a row sent again on top, Play and Send again on the row under the pointer",
                  view: rows),
        ProofShot(name: "panel-inbox-no-words", caption: "Inbox: No words lists recordings where no speech was heard",
                  view: panelView(wordless)),
    ]
}

func panelProofShots() -> [ProofShot] {
    var shots: [ProofShot] = []

    let list = makePanel(sampleFloraSource())
    list.open(.floraList)
    shots.append(ProofShot(name: "panel-flora-list", caption: "FLORA recent chats, newest first, unread bright",
                           view: panelView(list)))

    let thread = makePanel(sampleFloraSource())
    thread.open(.floraThread("plan-demo"))
    shots.append(ProofShot(name: "panel-flora-thread", caption: "A FLORA thread with the session composer",
                           view: panelView(thread)))

    let inbox = makePanel(sampleFloraSource())
    seedSampleInbox(inbox)
    inbox.open(.inbox)
    shots.append(ProofShot(name: "panel-inbox", caption: "Inbox with a failed recording pinned on top",
                           view: panelView(inbox)))

    shots += keptAudioShots()

    let settingsCaptions: [(PanelSettingsGroup, String)] = [
        (.voice, "Settings: Voice, the section switcher on top"),
        (.flora, "Settings: FLORA"),
        (.shortcuts, "Settings: every keyboard shortcut with what it does"),
        (.advanced, "Settings: Advanced pages"),
    ]
    for (group, caption) in settingsCaptions {
        let controller = SettingsPanelController(liveProbes: false)
        controller.state.group = group
        let panel = makePanel(sampleFloraSource(), settings: controller)
        panel.open(.settings)
        shots.append(ProofShot(name: "panel-settings-\(group.rawValue)", caption: caption, view: panelView(panel)))
    }

    shots += settingsPickerShots()

    let reader = makePanel(sampleFloraSource())
    reader.applyTTSRequest(TTSRequest(
        text: "Families lose about an hour a week deciding what to buy. We built a list that plans itself from what you already cook. It works offline, it shares with everyone at home, and it learns the brands you like.",
        voice: UserSettings.shared.speechProvider.chosenVoice, speed: 1.1,
        instructions: UserSettings.shared.ttsInstructions))
    reader.open(.readAloud)
    shots.append(ProofShot(name: "panel-read-aloud", caption: "Read aloud utility",
                           view: panelView(reader)))
    return shots
}

private func descendants(of view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap { descendants(of: $0) }
}

/// Draws a view into an image at 2x, through a borderless offscreen window.
private func snapshot(_ view: NSView, scale: CGFloat = 2) -> NSView {
    let host = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: view.bounds.width, height: view.bounds.height),
                        styleMask: [.borderless], backing: .buffered, defer: false)
    host.isReleasedWhenClosed = false
    host.contentView = view
    view.layoutSubtreeIfNeeded()
    pumpRunLoop()
    view.layoutSubtreeIfNeeded()
    view.display()
    CATransaction.flush()
    let size = view.bounds.size
    let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: scale, y: scale)
    if view.isFlipped || view.layer?.isGeometryFlipped == true {
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
    }
    view.layer?.render(in: context)
    host.contentView = nil
    let image = NSView(frame: NSRect(origin: .zero, size: size))
    image.wantsLayer = true
    image.layer?.contents = context.makeImage()
    image.layer?.contentsGravity = .resize
    return image
}

/// The Settings panel with the model list beside it. The list is a popover,
/// a separate window an offscreen render of the panel cannot include, so the
/// proof draws the same SwiftUI list next to the panel.
private func panelWithPopover(_ panel: NSView, list: SearchablePickerList, caption: String) -> NSView {
    let left = snapshot(panel)
    let popover = NSHostingView(rootView: list)
    popover.frame = NSRect(origin: .zero, size: SearchablePicker.popoverSize)
    let right = snapshot(popover)
    let gap: CGFloat = 24
    let container = NSView(frame: NSRect(x: 0, y: 0, width: left.frame.width + gap + right.frame.width,
                                         height: max(left.frame.height, right.frame.height)))
    container.wantsLayer = true
    left.frame.origin = NSPoint(x: 0, y: container.frame.height - left.frame.height)
    right.frame.origin = NSPoint(x: left.frame.width + gap, y: container.frame.height - right.frame.height - 96)
    right.layer?.cornerRadius = 10
    right.layer?.masksToBounds = true
    right.layer?.borderColor = Theme.borderHover.cgColor
    right.layer?.borderWidth = 1
    container.addSubview(left)
    container.addSubview(right)
    return container
}

private func settingsPickerShots() -> [ProofShot] {
    var shots: [ProofShot] = []
    let controller = SettingsPanelController(liveProbes: false)
    controller.store.provider = .openRouter
    controller.state.group = .voice
    let panel = makePanel(sampleFloraSource(), settings: controller)
    panel.open(.settings)
    let content = panelView(panel)
    let models = SearchableChoice.models(controller.store.provider.choices(including: controller.store.dictationModel),
                                         provider: .openRouter)
    let selected = controller.store.dictationModel.id
    for (query, caption) in [("streaming", "Settings: the model list searched for streaming"),
                             ("free", "Settings: the model list searched for free"),
                             ("", "Settings: the full model list, fixed size, current model ticked")] {
        let list = SearchablePickerList(prompt: "Search models…", choices: models, selection: selected,
                                        query: query, onPick: { _ in })
        let name = query.isEmpty ? "settings-model-list-open" : "settings-model-search-\(query)"
        shots.append(ProofShot(name: name, caption: caption, view: panelWithPopover(content, list: list, caption: caption)))
    }

    let gemini = SettingsPanelController(liveProbes: false)
    gemini.store.speechProvider = .gemini
    let geminiPanel = makePanel(sampleFloraSource(), settings: gemini)
    geminiPanel.open(.settings)
    let geminiContent = panelView(geminiPanel)
    if let scroll = descendants(of: gemini.view).compactMap({ $0 as? NSScrollView }).first,
       let document = scroll.documentView {
        let bottom = max(0, document.frame.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    let voices = SearchablePickerList(prompt: "Search voices…", choices: SearchableChoice.voices(SpeechProvider.gemini.voices),
                                      selection: gemini.store.speechVoice, query: "", onPick: { _ in })
    shots.append(ProofShot(name: "settings-voice-bottom-gemini-voices",
                           caption: "Settings scrolled to the bottom, with Gemini's 30 voices in the same searchable list",
                           view: panelWithPopover(geminiContent, list: voices, caption: "")))
    return shots
}
