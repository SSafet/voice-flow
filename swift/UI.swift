import Cocoa
import QuartzCore

struct Theme {
    static let bg        = NSColor(hex: "#0D0E11")
    static let bgLighter = NSColor(hex: "#13151A")
    static let surface   = NSColor(hex: "#111216")
    static let text      = NSColor(hex: "#F2F4F8")
    static let text2     = NSColor(hex: "#B4B9C3")
    static let text3     = NSColor(hex: "#828894")
    static let accent    = NSColor(hex: "#F0A83C")
    static let accentDim = NSColor(r: 240, g: 168, b: 60, a: 150)
    static let coral     = NSColor(hex: "#F2735A")
    static let dotRest   = NSColor(r: 242, g: 244, b: 248, a: 120)
    static let border    = NSColor(r: 255, g: 255, b: 255, a: 20)
    static let borderHover = NSColor(r: 255, g: 255, b: 255, a: 36)
    static let card      = NSColor(r: 255, g: 255, b: 255, a: 8)
    static let cardHover = NSColor(r: 255, g: 255, b: 255, a: 14)
    static let accentGlow = NSColor(r: 240, g: 168, b: 60, a: 30)

    static func stateColor(_ s: AppState) -> NSColor {
        switch s {
        case .idle:       return text3
        case .loading:    return accent
        case .recording:  return NSColor(r: 220, g: 80, b: 64)
        case .processing: return accent
        case .done:       return NSColor(r: 120, g: 180, b: 100)
        case .handsFree:  return NSColor(r: 230, g: 160, b: 50)
        }
    }
    static func stateLabel(_ s: AppState) -> String {
        switch s {
        case .idle: return "Ready"; case .loading: return "Loading…"
        case .recording: return "Recording"; case .processing: return "Processing…"
        case .done: return "Done"; case .handsFree: return "Hands-Free"
        }
    }
}

extension NSColor {
    convenience init(r: Int, g: Int, b: Int, a: Int = 255) {
        self.init(red: CGFloat(r)/255, green: CGFloat(g)/255,
                  blue: CGFloat(b)/255, alpha: CGFloat(a)/255)
    }
    convenience init(hex: String) {
        var h = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if h.hasPrefix("#") { h.removeFirst() }
        var rgb: UInt64 = 0; Scanner(string: h).scanHexInt64(&rgb)
        self.init(r: Int((rgb >> 16) & 0xFF), g: Int((rgb >> 8) & 0xFF), b: Int(rgb & 0xFF))
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Menu Bar Manager
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

class MenuBarManager: NSObject {
    var onShowHistory: (() -> Void)?
    var onShowSettings: (() -> Void)?
    var onShowPermissions: (() -> Void)?
    var onToggleSession: (() -> Void)?
    var onToggleWatcher: (() -> Void)?
    var onRunReview: (() -> Void)?
    var onOpenLatestReview: (() -> Void)?
    var onOpenWatcherFolder: (() -> Void)?
    /// Live one-liner for the watcher submenu, rebuilt every time it opens
    /// (e.g. "Watching — 71 frames today").
    var watcherStatusProvider: (() -> String)?
    var onCopyCapturePrompt: (() -> Void)?
    var onToggleAnnotate: (() -> Void)?
    var onShowQueue: (() -> Void)?
    var onShowChat: (() -> Void)?
    var onPairPhone: (() -> Void)?
    var onQuit: (() -> Void)?
    /// Connected Claude Code sessions for the "Voice Goes To" submenu,
    /// rebuilt every time it opens.
    var claudeSessionsProvider: (() -> [(id: String, title: String, isTarget: Bool)])?
    var onSelectClaudeSession: ((String) -> Void)?
    /// Pending inbox messages, shown live on the copy-queued-messages item.
    var inboxCountProvider: (() -> Int)?
    var onCopyInbox: (() -> Void)?

    private var statusItem: NSStatusItem!
    private var statusMenuItem: NSMenuItem!
    private var sessionMenuItem: NSMenuItem!
    private var watcherMenu: NSMenu!
    private var watcherStatusItem: NSMenuItem!
    private var watcherToggleItem: NSMenuItem!
    private var claudeSessionsMenu: NSMenu!
    private var mainMenu: NSMenu!
    private var inboxMenuItem: NSMenuItem!

    override init() {
        super.init()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let btn = statusItem.button {
            let bundle = Bundle.main
            if let imgPath = bundle.path(forResource: "StatusBarIconTemplate@2x", ofType: "png") {
                let img = NSImage(contentsOfFile: imgPath)
                img?.size = NSSize(width: 18, height: 18)
                img?.isTemplate = true
                btn.image = img
            } else {
                btn.title = "🎤"
            }
        }

        let menu = NSMenu()
        statusMenuItem = menu.addItem(withTitle: "Voice Flow — Loading…", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(.separator())
        sessionMenuItem = menu.addItem(withTitle: "Start Continuous Capture", action: #selector(toggleSessionAction), keyEquivalent: "")
        sessionMenuItem.target = self
        let watcherRootItem = menu.addItem(withTitle: "Workflow Watcher", action: nil, keyEquivalent: "")
        watcherMenu = NSMenu(title: "Workflow Watcher")
        watcherMenu.delegate = self
        watcherStatusItem = watcherMenu.addItem(withTitle: "Off", action: nil, keyEquivalent: "")
        watcherStatusItem.isEnabled = false
        watcherToggleItem = watcherMenu.addItem(withTitle: "Watch Workflow", action: #selector(toggleWatcherAction), keyEquivalent: "")
        watcherToggleItem.target = self
        watcherMenu.addItem(.separator())
        watcherMenu.addItem(withTitle: "Run Review Now", action: #selector(runReviewAction), keyEquivalent: "").target = self
        watcherMenu.addItem(withTitle: "Open Latest Review", action: #selector(openLatestReviewAction), keyEquivalent: "").target = self
        watcherMenu.addItem(withTitle: "Open Data Folder", action: #selector(openWatcherFolderAction), keyEquivalent: "").target = self
        menu.setSubmenu(watcherMenu, for: watcherRootItem)
        menu.addItem(withTitle: "Copy Prompt for Latest Capture", action: #selector(copyCaptureAction), keyEquivalent: "").target = self
        inboxMenuItem = menu.addItem(withTitle: "No Queued Messages for Claude", action: nil, keyEquivalent: "")
        let voiceTargetItem = menu.addItem(withTitle: "Voice Goes To", action: nil, keyEquivalent: "")
        claudeSessionsMenu = NSMenu(title: "Voice Goes To")
        claudeSessionsMenu.delegate = self
        menu.setSubmenu(claudeSessionsMenu, for: voiceTargetItem)
        menu.addItem(withTitle: "Annotate Screen", action: #selector(annotateAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show Next Queue", action: #selector(showQueueAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Edit Next Queue…", action: #selector(editQueueAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show Chat", action: #selector(chatAction), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Dictation History", action: #selector(historyAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Pair Phone", action: #selector(pairPhoneAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Permissions…", action: #selector(permissionsAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(settingsAction), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Voice Flow", action: #selector(quitAction), keyEquivalent: "").target = self
        menu.delegate = self
        mainMenu = menu
        statusItem.menu = menu
    }

    func setState(_ state: AppState) {
        statusMenuItem?.title = "Voice Flow — \(Theme.stateLabel(state))"
    }

    func setSessionActive(_ active: Bool) {
        sessionMenuItem?.title = active ? "End Continuous Capture" : "Start Continuous Capture"
        sessionMenuItem?.state = active ? .on : .off
    }

    func setWatcherActive(_ active: Bool) {
        watcherToggleItem?.state = active ? .on : .off
    }

    @objc private func historyAction() { onShowHistory?() }
    @objc private func permissionsAction() { onShowPermissions?() }
    @objc private func pairPhoneAction() { onPairPhone?() }
    @objc private func settingsAction() { onShowSettings?() }
    @objc private func toggleSessionAction() { onToggleSession?() }
    @objc private func toggleWatcherAction() { onToggleWatcher?() }
    @objc private func runReviewAction() { onRunReview?() }
    @objc private func openLatestReviewAction() { onOpenLatestReview?() }
    @objc private func openWatcherFolderAction() { onOpenWatcherFolder?() }
    @objc private func copyCaptureAction() { onCopyCapturePrompt?() }
    @objc private func copyInboxAction() { onCopyInbox?() }
    @objc private func annotateAction() { onToggleAnnotate?() }
    @objc private func showQueueAction() { onShowQueue?() }
    @objc private func editQueueAction() { NextQueue.shared?.showEditor() }
    @objc private func chatAction() { onShowChat?() }
    @objc private func quitAction() { onQuit?() }
    @objc private func selectClaudeSessionAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onSelectClaudeSession?(id)
    }
}

extension MenuBarManager: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === mainMenu {
            let count = inboxCountProvider?() ?? 0
            if count > 0 {
                inboxMenuItem.title = "Copy \(count) Queued Message\(count == 1 ? "" : "s") for Claude"
                inboxMenuItem.action = #selector(copyInboxAction)
                inboxMenuItem.target = self
            } else {
                inboxMenuItem.title = "No Queued Messages for Claude"
                inboxMenuItem.action = nil
                inboxMenuItem.target = nil
            }
            return
        }
        if menu === watcherMenu {
            watcherStatusItem.title = watcherStatusProvider?() ?? "Off"
            return
        }
        guard menu === claudeSessionsMenu else { return }
        menu.removeAllItems()
        let sessions = claudeSessionsProvider?() ?? []
        guard !sessions.isEmpty else {
            let empty = menu.addItem(withTitle: "No Claude Code sessions connected", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            return
        }
        for session in sessions {
            let item = menu.addItem(withTitle: session.title,
                                    action: #selector(selectClaudeSessionAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = session.id
            item.state = session.isTarget ? .on : .off
        }
    }
}

class FloatingIndicator: NSObject {
    var onClick: (() -> Void)?
    var onQuit: (() -> Void)?
    var onShowHistory: (() -> Void)?
    var onToggleSession: (() -> Void)?
    var onToggleAnnotate: (() -> Void)?
    var onToggleWatcher: (() -> Void)?
    var onShowQueue: (() -> Void)?
    var onSessionRemovals: (() -> [(id: String, label: String)])?
    var onRemoveSession: ((String) -> Void)?
    var levelProvider: (() -> Float)? {
        didSet { waveView?.levelProvider = levelProvider }
    }

    private let W: CGFloat = 52, H: CGFloat = 18

    private var panel: KeyablePanel!
    private var capsuleLayer: CALayer!
    private var pillLayer: CALayer!
    private var watcherRingLayer: CALayer!
    private var waveView: WaveDotsView!
    private var expandTitleLayer: CATextLayer!
    private var expandTimer: Timer?
    private var expandedSize: NSSize?
    private var clickMonitor: Any?

    private enum SurfaceMode { case pill, flash, grown, player }
    private var mode: SurfaceMode = .pill
    private var transitionGeneration = 0

    private func withoutAnimation(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
    var isGrownVisible: Bool { mode == .grown }
#if VOICE_FLOW_QA
    var qaState: [String: Any] {
        let modeName: String
        switch mode {
        case .pill: modeName = "pill"
        case .flash: modeName = "flash"
        case .grown: modeName = "grown"
        case .player: modeName = "player"
        }
        return [
            "mode": modeName,
            "wave_mode": String(describing: waveView?.mode ?? .rest),
            "unread_visible": waveView?.unread == true,
            "width": Int(panel?.contentView?.bounds.width ?? 0),
            "height": Int(panel?.contentView?.bounds.height ?? 0),
        ]
    }

    func qaSnapshot(name: String = "pill") throws -> (path: String, width: Int, height: Int) {
        precondition(Thread.isMainThread)
        guard let view = panel.contentView else {
            throw NSError(
                domain: "VoiceFlowQA", code: 21,
                userInfo: [NSLocalizedDescriptionKey: "Indicator has no content view."])
        }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bounds = view.bounds
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw NSError(
                domain: "VoiceFlowQA", code: 22,
                userInfo: [NSLocalizedDescriptionKey: "Indicator bitmap allocation failed."])
        }
        view.cacheDisplay(in: bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(
                domain: "VoiceFlowQA", code: 23,
                userInfo: [NSLocalizedDescriptionKey: "Indicator PNG encoding failed."])
        }
        let safeName = name.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let directory = VoiceFlowPaths.shared.directory("qa-artifacts")
        let url = directory.appendingPathComponent("indicator-\(safeName.isEmpty ? "state" : safeName).png")
        try png.write(to: url, options: .atomic)
        return (url.path, bitmap.pixelsWide, bitmap.pixelsHigh)
    }

    func qaTapSpeaker() { grownSpeakTapped() }

    func qaBuildSurface() -> NSView {
        buildSurface()
        return panel.contentView!
    }

    func qaAdvanceWave(seconds: Double, level: Float) {
        for _ in 0..<Int(seconds * 60) { waveView.advance(by: 1.0 / 60.0, level: level) }
    }
#endif
    var panelAnchor: PanelAnchor? {
        guard let panel else { return nil }
        let screen = panel.screen ?? NSScreen.screens.first {
            $0.frame.intersects(panel.frame)
        }
        guard let screen else { return nil }
        return PanelAnchor(frame: panel.frame, visibleFrame: screen.visibleFrame)
    }

    struct GrownSpec {
        var title: String?
        var text: String
        var earlier: [String] = []
        var hint: String?
        var isAsk = false
        var routesToAssistant = false
        var consumed = false
        var contentKey: String?
    }
    var onGrownSpeak: ((String) -> Void)?
    var onGrownTrash: (() -> Void)?
    var onGrownClose: (() -> Void)?
    var onCollapsed: (() -> Void)?
    var onGrownClick: (() -> Void)?
    var onEscape: (() -> Void)?
    private var grownBackdropLayer: CALayer!
    private var grownStatusLabel: NSTextField!
    private var grownHintLabel: NSTextField!
    private var grownScroll: NSScrollView!
    private var grownTextView: NSTextView!
    private var iconSpeaker: NSButton!
    private var iconTrash: NSButton!
    private var iconClose: NSButton!
    private var iconType: NSButton!
    private var grownComposer: NSTextField!
    private var composerActive = false
    private var grownContentKey: String?
    var onGrownTypedReply: ((String) -> Void)?
    private var grownStreaming = false
    var isGrownAssistantConversationVisible: Bool {
        mode == .grown && grownRoutesToAssistant
    }
    private var grownRoutesToAssistant = false
    private let grownWidth: CGFloat = 400
    private let grownMaxTextHeight: CGFloat = 320
    private let grownBodyFont = NSFont.systemFont(ofSize: 13)

    private var state: AppState = .idle
    private var sessionActive = false
    private var watcherActive = false
    private var annotating = false
    private var unread = false
    private var agentActivity: AgentActivity = .idle
    private var ttsSnapshot: TTSStatusSnapshot?

    private var panelSize: NSSize { expandedSize ?? NSSize(width: W, height: H) }

    func flashMessage(_ text: String, seconds: TimeInterval = 2.0, isError: Bool = false) {
        guard panel != nil else { return }
        expandTimer?.invalidate()

        let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        let textWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let shellW = max(W, min(360, textWidth + 32))
        let shellH: CGFloat = 26
        expandShell(width: shellW, height: shellH, as: .flash)

        withoutAnimation {
            expandTitleLayer.font = font
            expandTitleLayer.fontSize = 11.5
            expandTitleLayer.foregroundColor = (isError ? Theme.coral : Theme.text).cgColor
            expandTitleLayer.string = text
            expandTitleLayer.frame = CGRect(x: 16, y: (shellH - 15) / 2, width: shellW - 32, height: 15)
            expandTitleLayer.isHidden = false
        }

        expandTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            self?.collapseNow()
        }
    }

    private func expandShell(width shellW: CGFloat, height shellH: CGFloat, as newMode: SurfaceMode) {
        transitionGeneration += 1
        let previousWindowW = panelSize.width
        let previousCapsule = capsuleLayer.frame
        mode = newMode
        expandedSize = NSSize(width: shellW, height: shellH)
        recenter()

        withoutAnimation {
            let seedX = (shellW - previousWindowW) / 2 + previousCapsule.origin.x
            capsuleLayer.frame = CGRect(x: seedX, y: previousCapsule.origin.y,
                                        width: previousCapsule.width, height: previousCapsule.height)
            grownBackdropLayer.isHidden = true
            hideGrownChrome()
            waveView.isHidden = true
            pillLayer.isHidden = false
            watcherRingLayer.isHidden = false
        }

        capsuleLayer.frame = CGRect(x: 0, y: 0, width: shellW, height: shellH)
        layoutCapsule(width: shellW, height: shellH)

        if clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.collapseNow()
            }
        }
    }

    private func layoutCapsule(width: CGFloat, height: CGFloat) {
        for layer in [pillLayer, watcherRingLayer] as [CALayer] {
            layer.frame = CGRect(x: 0, y: 0, width: width, height: height)
            layer.cornerRadius = height / 2
        }
    }

    private func paintPillSkin() {
        withoutAnimation {
            pillLayer.backgroundColor = Theme.bg.withAlphaComponent(0.97).cgColor
            pillLayer.borderColor = Theme.border.cgColor
            pillLayer.borderWidth = 1
        }
    }

    func collapseNow() {
        guard mode == .flash else { return }
        collapseToPill()
    }

    func hideGrown() {
        guard mode == .grown else { return }
        grownStreaming = false
        collapseToPill()
    }

    func dismissGrown() {
        guard mode == .grown else { return }
        onGrownClose?()
        hideGrown()
    }

    private func collapseToPill() {
        transitionGeneration += 1
        let generation = transitionGeneration
        let wasExpanded = expandedSize
        mode = .pill
        grownRoutesToAssistant = false
        grownPlayerActive = false
        grownContentKey = nil
        expandTimer?.invalidate()
        expandTimer = nil
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }

        hideGrownChrome()
        expandTitleLayer.isHidden = true
        grownBackdropLayer.isHidden = true
        paintPillSkin()

        let windowW = wasExpanded?.width ?? W
        pillLayer.isHidden = false
        watcherRingLayer.isHidden = false
        capsuleLayer.frame = CGRect(x: (windowW - W) / 2, y: 0, width: W, height: H)
        layoutCapsule(width: W, height: H)
        waveView.isHidden = false
        waveView.frame = NSRect(x: (windowW - W) / 2, y: 0, width: W, height: H)

        let finish = { [weak self] in
            guard let self, self.transitionGeneration == generation else { return }
            self.expandedSize = nil
            self.withoutAnimation {
                self.capsuleLayer.frame = CGRect(x: 0, y: 0, width: self.W, height: self.H)
            }
            self.waveView.frame = NSRect(x: 0, y: 0, width: self.W, height: self.H)
            self.recenter()
            self.applyState()
            self.onCollapsed?()
        }
        if wasExpanded == nil {
            finish()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: finish)
        }
    }

    private func hideGrownChrome() {
        grownStatusLabel?.isHidden = true
        grownHintLabel?.isHidden = true
        grownScroll?.isHidden = true
        iconSpeaker?.isHidden = true
        iconTrash?.isHidden = true
        iconClose?.isHidden = true
        iconType?.isHidden = true
        grownComposer?.isHidden = true
        composerActive = false
        playerBand?.isHidden = true
    }

    // ── Session player surfaces (ticket VF-48) ──────────

    /// What the player band shows — same row at every size.
    struct PlayerState {
        let title: String
        let playing: Bool
        let envelope: [Float]
        let fraction: Double
        let speed: Double
    }

    var onPlayerToggle: (() -> Void)?
    var onPlayerSeek: ((Double) -> Void)?
    var onPlayerSpeed: ((Double) -> Void)?
    var onPlayerStop: (() -> Void)?
    private var playerBand: PlayerBandView?
    /// True while the band owns the grown bottom band — mid-stream
    /// relayouts (reply deltas) must not restore the dots under it.
    private var grownPlayerActive = false
    /// Viewport height while karaoke plays — a few lines instead of the
    /// full text (nil = normal height). The text keeps its full layout
    /// and slides behind this window.
    private var karaokeTextCap: CGFloat?

    private func ensurePlayerBand() -> PlayerBandView {
        if let playerBand { return playerBand }
        let band = PlayerBandView(frame: .zero)
        band.onToggle = { [weak self] in self?.onPlayerToggle?() }
        band.onSeek = { [weak self] fraction in self?.onPlayerSeek?(fraction) }
        band.onSpeed = { [weak self] delta in self?.onPlayerSpeed?(delta) }
        band.onStop = { [weak self] in self?.onPlayerStop?() }
        panel?.contentView?.addSubview(band)
        playerBand = band
        return band
    }

    var isPlayerStripVisible: Bool { mode == .player }

    /// The one-line player strip — the pill while you listen with the
    /// content collapsed (Telegram's pinned bar). Persists until playback
    /// ends or the user acts; never auto-hides.
    func showPlayerStrip(_ state: PlayerState) {
        // Transient surfaces (flash receipts, the picker) finish their few
        // seconds; their collapse fires onCollapsed and the strip returns
        // (interaction audit: the 10 Hz ticks were fighting the flash).
        guard panel != nil, mode != .grown, mode != .flash else { return }
        let shellW: CGFloat = 340
        let shellH = H + 8
        if mode != .player {
            expandTimer?.invalidate()
            expandTimer = nil
            expandTitleLayer.isHidden = true
            expandShell(width: shellW, height: shellH, as: .player)
        }
        // The idle pill is deliberately see-through; a strip carrying text
        // is NOT (Safet QA: the window behind — a mic button — bled right
        // through and read as our UI). Same backdrop as the grown panel.
        withoutAnimation {
            pillLayer.backgroundColor = NSColor(r: 33, g: 30, b: 27, a: 245).cgColor
            pillLayer.borderColor = NSColor(r: 255, g: 170, b: 60, a: 140).cgColor
        }
        let band = ensurePlayerBand()
        band.frame = CGRect(x: 12, y: 1, width: shellW - 24, height: shellH - 2)
        band.isHidden = false
        band.configure(title: state.title, playing: state.playing, speed: state.speed,
                       envelope: state.envelope, fraction: state.fraction)
    }

    func hidePlayerStrip() {
        guard mode == .player else { return }
        playerBand?.isHidden = true
        collapseToPill()
    }

    /// In grown mode the SAME band replaces the dots in the bottom band
    /// while this session's stack is playing; nil brings the dots back.
    func setGrownPlayer(_ state: PlayerState?) {
        guard mode == .grown else {
            grownPlayerActive = false
            if state == nil, mode != .player { playerBand?.isHidden = true }
            return
        }
        if let state {
            grownPlayerActive = true
            let band = ensurePlayerBand()
            // The capsule morphs; its MODEL width mid-transition can be the
            // collapsed pill's — size the band off the grown width instead.
            band.frame = CGRect(x: 14, y: 3, width: grownWidth - 28, height: 22)
            band.isHidden = false
            band.configure(title: state.title, playing: state.playing, speed: state.speed,
                           envelope: state.envelope, fraction: state.fraction)
            // The band OWNS the bottom band: dots AND the grown picker row
            // both yield (VF-48 QA: they were overlapping the waveform).
            waveView.isHidden = true
        } else {
            grownPlayerActive = false
            playerBand?.isHidden = true
            // Restore whichever bottom band the stack had (dots or picker).
            relayoutGrown()
        }
    }

    /// While the voice is inside the queue the viewport shrinks to a few
    /// lines, but the text underneath NEVER swaps (Safet QA: replacing the
    /// window every sentence was abrupt): the whole text keeps its layout
    /// and SLIDES so the bright sentence stays centered — the lyrics-view
    /// pattern every music app trained users on. Pass currentItem -1 once
    /// playback ended: the full height returns, everything dimmed heard.
    func renderGrownKaraoke(items: [[String]], currentItem: Int, currentSentence: Int) {
        guard mode == .grown else { return }
        let font = NSFont.systemFont(ofSize: 12.5)
        let spokenColor = NSColor(r: 111, g: 103, b: 92)
        let body = NSMutableAttributedString()
        var currentRange: NSRange?
        for (itemIndex, sentences) in items.enumerated() {
            if body.length > 0 {
                body.append(NSAttributedString(string: "\n\n", attributes: [.font: font]))
            }
            for (sentenceIndex, sentence) in sentences.enumerated() {
                let isSpoken = itemIndex < currentItem
                    || (itemIndex == currentItem && sentenceIndex < currentSentence)
                let isCurrent = itemIndex == currentItem && sentenceIndex == currentSentence
                let color = isCurrent ? Theme.text : (isSpoken ? spokenColor : Theme.text2)
                if sentenceIndex > 0 {
                    body.append(NSAttributedString(string: " ", attributes: [.font: font]))
                }
                let start = body.length
                body.append(NSAttributedString(
                    string: sentence,
                    attributes: [.font: font, .foregroundColor: color]))
                if isCurrent { currentRange = NSRange(location: start, length: body.length - start) }
            }
        }
        let wasCompact = karaokeTextCap != nil
        grownTextView.textStorage?.setAttributedString(body)
        // The viewport is a few lines — but NEVER smaller than the
        // sentence being spoken (Safet QA: a long sentence was clipped
        // mid-read). It grows to fit the bright sentence plus a peek of
        // context, and sits at the compact minimum otherwise.
        if let currentRange, let layoutManager = grownTextView.layoutManager,
           let container = grownTextView.textContainer {
            layoutManager.ensureLayout(for: container)
            let glyphs = layoutManager.glyphRange(forCharacterRange: currentRange, actualCharacterRange: nil)
            let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
            karaokeTextCap = max(68, rect.height + 30)
        } else {
            karaokeTextCap = nil
        }
        // The karaoke text's height differs from the plain render — resize
        // the container to it (callers re-apply the band AFTER this, since
        // relayout restores the dots).
        relayoutGrown()
        if let currentRange {
            // First frame lands in place; every later boundary glides.
            centerKaraoke(on: currentRange, animated: wasCompact)
        }
    }

    /// Keep the sentence being spoken vertically centered in the compact
    /// viewport, sliding to it instead of jumping.
    private func centerKaraoke(on range: NSRange, animated: Bool) {
        guard let layoutManager = grownTextView.layoutManager,
              let container = grownTextView.textContainer else { return }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
        let clip = grownScroll.contentView
        let visible = clip.bounds.height
        let docHeight = grownTextView.frame.height
        let targetY = max(0, min(rect.midY + grownTextView.textContainerInset.height - visible / 2,
                                 max(0, docHeight - visible)))
        let target = NSPoint(x: 0, y: targetY)
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                clip.animator().setBoundsOrigin(target)
            }
        } else {
            clip.setBoundsOrigin(target)
        }
        grownScroll.reflectScrolledClipView(clip)
    }

    func showGrown(_ spec: GrownSpec) {
        guard panel != nil else { return }
        expandTimer?.invalidate()
        expandTimer = nil
        expandTitleLayer.isHidden = true
        grownStreaming = false

        let entering = mode != .grown
        let previousWindowW = panelSize.width
        let previousCapsule = capsuleLayer.frame
        mode = .grown
        grownPlayerActive = false
        playerBand?.isHidden = true
        karaokeTextCap = nil
        let key = spec.contentKey ?? (spec.routesToAssistant ? "assistant" : nil)
        if key == nil || key != grownContentKey {
            composerActive = false
            grownComposer?.stringValue = ""
        }
        grownContentKey = key
        grownRoutesToAssistant = spec.routesToAssistant
        transitionGeneration += 1

        grownStatusLabel.stringValue = spec.title ?? ""
        grownHintLabel.stringValue = spec.hint ?? ""
        let body = NSMutableAttributedString()
        for older in spec.earlier {
            body.append(NSAttributedString(
                string: older + "\n\n",
                attributes: [.font: grownBodyFont, .foregroundColor: Theme.text3]))
        }
        body.append(NSAttributedString(
            string: spec.text,
            attributes: [.font: grownBodyFont,
                         .foregroundColor: spec.consumed ? Theme.text3 : Theme.text]))
        grownTextView.textStorage?.setAttributedString(body)
        withoutAnimation {
            grownBackdropLayer.borderColor = (spec.isAsk ? Theme.accent : Theme.accentDim).cgColor
        }
        relayoutGrown(enteringFrom: entering ? (previousWindowW, previousCapsule) : nil)
        if !spec.earlier.isEmpty {
            grownTextView.scrollToEndOfDocument(nil)
        }
    }

    func beginGrownStream(title: String?, routesToAssistant: Bool = false) {
        showGrown(GrownSpec(
            title: title ?? "Replying…",
            text: "",
            routesToAssistant: routesToAssistant))
        grownStreaming = true
    }

    func appendGrownDelta(_ delta: String) {
        guard mode == .grown, grownStreaming else { return }
        grownTextView.textStorage?.append(NSAttributedString(
            string: delta,
            attributes: [.font: grownBodyFont, .foregroundColor: Theme.text]))
        relayoutGrown()
        grownTextView.scrollToEndOfDocument(nil)
    }

    func finishGrownStream(_ fullText: String, title: String?) {
        guard mode == .grown, grownStreaming else { return }
        grownStreaming = false
        grownStatusLabel.stringValue = title ?? ""
        grownTextView.textStorage?.setAttributedString(NSAttributedString(
            string: fullText,
            attributes: [.font: grownBodyFont, .foregroundColor: Theme.text]))
        relayoutGrown()
    }

    private func relayoutGrown(enteringFrom seed: (windowW: CGFloat, capsule: CGRect)? = nil) {
        guard mode == .grown, let container = grownTextView.textContainer,
              let layoutManager = grownTextView.layoutManager else { return }

        let width = grownWidth
        let inset: CGFloat = 16
        let hasTitle = !grownStatusLabel.stringValue.isEmpty
        let hasHint = !grownHintLabel.stringValue.isEmpty
        let bottomBand: CGFloat = 28
        let composerSpace: CGFloat = composerActive ? 32 : 0

        withoutAnimation {
            grownScroll.frame.size.width = width - inset * 2
            grownTextView.frame.size.width = width - inset * 2
        }
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container).height
        let textHeight = min(max(used + 6, 22), karaokeTextCap ?? grownMaxTextHeight)

        let titleSpace: CGFloat = hasTitle ? 34 : 12
        let hintSpace: CGFloat = hasHint ? 22 : 0
        let totalH = titleSpace + textHeight + hintSpace + composerSpace + bottomBand
        expandedSize = NSSize(width: width, height: totalH)
        recenter()

        let band = NSRect(x: (width - W) / 2, y: 5, width: W, height: H)
        if let seed {
            withoutAnimation {
                let seedX = (width - seed.windowW) / 2 + seed.capsule.origin.x
                let seedRect = CGRect(x: seedX, y: seed.capsule.origin.y,
                                      width: seed.capsule.width, height: seed.capsule.height)
                grownBackdropLayer.isHidden = false
                grownBackdropLayer.frame = seedRect
                grownBackdropLayer.cornerRadius = seed.capsule.height / 2
                capsuleLayer.frame = seedRect
            }
        }

        let layout = {
            self.grownBackdropLayer.isHidden = false
            self.grownBackdropLayer.frame = CGRect(x: 0, y: 0, width: width, height: totalH)
            self.grownBackdropLayer.cornerRadius = 14
            self.pillLayer.isHidden = true
            self.watcherRingLayer.isHidden = true
            self.capsuleLayer.frame = band
        }
        if seed != nil {
            layout()
        } else {
            withoutAnimation(layout)
        }
        waveView.frame = band
        waveView.isHidden = grownPlayerActive

        grownScroll.isHidden = false
        grownScroll.frame = NSRect(x: inset, y: bottomBand + composerSpace + hintSpace,
                                   width: width - inset * 2, height: textHeight)
        grownComposer.isHidden = !composerActive
        if composerActive {
            grownComposer.frame = NSRect(x: inset, y: bottomBand + 4, width: width - inset * 2, height: 24)
        }
        grownHintLabel.isHidden = !hasHint
        if hasHint {
            grownHintLabel.frame = NSRect(x: inset - 2, y: bottomBand + composerSpace + 3,
                                          width: width - inset * 2, height: 15)
        }
        let iconY = totalH - 30
        grownStatusLabel.isHidden = !hasTitle
        if hasTitle {
            grownStatusLabel.frame = NSRect(x: inset - 2, y: iconY + 2, width: width - 140, height: 16)
        }
        let icons: [NSButton] = [iconClose, iconTrash, iconSpeaker, iconType]
        for (index, icon) in icons.enumerated() {
            icon.isHidden = false
            icon.frame = NSRect(x: width - 12 - 20 - CGFloat(index) * 26, y: iconY, width: 20, height: 20)
        }
        if seed != nil {
            let fading: [NSView] = [grownScroll, grownHintLabel, grownStatusLabel] + icons
            fading.forEach { $0.alphaValue = 0 }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                fading.forEach { $0.animator().alphaValue = 1 }
            }
        }
    }

    @objc private func grownTypeTapped() {
        composerActive.toggle()
        relayoutGrown()
        if composerActive {
            Desktop.focus(panel)
            panel.makeFirstResponder(grownComposer)
        }
    }

    @objc private func grownSpeakTapped() {
        onGrownSpeak?(grownTextView.string)
    }

    @objc private func grownTrashTapped() {
        onGrownTrash?()
        hideGrown()
    }

    @objc private func grownCloseTapped() {
        dismissGrown()
    }

    func show() {
        buildSurface()
        recenter()
        panel.orderFront(nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(wokeUp),
            name: NSWorkspace.didWakeNotification, object: nil
        )
    }

    private func buildSurface() {
        panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: W, height: H),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.ignoresMouseEvents = false
        panel.isReleasedWhenClosed = false
        panel.onEscape = { [weak self] in
            guard let self else { return }
            if let onEscape = self.onEscape {
                onEscape()
            } else if self.isGrownVisible {
                self.dismissGrown()
            } else {
                self.collapseNow()
            }
        }

        let rootView = IndicatorView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        rootView.onClick = { [weak self] in
            guard let self else { return }
            if self.isGrownVisible {
                self.onGrownClick?()
                return
            }
            self.collapseNow()
            self.onClick?()
        }
        rootView.onRightClick = { [weak self] view, point in self?.showContextMenu(in: view, at: point) }
        rootView.wantsLayer = true
        rootView.autoresizingMask = [.width, .height]
        let root = rootView.layer!

        grownBackdropLayer = CALayer()
        grownBackdropLayer.backgroundColor = Theme.bg.withAlphaComponent(0.97).cgColor
        grownBackdropLayer.borderColor = Theme.accentDim.cgColor
        grownBackdropLayer.borderWidth = 1
        grownBackdropLayer.cornerRadius = 14
        grownBackdropLayer.isHidden = true
        root.addSublayer(grownBackdropLayer)

        capsuleLayer = CALayer()
        capsuleLayer.frame = CGRect(x: 0, y: 0, width: W, height: H)
        root.addSublayer(capsuleLayer)

        pillLayer = CALayer()
        capsuleLayer.addSublayer(pillLayer)

        watcherRingLayer = CALayer()
        watcherRingLayer.backgroundColor = NSColor.clear.cgColor
        watcherRingLayer.borderColor = Theme.accent.withAlphaComponent(0.45).cgColor
        watcherRingLayer.borderWidth = 1
        watcherRingLayer.opacity = 0
        capsuleLayer.addSublayer(watcherRingLayer)
        layoutCapsule(width: W, height: H)
        paintPillSkin()

        expandTitleLayer = CATextLayer()
        expandTitleLayer.alignmentMode = .center
        expandTitleLayer.truncationMode = .end
        expandTitleLayer.contentsScale = 2
        expandTitleLayer.foregroundColor = Theme.text.cgColor
        expandTitleLayer.zPosition = 5
        expandTitleLayer.isHidden = true
        capsuleLayer.addSublayer(expandTitleLayer)

        panel.contentView = rootView

        waveView = WaveDotsView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        waveView.levelProvider = levelProvider
        rootView.addSubview(waveView)

        grownStatusLabel = NSTextField(labelWithString: "")
        grownStatusLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        grownStatusLabel.textColor = Theme.accent
        grownStatusLabel.lineBreakMode = .byTruncatingTail
        grownStatusLabel.isHidden = true
        rootView.addSubview(grownStatusLabel)

        grownHintLabel = NSTextField(labelWithString: "")
        grownHintLabel.font = .systemFont(ofSize: 11)
        grownHintLabel.textColor = Theme.text3
        grownHintLabel.lineBreakMode = .byTruncatingTail
        grownHintLabel.isHidden = true
        rootView.addSubview(grownHintLabel)

        let grownContent = GrownTextView(
            frame: NSRect(x: 0, y: 0, width: grownWidth - 32, height: 24))
        grownContent.onClick = { [weak self] in self?.onGrownClick?() }
        grownTextView = grownContent
        grownTextView.isEditable = false
        grownTextView.isSelectable = true
        grownTextView.drawsBackground = false
        grownTextView.isRichText = false
        grownTextView.textContainerInset = NSSize(width: 0, height: 2)
        grownTextView.textContainer?.lineFragmentPadding = 0
        grownTextView.textContainer?.widthTracksTextView = true
        grownTextView.isVerticallyResizable = true
        grownTextView.isHorizontallyResizable = false
        grownTextView.autoresizingMask = [.width]
        grownTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        grownScroll = NSScrollView()
        grownScroll.drawsBackground = false
        grownScroll.hasVerticalScroller = true
        grownScroll.scrollerStyle = .overlay
        grownScroll.documentView = grownTextView
        grownScroll.isHidden = true
        rootView.addSubview(grownScroll)

        func makeIcon(_ symbol: String, label: String, action: Selector) -> NSButton {
            let button = NSButton(
                image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
                    .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold)) ?? NSImage(),
                target: self, action: action)
            button.isBordered = false
            button.contentTintColor = Theme.text2
            button.wantsLayer = true
            button.layer?.backgroundColor = Theme.card.cgColor
            button.layer?.borderColor = Theme.border.cgColor
            button.layer?.borderWidth = 1
            button.layer?.cornerRadius = 10
            button.setAccessibilityLabel(label)
            button.isHidden = true
            rootView.addSubview(button)
            return button
        }
        iconSpeaker = makeIcon("speaker.wave.2.fill", label: "Read aloud", action: #selector(grownSpeakTapped))
        iconTrash = makeIcon("trash", label: "Done with this", action: #selector(grownTrashTapped))
        iconClose = makeIcon("xmark", label: "Close", action: #selector(grownCloseTapped))
        iconType = makeIcon("keyboard", label: "Type a reply", action: #selector(grownTypeTapped))

        grownComposer = NSTextField()
        grownComposer.isBordered = false
        grownComposer.focusRingType = .none
        grownComposer.wantsLayer = true
        grownComposer.layer?.backgroundColor = Theme.bgLighter.cgColor
        grownComposer.layer?.borderColor = Theme.border.cgColor
        grownComposer.layer?.borderWidth = 1
        grownComposer.layer?.cornerRadius = 8
        grownComposer.font = NSFont.systemFont(ofSize: 12.5)
        grownComposer.textColor = Theme.text
        grownComposer.backgroundColor = .clear
        grownComposer.placeholderAttributedString = NSAttributedString(
            string: "Type a reply, Return sends",
            attributes: [.font: NSFont.systemFont(ofSize: 12.5),
                         .foregroundColor: Theme.text3])
        grownComposer.delegate = self
        grownComposer.isHidden = true
        rootView.addSubview(grownComposer)

        applyState()
    }

    @objc private func screenChanged() {
        recenter()
        applyState()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.recenter()
        }
    }

    @objc private func wokeUp() {
        recenter()
        applyState()
    }

    private func recenter() {
        guard let display = DisplayTopology.primary else { return }
        let frame = display.frame
        let size = panelSize
        let x = (frame.minX + (frame.width - size.width) / 2).rounded()
        let y = (frame.minY + 5).rounded()
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }

    func setState(_ newState: AppState) {
        state = newState
        applyState()
        if newState == .done {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                if self.state == .done { self.state = .idle; self.applyState() }
            }
        }
    }

    func setSessionActive(_ active: Bool) {
        sessionActive = active
    }

    func setWatcherActive(_ active: Bool) {
        watcherActive = active
        applyState()
    }

    func setAnnotating(_ active: Bool) {
        annotating = active
        applyState()
    }

    func setUnread(_ value: Bool) {
        unread = value
        applyState()
    }

    func setAgentActivity(_ activity: AgentActivity) {
        agentActivity = activity
        applyState()
    }

    func setTTSStatus(_ snapshot: TTSStatusSnapshot) {
        ttsSnapshot = snapshot
        applyState()
    }

    private func applyState() {
        guard let waveView else { return }
        waveView.mode = PillVisual.mode(state: state, annotating: annotating,
                                        agent: agentActivity, tts: ttsSnapshot)
        if waveView.unread != unread { waveView.unread = unread }
        withoutAnimation { watcherRingLayer.opacity = watcherActive ? 1 : 0 }
    }

    func flashCapturePulse() {
        guard sessionActive, let watcherRingLayer else { return }
        watcherRingLayer.removeAnimation(forKey: "captureFlash")
        let resting = watcherRingLayer.opacity
        let ease = CAMediaTimingFunction(name: .easeInEaseOut)
        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.values = [resting, 1, resting]
        opacity.keyTimes = [0, 0.45, 1]
        opacity.timingFunctions = [ease, ease]
        let color = CAKeyframeAnimation(keyPath: "borderColor")
        let dim = watcherRingLayer.borderColor ?? Theme.accentDim.cgColor
        color.values = [dim, Theme.accent.cgColor, dim]
        color.keyTimes = [0, 0.45, 1]
        color.timingFunctions = [ease, ease]
        let flash = CAAnimationGroup()
        flash.animations = [opacity, color]
        flash.duration = 0.4
        flash.isRemovedOnCompletion = true
        watcherRingLayer.add(flash, forKey: "captureFlash")
    }

    private func showContextMenu(in view: NSView, at point: NSPoint) {
        let menu = NSMenu()
        let sessionItem = menu.addItem(
            withTitle: sessionActive ? "End Continuous Capture" : "Start Continuous Capture",
            action: #selector(ctxToggleSession), keyEquivalent: "")
        sessionItem.target = self
        let watcherItem = menu.addItem(
            withTitle: "Watch Workflow",
            action: #selector(ctxToggleWatcher), keyEquivalent: "")
        watcherItem.target = self
        watcherItem.state = watcherActive ? .on : .off
        menu.addItem(withTitle: "Annotate Screen", action: #selector(ctxAnnotate), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show Next Queue", action: #selector(ctxShowQueue), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Edit Next Queue…", action: #selector(ctxEditQueue), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Dictation History", action: #selector(ctxHistory), keyEquivalent: "").target = self
        let removals = onSessionRemovals?() ?? []
        if !removals.isEmpty {
            let removeMenu = NSMenu(title: "Remove Session")
            for (id, label) in removals {
                let item = NSMenuItem(title: label, action: #selector(ctxRemoveSession(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = id
                removeMenu.addItem(item)
            }
            let removeItem = menu.addItem(withTitle: "Remove Session", action: nil, keyEquivalent: "")
            menu.setSubmenu(removeMenu, for: removeItem)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Voice Flow", action: #selector(ctxQuit), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: point, in: view)
    }
    @objc private func ctxToggleSession() { onToggleSession?() }
    @objc private func ctxToggleWatcher() { onToggleWatcher?() }
    @objc private func ctxAnnotate() { onToggleAnnotate?() }
    @objc private func ctxShowQueue() { onShowQueue?() }
    @objc private func ctxEditQueue() { NextQueue.shared?.showEditor() }
    @objc private func ctxHistory() { onShowHistory?() }
    @objc private func ctxRemoveSession(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { onRemoveSession?(id) }
    }
    @objc private func ctxQuit() { onQuit?() }
}

extension FloatingIndicator: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView,
                 doCommandBy commandSelector: Selector) -> Bool {
        guard control === grownComposer else { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let text = grownComposer.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return true }
            grownComposer.stringValue = ""
            composerActive = false
            relayoutGrown()
            onGrownTypedReply?(text)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            composerActive = false
            relayoutGrown()
            return true
        }
        return false
    }
}

class IndicatorView: NSView {
    var onClick: (() -> Void)?
    var onRightClick: ((NSView, NSPoint) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func rightMouseDown(with event: NSEvent) {
        onRightClick?(self, convert(event.locationInWindow, from: nil))
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Session player band (ticket VF-48)
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

/// The waveform IS the progress bar and the scrubber (WhatsApp voice
/// notes): lit bars are what's played, click or drag anywhere to seek.
/// Bars come from the audio's RMS envelope; the two at the playhead
/// breathe while playing.
final class WaveformView: NSView {
    var onSeek: ((Double) -> Void)?
    private var envelope: [Float] = []
    private var fraction: Double = 0
    private var playing = false
    private var phase: Double = 0
    private var pulseTimer: Timer?
    /// Slim fixed-pitch bars — the count follows the width so the bars
    /// never fatten into capsules (VF-48 QA).
    private var barCount: Int { max(8, Int(bounds.width / 4.5)) }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(envelope: [Float], fraction: Double, playing: Bool) {
        self.envelope = envelope
        self.fraction = max(0, min(1, fraction))
        if playing != self.playing {
            self.playing = playing
            pulseTimer?.invalidate()
            pulseTimer = nil
            if playing {
                pulseTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 12.0, repeats: true) { [weak self] _ in
                    self?.phase += 0.55
                    self?.needsDisplay = true
                }
            }
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let width = bounds.width, height = bounds.height
        guard width > 10, height > 4 else { return }
        let barCount = self.barCount
        let gap: CGFloat = 2
        let barWidth = max(1.5, min(3, (width - gap * CGFloat(barCount - 1)) / CGFloat(barCount)))
        let litColor = NSColor(r: 255, g: 194, b: 75)
        let dimColor = NSColor(r: 69, g: 63, b: 56)
        let litBars = fraction * Double(barCount)
        for bar in 0..<barCount {
            var level: CGFloat = 0.45
            if !envelope.isEmpty {
                let bucket = min(envelope.count - 1, bar * envelope.count / barCount)
                level = CGFloat(max(0.18, min(1, envelope[bucket] * 2.2)))
            }
            // The pair at the playhead breathes while the voice speaks.
            let isHot = playing && abs(Double(bar) + 0.5 - litBars) < 1.2
            if isHot { level = min(1, level * (0.75 + 0.45 * CGFloat(abs(sin(phase + Double(bar)))))) }
            let barHeight = max(3, height * level)
            let rect = NSRect(x: CGFloat(bar) * (barWidth + gap),
                              y: (height - barHeight) / 2,
                              width: barWidth, height: barHeight)
            let lit = Double(bar) + 0.5 <= litBars || isHot
            (lit ? litColor : dimColor).setFill()
            NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
        }
    }

    private func seek(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        onSeek?(max(0, min(1, Double(x / max(1, bounds.width)))))
    }

    override func mouseDown(with event: NSEvent) { seek(with: event) }
    override func mouseDragged(with event: NSEvent) { seek(with: event) }
}

/// One row, used at every size (Safet's rule — one action, one
/// visualization): title on the left, the waveform-scrubber in the middle,
/// play/pause and the ±0.1× speed chip on the right. No ✕, no stop.
final class PlayerBandView: NSView {
    var onToggle: (() -> Void)?
    var onSpeed: ((Double) -> Void)?
    var onStop: (() -> Void)?
    var onSeek: ((Double) -> Void)? {
        didSet { wave.onSeek = onSeek }
    }

    private let titleLabel = NSTextField(labelWithString: "")
    private let wave = WaveformView()
    private let playButton = NSButton()
    private let speedChip = NSButton()
    private let stopButton = NSButton()
    private var playing = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        titleLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        titleLabel.textColor = Theme.text
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)
        addSubview(wave)
        playButton.isBordered = false
        playButton.bezelStyle = .regularSquare
        playButton.imagePosition = .imageOnly
        playButton.target = self
        playButton.action = #selector(togglePressed)
        addSubview(playButton)
        speedChip.isBordered = false
        speedChip.bezelStyle = .regularSquare
        speedChip.wantsLayer = true
        speedChip.layer?.backgroundColor = NSColor(r: 255, g: 194, b: 75, a: 30).cgColor
        speedChip.layer?.cornerRadius = 7
        speedChip.target = self
        speedChip.action = #selector(speedPressed)
        addSubview(speedChip)
        // A real STOP, distinct from pause (Safet QA: "right now it's
        // sitting at paused" with no way out).
        stopButton.isBordered = false
        stopButton.bezelStyle = .regularSquare
        stopButton.imagePosition = .imageOnly
        stopButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "stop")?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .bold))
        stopButton.contentTintColor = Theme.text2
        stopButton.target = self
        stopButton.action = #selector(stopPressed)
        addSubview(stopButton)
    }

    required init?(coder: NSCoder) { fatalError("unused") }

    func configure(title: String, playing: Bool, speed: Double,
                   envelope: [Float], fraction: Double) {
        self.playing = playing
        titleLabel.stringValue = title
        let symbol = playing ? "pause.fill" : "play.fill"
        playButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: playing ? "pause" : "play")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        playButton.contentTintColor = NSColor(r: 255, g: 194, b: 75)
        let label = String(format: speed.truncatingRemainder(dividingBy: 1) == 0 ? "%.0f×" : "%.1f×", speed)
        // Two-way chip (Safet QA: "no way to slow down"): the chevrons ARE
        // the buttons — left half −0.1, right half +0.1.
        let title = NSMutableAttributedString(
            string: "‹ ",
            attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .bold),
                         .foregroundColor: NSColor(r: 255, g: 194, b: 75, a: 140)])
        title.append(NSAttributedString(
            string: label,
            attributes: [.font: NSFont.systemFont(ofSize: 9.5, weight: .bold),
                         .foregroundColor: NSColor(r: 255, g: 194, b: 75)]))
        title.append(NSAttributedString(
            string: " ›",
            attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .bold),
                         .foregroundColor: NSColor(r: 255, g: 194, b: 75, a: 140)]))
        speedChip.attributedTitle = title
        wave.update(envelope: envelope, fraction: fraction, playing: playing)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        titleLabel.sizeToFit()
        let titleWidth = min(titleLabel.frame.width, bounds.width * 0.42)
        titleLabel.frame = NSRect(x: 2, y: (height - titleLabel.frame.height) / 2,
                                  width: titleWidth, height: titleLabel.frame.height)
        stopButton.frame = NSRect(x: bounds.width - 16, y: (height - 16) / 2,
                                  width: 16, height: 16)
        let chipWidth: CGFloat = 52
        speedChip.frame = NSRect(x: stopButton.frame.minX - 8 - chipWidth, y: (height - 14) / 2,
                                 width: chipWidth, height: 14)
        playButton.frame = NSRect(x: speedChip.frame.minX - 24, y: (height - 18) / 2,
                                  width: 18, height: 18)
        // The waveform stays compact and centered in the gap — never a
        // full-width run of fat bars (VF-48 QA).
        let waveX = titleLabel.frame.maxX + 10
        let available = max(30, playButton.frame.minX - 10 - waveX)
        let waveWidth = min(150, available)
        wave.frame = NSRect(x: waveX + (available - waveWidth) / 2, y: 3,
                            width: waveWidth, height: height - 6)
    }

    @objc private func togglePressed() { onToggle?() }

    @objc private func stopPressed() { onStop?() }

    @objc private func speedPressed() {
        guard let event = NSApp.currentEvent else {
            onSpeed?(0.1)
            return
        }
        let point = speedChip.convert(event.locationInWindow, from: nil)
        let slower = event.modifierFlags.contains(.shift) || point.x < speedChip.bounds.midX
        onSpeed?(slower ? -0.1 : 0.1)
    }
}

/// A normal selectable reply body: a simple click opens the Assistant, while
/// dragging to select text remains available and does not trigger navigation.
private final class GrownTextView: NSTextView {
    var onClick: (() -> Void)?

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        if selectedRange().length == 0 { onClick?() }
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Dictation history entry (shown in the ChatPanel Dictations tab)
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

/// Where a capture went. Stored as data only — the Inbox filter chips are the
/// one place it surfaces; rows never label it (panel redesign, ticket #15).
enum CaptureDestination: String, Codable {
    case pasted      // landed in the frontmost app (classic dictation)
    case kept        // brain dump — recorded into Voice Flow only (ticket #2)
    case assistant   // routed to the in-app assistant
    case session     // routed to a Claude session
}

struct HistoryEntry: Codable {
    var text: String
    var time: String
    /// Full creation date-time for processing cursors. Optional so existing
    /// history continues to decode without rewriting or dropping any fields.
    var timestamp: String?
    /// Stable identity for Continue-append and cross-device sync upserts
    /// (ticket #36). Optional so existing entries keep decoding; assigned
    /// lazily the first time identity is needed.
    var id: String?
    // Optional so pre-redesign dictations.json entries still decode:
    // nil destination = pasted, nil seen = already revisited.
    var destination: CaptureDestination?
    var seen: Bool?
    /// Optional so existing dictations.json and mobile records keep decoding.
    /// Local paths are intentionally not synced to Android.
    var capability: CaptureCapability?
    var attachments: [String]?
    var captureId: String?

    var effectiveDestination: CaptureDestination { destination ?? .pasted }
    /// Only kept items carry unread semantics.
    var isUnrevisited: Bool { effectiveDestination == .kept && seen == false }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Dictations view — browsable, copyable dictation history
//  Hosted as a tab inside ChatPanel. Persists to
//  ~/.config/voice-flow/dictations.json so history survives restarts.
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

final class DictationsView: NSView, NSGestureRecognizerDelegate {
    /// Synchronous portable persistence hook, installed by the cloud adapter.
    static var onPersist: (([HistoryEntry]) -> Void)?
    /// The Inbox filters — views over HistoryEntry.destination.
    private enum InboxFilter: Int, CaseIterable {
        case all, kept, pasted, assistant
        var label: String {
            switch self {
            case .all: return "All"; case .kept: return "Kept"
            case .pasted: return "Pasted"; case .assistant: return "Assistant"
            }
        }
        func matches(_ entry: HistoryEntry) -> Bool {
            switch self {
            case .all: return true
            case .kept: return entry.effectiveDestination == .kept
            case .pasted: return entry.effectiveDestination == .pasted
            case .assistant: return entry.effectiveDestination == .assistant
            }
        }
    }

    private var entries: [HistoryEntry] = []
    private var filter: InboxFilter = .all
    private var chipButtons: [NSButton] = []
    private var contentStack: NSView!          // flipped document view
    private var emptyView: NSView!
    private var scrollView: NSScrollView!

    private let renderCap = 60
    private let storeCap = 200
    private static let storeURL = VoiceFlowPaths.shared.file("dictations.json")

    /// Kept items not yet revisited — surfaced on the Kept chip and usable
    /// for a future tab badge.
    var unrevisitedCount: Int { entries.filter { $0.isUnrevisited }.count + undelivered.count }
    var onRetryRecording: ((UUID) -> Void)?
    var onDeleteRecording: ((UUID) -> Void)?
    var undelivered: [PendingRecording] = [] {
        didSet {
            styleChips()
            rebuildContent()
        }
    }
    var onUnreadChanged: ((Int) -> Void)?
    /// Hover "Continue" tapped on a row — carries the entry's stable id so
    /// the capture pipeline can freeze the append target (ticket #36).
    var onContinueRequested: ((String) -> Void)?
    /// The entry currently receiving a continuation. Kept independently of
    /// any one button instance so rebuilds, scrolling, and hotkey stops cannot
    /// leave stale row chrome behind.
    private var activeContinuationEntryId: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        entries = DictationsView.loadEntries()
        setupUI()
        rebuildContent()
    }
    required init?(coder: NSCoder) { fatalError() }
    convenience init() { self.init(frame: .zero) }

    private func setupUI() {
        let chipsRow = NSStackView()
        chipsRow.orientation = .horizontal
        chipsRow.spacing = 6
        chipsRow.translatesAutoresizingMaskIntoConstraints = false
        for f in InboxFilter.allCases {
            let chip = PaddedInlineButton(title: f.label, target: self, action: #selector(chipTapped(_:)))
            chip.tag = f.rawValue
            chip.isBordered = false
            chip.font = .systemFont(ofSize: 10.5, weight: .semibold)
            chip.wantsLayer = true
            chip.layer?.cornerRadius = 10
            chip.layer?.borderWidth = 1
            chip.translatesAutoresizingMaskIntoConstraints = false
            chip.heightAnchor.constraint(equalToConstant: 20).isActive = true
            chipButtons.append(chip)
            chipsRow.addArrangedSubview(chip)
        }
        styleChips()

        contentStack = FlippedView()
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        emptyView = makeEmptyState()
        emptyView.translatesAutoresizingMaskIntoConstraints = false

        scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = contentStack
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(chipsRow)
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            chipsRow.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            chipsRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            scrollView.topAnchor.constraint(equalTo: chipsRow.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            contentStack.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
        ])
    }

    private func styleChips() {
        for chip in chipButtons {
            let isOn = chip.tag == filter.rawValue
            if chip.tag == InboxFilter.kept.rawValue, unrevisitedCount > 0 {
                chip.title = "Kept \(unrevisitedCount)"
            } else if chip.tag == InboxFilter.kept.rawValue {
                chip.title = "Kept"
            }
            chip.contentTintColor = isOn ? Theme.bg : Theme.text2
            chip.layer?.backgroundColor = isOn ? Theme.accent.cgColor : NSColor.clear.cgColor
            chip.layer?.borderColor = isOn ? Theme.accent.cgColor : Theme.borderHover.cgColor
        }
    }

    @objc private func chipTapped(_ sender: NSButton) {
        filter = InboxFilter(rawValue: sender.tag) ?? .all
        styleChips()
        rebuildContent()
    }

    func addEntry(text: String, time: String,
                  timestamp: String? = nil,
                  destination: CaptureDestination = .pasted, seen: Bool? = nil,
                  capability: CaptureCapability? = nil,
                  attachments: [String] = [], captureId: String? = nil,
                  id: String? = nil) {
        entries.insert(HistoryEntry(text: text, time: time,
                                    timestamp: timestamp ?? Self.fullTimestamp(),
                                    id: id ?? UUID().uuidString,
                                    destination: destination, seen: seen,
                                    capability: capability,
                                    attachments: attachments.isEmpty ? nil : attachments,
                                    captureId: captureId), at: 0)
        if entries.count > storeCap { entries = Array(entries.prefix(storeCap)) }
        DictationsView.saveEntries(entries)
        styleChips()
        rebuildContent()
        onUnreadChanged?(unrevisitedCount)
    }

    /// Continue-append (ticket #36): the new transcript joins the existing
    /// entry with a paragraph break; the entry becomes "new" again — fresh
    /// timestamp, unseen, top of the list — so the intake watermark picks it
    /// back up. Falls back to a fresh kept entry if the target is gone.
    func appendToEntry(id: String, text: String) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else {
            addEntry(text: text, time: Self.clockTime(), destination: .kept,
                     seen: false, capability: .dictate)
            return
        }
        var entry = entries[idx]
        entry.text += "\n\n" + text
        entry.time = Self.clockTime()
        entry.timestamp = Self.fullTimestamp()
        entry.seen = false
        entries.remove(at: idx)
        entries.insert(entry, at: 0)
        DictationsView.saveEntries(entries)
        styleChips()
        rebuildContent()
        onUnreadChanged?(unrevisitedCount)
    }

    /// Keep the row affordance aligned with the recorder's actual state.
    /// Rebuilding also makes a newly opened/scrolled row show Stop while its
    /// continuation is active.
    func setContinuationActive(entryId: String?) {
        activeContinuationEntryId = entryId
        rebuildContent()
    }

    /// Sync path (ticket #36): the phone sends whole entries with stable ids.
    /// A known id whose text changed is an update-in-place (continued on the
    /// phone) — refresh text/timestamp, reset unseen, re-sort to top; an
    /// unknown id is a plain add that adopts the phone's id.
    func upsertEntry(id: String?, text: String, time: String, timestamp: String?,
                     destination: CaptureDestination, seen: Bool?) {
        if let id, let idx = entries.firstIndex(where: { $0.id == id }) {
            guard entries[idx].text != text else { return }
            var entry = entries[idx]
            entry.text = text
            entry.time = time
            entry.timestamp = timestamp ?? Self.fullTimestamp()
            entry.seen = false
            entries.remove(at: idx)
            entries.insert(entry, at: 0)
            DictationsView.saveEntries(entries)
            styleChips()
            rebuildContent()
            onUnreadChanged?(unrevisitedCount)
        } else {
            addEntry(text: text, time: time, timestamp: timestamp,
                     destination: destination, seen: seen, id: id)
        }
    }

    private static func fullTimestamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    private static func clockTime() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date())
    }

    private func rebuildContent() {
        contentStack.subviews.forEach { $0.removeFromSuperview() }

        // Filtered, newest first, capped. Rows are nothing but the words
        // (panel redesign): destination and time stay data, not chrome.
        let visible = entries.enumerated()
            .filter { filter.matches($0.element) }
            .prefix(renderCap)

        let waiting = filter == .all || filter == .kept ? undelivered : []
        if visible.isEmpty && waiting.isEmpty {
            contentStack.addSubview(emptyView)
            NSLayoutConstraint.activate([
                emptyView.topAnchor.constraint(equalTo: contentStack.topAnchor, constant: 60),
                emptyView.centerXAnchor.constraint(equalTo: contentStack.centerXAnchor),
            ])
            return
        }

        var topAnchor = contentStack.topAnchor
        let cards = waiting.map(makeUndeliveredCard)
            + visible.map { makeCard(entry: $0.element, index: $0.offset) }
        for card in cards {
            card.translatesAutoresizingMaskIntoConstraints = false
            contentStack.addSubview(card)
            NSLayoutConstraint.activate([
                card.topAnchor.constraint(equalTo: topAnchor, constant: 6),
                card.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor),
                card.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor),
            ])
            topAnchor = card.bottomAnchor
        }

        // Pin bottom to size the document view for scrolling
        let bottom = topAnchor.constraint(equalTo: contentStack.bottomAnchor, constant: -12)
        bottom.priority = .defaultLow
        bottom.isActive = true
    }

    private func makeUndeliveredCard(_ recording: PendingRecording) -> NSView {
        let card = NSView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.backgroundColor = Theme.card.cgColor
        card.layer?.borderWidth = 1
        card.layer?.borderColor = Theme.accent.cgColor

        let when = recording.recordedAt.formatted(date: .abbreviated, time: .shortened)
        let title = NSTextField(labelWithString: "Not sent: \(Int(recording.seconds.rounded())) s recording, \(when)")
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.textColor = Theme.text
        var reason = "Not transcribed yet"
        if case .failed(let message) = recording.status { reason = message }
        let detail = NSTextField(wrappingLabelWithString: reason)
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = Theme.text2
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let words = NSStackView(views: [title, detail])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 2

        let delete = undeliveredButton("Delete", #selector(deleteClicked(_:)), for: recording,
                                       color: Theme.text2, toolTip: "Delete this recording for good")
        let retry = undeliveredButton("Send again", #selector(retryClicked(_:)), for: recording,
                                      color: Theme.accent, toolTip: "Transcribe this recording into your Inbox")
        let row = NSStackView(views: [words, NSView(), delete, retry])
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])
        return card
    }

    private func undeliveredButton(_ title: String, _ action: Selector, for recording: PendingRecording,
                                   color: NSColor, toolTip: String) -> NSButton {
        let button = PaddedInlineButton(title: title, target: self, action: action)
        button.isBordered = false
        button.font = .systemFont(ofSize: 12, weight: .semibold)
        button.contentTintColor = color
        button.identifier = NSUserInterfaceItemIdentifier(recording.id.uuidString)
        button.toolTip = toolTip
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    @objc private func deleteClicked(_ sender: NSButton) {
        guard let id = sender.identifier.flatMap({ UUID(uuidString: $0.rawValue) }) else { return }
        onDeleteRecording?(id)
    }

    @objc private func retryClicked(_ sender: NSButton) {
        guard let id = sender.identifier.flatMap({ UUID(uuidString: $0.rawValue) }) else { return }
        sender.isEnabled = false
        sender.title = "Sending…"
        onRetryRecording?(id)
    }

    private func makeCard(entry: HistoryEntry, index: Int) -> NSView {
        let card = InboxCard()
        card.entryIndex = index
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.backgroundColor = Theme.card.cgColor
        card.layer?.borderWidth = 1
        card.layer?.borderColor = Theme.border.cgColor
        let attachments = entry.attachments ?? []
        card.toolTip = attachments.isEmpty ? "Click to copy" : "Click to copy text + image"

        let textLabel = NSTextField(wrappingLabelWithString: entry.text)
        textLabel.font = .systemFont(ofSize: 13)
        // Unrevisited brain dumps read bright; everything else is quiet.
        textLabel.textColor = entry.isUnrevisited ? Theme.text : Theme.text2
        textLabel.maximumNumberOfLines = 0
        textLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        card.textLabel = textLabel

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        if let thumbnail = HistoryAttachmentThumbnail(paths: attachments) {
            row.addArrangedSubview(thumbnail)
        }
        row.addArrangedSubview(textLabel)
        textLabel.translatesAutoresizingMaskIntoConstraints = false

        // Hover-only "Continue" (ticket #36): dictate more into this entry.
        let continueBtn = PaddedInlineButton(title: "Continue", target: self,
                                             action: #selector(continueClicked(_:)))
        continueBtn.setButtonType(.toggle)
        continueBtn.bezelStyle = .inline
        continueBtn.font = .systemFont(ofSize: 11)
        continueBtn.tag = index
        continueBtn.toolTip = "Continue this dictation — record and append"
        let continuationActive = entry.id == activeContinuationEntryId
        continueBtn.state = continuationActive ? .on : .off
        continueBtn.title = continuationActive ? "Stop" : "Continue"
        continueBtn.alphaValue = continuationActive ? 1 : 0
        continueBtn.setContentHuggingPriority(.required, for: .horizontal)
        continueBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.addArrangedSubview(continueBtn)
        card.hoverAction = continueBtn

        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])

        let click = NSClickGestureRecognizer(target: self, action: #selector(cardClicked(_:)))
        click.delegate = self
        card.addGestureRecognizer(click)
        return card
    }

    /// Let a click over the VISIBLE Continue button reach the button itself
    /// (native press + action) instead of being consumed by the card's
    /// copy recognizer. An invisible button never captures the click.
    func gestureRecognizerShouldBegin(_ gesture: NSGestureRecognizer) -> Bool {
        guard let card = gesture.view as? InboxCard,
              let btn = card.hoverAction, btn.alphaValue > 0.5,
              let host = btn.superview else { return true }
        return !btn.frame.contains(gesture.location(in: host))
    }

    /// Click = copy (green flash) and, for an unrevisited brain dump,
    /// mark it revisited.
    @objc private func cardClicked(_ gesture: NSClickGestureRecognizer) {
        guard let card = gesture.view as? InboxCard,
              card.entryIndex >= 0, card.entryIndex < entries.count else { return }
        // A click on the hover Continue button belongs to the button, not
        // the card's copy behavior.
        if let btn = card.hoverAction, let host = btn.superview,
           btn.frame.contains(gesture.location(in: host)) { return }
        let entry = entries[card.entryIndex]

        CaptureClipboard.copy(text: entry.text, attachmentPaths: entry.attachments ?? [],
                              to: Desktop.pasteboard)

        card.layer?.backgroundColor = NSColor(r: 120, g: 180, b: 100, a: 15).cgColor
        card.layer?.borderColor = NSColor(r: 120, g: 180, b: 100, a: 30).cgColor
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            card.layer?.backgroundColor = Theme.card.cgColor
            card.layer?.borderColor = Theme.border.cgColor
        }

        if entry.isUnrevisited {
            entries[card.entryIndex].seen = true
            DictationsView.saveEntries(entries)
            card.textLabel?.textColor = Theme.text2
            styleChips()
            onUnreadChanged?(unrevisitedCount)
        }
    }

    /// Hover "Continue": pin down the entry's stable id (assigning one to a
    /// pre-#36 entry on first use), then hand it to the capture pipeline.
    @objc private func continueClicked(_ sender: NSButton) {
        guard sender.alphaValue > 0.5 else { return }
        let index = sender.tag
        guard index >= 0, index < entries.count else { return }
        if entries[index].id == nil {
            entries[index].id = UUID().uuidString
            DictationsView.saveEntries(entries)
        }
        guard let id = entries[index].id else { return }
        onContinueRequested?(id)
    }

    private func makeEmptyState() -> NSView {
        let v = NSStackView()
        v.orientation = .vertical
        v.alignment = .centerX
        v.spacing = 8

        let bundle = Bundle.main
        if let iconPath = bundle.path(forResource: "icon", ofType: "icns"),
           let img = NSImage(contentsOfFile: iconPath) {
            let iv = NSImageView(image: img)
            iv.imageScaling = .scaleProportionallyDown
            iv.translatesAutoresizingMaskIntoConstraints = false
            iv.widthAnchor.constraint(equalToConstant: 72).isActive = true
            iv.heightAnchor.constraint(equalToConstant: 72).isActive = true
            v.addArrangedSubview(iv)
        }

        let t = NSTextField(labelWithString: "No dictations yet")
        t.font = .systemFont(ofSize: 14, weight: .medium)
        t.textColor = Theme.text2
        t.alignment = .center
        v.addArrangedSubview(t)

        let h = NSTextField(labelWithString: "Your dictations will appear here")
        h.font = .systemFont(ofSize: 12)
        h.textColor = Theme.text3
        h.alignment = .center
        v.addArrangedSubview(h)

        return v
    }

    // ── Persistence ────────────────────────────────────

    /// Newest-first dictations straight from the store (used by the MCP
    /// get_recent_dictations tool — no UI involved).
    func reloadSavedEntries() {
        entries = Self.loadEntries()
        styleChips()
        rebuildContent()
        onUnreadChanged?(unrevisitedCount)
    }

    static func projectPortableEntries(_ entries: [HistoryEntry]) {
        saveEntries(entries)
    }

    static func recentEntries(limit: Int) -> [HistoryEntry] {
        Array(loadEntries().prefix(max(0, limit)))
    }

    private static func loadEntries() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: storeURL),
              var list = try? JSONDecoder().decode([HistoryEntry].self, from: data) else { return [] }
        // One-time compatibility migration for pre-Continue history. IDs must
        // be durable before sync exports an entry; otherwise Android invents
        // an identity the Mac cannot recognize when the continued text returns.
        var migrated = false
        for index in list.indices where list[index].id?.isEmpty ?? true {
            list[index].id = UUID().uuidString
            migrated = true
        }
        if migrated { saveEntries(list) }
        return list
    }

    private static func saveEntries(_ entries: [HistoryEntry]) {
        onPersist?(entries)
        let dir = storeURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: storeURL, options: .atomic)
        }
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Messages view — everything agents pushed over MCP
//  Hosted as the ChatPanel's MAIN tab. Persists to
//  ~/.config/voice-flow/messages.json so the history outlives the
//  sessions (and app restarts) that produced it.
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

struct AgentMessageEntry: Codable {
    let time: String
    let session: String
    let text: String
    let isAsk: Bool
}

final class MessagesView: NSView {
    private var entries: [AgentMessageEntry] = []
    private var contentStack: NSView!          // flipped document view
    private var emptyView: NSView!
    private var scrollView: NSScrollView!

    private let renderCap = 60
    private let storeCap = 200
    private static let storeURL = VoiceFlowPaths.shared.file("messages.json")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        entries = MessagesView.loadEntries()
        setupUI()
        rebuildContent()
    }
    required init?(coder: NSCoder) { fatalError() }
    convenience init() { self.init(frame: .zero) }

    private func setupUI() {
        let secLabel = NSTextField(labelWithString: "FROM YOUR AGENTS")
        secLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        secLabel.textColor = Theme.text3
        secLabel.translatesAutoresizingMaskIntoConstraints = false

        contentStack = FlippedView()
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        emptyView = makeEmptyState()
        emptyView.translatesAutoresizingMaskIntoConstraints = false

        scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = contentStack
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(secLabel)
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            secLabel.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            secLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            scrollView.topAnchor.constraint(equalTo: secLabel.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            contentStack.widthAnchor.constraint(equalTo: scrollView.widthAnchor),
        ])
    }

    func addEntry(time: String, session: String, text: String, isAsk: Bool) {
        // A re-sent duplicate (agent retry loops) refreshes the newest
        // entry's time instead of piling up identical rows.
        if let newest = entries.first, newest.session == session,
           newest.text == text, newest.isAsk == isAsk {
            entries.removeFirst()
        }
        entries.insert(AgentMessageEntry(time: time, session: session, text: text, isAsk: isAsk), at: 0)
        if entries.count > storeCap { entries = Array(entries.prefix(storeCap)) }
        MessagesView.saveEntries(entries)
        rebuildContent()
    }

    private func rebuildContent() {
        contentStack.subviews.forEach { $0.removeFromSuperview() }

        if entries.isEmpty {
            contentStack.addSubview(emptyView)
            NSLayoutConstraint.activate([
                emptyView.topAnchor.constraint(equalTo: contentStack.topAnchor, constant: 60),
                emptyView.centerXAnchor.constraint(equalTo: contentStack.centerXAnchor),
            ])
            return
        }

        var topAnchor = contentStack.topAnchor
        for entry in entries.prefix(renderCap) {
            let card = makeCard(entry)
            card.translatesAutoresizingMaskIntoConstraints = false
            contentStack.addSubview(card)
            NSLayoutConstraint.activate([
                card.topAnchor.constraint(equalTo: topAnchor, constant: 6),
                card.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor),
                card.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor),
            ])
            topAnchor = card.bottomAnchor
        }

        let bottom = topAnchor.constraint(equalTo: contentStack.bottomAnchor, constant: -12)
        bottom.priority = .defaultLow
        bottom.isActive = true
    }

    private func makeCard(_ entry: AgentMessageEntry) -> NSView {
        let card = HoverCardView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.backgroundColor = Theme.card.cgColor
        card.layer?.borderWidth = 1
        card.layer?.borderColor = Theme.border.cgColor

        let sessionLabel = NSTextField(labelWithString: entry.isAsk ? "\(entry.session) · ask" : entry.session)
        sessionLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        sessionLabel.textColor = Theme.accent
        sessionLabel.lineBreakMode = .byTruncatingTail

        let textLabel = NSTextField(wrappingLabelWithString: entry.text)
        textLabel.font = .systemFont(ofSize: 13)
        textLabel.textColor = Theme.text
        textLabel.maximumNumberOfLines = 0
        textLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let timeLabel = NSTextField(labelWithString: entry.time)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        timeLabel.textColor = Theme.text3

        let copyBtn = NSButton(title: "Copy", target: self, action: #selector(copyClicked(_:)))
        copyBtn.bezelStyle = .inline
        copyBtn.font = .systemFont(ofSize: 11)
        copyBtn.toolTip = entry.text
        copyBtn.setContentHuggingPriority(.required, for: .horizontal)
        copyBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        card.addSubview(sessionLabel)
        card.addSubview(textLabel)
        card.addSubview(timeLabel)
        card.addSubview(copyBtn)
        sessionLabel.translatesAutoresizingMaskIntoConstraints = false
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        copyBtn.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            sessionLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            sessionLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            sessionLabel.trailingAnchor.constraint(lessThanOrEqualTo: copyBtn.leadingAnchor, constant: -10),

            textLabel.topAnchor.constraint(equalTo: sessionLabel.bottomAnchor, constant: 4),
            textLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            textLabel.trailingAnchor.constraint(equalTo: copyBtn.leadingAnchor, constant: -10),

            copyBtn.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            copyBtn.centerYAnchor.constraint(equalTo: card.centerYAnchor),

            timeLabel.topAnchor.constraint(equalTo: textLabel.bottomAnchor, constant: 3),
            timeLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            timeLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])

        return card
    }

    @objc private func copyClicked(_ sender: NSButton) {
        guard let text = sender.toolTip else { return }
        Desktop.pasteboard.clearContents()
        Desktop.pasteboard.setString(text, forType: .string)

        if let card = sender.superview as? HoverCardView {
            card.layer?.backgroundColor = NSColor(r: 120, g: 180, b: 100, a: 15).cgColor
            card.layer?.borderColor = NSColor(r: 120, g: 180, b: 100, a: 30).cgColor
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                card.layer?.backgroundColor = Theme.card.cgColor
                card.layer?.borderColor = Theme.border.cgColor
            }
        }
    }

    private func makeEmptyState() -> NSView {
        let v = NSStackView()
        v.orientation = .vertical
        v.alignment = .centerX
        v.spacing = 8

        let t = NSTextField(labelWithString: "Nothing from your agents yet")
        t.font = .systemFont(ofSize: 14, weight: .medium)
        t.textColor = Theme.text2
        t.alignment = .center
        v.addArrangedSubview(t)

        let h = NSTextField(labelWithString: "notify · ask · speak messages land here — and stay after their session ends")
        h.font = .systemFont(ofSize: 12)
        h.textColor = Theme.text3
        h.alignment = .center
        v.addArrangedSubview(h)

        return v
    }

    // ── Persistence ────────────────────────────────────

    private static func loadEntries() -> [AgentMessageEntry] {
        guard let data = try? Data(contentsOf: storeURL),
              let list = try? JSONDecoder().decode([AgentMessageEntry].self, from: data) else { return [] }
        return list
    }

    private static func saveEntries(_ entries: [AgentMessageEntry]) {
        let dir = storeURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: storeURL, options: .atomic)
        }
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Text-to-Speech view — paste text and play it
//  Hosted as a tab inside ChatPanel; drives the shared TTS engine.
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

final class TTSView: NSView {
    var onSpeak: ((TTSRequest) -> Void)?
    var onSeek: ((Double) -> Void)?
    var onStop: (() -> Void)?

    private var ttsStatusLabel: NSTextField!
    private var ttsServerLabel: NSTextField!
    private var ttsVoicePopup: NSPopUpButton!
    private var ttsStylePresetPopup: NSPopUpButton!
    private var ttsSpeedSlider: NSSlider!
    private var ttsSpeedValueLabel: NSTextField!
    private var ttsTimelineSlider: NSSlider!
    private var ttsTimelineValueLabel: NSTextField!
    private var ttsInstructionsField: NSTextField!
    private var ttsTextView: NSTextView!
    private var ttsSpeakButton: NSButton!
    private var ttsTimelineIsUpdating = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupUI()
        updateTTSSpeedLabel()
    }
    required init?(coder: NSCoder) { fatalError() }
    convenience init() { self.init(frame: .zero) }

    private func setupUI() {
        let ttsHeader = NSStackView()
        ttsHeader.orientation = .horizontal
        ttsHeader.spacing = 8
        ttsHeader.translatesAutoresizingMaskIntoConstraints = false

        let ttsLabel = NSTextField(labelWithString: "TEXT TO SPEECH")
        ttsLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        ttsLabel.textColor = Theme.text3

        let ttsHeaderSpacer = NSView()
        ttsHeaderSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        ttsStatusLabel = NSTextField(labelWithString: "Idle")
        ttsStatusLabel.font = .systemFont(ofSize: 10, weight: .medium)
        ttsStatusLabel.textColor = Theme.text3

        ttsHeader.addArrangedSubview(ttsLabel)
        ttsHeader.addArrangedSubview(ttsHeaderSpacer)
        ttsHeader.addArrangedSubview(ttsStatusLabel)

        ttsVoicePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        reloadTTSVoices()
        ttsVoicePopup.target = self
        ttsVoicePopup.action = #selector(ttsControlsChanged)
        ttsVoicePopup.setAccessibilityLabel("Speech voice")

        ttsStylePresetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        ttsStylePresetPopup.addItem(withTitle: "Quick styles…")
        for preset in TTSStylePresets {
            ttsStylePresetPopup.addItem(withTitle: preset.title)
        }
        ttsStylePresetPopup.selectItem(at: 0)
        ttsStylePresetPopup.target = self
        ttsStylePresetPopup.action = #selector(ttsStylePresetChanged)
        ttsStylePresetPopup.setAccessibilityLabel("Speech style preset")

        ttsSpeedSlider = NSSlider(value: UserSettings.shared.ttsSpeed, minValue: 0.25, maxValue: 4.0, target: self, action: #selector(ttsControlsChanged))
        ttsSpeedSlider.numberOfTickMarks = 16
        ttsSpeedSlider.allowsTickMarkValuesOnly = false
        ttsSpeedSlider.setAccessibilityLabel("Speech speed")

        ttsSpeedValueLabel = NSTextField(labelWithString: "")
        ttsSpeedValueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        ttsSpeedValueLabel.textColor = Theme.text2

        ttsTimelineSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: self, action: #selector(ttsTimelineChanged))
        ttsTimelineSlider.isEnabled = false
        ttsTimelineSlider.isContinuous = true
        ttsTimelineSlider.setAccessibilityLabel("Speech playback position")

        ttsTimelineValueLabel = NSTextField(labelWithString: "00:00 / 00:00")
        ttsTimelineValueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        ttsTimelineValueLabel.textColor = Theme.text2

        ttsSpeakButton = NSButton(title: "Speak", target: self, action: #selector(ttsSpeakClicked))
        ttsSpeakButton.bezelStyle = .rounded

        let ttsStopButton = NSButton(title: "Stop", target: self, action: #selector(ttsStopClicked))
        ttsStopButton.bezelStyle = .rounded

        let ttsClearButton = NSButton(title: "Clear", target: self, action: #selector(ttsClearClicked))
        ttsClearButton.bezelStyle = .rounded

        let controlsRow = NSGridView(numberOfColumns: 2, rows: 0)
        controlsRow.rowSpacing = 10
        controlsRow.columnSpacing = 10

        let speedRow = NSStackView(views: [ttsSpeedSlider, ttsSpeedValueLabel])
        speedRow.orientation = .horizontal
        speedRow.spacing = 8

        let timelineRow = NSStackView(views: [ttsTimelineSlider, ttsTimelineValueLabel])
        timelineRow.orientation = .horizontal
        timelineRow.spacing = 8

        let buttonRow = NSStackView(views: [ttsSpeakButton, ttsStopButton, ttsClearButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8

        ttsInstructionsField = NSTextField(frame: .zero)
        ttsInstructionsField.stringValue = UserSettings.shared.ttsInstructions
        ttsInstructionsField.placeholderString = DefaultTTSInstructions
        ttsInstructionsField.target = self
        ttsInstructionsField.action = #selector(ttsControlsChanged)
        ttsInstructionsField.setAccessibilityLabel("Speech style instructions")
        controlsRow.addRow(with: [gridLabel("Voice:"), ttsVoicePopup])
        controlsRow.addRow(with: [gridLabel("Preset:"), ttsStylePresetPopup])
        controlsRow.addRow(with: [gridLabel("Speed:"), speedRow])
        controlsRow.addRow(with: [gridLabel("Style:"), ttsInstructionsField])
        controlsRow.addRow(with: [gridLabel("Actions:"), buttonRow])
        controlsRow.addRow(with: [gridLabel("Timeline:"), timelineRow])
        controlsRow.translatesAutoresizingMaskIntoConstraints = false

        ttsServerLabel = NSTextField(labelWithString: "Paste or type text below to read it aloud.")
        ttsServerLabel.font = .systemFont(ofSize: 11)
        ttsServerLabel.textColor = Theme.text3
        ttsServerLabel.lineBreakMode = .byWordWrapping
        ttsServerLabel.maximumNumberOfLines = 0
        ttsServerLabel.translatesAutoresizingMaskIntoConstraints = false

        let textScroll = NSScrollView()
        textScroll.drawsBackground = false
        textScroll.hasVerticalScroller = true
        textScroll.scrollerStyle = .overlay
        textScroll.translatesAutoresizingMaskIntoConstraints = false

        ttsTextView = NSTextView(frame: .zero)
        ttsTextView.isRichText = false
        ttsTextView.isAutomaticQuoteSubstitutionEnabled = false
        ttsTextView.isAutomaticDashSubstitutionEnabled = false
        ttsTextView.isAutomaticTextCompletionEnabled = false
        ttsTextView.font = .systemFont(ofSize: 13)
        ttsTextView.textColor = Theme.text
        ttsTextView.backgroundColor = Theme.bgLighter
        ttsTextView.insertionPointColor = Theme.accent
        ttsTextView.isHorizontallyResizable = false
        ttsTextView.isVerticallyResizable = true
        ttsTextView.minSize = NSSize(width: 0, height: 0)
        ttsTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        ttsTextView.textContainer?.widthTracksTextView = true
        ttsTextView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        ttsTextView.string = ""
        ttsTextView.setAccessibilityLabel("Text to read aloud")
        ttsTextView.textContainerInset = NSSize(width: 12, height: 12)
        textScroll.documentView = ttsTextView
        textScroll.contentView.postsBoundsChangedNotifications = true

        addSubview(ttsHeader)
        addSubview(controlsRow)
        addSubview(ttsServerLabel)
        addSubview(textScroll)

        NSLayoutConstraint.activate([
            ttsHeader.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            ttsHeader.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            ttsHeader.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),

            controlsRow.topAnchor.constraint(equalTo: ttsHeader.bottomAnchor, constant: 12),
            controlsRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            controlsRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),

            ttsServerLabel.topAnchor.constraint(equalTo: controlsRow.bottomAnchor, constant: 12),
            ttsServerLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            ttsServerLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),

            textScroll.topAnchor.constraint(equalTo: ttsServerLabel.bottomAnchor, constant: 10),
            textScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            textScroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            textScroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
    }

    private func gridLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = Theme.text2
        return label
    }

    func currentTTSRequest() -> TTSRequest {
        TTSRequest(
            text: ttsTextView?.string ?? "",
            voice: ttsVoicePopup?.selectedItem?.title ?? UserSettings.shared.speechProvider.chosenVoice,
            speed: ttsSpeedSlider?.doubleValue ?? UserSettings.shared.ttsSpeed,
            instructions: ttsInstructionsField?.stringValue ?? UserSettings.shared.ttsInstructions
        ).normalized()
    }

    func reloadTTSVoices() {
        let provider = UserSettings.shared.speechProvider
        ttsVoicePopup?.removeAllItems()
        ttsVoicePopup?.addItems(withTitles: provider.voices.map(\.id))
        ttsVoicePopup?.selectItem(withTitle: provider.chosenVoice)
    }

    func reloadTTSControls() {
        reloadTTSVoices()
        ttsSpeedSlider?.doubleValue = UserSettings.shared.ttsSpeed
        ttsInstructionsField?.stringValue = UserSettings.shared.ttsInstructions
        updateTTSSpeedLabel()
    }

    func applyTTSRequest(_ request: TTSRequest) {
        let normalized = request.normalized()
        reloadTTSVoices()
        ttsTextView?.string = normalized.text
        ttsVoicePopup?.selectItem(withTitle: normalized.voice)
        ttsSpeedSlider?.doubleValue = normalized.speed
        ttsInstructionsField?.stringValue = normalized.instructions
        updateTTSSpeedLabel()
        persistTTSControls()
    }

    func setTTSStatus(_ snapshot: TTSStatusSnapshot) {
        ttsStatusLabel?.stringValue = snapshot.message
        switch snapshot.phase {
        case .idle:
            ttsStatusLabel?.textColor = Theme.text3
        case .generating:
            ttsStatusLabel?.textColor = Theme.accent
        case .ready:
            ttsStatusLabel?.textColor = Theme.text2
        case .playing:
            ttsStatusLabel?.textColor = NSColor(r: 120, g: 180, b: 100)
        case .error:
            ttsStatusLabel?.textColor = NSColor(r: 220, g: 90, b: 70)
        }

        ttsTimelineIsUpdating = true
        let duration = max(snapshot.duration, 0)
        ttsTimelineSlider?.minValue = 0
        ttsTimelineSlider?.maxValue = max(duration, 1)
        ttsTimelineSlider?.doubleValue = min(snapshot.currentTime, duration)
        ttsTimelineSlider?.isEnabled = snapshot.hasAudio && duration > 0
        ttsTimelineIsUpdating = false
        ttsTimelineValueLabel?.stringValue = "\(formatPlaybackTime(snapshot.currentTime)) / \(formatPlaybackTime(duration))"

        let hasText = !(ttsTextView?.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if snapshot.phase == .playing || snapshot.phase == .generating {
            ttsSpeakButton?.title = "Pause"
        } else if snapshot.hasAudio || hasText {
            ttsSpeakButton?.title = "Play"
        } else {
            ttsSpeakButton?.title = "Speak"
        }
    }

    func setTTSServerLabel(_ text: String) {
        ttsServerLabel?.toolTip = text
        ttsServerLabel?.setAccessibilityHelp(text)
    }

    private func updateTTSSpeedLabel() {
        ttsSpeedValueLabel?.stringValue = String(format: "%.2fx", ttsSpeedSlider?.doubleValue ?? UserSettings.shared.ttsSpeed)
    }

    private func formatPlaybackTime(_ value: Double) -> String {
        let totalSeconds = max(Int(value.rounded(.down)), 0)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private func persistTTSControls() {
        let settings = UserSettings.shared
        if let voice = ttsVoicePopup?.selectedItem?.title {
            if settings.speechProvider == .gemini { settings.geminiSpeechVoice = voice } else { settings.ttsVoice = voice }
        }
        settings.ttsSpeed = ttsSpeedSlider?.doubleValue ?? settings.ttsSpeed
        settings.ttsInstructions = ttsInstructionsField?.stringValue ?? settings.ttsInstructions
        settings.save()
    }

    @objc private func ttsControlsChanged() {
        updateTTSSpeedLabel()
        persistTTSControls()
    }

    @objc private func ttsStylePresetChanged() {
        let index = ttsStylePresetPopup?.indexOfSelectedItem ?? 0
        guard index > 0, index - 1 < TTSStylePresets.count else { return }
        let preset = TTSStylePresets[index - 1]
        ttsInstructionsField?.stringValue = preset.instructions
        ttsStylePresetPopup?.selectItem(at: 0)
        persistTTSControls()
    }

    @objc private func ttsTimelineChanged() {
        guard !ttsTimelineIsUpdating else { return }
        onSeek?(ttsTimelineSlider?.doubleValue ?? 0)
    }

    @objc private func ttsSpeakClicked() {
        onSpeak?(currentTTSRequest())
    }

    @objc private func ttsStopClicked() {
        onStop?()
    }

    @objc private func ttsClearClicked() {
        ttsTextView?.string = ""
    }
}

class HoverCardView: NSView {
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }
    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = Theme.cardHover.cgColor
        layer?.borderColor = Theme.borderHover.cgColor
    }
    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = Theme.card.cgColor
        layer?.borderColor = Theme.border.cgColor
    }
}

/// Inline-bezel button whose border keeps breathing room around the title
/// (the stock inline bezel hugs the text).
final class PaddedInlineButton: NSButton {
    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += 16
        size.height += 6
        return size
    }
}

/// Inbox row: a hover card that knows which HistoryEntry it renders so a
/// click can copy it and clear its unread state in place.
final class InboxCard: HoverCardView {
    var entryIndex: Int = -1
    weak var textLabel: NSTextField?
    /// Revealed on hover, hidden on exit (the Continue affordance, ticket #36).
    weak var hoverAction: NSButton?
    /// Scroll can move rows under a stationary cursor, firing enters without
    /// matching exits — a single app-wide slot guarantees at most one revealed
    /// button. A button mid-recording (state .on) stays visible regardless.
    private static weak var revealedAction: NSButton?

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if let previous = InboxCard.revealedAction, previous !== hoverAction,
           previous.state != .on {
            previous.alphaValue = 0
        }
        InboxCard.revealedAction = hoverAction
        hoverAction?.alphaValue = 1
    }
    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if let btn = hoverAction, btn.state != .on {
            btn.alphaValue = 0
        }
        if InboxCard.revealedAction === hoverAction {
            InboxCard.revealedAction = nil
        }
    }
}

/// Compact first-image preview; continuous captures keep the narrow card and
/// surface their remaining evidence as a count instead of a filmstrip.
final class HistoryAttachmentThumbnail: NSView {
    init?(paths: [String]) {
        guard let first = paths.first(where: { NSImage(contentsOfFile: $0) != nil }),
              let image = NSImage(contentsOfFile: first) else { return nil }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(r: 18, g: 16, b: 14).cgColor

        let imageView = NSImageView(image: image)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 72),
            heightAnchor.constraint(equalToConstant: 50),
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        if paths.count > 1 {
            let count = NSTextField(labelWithString: "+\(paths.count - 1)")
            count.font = .systemFont(ofSize: 9, weight: .semibold)
            count.textColor = Theme.text
            count.alignment = .center
            count.wantsLayer = true
            count.layer?.backgroundColor = NSColor(r: 20, g: 18, b: 16, a: 210).cgColor
            count.layer?.cornerRadius = 7
            count.translatesAutoresizingMaskIntoConstraints = false
            addSubview(count)
            NSLayoutConstraint.activate([
                count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
                count.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
                count.widthAnchor.constraint(greaterThanOrEqualToConstant: 22),
                count.heightAnchor.constraint(equalToConstant: 14),
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError() }
}

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

class FlippedClipView: NSClipView {
    override var isFlipped: Bool { true }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Key Recorder Button (click → press any key/combo)
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

class KeyRecorderButton: NSButton {
    var currentSpec: HotkeySpec?
    var onRecorded: ((HotkeySpec) -> Void)?

    private var isRecording = false
    private var eventMonitor: Any?
    private var focusObserver: NSObjectProtocol?
    private var recordingPrompt: String?
    private var pendingCommitSpec: HotkeySpec?
    private var pendingCommitKeyCode: UInt16?
    private var pressedModifierKeyCodes: Set<UInt16> = []

    private static let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 58, 59, 60, 61, 62, 63]

    init(spec: HotkeySpec?) {
        super.init(frame: .zero)
        self.currentSpec = spec
        self.bezelStyle = .rounded
        self.target = self
        self.action = #selector(startRecording)
        self.setContentHuggingPriority(.defaultLow, for: .horizontal)
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateTitle() {
        title = isRecording ? (recordingPrompt ?? "Hold modifiers, then press key") : (currentSpec?.label ?? "Click to set")
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if isRecording { stopRecording() }
    }

    @objc private func startRecording() {
        stopRecording()
        isRecording = true
        focusObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in self?.stopRecording() }
        // Park the global hotkeys: they must neither fire nor swallow the
        // keys the user is trying to record.
        HotkeyManager.isCapturingHotkey = true
        recordingPrompt = "Hold modifiers, then press key"
        pendingCommitSpec = nil
        pendingCommitKeyCode = nil
        pressedModifierKeyCodes.removeAll()
        window?.makeFirstResponder(nil)
        updateTitle()

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self else { return event }

            if let pendingKeyCode = self.pendingCommitKeyCode {
                if event.keyCode == pendingKeyCode {
                    if event.type == .keyUp {
                        self.commitPendingRecording()
                    } else if event.type == .flagsChanged,
                              !self.isModifierKeyDown(CGKeyCode(pendingKeyCode), flags: event.modifierFlags) {
                        self.commitPendingRecording()
                    }
                }
                return nil
            }

            guard self.isRecording else { return event }

            if event.type == .keyDown {
                return self.handleKeyDown(event)
            } else if event.type == .keyUp {
                return self.handleKeyUp(event)
            } else if event.type == .flagsChanged {
                return self.handleFlagsChanged(event)
            }
            return event
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        let kc = CGKeyCode(event.keyCode)
        if kc == 53 {
            stopRecording()
            return nil
        }
        if event.isARepeat {
            return nil
        }
        guard !Self.modifierKeyCodes.contains(event.keyCode) else {
            return nil
        }

        let mods = recordingModifiers(from: event.modifierFlags)
        let label = HotkeySpec.buildLabel(keyCode: kc, modifiers: mods)
        armPendingRecording(
            HotkeySpec(keyCode: kc, modifiers: mods, label: label),
            commitOnReleaseOf: event.keyCode
        )
        return nil
    }

    private func handleKeyUp(_ event: NSEvent) -> NSEvent? {
        if pendingCommitKeyCode == event.keyCode {
            commitPendingRecording()
            return nil
        }
        if pendingCommitKeyCode != nil {
            return nil
        }
        return event
    }

    private func handleFlagsChanged(_ event: NSEvent) -> NSEvent? {
        let kc = CGKeyCode(event.keyCode)
        guard Self.modifierKeyCodes.contains(event.keyCode) else { return event }

        let flags = event.modifierFlags
        let mods = recordingModifiers(from: flags)
        let isDown = isModifierKeyDown(kc, flags: flags)

        if isDown {
            pressedModifierKeyCodes.insert(event.keyCode)
            updateRecordingPrompt(with: mods)
            return nil
        }

        let wasPressed = pressedModifierKeyCodes.contains(event.keyCode)
        pressedModifierKeyCodes.remove(event.keyCode)

        if pendingCommitKeyCode == event.keyCode {
            commitPendingRecording()
            return nil
        }
        if pendingCommitKeyCode != nil {
            return nil
        }

        guard wasPressed else { return nil }

        let label = HotkeySpec.buildLabel(keyCode: kc, modifiers: mods)
        let spec = HotkeySpec(
            keyCode: kc,
            modifiers: mods,
            label: mods.isEmpty ? HotkeySpec.keyCodeName(kc) : label
        )
        finishRecording(spec)
        return nil
    }

    private func armPendingRecording(_ spec: HotkeySpec, commitOnReleaseOf keyCode: UInt16) {
        pendingCommitSpec = spec
        pendingCommitKeyCode = keyCode
        recordingPrompt = "Release to save \(spec.label)"
        updateTitle()
    }

    private func commitPendingRecording() {
        guard let spec = pendingCommitSpec else {
            stopRecording()
            return
        }
        pendingCommitSpec = nil
        pendingCommitKeyCode = nil
        finishRecording(spec)
    }

    private func finishRecording(_ spec: HotkeySpec) {
        currentSpec = spec
        recordingPrompt = nil
        pendingCommitSpec = nil
        pendingCommitKeyCode = nil
        pressedModifierKeyCodes.removeAll()
        stopRecording()
        onRecorded?(spec)
    }

    private func stopRecording() {
        isRecording = false
        HotkeyManager.isCapturingHotkey = false
        focusObserver.map(NotificationCenter.default.removeObserver)
        focusObserver = nil
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        recordingPrompt = nil
        pendingCommitSpec = nil
        pendingCommitKeyCode = nil
        pressedModifierKeyCodes.removeAll()
        updateTitle()
    }

    private func updateRecordingPrompt(with modifiers: CGEventFlags) {
        if modifiers.isEmpty {
            recordingPrompt = "Hold modifiers, then press key"
        } else {
            recordingPrompt = "Release to save \(modifierLabel(for: modifiers))"
        }
        updateTitle()
    }

    private func recordingModifiers(from flags: NSEvent.ModifierFlags) -> CGEventFlags {
        var mods = CGEventFlags()
        if flags.contains(.control)  { mods.insert(.maskControl) }
        if flags.contains(.option)   { mods.insert(.maskAlternate) }
        if flags.contains(.shift)    { mods.insert(.maskShift) }
        if flags.contains(.command)  { mods.insert(.maskCommand) }
        if flags.contains(.function) { mods.insert(.maskSecondaryFn) }
        return mods
    }

    private func modifierLabel(for modifiers: CGEventFlags) -> String {
        var parts: [String] = []
        if modifiers.contains(.maskControl) { parts.append("⌃") }
        if modifiers.contains(.maskAlternate) { parts.append("⌥") }
        if modifiers.contains(.maskShift) { parts.append("⇧") }
        if modifiers.contains(.maskCommand) { parts.append("⌘") }
        if modifiers.contains(.maskSecondaryFn) { parts.append("Fn") }
        return parts.joined()
    }

    private func isModifierKeyDown(_ keyCode: CGKeyCode, flags: NSEvent.ModifierFlags) -> Bool {
        switch keyCode {
        case 54, 55:
            return flags.contains(.command)
        case 56, 60:
            return flags.contains(.shift)
        case 58, 61:
            return flags.contains(.option)
        case 59, 62:
            return flags.contains(.control)
        case 63:
            return flags.contains(.function)
        default:
            return false
        }
    }
}
