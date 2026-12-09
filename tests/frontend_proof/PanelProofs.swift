import Cocoa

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
            id: id, kind: kind, number: nil, name: title, preview: "", time: "",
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
    chatPanel.setUndeliveredRecordings([PendingRecording(
        id: UUID(uuidString: "6F1C2A4E-0000-4000-8000-00000000C0DE")!, recordedAt: Date().addingTimeInterval(-300),
        seconds: 47, status: .failed("OpenRouter timed out"), screenshot: nil)])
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

    let settingsTop = SettingsPanelController(liveProbes: false)
    let settings = makePanel(sampleFloraSource(), settings: settingsTop)
    settings.open(.settings)
    shots.append(ProofShot(name: "panel-settings-top", caption: "Settings: Dictation first",
                           view: panelView(settings)))

    let settingsMiddle = SettingsPanelController(liveProbes: false)
    let middle = makePanel(sampleFloraSource(), settings: settingsMiddle)
    middle.open(.settings)
    settingsMiddle.state.scrollTarget = .readAloud
    shots.append(ProofShot(name: "panel-settings-read-aloud-flora", caption: "Settings scrolled to Read aloud and FLORA",
                           view: panelView(middle)))

    let settingsFlora = SettingsPanelController(liveProbes: false)
    let floraSettings = makePanel(sampleFloraSource(), settings: settingsFlora)
    floraSettings.open(.settings)
    settingsFlora.state.scrollTarget = .flora
    shots.append(ProofShot(name: "panel-settings-flora-shortcuts", caption: "Settings scrolled to FLORA and shortcuts",
                           view: panelView(floraSettings)))

    let settingsAdvanced = SettingsPanelController(liveProbes: false)
    let advanced = makePanel(sampleFloraSource(), settings: settingsAdvanced)
    advanced.open(.settings)
    settingsAdvanced.state.advancedExpanded = true
    settingsAdvanced.state.scrollTarget = .advanced
    shots.append(ProofShot(name: "panel-settings-advanced", caption: "Advanced expanded",
                           view: panelView(advanced)))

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
