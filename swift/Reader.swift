import Cocoa

struct ReaderModel: Equatable {
    enum Scroll: Equatable {
        case following
        case browsing
    }

    enum Event: Equatable {
        case chunkChanged(Int)
        case userScrolled
        case tappedCharacter(Int)
        case returnToCurrent
    }

    enum Effect: Equatable {
        case none
        case followCurrent
        case skip(to: Int)
    }

    enum Update: Equatable {
        case unchanged
        case appended(String)
        case replaced
    }

    static let sentenceGap = " "
    static let paragraphGap = "\n\n"

    private(set) var paragraphs: [[String]] = []
    private(set) var text = ""
    private(set) var ranges: [NSRange] = []
    private(set) var current: Int?
    private(set) var scroll: Scroll = .following

    init(paragraphs: [[String]] = [], current: Int? = nil) {
        (text, ranges) = Self.layout(paragraphs)
        self.paragraphs = paragraphs
        self.current = current.flatMap { ranges.indices.contains($0) ? $0 : nil }
    }

    var sentenceCount: Int { ranges.count }

    func sentence(atCharacter index: Int) -> Int? {
        ranges.firstIndex { NSLocationInRange(index, $0) }
    }

    func showsCurrentControl(currentVisible: Bool) -> Bool {
        scroll == .browsing && current != nil && !currentVisible
    }

    mutating func update(paragraphs next: [[String]]) -> Update {
        guard next != paragraphs else { return .unchanged }
        let (nextText, nextRanges) = Self.layout(next)
        let previous = text as NSString
        let grows = nextText.hasPrefix(text) && nextRanges.starts(with: ranges)
        paragraphs = next
        ranges = nextRanges
        text = nextText
        if grows { return .appended((nextText as NSString).substring(from: previous.length)) }
        current = current.flatMap { ranges.indices.contains($0) ? $0 : nil }
        scroll = .following
        return .replaced
    }

    mutating func handle(_ event: Event) -> Effect {
        switch event {
        case .chunkChanged(let chunk):
            guard ranges.indices.contains(chunk) else { return .none }
            current = chunk
            return scroll == .following ? .followCurrent : .none
        case .userScrolled:
            scroll = .browsing
            return .none
        case .tappedCharacter(let index):
            guard let target = sentence(atCharacter: index) else { return .none }
            scroll = .following
            return .skip(to: target)
        case .returnToCurrent:
            scroll = .following
            return current == nil ? .none : .followCurrent
        }
    }

    private static func layout(_ paragraphs: [[String]]) -> (String, [NSRange]) {
        var text = ""
        var length = 0
        var ranges: [NSRange] = []
        for paragraph in paragraphs where !paragraph.isEmpty {
            if !ranges.isEmpty {
                text += paragraphGap
                length += paragraphGap.utf16.count
            }
            for (index, sentence) in paragraph.enumerated() {
                if index > 0 {
                    text += sentenceGap
                    length += sentenceGap.utf16.count
                }
                let count = sentence.utf16.count
                ranges.append(NSRange(location: length, length: count))
                text += sentence
                length += count
            }
        }
        return (text, ranges)
    }
}

struct ReaderState: Equatable {
    var reading: Int
    var title: String
    var paragraphs: [[String]]
    var current: Int?
    var playback: WaveDotsMode
    var speed: Double
}

final class ReaderScrollView: NSScrollView {
    var onUserScroll: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        onUserScroll?()
        super.scrollWheel(with: event)
    }
}

/// `mouseDown` runs AppKit's whole knob-drag or track-click loop, so it brackets the drag.
final class ReaderScroller: NSScroller {
    var onTracking: ((Bool) -> Void)?

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override func mouseDown(with event: NSEvent) {
        onTracking?(true)
        defer { onTracking?(false) }
        super.mouseDown(with: event)
    }
}

final class ReaderTextView: NSTextView {
    var onTapCharacter: ((Int) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        guard let index = characterIndex(at: convert(event.locationInWindow, from: nil)) else { return }
        onTapCharacter?(index)
    }

    func characterIndex(at point: NSPoint) -> Int? {
        guard let layoutManager, let textContainer, textStorage?.length ?? 0 > 0 else { return nil }
        let origin = textContainerOrigin
        let local = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let glyph = layoutManager.glyphIndex(for: local, in: textContainer)
        let box = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        guard box.insetBy(dx: -1, dy: 0).contains(local) else { return nil }
        return layoutManager.characterIndexForGlyph(at: glyph)
    }
}

final class ReaderButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class ReaderView: NSView {
    static let width: CGFloat = 440
    static let lineHeight: CGFloat = 22
    static let visibleLines = 4
    static let sideInset: CGFloat = 18
    static let textTop: CGFloat = 14
    static let textGap: CGFloat = 10
    static let stripHeight: CGFloat = 40
    static let font = NSFont.systemFont(ofSize: 15)
    static func size(lines: Int) -> NSSize {
        let shown = min(max(1, lines), visibleLines)
        return NSSize(width: width, height: textTop + lineHeight * CGFloat(shown) + textGap + 1 + stripHeight)
    }

    var onSkip: ((_ reading: Int, _ sentence: Int) -> Void)?
    var onToggle: (() -> Void)?
    var onSpeed: ((Double) -> Void)?
    var onStop: (() -> Void)?
    var onResize: ((NSSize) -> Void)?
    var levelProvider: (() -> Float)? {
        get { dots.levelProvider }
        set { dots.levelProvider = newValue }
    }

    private(set) var model = ReaderModel()
    private(set) var state: ReaderState?
    let scrollView = ReaderScrollView()
    let textView: ReaderTextView
    let currentButton = ReaderButton()
    let dots = WaveDotsView(frame: NSRect(x: 0, y: 0, width: 48, height: 24))
    let titleLabel = NSTextField(labelWithString: "")
    let playButton = ReaderButton()
    let slowerButton = ReaderButton()
    let fasterButton = ReaderButton()
    let speedLabel = NSTextField(labelWithString: "")
    let stopButton = ReaderButton()
    private let speedChip = NSView()
    private let divider = NSView()
    private var glide: Timer?
    private var settle: Timer?
    private var dragging = false
    private var programmatic = 0
    private var observers: [NSObjectProtocol] = []
    private(set) var lines = 1
    var preferredSize: NSSize { Self.size(lines: lines) }
    private var viewportHeight: CGFloat { Self.lineHeight * CGFloat(min(lines, Self.visibleLines)) }

    override init(frame: NSRect) {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let width = Self.width - Self.sideInset * 2
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        textView = ReaderTextView(frame: NSRect(x: 0, y: 0, width: width, height: Self.lineHeight),
                                  textContainer: container)
        super.init(frame: NSRect(origin: frame.origin, size: Self.size(lines: 1)))
        wantsLayer = true
        layer?.backgroundColor = Theme.surface.cgColor
        layer?.borderColor = Theme.border.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
        buildText()
        buildStrip()
        layoutParts()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        glide?.invalidate()
        settle?.invalidate()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}

    var isCurrentControlVisible: Bool { !currentButton.isHidden }
    var scrollTop: CGFloat { scrollView.contentView.bounds.origin.y }

    func apply(_ next: ReaderState) {
        let fresh = state?.reading != next.reading
        state = next
        var rewritten = fresh
        if fresh {
            stopGlide()
            model = ReaderModel(paragraphs: next.paragraphs)
            setText(model.text)
            scroll(to: 0, animated: false)
        } else {
            switch model.update(paragraphs: next.paragraphs) {
            case .unchanged: break
            case .appended(let delta):
                textView.textStorage?.append(NSAttributedString(string: delta, attributes: Self.restingAttributes))
                fitText()
            case .replaced:
                setText(model.text)
                rewritten = true
            }
        }
        if let current = next.current, fresh || current != model.current {
            let previous = model.current
            let effect = model.handle(.chunkChanged(current))
            restyle(from: rewritten ? nil : previous, to: model.current)
            perform(effect, animated: !fresh)
        } else if rewritten {
            restyle(from: nil, to: model.current)
        }
        dots.mode = next.playback
        titleLabel.stringValue = next.playback == .thinking ? "\(next.title) · Generating…" : next.title
        let paused = next.playback == .paused
        playButton.image = Self.symbol(paused ? "play.fill" : "pause.fill", size: 10, weight: .bold)
        playButton.setAccessibilityLabel(paused ? "Resume" : "Pause")
        speedLabel.stringValue = Self.speedText(next.speed)
        refreshCurrentControl()
    }

    static func speedText(_ speed: Double) -> String {
        String(format: "%.1fx", (speed * 10).rounded() / 10)
    }

    func rect(ofSentence index: Int) -> NSRect? {
        guard model.ranges.indices.contains(index), let layoutManager = textView.layoutManager,
              let container = textView.textContainer else { return nil }
        let glyphs = layoutManager.glyphRange(forCharacterRange: model.ranges[index], actualCharacterRange: nil)
        return layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
    }

    func isSentenceVisible(_ index: Int) -> Bool {
        guard let rect = rect(ofSentence: index) else { return false }
        let visible = scrollView.contentView.bounds
        if rect.height > visible.height + 0.5 {
            return rect.minY < visible.maxY && rect.maxY > visible.minY
        }
        return rect.minY >= visible.minY - 0.5 && rect.maxY <= visible.maxY + 0.5
    }

    private func handle(_ event: ReaderModel.Event) {
        let previous = model.current
        let effect = model.handle(event)
        restyle(from: previous, to: model.current)
        perform(effect, animated: true)
        refreshCurrentControl()
    }

    private func perform(_ effect: ReaderModel.Effect, animated: Bool) {
        switch effect {
        case .none:
            break
        case .followCurrent:
            followCurrent(animated: animated)
        case .skip(let sentence):
            if let reading = state?.reading { onSkip?(reading, sentence) }
            if !isSentenceVisible(sentence) { followCurrent(animated: animated) }
        }
    }

    private func followCurrent(animated: Bool) {
        guard let current = model.current, let rect = rect(ofSentence: current) else { return }
        guard !isSentenceVisible(current) else { return }
        let line = Self.lineHeight
        let top = (rect.minY / line).rounded(.down) * line
        let lead = rect.height + line <= viewportHeight && !isBlankLine(at: top - line) ? line : 0
        scroll(to: top - lead, animated: animated)
    }

    private func isBlankLine(at top: CGFloat) -> Bool {
        guard top >= 0, let layoutManager = textView.layoutManager, let container = textView.textContainer,
              let storage = textView.textStorage else { return true }
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: 1, y: top + Self.lineHeight / 2), in: container)
        var line = NSRange()
        layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
        let characters = layoutManager.characterRange(forGlyphRange: line, actualGlyphRange: nil)
        return (storage.string as NSString).substring(with: characters)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var maxScrollTop: CGFloat {
        max(0, textView.frame.height - scrollView.contentView.bounds.height)
    }

    private func scroll(to top: CGFloat, animated: Bool) {
        stopGlide()
        let target = min(max(0, top), maxScrollTop)
        let clip = scrollView.contentView
        let start = clip.bounds.origin.y
        guard animated, abs(target - start) > 0.5 else {
            programmatic += 1
            clip.setBoundsOrigin(NSPoint(x: 0, y: target))
            scrollView.reflectScrolledClipView(clip)
            programmatic -= 1
            refreshCurrentControl()
            return
        }
        let began = CACurrentMediaTime()
        let duration = 0.26
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let t = min(1, (CACurrentMediaTime() - began) / duration)
            let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            self.programmatic += 1
            clip.setBoundsOrigin(NSPoint(x: 0, y: start + (target - start) * CGFloat(eased)))
            self.scrollView.reflectScrolledClipView(clip)
            self.programmatic -= 1
            if t >= 1 {
                self.stopGlide()
                self.refreshCurrentControl()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        glide = timer
    }

    private func stopGlide() {
        glide?.invalidate()
        glide = nil
        settle?.invalidate()
        settle = nil
    }

    private func userScrolled() {
        stopGlide()
        if model.scroll != .browsing { handle(.userScrolled) }
        if !dragging { armSettle() }
    }

    /// A scroller drag owns the clip until it ends: no glide or line settle may move it meanwhile.
    private func scrollerTracking(_ began: Bool) {
        dragging = began
        if began { userScrolled() } else { armSettle() }
    }

    private func armSettle() {
        settle?.invalidate()
        let timer = Timer(timeInterval: 0.3, repeats: false) { [weak self] _ in self?.settleOnLine() }
        RunLoop.main.add(timer, forMode: .common)
        settle = timer
    }

    private func clipMoved() {
        guard programmatic == 0 else { return }
        if model.scroll != .browsing { handle(.userScrolled) } else { refreshCurrentControl() }
    }

    private func settleOnLine() {
        settle = nil
        let line = Self.lineHeight
        scroll(to: (scrollTop / line).rounded() * line, animated: true)
    }

    private func refreshCurrentControl() {
        let visible = model.current.map(isSentenceVisible) ?? true
        let shows = model.showsCurrentControl(currentVisible: visible)
        currentButton.isHidden = !shows
        guard shows, let current = model.current, let rect = rect(ofSentence: current) else { return }
        let below = rect.minY >= scrollTop
        currentButton.image = Self.symbol(below ? "arrow.down" : "arrow.up", size: 9, weight: .semibold)
        let size = NSSize(width: 84, height: 22)
        let text = scrollView.frame
        currentButton.frame = NSRect(x: text.maxX - size.width,
                                     y: below ? text.minY + 2 : text.maxY - size.height - 2,
                                     width: size.width, height: size.height)
    }

    private func setText(_ text: String) {
        programmatic += 1
        defer { programmatic -= 1 }
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: Self.restingAttributes))
        fitText()
    }

    /// Resizing the text or viewport can move the clip; that is layout, not the user scrolling.
    private func fitText() {
        programmatic += 1
        defer { programmatic -= 1 }
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer else { return }
        layoutManager.ensureLayout(for: container)
        let used = ceil(layoutManager.usedRect(for: container).height)
        let needed = min(max(1, Int((used / Self.lineHeight).rounded())), Self.visibleLines)
        if needed != lines {
            lines = needed
            layoutParts()
            onResize?(preferredSize)
        }
        textView.setFrameSize(NSSize(width: scrollView.contentSize.width, height: max(viewportHeight, used)))
    }

    private func restyle(from previous: Int?, to current: Int?) {
        guard let storage = textView.textStorage else { return }
        storage.beginEditing()
        if let previous, model.ranges.indices.contains(previous), previous != current {
            storage.addAttributes(Self.restingColors, range: model.ranges[previous])
        }
        if let current, model.ranges.indices.contains(current) {
            storage.addAttributes(Self.spokenColors, range: model.ranges[current])
        }
        storage.endEditing()
    }

    private static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.lineBreakMode = .byWordWrapping
        return style
    }()

    private static var restingColors: [NSAttributedString.Key: Any] {
        [.foregroundColor: Theme.text3, .strokeWidth: 0]
    }

    private static var spokenColors: [NSAttributedString.Key: Any] {
        [.foregroundColor: Theme.text, .strokeColor: Theme.text, .strokeWidth: -1.6]
    }

    static var restingAttributes: [NSAttributedString.Key: Any] {
        restingColors.merging([
            .font: font,
            .paragraphStyle: paragraph,
            .baselineOffset: ((lineHeight - (font.ascender - font.descender)) / 2).rounded(),
        ]) { $1 }
    }

    private static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

    private func buildText() {
        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.onTapCharacter = { [weak self] index in self?.handle(.tappedCharacter(index)) }
        textView.setAccessibilityLabel("Text being read aloud")
        scrollView.documentView = textView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        let scroller = ReaderScroller()
        scroller.onTracking = { [weak self] in self?.scrollerTracking($0) }
        scrollView.verticalScroller = scroller
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.scrollerKnobStyle = .light
        scrollView.verticalLineScroll = Self.lineHeight
        scrollView.contentView.drawsBackground = false
        scrollView.onUserScroll = { [weak self] in self?.userScrolled() }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: .main
        ) { [weak self] _ in self?.userScrolled() })
        scrollView.contentView.postsBoundsChangedNotifications = true
        observers.append(NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main
        ) { [weak self] _ in self?.clipMoved() })
        addSubview(scrollView)

        currentButton.isBordered = false
        currentButton.bezelStyle = .regularSquare
        currentButton.wantsLayer = true
        currentButton.layer?.backgroundColor = Theme.bgLighter.cgColor
        currentButton.layer?.borderColor = Theme.borderHover.cgColor
        currentButton.layer?.borderWidth = 1
        currentButton.layer?.cornerRadius = 11
        currentButton.imagePosition = .imageTrailing
        currentButton.imageHugsTitle = true
        currentButton.contentTintColor = Theme.text2
        currentButton.attributedTitle = NSAttributedString(string: "Current", attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: Theme.text2])
        currentButton.setAccessibilityLabel("Back to the sentence being read")
        currentButton.target = self
        currentButton.action = #selector(currentPressed)
        currentButton.isHidden = true
        addSubview(currentButton)
    }

    private func buildStrip() {
        divider.wantsLayer = true
        divider.layer?.backgroundColor = Theme.border.cgColor
        addSubview(divider)
        dots.style = WaveDotsStyle(size: CGSize(width: 48, height: 24), spacing: 12,
                                   dotRadius: 2.8, amplitude: 7.5, lineWidth: 1.9)
        addSubview(dots)
        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = Theme.text2
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        style(playButton, fill: Theme.accent, border: nil, radius: 13)
        playButton.contentTintColor = Theme.bg
        playButton.action = #selector(togglePressed)
        addSubview(playButton)

        speedChip.wantsLayer = true
        speedChip.layer?.backgroundColor = Theme.accentGlow.cgColor
        speedChip.layer?.borderColor = Theme.accent.withAlphaComponent(0.22).cgColor
        speedChip.layer?.borderWidth = 1
        speedChip.layer?.cornerRadius = 11
        addSubview(speedChip)
        for (button, name, label, action) in [
            (slowerButton, "minus", "0.1x slower", #selector(slowerPressed)),
            (fasterButton, "plus", "0.1x faster", #selector(fasterPressed)),
        ] {
            style(button, fill: nil, border: nil, radius: 10)
            button.image = Self.symbol(name, size: 9, weight: .bold)
            button.contentTintColor = Theme.accent.withAlphaComponent(0.8)
            button.setAccessibilityLabel(label)
            button.action = action
            speedChip.addSubview(button)
        }
        speedLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        speedLabel.textColor = Theme.accent
        speedLabel.alignment = .center
        speedChip.addSubview(speedLabel)

        style(stopButton, fill: Theme.card, border: Theme.borderHover, radius: 11)
        stopButton.image = Self.symbol("xmark", size: 9, weight: .semibold)
        stopButton.contentTintColor = Theme.text2
        stopButton.setAccessibilityLabel("Stop and discard")
        stopButton.action = #selector(stopPressed)
        addSubview(stopButton)
    }

    private func style(_ button: ReaderButton, fill: NSColor?, border: NSColor?, radius: CGFloat) {
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.imagePosition = .imageOnly
        button.title = ""
        button.wantsLayer = true
        button.layer?.cornerRadius = radius
        button.layer?.backgroundColor = fill?.cgColor
        if let border {
            button.layer?.borderColor = border.cgColor
            button.layer?.borderWidth = 1
        }
        button.target = self
    }

    private func layoutParts() {
        let size = preferredSize
        setFrameSize(size)
        let strip = Self.stripHeight
        scrollView.frame = NSRect(x: Self.sideInset, y: strip + 1 + Self.textGap,
                                  width: size.width - Self.sideInset * 2, height: viewportHeight)
        divider.frame = NSRect(x: 0, y: strip, width: size.width, height: 1)
        dots.frame = NSRect(x: 12, y: (strip - 24) / 2, width: 48, height: 24)
        stopButton.frame = NSRect(x: size.width - 14 - 22, y: (strip - 22) / 2, width: 22, height: 22)
        speedChip.frame = NSRect(x: stopButton.frame.minX - 10 - 80, y: (strip - 22) / 2, width: 80, height: 22)
        slowerButton.frame = NSRect(x: 1, y: 1, width: 20, height: 20)
        fasterButton.frame = NSRect(x: 80 - 21, y: 1, width: 20, height: 20)
        speedLabel.frame = NSRect(x: 21, y: (22 - 15) / 2, width: 38, height: 15)
        playButton.frame = NSRect(x: speedChip.frame.minX - 12 - 26, y: (strip - 26) / 2, width: 26, height: 26)
        let titleX = dots.frame.maxX + 6
        titleLabel.frame = NSRect(x: titleX, y: (strip - 16) / 2,
                                  width: playButton.frame.minX - 12 - titleX, height: 16)
    }

    @objc private func currentPressed() { handle(.returnToCurrent) }
    @objc private func togglePressed() { onToggle?() }
    @objc private func slowerPressed() { onSpeed?(-0.1) }
    @objc private func fasterPressed() { onSpeed?(0.1) }
    @objc private func stopPressed() { onStop?() }
}
