import Cocoa

final class ChatPanel {
    var onShown: (() -> Void)?
    var onSnap: ((String) -> Void)?
    var onToggleAnnotate: (() -> Void)?
    var onStop: ((String) -> Void)?
    var onNewAssistant: (() -> Void)?
    var onOpenAssistantSession: ((String) -> Void)?
    var onSelectAssistantRuntime: ((AgentRuntimeKind, String) -> Void)?
    var onSelectReasoningEffort: ((String) -> Void)?
    var onSelectAccessMode: ((AgentCapabilityDial.AccessMode) -> Void)?
    var onSelectModel: ((AgentRuntimeKind, String, String) -> Void)?
    var onMicToggle: ((String) -> Void)?
    var onEscape: (() -> Void)?
    var onContinueDictation: ((String) -> Void)?
    var panelAnchorProvider: (() -> PanelAnchor?)?
    var onTTSSpeak: ((TTSRequest) -> Void)?
    var onTTSSeek: ((Double) -> Void)?
    var onTTSStop: (() -> Void)?
    var onSourcesSelected: (() -> Void)?
    var onSourcesBack: (() -> Bool)?
    var onSettingsVisibilityChanged: ((Bool) -> Void)?
    var onRouteChanged: ((PanelRoute) -> Void)?
    var advancedPageProvider: ((AdvancedSurface) -> NSView?)?

    private(set) var route: PanelRoute = .floraList
    private var lastTab: PanelRoute = .floraList

    private var panel: KeyablePanel!
    private var rootWidth: NSLayoutConstraint!
    private var rootHeight: NSLayoutConstraint!
    private var topBar: PanelTopBar!
    private var content: NSView!
    private var floraList: FloraListView!
    private var messagesView: MessagesView!
    private var dictationsView: DictationsView!
    private var agentsView: AgentsView!
    private var ttsView: TTSView!
    private var advancedPages: [AdvancedSurface: NSView] = [:]
    private var settingsView: NSView?
    private var clickOutsideMonitor: Any?
    private var lastActivity: AgentActivity = .idle
    /// The app that was in front when an explicit open activated Voice Flow;
    /// it gets activation back when the panel hides.
    private(set) var returnsFocusTo: pid_t?

    var isVisible: Bool { panel?.isVisible ?? false }

    var conversationFocus: ConversationFocus {
        guard isVisible, case .floraThread = route, agentsView.openAssistantThreadClaimsFocus else { return .none }
        return .assistant
    }

    init() {
        build()
    }

    func present(_ next: PanelRoute) {
        open(next)
        show(focusInput: false)
        takeFocus()
    }

    private func takeFocus() {
        returnsFocusTo = Desktop.takeFocus(returningTo: returnsFocusTo)
        Desktop.focus(panel)
    }

    func show(focusInput: Bool = true) {
        let wasVisible = panel.isVisible
        if focusInput {
            switch route {
            case .floraList, .floraThread, .inbox: break
            case .settings, .readAloud, .advanced: open(.floraList)
            }
        }
        position(animated: false)
        if panel.isVisible {
            panel.orderFront(nil)
        } else {
            panel.alphaValue = 0
            panel.orderFront(nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                panel.animator().alphaValue = 1
            }
        }
        if focusInput { takeFocus() }
        refreshAgents()
        installClickOutsideMonitor()
        if !wasVisible, route == .settings { onSettingsVisibilityChanged?(true) }
        onShown?()
    }

    /// Why the panel hid; app.log names it so a report says which path fired.
    enum HideReason: String {
        case clickOutside, close, toggle, escape, reading, qa
    }

    /// Every hide gives activation back to the app that was in front. A click
    /// outside activates the clicked app itself, so that path waits for it
    /// and gives activation back only when the click went to no app, such as
    /// the menu bar.
    func hide(_ reason: HideReason) {
        vflog("chat panel: hide() reason=\(reason.rawValue)")
        removeClickOutsideMonitor()
        panel.orderOut(nil)
        Desktop.returnFocus(to: returnsFocusTo, after: reason == .clickOutside ? 0.3 : 0)
        returnsFocusTo = nil
        if route == .settings { onSettingsVisibilityChanged?(false) }
    }

    func toggle() {
        if isVisible { hide(.toggle) } else { show() }
    }

    func open(_ next: PanelRoute) {
        let wasSettings = route == .settings
        if next.isTab { lastTab = next }
        route = next
        switch next {
        case .floraList: refreshFloraList()
        case .floraThread(let id):
            let thread = AgentsThreadID(source: .assistant, value: id)
            if agentsView.openThreadID != thread { agentsView.openThread(thread) }
        case .advanced(.assistants): agentsView.showRoot(.assistants)
        case .advanced(.automations): agentsView.showRoot(.automations)
        case .advanced(let surface):
            if advancedPages[surface] == nil, let page = advancedPageProvider?(surface) {
                advancedPages[surface] = page
                attach(page)
            }
            if surface == .queue { (advancedPages[.queue] as? QueueEditorView)?.activate() }
            if surface == .sources { onSourcesSelected?() }
        case .inbox, .settings, .readAloud: break
        }
        applyRoute()
        if wasSettings != (route == .settings), isVisible { onSettingsVisibilityChanged?(route == .settings) }
        onRouteChanged?(route)
    }

    func goBack() {
        guard let previous = route.back(lastTab: lastTab) else { return }
        open(previous)
    }

    private var agentsRoute: Bool {
        switch route {
        case .floraThread, .advanced(.assistants), .advanced(.automations): return true
        default: return false
        }
    }

    private func applyRoute() {
        floraList.isHidden = route != .floraList
        dictationsView.isHidden = route != .inbox
        agentsView.isHidden = !agentsRoute
        ttsView.isHidden = route != .readAloud
        settingsView?.isHidden = route != .settings
        for (surface, page) in advancedPages { page.isHidden = route != .advanced(surface) }
        styleTopBar()
        if agentsRoute { agentsView.refresh() }
        position(animated: isVisible)
    }

    private func styleTopBar() {
        guard let topBar else { return }
        var title = route.title
        var canSpeak = false
        if case .floraThread(let id) = route,
           let detail = agentsDataSource?.agentThreadDetail(for: AgentsThreadID(source: .assistant, value: id)) {
            title = detail.title
            canSpeak = detail.canSpeak
        }
        let floraUnread = floraList.rows.filter(\.unread).count
        topBar.show(route: route, title: title, inboxCount: dictationsView.unrevisitedCount,
                    floraUnread: floraUnread, canSpeak: canSpeak)
    }

    private func installClickOutsideMonitor() {
        guard clickOutsideMonitor == nil else { return }
        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            // A global event has no window, so its location is on the screen.
            self?.globalMouseDown(at: event.locationInWindow)
        }
    }

    /// A mouse-down the global monitor saw. Seeing it does not prove the click
    /// missed the panel: a click on the panel's own gear reached the monitor
    /// and hid the panel under the cursor. Only a click outside the panel's
    /// frame closes it.
    func globalMouseDown(at location: NSPoint) {
        guard isVisible, panel.attachedSheet == nil,
              !(NSApp.keyWindow is NSOpenPanel), !(NSApp.keyWindow is NSSavePanel) else { return }
        if NSMouseInRect(location, panel.frame, false) {
            vflog("chat panel: kept open, the click at \(Int(location.x)),\(Int(location.y)) is inside it "
                  + "(active=\(NSApp.isActive))")
            return
        }
        hide(.clickOutside)
    }

    private func removeClickOutsideMonitor() {
        if let monitor = clickOutsideMonitor {
            NSEvent.removeMonitor(monitor)
            clickOutsideMonitor = nil
        }
    }

    private func position(animated: Bool) {
        let size = PanelGeometry.size(for: route)
        let anchor: PanelAnchor?
        if let exact = panelAnchorProvider?() {
            anchor = exact
        } else {
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
                ?? NSScreen.main ?? NSScreen.screens.first
            let pill = WaveDotsStyle.pillRest.size
            anchor = screen.map {
                PanelAnchor(
                    frame: NSRect(x: $0.frame.midX - pill.width / 2, y: $0.frame.minY + 5,
                                  width: pill.width, height: pill.height),
                    visibleFrame: $0.visibleFrame)
            }
        }
        guard let anchor else { return }
        let target = AnchoredPanelPlacement.frame(size: NSSize(width: size.width, height: size.height),
                                                  anchor: anchor)
        guard animated, target.size != panel.frame.size else {
            rootWidth.constant = target.width
            rootHeight.constant = target.height
            panel.setFrame(target, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true
            rootWidth.animator().constant = target.width
            rootHeight.animator().constant = target.height
            panel.animator().setFrame(target, display: true)
        }
    }

    func setAdvancedPage(_ view: NSView, for surface: AdvancedSurface) {
        advancedPages[surface]?.removeFromSuperview()
        advancedPages[surface] = view
        attach(view)
        applyRoute()
    }

    func setSettingsView(_ view: NSView) {
        settingsView?.removeFromSuperview()
        settingsView = view
        attach(view)
        applyRoute()
    }

    func showSources() { open(.advanced(.sources)) }

    func showSourceConsumer(_ object: AgentsObjectID) {
        switch object {
        case .assistant: route = .advanced(.assistants)
        case .automation: route = .advanced(.automations)
        case .thread(let id): route = .floraThread(id.value)
        }
        agentsView.showSourceConsumer(object)
        applyRoute()
    }

    func restoreAssistantConversation(_ conversation: AssistantConversation, open: Bool = false) {
        if open { openAssistantConversation(conversation.id) } else { refreshAgents() }
    }

    func openAssistantConversation(_ id: String) {
        open(.floraThread(id))
        DispatchQueue.main.async { [weak self] in self?.agentsView.focusComposer() }
    }

    func addNote(_ text: String) {
        agentsView.showTransientNote(text)
    }

    func setActivity(_ activity: AgentActivity, detail: String? = nil, conversationID: String) {
        lastActivity = activity
        agentsView.setAssistantActivity(activity, detail: detail, conversationID: conversationID)
    }

    func setToolDetail(_ text: String, conversationID: String) {
        agentsView.setAssistantActivity(lastActivity, detail: text, conversationID: conversationID)
    }

    func setAnnotating(_ active: Bool) { topBar.setDrawing(active) }

    func setRecording(_ on: Bool) { agentsView.setRecording(on) }

    func addAgentMessage(time: String, session: String, text: String, isAsk: Bool) {
        messagesView.addEntry(time: time, session: session, text: text, isAsk: isAsk)
    }

    var agentsDataSource: AgentsDataSource? {
        get { agentsView.dataSource }
        set { agentsView.dataSource = newValue; refreshAgents() }
    }

    func refreshAgents() {
        refreshFloraList()
        if case .floraThread = route, agentsView.openThreadID == nil {
            open(.floraList)
            return
        }
        if isVisible, agentsRoute { agentsView.refresh() }
        styleTopBar()
    }

    func refreshTabBadges() {
        refreshFloraList()
        styleTopBar()
    }

    private func refreshFloraList() {
        let chats = (agentsDataSource?.agentSessionRows() ?? []).filter { $0.kind == .assistant }.map {
            FloraChatInput(id: $0.id, title: $0.name, updatedAt: $0.updatedAt, unread: $0.unread,
                           interrupted: $0.pendingAsk, running: $0.running)
        }
        floraList.show(FloraChatProjection.rows(chats))
    }

    func beginAssistantThreadStream(conversationID: String) {
        agentsView.beginAssistantThreadStream(conversationID: conversationID)
    }

    func appendAssistantThreadDelta(_ delta: String, conversationID: String) {
        agentsView.appendAssistantThreadDelta(delta, conversationID: conversationID)
    }

    func finishAssistantThreadStream(conversationID: String) {
        agentsView.finishAssistantThreadStream(conversationID: conversationID)
    }

    @discardableResult
    func handleMissionControlEscape() -> Bool {
        guard isVisible else { return false }
        if route == .advanced(.sources), onSourcesBack?() == true { return true }
        if case .advanced = route, agentsRoute, agentsView.handleMissionControlEscape() { return true }
        guard route.back(lastTab: lastTab) != nil else { return false }
        goBack()
        return true
    }

    var onRetryRecording: ((UUID) -> Void)? {
        get { dictationsView.onRetryRecording }
        set { dictationsView.onRetryRecording = newValue }
    }

    var onDeleteRecording: ((UUID) -> Void)? {
        get { dictationsView.onDeleteRecording }
        set { dictationsView.onDeleteRecording = newValue }
    }

    var onPlayRecording: ((UUID) -> Void)? {
        get { dictationsView.onPlayRecording }
        set { dictationsView.onPlayRecording = newValue }
    }

    var onPlayAudio: (([UUID]) -> Void)? {
        get { dictationsView.onPlayAudio }
        set { dictationsView.onPlayAudio = newValue }
    }

    var onSendAudioAgain: (([UUID], String?) -> Void)? {
        get { dictationsView.onSendAudioAgain }
        set { dictationsView.onSendAudioAgain = newValue }
    }

    var onDeleteAudio: (([UUID]) -> Void)? {
        get { dictationsView.onDeleteAudio }
        set { dictationsView.onDeleteAudio = newValue }
    }

    func showAudio(playing: UUID?, sending: Set<UUID>) {
        dictationsView.playing = playing
        dictationsView.sending = sending
    }

    func reloadKeptRecordings() { dictationsView.refreshKept() }

    func addSentAgain(text: String, audio: [UUID], from entryId: String?) {
        dictationsView.addSentAgain(text: text, audio: audio, from: entryId)
        styleTopBar()
    }

    func setUndeliveredRecordings(_ recordings: [PendingRecording]) {
        dictationsView.undelivered = recordings
        styleTopBar()
    }

    func addDictation(text: String, time: String, timestamp: String? = nil,
                      destination: CaptureDestination = .pasted, seen: Bool? = nil,
                      capability: CaptureCapability? = nil,
                      attachments: [String] = [], captureId: String? = nil, audio: [UUID] = []) {
        dictationsView.addEntry(text: text, time: time, timestamp: timestamp,
                               destination: destination, seen: seen,
                               capability: capability, attachments: attachments, captureId: captureId, audio: audio)
        styleTopBar()
    }

    func appendDictation(entryId: String, text: String, audio: [UUID] = []) {
        dictationsView.appendToEntry(id: entryId, text: text, audio: audio)
        styleTopBar()
    }

    func setContinuationActive(entryId: String?) {
        dictationsView.setContinuationActive(entryId: entryId)
    }

    func reloadCloudInbox() {
        dictationsView.reloadSavedEntries()
        styleTopBar()
    }

    func upsertDictation(id: String?, text: String, time: String, timestamp: String? = nil,
                         destination: CaptureDestination = .kept, seen: Bool? = nil) {
        dictationsView.upsertEntry(id: id, text: text, time: time, timestamp: timestamp,
                                   destination: destination, seen: seen)
        styleTopBar()
    }

    func currentTTSRequest() -> TTSRequest { ttsView.currentTTSRequest() }
    func applyTTSRequest(_ request: TTSRequest) { ttsView.applyTTSRequest(request) }
    func reloadTTSControls() { ttsView.reloadTTSControls() }
    func setTTSStatus(_ snapshot: TTSStatusSnapshot) { ttsView.setTTSStatus(snapshot) }
    func setTTSServerLabel(_ text: String) { ttsView.setTTSServerLabel(text) }

    private func attach(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: content.topAnchor),
            view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
    }

    private func build() {
        let size = PanelGeometry.size(for: route)
        panel = KeyablePanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless], backing: .buffered, defer: false)
        panel.hidesOnDeactivate = false
        panel.level = .floating + 1
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.onEscape = { [weak self] in self?.onEscape?() }
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        rootWidth = root.widthAnchor.constraint(equalToConstant: size.width)
        rootHeight = root.heightAnchor.constraint(equalToConstant: size.height)
        NSLayoutConstraint.activate([rootWidth, rootHeight])
        root.appearance = NSAppearance(named: .darkAqua)
        root.wantsLayer = true
        root.layer?.backgroundColor = Theme.bg.cgColor
        root.layer?.cornerRadius = 14
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 1
        root.layer?.borderColor = Theme.border.cgColor

        topBar = PanelTopBar()
        topBar.onAction = { [weak self] in self?.topBarAction($0) }
        content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(topBar)
        root.addSubview(content)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: root.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        messagesView = MessagesView()
        floraList = FloraListView()
        floraList.onOpen = { [weak self] id in self?.onOpenAssistantSession?(id) }
        floraList.onNewChat = { [weak self] in self?.onNewAssistant?() }
        dictationsView = DictationsView()
        dictationsView.onUnreadChanged = { [weak self] _ in self?.styleTopBar() }
        dictationsView.onContinueRequested = { [weak self] id in self?.onContinueDictation?(id) }
        agentsView = AgentsView()
        agentsView.onModeChanged = { [weak self] in self?.styleTopBar() }
        agentsView.onThreadOpened = { [weak self] id in
            guard let self, id.source == .assistant, self.route != .floraThread(id.value) else { return }
            self.route = .floraThread(id.value)
            self.applyRoute()
        }
        agentsView.onWorkspaceOriginBack = { [weak self] in self?.showSources() }
        agentsView.onNewAssistant = { [weak self] in self?.onNewAssistant?() }
        agentsView.onOpenAssistantSession = { [weak self] id in self?.onOpenAssistantSession?(id) }
        agentsView.onSnap = { [weak self] id in self?.onSnap?(id.value) }
        agentsView.onStop = { [weak self] id in self?.onStop?(id.value) }
        agentsView.onSelectAssistantRuntime = { [weak self] runtime, id in
            self?.onSelectAssistantRuntime?(runtime, id.value)
        }
        agentsView.onSelectReasoningEffort = { [weak self] effort in self?.onSelectReasoningEffort?(effort) }
        agentsView.onSelectAccessMode = { [weak self] mode in self?.onSelectAccessMode?(mode) }
        agentsView.onSelectModel = { [weak self] kind, model, id in self?.onSelectModel?(kind, model, id.value) }
        agentsView.onMicToggle = { [weak self] id in self?.onMicToggle?(id.value) }
        panel.onCommand = { [weak self] key in
            guard let self else { return false }
            if key == "[" { return self.handleMissionControlEscape() }
            if key == "," { self.open(.settings); return true }
            return false
        }
        ttsView = TTSView()
        ttsView.onSpeak = { [weak self] request in self?.onTTSSpeak?(request) }
        ttsView.onSeek = { [weak self] position in self?.onTTSSeek?(position) }
        ttsView.onStop = { [weak self] in self?.onTTSStop?() }
        for view in [floraList, dictationsView, agentsView, ttsView] as [NSView] { attach(view) }
        panel.contentView = root
        applyRoute()
    }

    private func topBarAction(_ action: PanelTopBar.Action) {
        switch action {
        case .flora: open(.floraList)
        case .inbox: open(.inbox)
        case .draw: onToggleAnnotate?()
        case .readAloud: open(.readAloud)
        case .settings: open(.settings)
        case .close: hide(.close)
        case .back: goBack()
        case .newChat: onNewAssistant?()
        case .speakThread:
            if case .floraThread(let id) = route {
                agentsDataSource?.speakThread(AgentsThreadID(source: .assistant, value: id))
            }
        }
    }

#if VOICE_FLOW_QA
    var qaContentView: NSView { panel.contentView! }

    func qaLayoutForProof() {
        let size = PanelGeometry.size(for: route)
        rootWidth.constant = size.width
        rootHeight.constant = size.height
        qaContentView.setFrameSize(size)
        refreshAgents()
        qaContentView.layoutSubtreeIfNeeded()
    }

    var qaInboxView: DictationsView { dictationsView }
    var qaFloraList: FloraListView { floraList }
    var qaTopBar: PanelTopBar { topBar }

    func qaSourceSelection(_ payload: [String: Any]) -> [String: Any] {
        agentsView.qaSourceSelection(payload)
    }

    var qaControlState: [String: Any] {
        let assistant = agentsView.qaAssistantControlState
        return [
            "route": String(describing: route),
            "workspace_width": panel.frame.width,
            "workspace_height": panel.frame.height,
            "runtime_present": assistant["runtime_present"] ?? false,
            "runtime_enabled": assistant["runtime_enabled"] ?? false,
            "runtime_title": assistant["runtime_title"] ?? "",
            "model_title": assistant["model_title"] ?? "",
            "access_mode": assistant["access_mode"] ?? "",
            "composer_running": assistant["composer_running"] ?? false,
            "composer_status": assistant["composer_status"] ?? "",
            "accessibility_labels": assistant["accessibility_labels"] as? [String] ?? [],
        ]
    }

    func qaSnapshot() throws -> (path: String, width: Int, height: Int) {
        precondition(Thread.isMainThread)
        guard let view = panel.contentView else {
            throw NSError(domain: "VoiceFlowQA", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "ChatPanel has no content view."])
        }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bounds = view.bounds
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw NSError(domain: "VoiceFlowQA", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "ChatPanel bitmap allocation failed."])
        }
        view.cacheDisplay(in: bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "VoiceFlowQA", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "ChatPanel PNG encoding failed."])
        }
        let url = VoiceFlowPaths.shared.directory("qa-artifacts").appendingPathComponent("agents-panel.png")
        try png.write(to: url, options: .atomic)
        return (url.path, bitmap.pixelsWide, bitmap.pixelsHigh)
    }

    func qaOpen(destination: String) -> Bool {
        let routes: [String: PanelRoute] = [
            "now": .floraList, "threads": .floraList, "flora": .floraList, "inbox": .inbox,
            "settings": .settings, "speech": .readAloud, "read_aloud": .readAloud,
            "data": .advanced(.sources), "assistants": .advanced(.assistants),
            "automations": .advanced(.automations), "queue": .advanced(.queue),
        ]
        guard let next = routes[destination] ?? AdvancedSurface(rawValue: destination).map(PanelRoute.advanced) else {
            return false
        }
        open(next)
        return true
    }

    @discardableResult
    func qaShowAgents(destination: String, automationAction: String?, jobID: String?,
                      threadSource: String?, threadID: String?, systemAgent: String? = nil) -> Bool {
        if threadSource == AgentsThreadSource.assistant.rawValue, let threadID {
            open(.floraThread(threadID))
            return true
        }
        open(destination == "automations" ? .advanced(.automations) : .advanced(.assistants))
        return agentsView.qaNavigate(
            destination: destination, automationAction: automationAction, jobID: jobID,
            threadSource: threadSource, threadID: threadID, systemAgent: systemAgent)
    }

    func qaSystemAgentState() -> [String: Any] { agentsView.qaSystemAgentState() }

    func qaSystemAgentEdit(model: String?, effort: String?, instructions: String?) -> Bool {
        agentsView.qaSystemAgentEdit(model: model, effort: effort, instructions: instructions)
    }

    func qaSystemAgentAction(_ action: String) -> Bool { agentsView.qaSystemAgentAction(action) }

    var qaAgentsNavigationState: [String: Any] { agentsView.qaNavigationState }

    func qaThreadUIAction(_ action: String) -> Bool { agentsView.qaThreadUIAction(action) }

    func qaSetAgentsComposerText(_ text: String) -> Bool { agentsView.qaSetComposerText(text) }
#endif
}

final class KeyablePanel: NSPanel {
    var onEscape: (() -> Void)?
    var onCommand: ((String) -> Bool)?
    /// Whether the panel may take the keyboard now. A nonactivating panel
    /// that takes it steals the typing, and the ⌘V of a paste, from the app
    /// in front, so the pill allows it only while its composer is open.
    var takesKeyboard: () -> Bool = { true }
    override var canBecomeKey: Bool { takesKeyboard() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command,
           let key = event.charactersIgnoringModifiers,
           onCommand?(key) == true {
            return true
        }
        if let action = KeyablePanel.editingAction(for: event),
           NSApp.sendAction(action, to: nil, from: self) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// This is a `.nonactivatingPanel` in an `.accessory` app: it takes key
    /// focus without activating us, so the frontmost app keeps the menu bar
    /// and our own Edit menu's ⌘V / ⌘C / ⌘X / ⌘A / ⌘Z never fires. Typing
    /// works (keys go to the key window), pasting did not. Send the standard
    /// editing actions down the responder chain ourselves instead.
    private static func editingAction(for event: NSEvent) -> Selector? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags == .command || flags == [.command, .shift],
              let key = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        let shifted = flags.contains(.shift)
        switch key {
        case "v" where !shifted: return #selector(NSText.paste(_:))
        case "c" where !shifted: return #selector(NSText.copy(_:))
        case "x" where !shifted: return #selector(NSText.cut(_:))
        case "a" where !shifted: return #selector(NSResponder.selectAll(_:))
        case "z": return Selector((shifted ? "redo:" : "undo:"))
        default: return nil
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}
