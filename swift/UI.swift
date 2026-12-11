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
    var onShowSettings: (() -> Void)?
    var onShowPermissions: (() -> Void)?
    var onToggleAnnotate: (() -> Void)?
    var onShowChat: (() -> Void)?
    var onPairPhone: (() -> Void)?
    var onQuit: (() -> Void)?

    private var statusItem: NSStatusItem!
    private var statusMenuItem: NSMenuItem!
    private(set) var menu: NSMenu!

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
        menu = Self.makeMenu(target: self)
        statusMenuItem = menu.items.first
        statusItem.menu = menu
    }

    static func makeMenu(target: AnyObject?) -> NSMenu {
        let menu = NSMenu()
        let status = menu.addItem(withTitle: "Voice Flow — Loading…", action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open Voice Flow", action: #selector(chatAction), keyEquivalent: "").target = target
        menu.addItem(withTitle: "Annotate Screen", action: #selector(annotateAction), keyEquivalent: "").target = target
        menu.addItem(.separator())
        menu.addItem(withTitle: "Pair Phone", action: #selector(pairPhoneAction), keyEquivalent: "").target = target
        menu.addItem(withTitle: "Permissions…", action: #selector(permissionsAction), keyEquivalent: "").target = target
        menu.addItem(withTitle: "Settings…", action: #selector(settingsAction), keyEquivalent: ",").target = target
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Voice Flow", action: #selector(quitAction), keyEquivalent: "q").target = target
        return menu
    }

    func setState(_ state: AppState) {
        statusMenuItem?.title = "Voice Flow — \(Theme.stateLabel(state))"
    }

    @objc private func permissionsAction() { onShowPermissions?() }
    @objc private func pairPhoneAction() { onPairPhone?() }
    @objc private func settingsAction() { onShowSettings?() }
    @objc private func annotateAction() { onToggleAnnotate?() }
    @objc private func chatAction() { onShowChat?() }
    @objc private func quitAction() { onQuit?() }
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

    private let W = WaveDotsStyle.pillRest.size.width, H = WaveDotsStyle.pillRest.size.height
    private static let badgeWidth: CGFloat = 30

    private var panel: KeyablePanel!
    private var capsuleLayer: CALayer!
    private var pillLayer: CALayer!
    private var glassView: PillGlassView!
    private var watcherRingLayer: CALayer!
    private var waveView: WaveDotsView!
    private var recordingLayer: CATextLayer!
    private var recording = RecordingStatus.off
    private var expandTitleLayer: CATextLayer!
    private var expandTimer: Timer?
    private var expandedSize: NSSize?
    private var clickMonitor: Any?

    private enum SurfaceMode { case pill, flash, grown, reader }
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
        case .reader: modeName = "reader"
        }
        return [
            "mode": modeName,
            "wave_mode": String(describing: waveView?.mode ?? .rest),
            "unread_visible": waveView?.unread == true,
            "recording_badge": recordingLayer?.isHidden == false ? (recordingLayer?.string as? String ?? "") : "",
            "glass_visible": glassView?.isHidden == false,
            "width": Int(panel?.contentView?.bounds.width ?? 0),
            "height": Int(panel?.contentView?.bounds.height ?? 0),
            "takes_keyboard": panel?.canBecomeKey == true,
            "key_only_if_needed": panel?.becomesKeyOnlyIfNeeded == true,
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

    /// Where the frosted backdrop sits, in surface coordinates, while it shows.
    var qaGlassFrame: CGRect? { glassView?.isHidden == false ? glassView.frame : nil }

    func qaTapSpeaker() { grownSpeakTapped() }

    func qaTapType() { grownTypeTapped() }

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

    private var panelSize: NSSize { expandedSize ?? pillFootprint }

    private var badgeWidth: CGFloat { recording.frames == nil ? 0 : Self.badgeWidth }

    private var pillFootprint: NSSize {
        guard let model = waveView?.model, model.isActive || model.growth > 0 || recording.frames != nil else {
            return NSSize(width: W, height: H)
        }
        let active = WaveDotsStyle.pillActive.size
        return NSSize(width: active.width + badgeWidth, height: active.height)
    }

    private func fitPill() {
        guard mode == .pill, let waveView, let panel else { return }
        let size = pillFootprint
        if expandedSize != nil {
            let windowW = panel.frame.width
            capsuleLayer.frame = CGRect(x: ((windowW - size.width) / 2).rounded(), y: 0,
                                        width: size.width, height: size.height)
            layoutCapsule(width: size.width, height: size.height)
            return
        }
        if panel.frame.size != size {
            recenter()
            waveView.frame = NSRect(x: 0, y: 0, width: size.width - badgeWidth, height: size.height)
        }
        trackPill(waveView.currentStyle)
    }

    private func trackPill(_ look: WaveDotsStyle) {
        guard mode == .pill, expandedSize == nil, let panel, let recordingLayer else { return }
        let windowW = panel.frame.width
        let width = look.size.width + badgeWidth, height = look.size.height
        withoutAnimation {
            capsuleLayer.frame = CGRect(x: ((windowW - width) / 2).rounded(), y: 0, width: width, height: height)
            layoutCapsule(width: width, height: height)
            recordingLayer.isHidden = recording.frames == nil
            if let frames = recording.frames {
                recordingLayer.string = "● \(frames)"
                recordingLayer.frame = CGRect(x: width - badgeWidth - 12, y: (height - 14) / 2,
                                              width: badgeWidth + 4, height: 14)
            }
        }
        if look == WaveDotsStyle.pillRest, recording.frames == nil, panel.frame.size != pillFootprint {
            fitPill()
        }
    }

    func setRecording(_ status: RecordingStatus) {
        guard status != recording else { return }
        recording = status
        paintPillSkin()
        fitPill()
    }

    func flashMessage(_ text: String, seconds: TimeInterval = 2.0, isError: Bool = false) {
        guard panel != nil, mode != .reader else { return }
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
            recordingLayer.isHidden = true
            pillLayer.isHidden = false
            watcherRingLayer.isHidden = false
            paintPillSkin()
            syncGlass()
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
        syncGlass()
    }

    /// The frosted backdrop follows the capsule in pill and flash modes. The
    /// grown card and the reader keep their own solid surfaces. It eases with
    /// the capsule's implicit animation, except when it reappears: then its
    /// old frame is stale, so it snaps to the capsule.
    private func syncGlass() {
        guard let glassView, let capsuleLayer, let pillLayer else { return }
        let shown = (mode == .pill || mode == .flash) && !capsuleLayer.isHidden && !pillLayer.isHidden
        let appearing = glassView.isHidden && shown
        glassView.isHidden = !shown
        guard shown else { return }
        let frame = capsuleLayer.frame
        let mask = PillGlassView.capsuleMask(height: frame.height)
        if glassView.maskImage !== mask { glassView.maskImage = mask }
        let animate = !CATransaction.disableActions() && !appearing && !glassView.frame.isEmpty
            && glassView.window?.isVisible == true
        guard glassView.frame != frame || glassView.runningAnimation != nil else { return }
        if !animate, glassView.runningAnimation == nil {
            glassView.frame = frame
            return
        }
        // Already easing to this frame: a second group would not restart it,
        // but its completion would fire at once and clear the flag early.
        if animate, glassView.runningAnimation != nil, glassView.animationTarget == frame { return }
        glassView.animationGeneration += 1
        let generation = glassView.animationGeneration
        glassView.runningAnimation = animate ? generation : nil
        glassView.animationTarget = frame
        NSAnimationContext.runAnimationGroup({ context in
            // A zero-length group replaces an animation still running.
            context.duration = animate ? CATransaction.animationDuration() : 0
            glassView.animator().frame = frame
        }, completionHandler: { [weak glassView] in
            // A superseded animation must not clear the flag of a newer one.
            if glassView?.runningAnimation == generation {
                glassView?.runningAnimation = nil
                glassView?.frame = frame
            }
        })
        if !animate { glassView.frame = frame }
    }

    private func paintPillSkin() {
        guard let glassView, let pillLayer else { return }
        withoutAnimation {
            let carriesText = mode == .flash || recording.frames != nil
            let glass = carriesText ? PillGlassView.dense : PillGlassView.clear
            glassView.alphaValue = glass.frost
            pillLayer.backgroundColor = glass.tint.cgColor
            pillLayer.borderColor = PillGlassView.rim.cgColor
            pillLayer.borderWidth = 0.75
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

        let footprint = pillFootprint
        let active = WaveDotsStyle.pillActive.size
        let previousW = wasExpanded?.width ?? footprint.width
        let transit = NSSize(width: max(previousW, active.width + badgeWidth),
                             height: max(wasExpanded?.height ?? footprint.height, active.height))
        if wasExpanded != nil, transit != wasExpanded {
            let previousCapsule = capsuleLayer.frame
            expandedSize = transit
            recenter()
            withoutAnimation {
                capsuleLayer.frame = previousCapsule.offsetBy(dx: (transit.width - previousW) / 2, dy: 0)
                syncGlass()
            }
        }
        let windowW = wasExpanded == nil ? footprint.width : transit.width
        pillLayer.isHidden = false
        watcherRingLayer.isHidden = false
        capsuleLayer.frame = CGRect(x: (windowW - footprint.width) / 2, y: 0,
                                    width: footprint.width, height: footprint.height)
        layoutCapsule(width: footprint.width, height: footprint.height)
        waveView.activeStyle = .pillActive
        waveView.isHidden = false
        waveView.frame = wasExpanded == nil
            ? NSRect(x: 0, y: 0, width: footprint.width - badgeWidth, height: footprint.height)
            : NSRect(x: 0, y: 0, width: windowW - badgeWidth, height: transit.height)

        let finish = { [weak self] in
            guard let self, self.transitionGeneration == generation else { return }
            self.expandedSize = nil
            let size = self.pillFootprint
            self.waveView.frame = NSRect(x: 0, y: 0, width: size.width - self.badgeWidth, height: size.height)
            self.recenter()
            self.applyState()
            self.trackPill(self.waveView.currentStyle)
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
    }

    var onReaderSkip: ((_ reading: Int, _ sentence: Int) -> Void)?
    var onPlayerToggle: (() -> Void)?
    var onPlayerSpeed: ((Double) -> Void)?
    var onPlayerStop: (() -> Void)?
    var readerLevel: (() -> Float)?
    private var readerView: ReaderView?
    var isReaderVisible: Bool { mode == .reader }
#if VOICE_FLOW_QA
    var qaReader: ReaderView? { mode == .reader ? readerView : nil }
#endif

    func showReader(_ state: ReaderState) {
        guard let content = panel?.contentView else { return }
        let reader = readerView ?? makeReader(in: content)
        reader.apply(state)
        if mode != .reader {
            let tookCard = mode == .grown
            transitionGeneration += 1
            expandTimer?.invalidate()
            expandTimer = nil
            if let clickMonitor {
                NSEvent.removeMonitor(clickMonitor)
                self.clickMonitor = nil
            }
            mode = .reader
            grownStreaming = false
            grownRoutesToAssistant = false
            grownContentKey = nil
            withoutAnimation {
                hideGrownChrome()
                grownBackdropLayer.isHidden = true
                expandTitleLayer.isHidden = true
                capsuleLayer.isHidden = true
                waveView.isHidden = true
                syncGlass()
            }
            expandedSize = reader.preferredSize
            recenter()
            reader.setFrameOrigin(.zero)
            reader.isHidden = false
            reader.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                reader.animator().alphaValue = 1
            }
            if tookCard { onGrownClose?() }
        }
    }

    func hideReader() {
        guard mode == .reader else { return }
        readerView?.isHidden = true
        withoutAnimation {
            let footprint = pillFootprint
            capsuleLayer.frame = CGRect(x: (panelSize.width - footprint.width) / 2, y: 0,
                                        width: footprint.width, height: footprint.height)
            capsuleLayer.isHidden = false
            waveView.isHidden = false
        }
        collapseToPill()
    }

    private func makeReader(in content: NSView) -> ReaderView {
        let reader = ReaderView(frame: .zero)
        reader.onSkip = { [weak self] reading, sentence in self?.onReaderSkip?(reading, sentence) }
        reader.onToggle = { [weak self] in self?.onPlayerToggle?() }
        reader.onSpeed = { [weak self] delta in self?.onPlayerSpeed?(delta) }
        reader.onStop = { [weak self] in self?.onPlayerStop?() }
        reader.levelProvider = { [weak self] in self?.readerLevel?() ?? 0 }
        reader.onResize = { [weak self] size in
            guard let self, self.mode == .reader else { return }
            self.expandedSize = size
            self.recenter()
            self.readerView?.setFrameOrigin(.zero)
        }
        reader.isHidden = true
        content.addSubview(reader)
        readerView = reader
        return reader
    }

    func showGrown(_ spec: GrownSpec) {
        guard panel != nil, mode != .reader else { return }
        expandTimer?.invalidate()
        expandTimer = nil
        expandTitleLayer.isHidden = true
        grownStreaming = false

        let entering = mode != .grown
        let previousWindowW = panelSize.width
        let previousCapsule = capsuleLayer.frame
        mode = .grown
        syncGlass()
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
        let textHeight = min(max(used + 6, 22), grownMaxTextHeight)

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
        waveView.activeStyle = nil
        recordingLayer.isHidden = true
        waveView.frame = band
        waveView.isHidden = false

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
        // Clicks on the pill, flash, card and reader never take the keyboard
        // from the app in front; only the reply composer does.
        panel.becomesKeyOnlyIfNeeded = true
        panel.takesKeyboard = { [weak self] in self?.composerActive == true }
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

        glassView = PillGlassView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        rootView.addSubview(glassView, positioned: .below, relativeTo: nil)

        pillLayer = CALayer()
        pillLayer.masksToBounds = true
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

        recordingLayer = CATextLayer()
        recordingLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        recordingLayer.fontSize = 11
        recordingLayer.alignmentMode = .right
        recordingLayer.foregroundColor = Theme.coral.cgColor
        recordingLayer.contentsScale = 4
        recordingLayer.isHidden = true
        capsuleLayer.addSublayer(recordingLayer)

        waveView = WaveDotsView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        waveView.activeStyle = .pillActive
        waveView.levelProvider = levelProvider
        waveView.onRender = { [weak self] look in self?.trackPill(look) }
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
        fitPill()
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

/// Clear dark glass behind the pill capsule: the window server blurs what is
/// behind the pill, the capsule layers on top add an obsidian tint and a light
/// rim. The blurred material alone hides the page, so the view is faded and
/// the sharp page shows through it. It never takes clicks; the pill below
/// handles them.
final class PillGlassView: NSVisualEffectView {
    /// `frost` is the opacity of the blurred material, `tint` the obsidian over it.
    typealias Glass = (frost: CGFloat, tint: NSColor)
    static let clear: Glass = (0.3, NSColor(r: 13, g: 14, b: 17, a: 36))
    /// Behind text: a flash receipt, or the frame count while it shows.
    static let dense: Glass = (0.9, NSColor(r: 13, g: 14, b: 17, a: 130))
    static let rim = NSColor(r: 255, g: 255, b: 255, a: 62)
    private static var masks: [Int: NSImage] = [:]
    /// The generation of the frame animation still running, if any.
    var runningAnimation: Int?
    var animationGeneration = 0
    var animationTarget: CGRect?

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.zPosition = -10
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// One stretchable capsule mask per half-point height, cached, because the
    /// pill's height eases every frame while it grows.
    static func capsuleMask(height: CGFloat) -> NSImage {
        let key = Int((height * 2).rounded())
        if let cached = masks[key] { return cached }
        let radius = max(1, CGFloat(key) / 4)
        let image = NSImage(size: NSSize(width: radius * 2 + 1, height: radius * 2), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        masks[key] = image
        return image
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
    enum InboxFilter: Int, CaseIterable {
        case all, kept, failed
        var label: String {
            switch self {
            case .all: return "All"; case .kept: return "Kept"; case .failed: return "Failed"
            }
        }
        func matches(_ entry: HistoryEntry) -> Bool {
            switch self {
            case .all: return true
            case .kept: return entry.effectiveDestination == .kept
            case .failed: return false
            }
        }
        var showsRecordings: Bool { self != .kept }
    }

    private var entries: [HistoryEntry] = []
    private(set) var filter: InboxFilter = .all
    var pasteboard: NSPasteboard = Desktop.pasteboard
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
    var onPlayRecording: ((UUID) -> Void)?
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
            chip.wantsLayer = true
            chip.layer?.cornerRadius = 11
            chip.layer?.borderWidth = 1
            chip.translatesAutoresizingMaskIntoConstraints = false
            chip.heightAnchor.constraint(equalToConstant: 22).isActive = true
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
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(listScrolled), name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView)

        addSubview(chipsRow)
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            chipsRow.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            chipsRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            scrollView.topAnchor.constraint(equalTo: chipsRow.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            contentStack.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
        ])
    }

    private func styleChips() {
        let keptUnread = entries.filter { $0.isUnrevisited }.count
        for chip in chipButtons {
            guard let item = InboxFilter(rawValue: chip.tag) else { continue }
            let isOn = item == filter
            let count = item == .kept ? keptUnread : item == .failed ? undelivered.count : 0
            let title = count > 0 ? "\(item.label)  \(count)" : item.label
            let attributed = NSMutableAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: isOn ? Theme.bg : Theme.text2,
            ])
            if count > 0 {
                attributed.addAttribute(.foregroundColor, value: isOn ? Theme.bg : item == .failed ? Theme.coral : Theme.accent,
                                        range: NSRange(location: item.label.count + 2, length: title.count - item.label.count - 2))
            }
            chip.attributedTitle = attributed
            chip.layer?.backgroundColor = isOn ? Theme.text.cgColor : NSColor.clear.cgColor
            chip.layer?.borderColor = isOn ? Theme.text.cgColor : Theme.border.cgColor
            chip.setAccessibilityLabel("Show \(item.label)")
            chip.setAccessibilityValue(isOn ? "Selected" : "")
        }
    }

    @objc private func chipTapped(_ sender: NSButton) {
        select(InboxFilter(rawValue: sender.tag) ?? .all)
    }

    func select(_ next: InboxFilter) {
        filter = next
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

        let waiting = filter.showsRecordings ? undelivered : []
        if visible.isEmpty && waiting.isEmpty {
            setEmptyText(for: filter)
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
                card.topAnchor.constraint(equalTo: topAnchor, constant: card is InboxCard ? 1 : 6),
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
        card.layer?.cornerRadius = 10
        card.layer?.backgroundColor = Theme.coral.withAlphaComponent(0.08).cgColor
        card.layer?.borderWidth = 1
        card.layer?.borderColor = Theme.coral.withAlphaComponent(0.35).cgColor
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilityLabel("Recording not sent")

        let wave = NSImageView(image: NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) ?? NSImage())
        wave.contentTintColor = Theme.coral
        wave.setContentHuggingPriority(.required, for: .horizontal)
        let total = Int(recording.seconds.rounded())
        let title = NSTextField(labelWithString: "Not sent")
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.textColor = Theme.text
        let length = NSTextField(labelWithString: "· \(total / 60):\(String(format: "%02d", total % 60))")
        length.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
        length.textColor = Theme.text3
        var reason = "Not transcribed yet"
        if case .failed(let message) = recording.status { reason = message }
        card.toolTip = "\(reason) · recorded \(recording.recordedAt.formatted(date: .abbreviated, time: .shortened))"

        let play = undeliveredButton("▶ Play", #selector(playClicked(_:)), for: recording,
                                     style: .bordered, toolTip: "Listen to this recording")
        let retry = undeliveredButton("Send again", #selector(retryClicked(_:)), for: recording,
                                      style: .filled, toolTip: "Transcribe this recording into your Inbox")
        let discard = undeliveredButton("Discard", #selector(deleteClicked(_:)), for: recording,
                                        style: .quiet, toolTip: "Delete this recording for good")
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [wave, title, length, spacer, play, retry, discard])
        row.spacing = 8
        row.setCustomSpacing(4, after: title)
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
        ])
        return card
    }

    private func undeliveredButton(_ title: String, _ action: Selector, for recording: PendingRecording,
                                   style: PanelButton.Style, toolTip: String) -> NSButton {
        let button = PanelButton(title, style: style, target: self, action: action)
        button.identifier = NSUserInterfaceItemIdentifier(recording.id.uuidString)
        button.toolTip = toolTip
        return button
    }

    @objc private func deleteClicked(_ sender: NSButton) {
        guard let id = sender.identifier.flatMap({ UUID(uuidString: $0.rawValue) }) else { return }
        onDeleteRecording?(id)
    }

    @objc private func playClicked(_ sender: NSButton) {
        guard let id = sender.identifier.flatMap({ UUID(uuidString: $0.rawValue) }) else { return }
        onPlayRecording?(id)
    }

    @objc private func retryClicked(_ sender: NSButton) {
        guard let id = sender.identifier.flatMap({ UUID(uuidString: $0.rawValue) }) else { return }
        sender.isEnabled = false
        sender.attributedTitle = NSAttributedString(string: "Sending…", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Theme.bg])
        onRetryRecording?(id)
    }

    private func makeCard(entry: HistoryEntry, index: Int) -> NSView {
        let card = InboxCard()
        card.entryIndex = index
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        let attachments = entry.attachments ?? []
        card.toolTip = attachments.isEmpty ? "Click to copy" : "Click to copy text + image"
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.button)
        card.setAccessibilityLabel(entry.text)

        let textLabel = NSTextField(labelWithString: entry.text.replacingOccurrences(of: "\n", with: " "))
        textLabel.font = .systemFont(ofSize: 13)
        textLabel.textColor = entry.isUnrevisited ? Theme.text : Theme.text2
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.maximumNumberOfLines = 1
        textLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        card.textLabel = textLabel

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.distribution = .fill
        row.translatesAutoresizingMaskIntoConstraints = false
        if !attachments.isEmpty {
            let image = NSImageView(image: NSImage(systemSymbolName: "photo", accessibilityDescription: "Has image")?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .regular)) ?? NSImage())
            image.contentTintColor = Theme.text3
            // An image view hugs at 250 like the text, so the row would hand
            // the spare width to the icon and push the text right.
            image.setContentHuggingPriority(.required, for: .horizontal)
            image.setContentCompressionResistancePriority(.required, for: .horizontal)
            row.addArrangedSubview(image)
        }
        row.addArrangedSubview(textLabel)

        let copied = NSTextField(labelWithString: "Copied")
        copied.font = .systemFont(ofSize: 11.5, weight: .semibold)
        copied.textColor = Theme.accent
        copied.isHidden = true
        copied.setContentHuggingPriority(.required, for: .horizontal)
        row.addArrangedSubview(copied)
        card.copiedLabel = copied

        let time = NSTextField(labelWithString: entry.time)
        time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        time.textColor = Theme.text3
        time.setContentHuggingPriority(.required, for: .horizontal)
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.addArrangedSubview(time)
        card.timeLabel = time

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
        continueBtn.setContentHuggingPriority(.required, for: .horizontal)
        continueBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        // Continue takes the time's place in the row, so the text truncates
        // before it instead of running underneath.
        row.addArrangedSubview(continueBtn)
        card.hoverAction = continueBtn
        card.setActionRevealed(continuationActive)

        card.addSubview(row)
        NSLayoutConstraint.activate([
            card.heightAnchor.constraint(equalToConstant: 36),
            row.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
        ])

        let click = NSClickGestureRecognizer(target: self, action: #selector(cardClicked(_:)))
        click.delegate = self
        card.addGestureRecognizer(click)
        card.onPress = { [weak self, weak card] in
            guard let self, let card else { return }
            self.copy(card)
        }
        return card
    }

    @objc private func listScrolled() {
        guard let window else { return }
        let pointer = window.mouseLocationOutsideOfEventStream
        let clip = scrollView.contentView
        let inList = clip.bounds.contains(clip.convert(pointer, from: nil))
        for case let card as InboxCard in contentStack.subviews {
            let inside = inList && card.bounds.contains(card.convert(pointer, from: nil))
            if inside != (InboxCard.revealedCard === card) { card.setHovered(inside) }
        }
    }

    func gestureRecognizerShouldBegin(_ gesture: NSGestureRecognizer) -> Bool {
        guard let card = gesture.view as? InboxCard,
              let btn = card.hoverAction, !btn.isHidden,
              let host = btn.superview else { return true }
        return !btn.frame.contains(gesture.location(in: host))
    }

    @objc private func cardClicked(_ gesture: NSClickGestureRecognizer) {
        guard let card = gesture.view as? InboxCard else { return }
        if let btn = card.hoverAction, !btn.isHidden, let host = btn.superview,
           btn.frame.contains(gesture.location(in: host)) { return }
        copy(card)
    }

    private func copy(_ card: InboxCard) {
        guard card.entryIndex >= 0, card.entryIndex < entries.count else { return }
        let entry = entries[card.entryIndex]
        CaptureClipboard.copy(text: entry.text, attachmentPaths: entry.attachments ?? [], to: pasteboard)
        card.showCopied()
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
        guard !sender.isHidden else { return }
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
        emptyTitle = t

        let h = NSTextField(labelWithString: "Your dictations will appear here")
        h.font = .systemFont(ofSize: 12)
        h.textColor = Theme.text3
        h.alignment = .center
        v.addArrangedSubview(h)
        emptyHint = h

        return v
    }

    private weak var emptyTitle: NSTextField?
    private weak var emptyHint: NSTextField?

    /// An empty filter says what it filters, so an empty Failed list never
    /// reads as if there were no dictations at all.
    private func setEmptyText(for filter: InboxFilter) {
        let (title, hint): (String, String)
        switch filter {
        case .all: (title, hint) = ("No dictations yet", "Your dictations will appear here")
        case .kept: (title, hint) = ("Nothing kept yet", "Dictations sent to the Inbox stay here")
        case .failed: (title, hint) = ("No failed recordings", "A recording that was not delivered waits here")
        }
        emptyTitle?.stringValue = title
        emptyHint?.stringValue = hint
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
                card.topAnchor.constraint(equalTo: topAnchor, constant: card is InboxCard ? 1 : 6),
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

    private let statusLabel = NSTextField(labelWithString: "Idle")
    private let placeholder = NSTextField(labelWithString: "Paste or type text to read aloud")
    private let voicePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let speedLabel = NSTextField(labelWithString: "")
    private let timelineSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let timeLabel = NSTextField(labelWithString: "0:00 / 0:00")
    private let textView = NSTextView(frame: .zero)
    private var speakButton: PanelButton!
    private var speed = UserSettings.shared.ttsSpeed
    private var instructions = UserSettings.shared.ttsInstructions
    private var timelineIsUpdating = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupUI()
        updateSpeedLabel()
    }
    required init?(coder: NSCoder) { fatalError() }
    convenience init() { self.init(frame: .zero) }

    private func setupUI() {
        let textScroll = NSScrollView()
        textScroll.drawsBackground = false
        textScroll.hasVerticalScroller = true
        textScroll.scrollerStyle = .overlay
        textScroll.translatesAutoresizingMaskIntoConstraints = false
        let textBox = NSView()
        textBox.wantsLayer = true
        textBox.layer?.cornerRadius = 10
        textBox.layer?.borderWidth = 1
        textBox.layer?.borderColor = Theme.border.cgColor
        textBox.layer?.backgroundColor = Theme.bgLighter.cgColor
        textBox.translatesAutoresizingMaskIntoConstraints = false
        textBox.addSubview(textScroll)

        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.font = .systemFont(ofSize: 13)
        textView.textColor = Theme.text
        textView.drawsBackground = false
        textView.insertionPointColor = Theme.accent
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 8, height: 10)
        textView.setAccessibilityLabel("Text to read aloud")
        textScroll.documentView = textView
        NotificationCenter.default.addObserver(self, selector: #selector(textChanged),
                                               name: NSText.didChangeNotification, object: textView)

        placeholder.font = .systemFont(ofSize: 13)
        placeholder.textColor = Theme.text3
        placeholder.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = Theme.text3
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        timelineSlider.target = self
        timelineSlider.action = #selector(timelineChanged)
        timelineSlider.isEnabled = false
        timelineSlider.isContinuous = true
        timelineSlider.controlSize = .small
        timelineSlider.setAccessibilityLabel("Speech playback position")

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = Theme.text3
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)

        let timeline = NSStackView(views: [statusLabel, timelineSlider, timeLabel])
        timeline.orientation = .horizontal
        timeline.spacing = 10
        timeline.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 120).isActive = true

        reloadTTSVoices()
        voicePopup.target = self
        voicePopup.action = #selector(controlsChanged)
        voicePopup.controlSize = .small
        voicePopup.font = .systemFont(ofSize: 12)
        voicePopup.setAccessibilityLabel("Speech voice")

        let slower = PanelButton("−", style: .quiet, target: self, action: #selector(slowerClicked))
        slower.setAccessibilityLabel("Slower")
        let faster = PanelButton("+", style: .quiet, target: self, action: #selector(fasterClicked))
        faster.setAccessibilityLabel("Faster")
        speedLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        speedLabel.textColor = Theme.text2
        speedLabel.setAccessibilityLabel("Speaking speed")

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        speakButton = PanelButton("Play", style: .filled, target: self, action: #selector(speakClicked))
        let controls = NSStackView(views: [
            voicePopup, slower, speedLabel, faster, spacer,
            PanelButton("Clear", style: .quiet, target: self, action: #selector(clearClicked)),
            PanelButton("Stop", style: .bordered, target: self, action: #selector(stopClicked)),
            speakButton,
        ])
        controls.orientation = .horizontal
        controls.spacing = 4
        controls.setCustomSpacing(10, after: voicePopup)
        controls.setCustomSpacing(8, after: controls.views[5])
        controls.setCustomSpacing(8, after: controls.views[6])
        controls.translatesAutoresizingMaskIntoConstraints = false

        addSubview(textBox)
        addSubview(placeholder)
        addSubview(timeline)
        addSubview(controls)

        NSLayoutConstraint.activate([
            textBox.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            textBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            textBox.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            textScroll.topAnchor.constraint(equalTo: textBox.topAnchor, constant: 1),
            textScroll.leadingAnchor.constraint(equalTo: textBox.leadingAnchor, constant: 1),
            textScroll.trailingAnchor.constraint(equalTo: textBox.trailingAnchor, constant: -1),
            textScroll.bottomAnchor.constraint(equalTo: textBox.bottomAnchor, constant: -1),
            placeholder.topAnchor.constraint(equalTo: textBox.topAnchor, constant: 11),
            placeholder.leadingAnchor.constraint(equalTo: textBox.leadingAnchor, constant: 14),

            timeline.topAnchor.constraint(equalTo: textBox.bottomAnchor, constant: 10),
            timeline.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            timeline.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),

            controls.topAnchor.constraint(equalTo: timeline.bottomAnchor, constant: 10),
            controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            controls.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])
    }

    func currentTTSRequest() -> TTSRequest {
        TTSRequest(
            text: textView.string,
            voice: voicePopup.selectedItem?.title ?? UserSettings.shared.speechProvider.chosenVoice,
            speed: speed,
            instructions: instructions
        ).normalized()
    }

    func reloadTTSVoices() {
        let provider = UserSettings.shared.speechProvider
        voicePopup.removeAllItems()
        voicePopup.addItems(withTitles: provider.voices.map(\.id))
        voicePopup.selectItem(withTitle: provider.chosenVoice)
    }

    func reloadTTSControls() {
        reloadTTSVoices()
        speed = UserSettings.shared.ttsSpeed
        instructions = UserSettings.shared.ttsInstructions
        updateSpeedLabel()
    }

    func applyTTSRequest(_ request: TTSRequest) {
        let normalized = request.normalized()
        reloadTTSVoices()
        textView.string = normalized.text
        voicePopup.selectItem(withTitle: normalized.voice)
        speed = normalized.speed
        instructions = normalized.instructions
        updateSpeedLabel()
        textChanged()
        persistControls()
    }

    func setTTSStatus(_ snapshot: TTSStatusSnapshot) {
        statusLabel.stringValue = snapshot.message
        switch snapshot.phase {
        case .idle, .ready: statusLabel.textColor = Theme.text3
        case .generating, .playing: statusLabel.textColor = Theme.accent
        case .error: statusLabel.textColor = Theme.coral
        }
        timelineIsUpdating = true
        let duration = max(snapshot.duration, 0)
        timelineSlider.maxValue = max(duration, 1)
        timelineSlider.doubleValue = min(snapshot.currentTime, duration)
        timelineSlider.isEnabled = snapshot.hasAudio && duration > 0
        timelineIsUpdating = false
        timeLabel.stringValue = "\(Self.clock(snapshot.currentTime)) / \(Self.clock(duration))"
        speakButton.label = snapshot.phase == .playing || snapshot.phase == .generating ? "Pause" : "Play"
    }

    func setTTSServerLabel(_ text: String) {
        statusLabel.toolTip = text
        statusLabel.setAccessibilityHelp(text)
    }

    static func clock(_ value: Double) -> String {
        let total = max(Int(value.rounded(.down)), 0)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func updateSpeedLabel() {
        speedLabel.stringValue = String(format: "%.1f×", speed)
    }

    private func step(_ delta: Double) {
        let next = ((speed + delta) * 10).rounded() / 10
        speed = min(max(next, TTSRequest.speedRange.lowerBound), TTSRequest.speedRange.upperBound)
        updateSpeedLabel()
        persistControls()
    }

    private func persistControls() {
        let settings = UserSettings.shared
        if let voice = voicePopup.selectedItem?.title {
            if settings.speechProvider == .gemini { settings.geminiSpeechVoice = voice } else { settings.ttsVoice = voice }
        }
        settings.ttsSpeed = speed
        settings.ttsInstructions = instructions
        settings.save()
    }

    @objc private func textChanged() { placeholder.isHidden = !textView.string.isEmpty }
    @objc private func controlsChanged() { persistControls() }
    @objc private func slowerClicked() { step(-0.1) }
    @objc private func fasterClicked() { step(0.1) }

    @objc private func timelineChanged() {
        guard !timelineIsUpdating else { return }
        onSeek?(timelineSlider.doubleValue)
    }

    @objc private func speakClicked() { onSpeak?(currentTTSRequest()) }
    @objc private func stopClicked() { onStop?() }

    @objc private func clearClicked() {
        textView.string = ""
        textChanged()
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

final class InboxCard: HoverCardView {
    var entryIndex: Int = -1
    weak var textLabel: NSTextField?
    weak var copiedLabel: NSTextField?
    weak var hoverAction: NSButton?
    weak var timeLabel: NSTextField?
    var onPress: (() -> Void)?
    private var copiedUntil: Date?

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return onPress != nil
    }

    func showCopied() {
        if hoverAction?.state != .on { setActionRevealed(false) }
        copiedLabel?.isHidden = false
        layer?.backgroundColor = Theme.accentGlow.cgColor
        let until = Date().addingTimeInterval(1.2)
        copiedUntil = until
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.copiedUntil == until else { return }
            self.copiedLabel?.isHidden = true
            self.layer?.backgroundColor = NSColor.clear.cgColor
        }
    }

    fileprivate static weak var revealedCard: InboxCard?

    func setActionRevealed(_ revealed: Bool) {
        hoverAction?.isHidden = !revealed
        timeLabel?.isHidden = revealed
        if revealed { copiedLabel?.isHidden = true }
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    /// Scrolling moves rows under a still pointer without enter or exit
    /// events, so the list also sets hover from the pointer after a scroll.
    func setHovered(_ hovered: Bool) {
        if hovered {
            layer?.backgroundColor = Theme.card.cgColor
            if let previous = InboxCard.revealedCard, previous !== self {
                previous.setHovered(false)
            }
            InboxCard.revealedCard = self
            setActionRevealed(true)
        } else {
            if copiedUntil.map({ $0 < Date() }) ?? true { layer?.backgroundColor = NSColor.clear.cgColor }
            if hoverAction?.state != .on { setActionRevealed(false) }
            if InboxCard.revealedCard === self { InboxCard.revealedCard = nil }
        }
    }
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
