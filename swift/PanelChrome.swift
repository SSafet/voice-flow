import Cocoa

final class PanelTopBar: NSView {
    enum Action { case flora, inbox, draw, readAloud, settings, close, back, speakThread, newChat }

    var onAction: ((Action) -> Void)?
    private let tabs = NSView()
    private let floraTab = PanelTopBar.tabButton("FLORA")
    private let inboxTab = PanelTopBar.tabButton("Inbox")
    private let backButton = NSButton(title: "", target: nil, action: nil)
    private let titleLabel = NSTextField(labelWithString: "")
    private let trailing = NSStackView()
    private lazy var drawButton = icon("pencil.tip", "Draw on the screen", .draw)
    private lazy var readAloudButton = icon("music.note", "Read aloud", .readAloud)
    private lazy var settingsButton = icon("gearshape", "Settings", .settings)
    private lazy var speakButton = icon("speaker.wave.2", "Read this chat aloud", .speakThread)
    private lazy var newChatButton = icon("square.and.pencil", "New chat", .newChat)
    private lazy var closeButton = icon("xmark", "Close", .close)

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        tabs.wantsLayer = true
        tabs.layer?.cornerRadius = 8
        tabs.layer?.backgroundColor = Theme.bgLighter.cgColor
        tabs.layer?.borderWidth = 1
        tabs.layer?.borderColor = Theme.border.cgColor
        floraTab.target = self
        floraTab.action = #selector(floraTapped)
        inboxTab.target = self
        inboxTab.action = #selector(inboxTapped)
        let tabStack = NSStackView(views: [floraTab, inboxTab])
        tabStack.spacing = 2
        tabStack.translatesAutoresizingMaskIntoConstraints = false
        tabs.addSubview(tabStack)

        backButton.isBordered = false
        backButton.target = self
        backButton.action = #selector(backTapped)
        backButton.attributedTitle = NSAttributedString(string: "‹ Back", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .regular), .foregroundColor: Theme.text2])
        backButton.setAccessibilityLabel("Back")
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = Theme.text
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        trailing.orientation = .horizontal
        trailing.spacing = 6

        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = Theme.border.cgColor
        for view in [tabs, backButton, titleLabel, trailing, line] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 46),
            tabs.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            tabs.centerYAnchor.constraint(equalTo: centerYAnchor),
            tabStack.leadingAnchor.constraint(equalTo: tabs.leadingAnchor, constant: 3),
            tabStack.trailingAnchor.constraint(equalTo: tabs.trailingAnchor, constant: -3),
            tabStack.topAnchor.constraint(equalTo: tabs.topAnchor, constant: 3),
            tabStack.bottomAnchor.constraint(equalTo: tabs.bottomAnchor, constant: -3),
            backButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            backButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: backButton.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -10),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(route: PanelRoute, title: String, inboxCount: Int, floraUnread: Int, canSpeak: Bool) {
        let tab = route.isTab
        tabs.isHidden = !tab
        backButton.isHidden = tab
        titleLabel.isHidden = tab
        titleLabel.stringValue = title
        style(floraTab, title: "FLORA", count: floraUnread, active: route == .floraList)
        style(inboxTab, title: "Inbox", count: inboxCount, active: route == .inbox)
        trailing.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var items: [NSButton]
        switch route {
        case .floraList, .inbox: items = [drawButton, readAloudButton, settingsButton]
        case .floraThread: items = [speakButton, newChatButton]
        case .settings, .readAloud, .advanced: items = []
        }
        speakButton.isEnabled = canSpeak
        items.append(closeButton)
        items.forEach { trailing.addArrangedSubview($0) }
    }

    func setDrawing(_ on: Bool) { drawButton.contentTintColor = on ? Theme.accent : Theme.text2 }

    private static func tabButton(_ title: String) -> NSButton {
        let button = PaddedInlineButton(title: title, target: nil, action: nil)
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
        button.setAccessibilityLabel("Open \(title)")
        return button
    }

    private func style(_ button: NSButton, title: String, count: Int, active: Bool) {
        let text = count > 0 ? "\(title)  \(count)" : title
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: active ? .semibold : .medium),
            .foregroundColor: active ? Theme.text : Theme.text3,
        ])
        if count > 0 {
            attributed.addAttributes([.foregroundColor: Theme.accent],
                                     range: NSRange(location: title.count + 2, length: text.count - title.count - 2))
        }
        button.attributedTitle = attributed
        button.layer?.backgroundColor = active ? Theme.cardHover.cgColor : NSColor.clear.cgColor
        button.setAccessibilityValue(active ? "Selected" : "")
    }

    private func icon(_ symbol: String, _ label: String, _ action: Action) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular)) ?? NSImage(),
                              target: self, action: #selector(iconTapped(_:)))
        button.isBordered = false
        button.contentTintColor = Theme.text2
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.tag = [Action.draw, .readAloud, .settings, .speakThread, .newChat, .close].firstIndex(of: action) ?? 0
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 26).isActive = true
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    @objc private func iconTapped(_ sender: NSButton) {
        let actions: [Action] = [.draw, .readAloud, .settings, .speakThread, .newChat, .close]
        guard actions.indices.contains(sender.tag) else { return }
        onAction?(actions[sender.tag])
    }
    @objc private func floraTapped() { onAction?(.flora) }
    @objc private func inboxTapped() { onAction?(.inbox) }
    @objc private func backTapped() { onAction?(.back) }
}

final class FloraListView: NSView {
    var onOpen: ((String) -> Void)?
    var onNewChat: (() -> Void)?
    private let scrollView = NSScrollView()
    private let content = FlippedView()
    private(set) var rows: [FloraChatRow] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = content
        content.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ rows: [FloraChatRow], now: Date = Date()) {
        guard rows != self.rows || content.subviews.isEmpty else { return }
        self.rows = rows
        content.subviews.forEach { $0.removeFromSuperview() }
        var views: [NSView] = [header()]
        if rows.isEmpty {
            let empty = NSTextField(wrappingLabelWithString: "No chats yet. Say “FLORA, …” while you dictate, or start a new chat.")
            empty.font = .systemFont(ofSize: 12.5)
            empty.textColor = Theme.text3
            views.append(inset(empty))
        }
        views += rows.map { row(for: $0, now: now) }
        var top = content.topAnchor
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: top, constant: 2),
                view.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
                view.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            ])
            top = view.bottomAnchor
        }
        let bottom = top.constraint(equalTo: content.bottomAnchor, constant: -10)
        bottom.priority = .defaultLow
        bottom.isActive = true
    }

    private func header() -> NSView {
        let view = NSView()
        let mark = WaveformIconView()
        mark.tint = Theme.accent
        let title = NSTextField(labelWithString: "FLORA")
        title.font = .systemFont(ofSize: 13.5, weight: .medium)
        title.textColor = Theme.text2
        let new = NSButton(title: "", target: self, action: #selector(newChatTapped))
        new.isBordered = false
        new.attributedTitle = NSAttributedString(string: "+ New chat", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: Theme.text3])
        new.setAccessibilityLabel("New chat")
        for subview in [mark, title, new] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            view.heightAnchor.constraint(equalToConstant: 44),
            mark.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            mark.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            title.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            new.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            new.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        return view
    }

    private func inset(_ label: NSTextField) -> NSView {
        let view = NSView()
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
        ])
        return view
    }

    private func row(for chat: FloraChatRow, now: Date) -> NSView {
        let view = FloraChatRowView(chatID: chat.id, title: chat.title) { [weak self] in self?.onOpen?($0) }
        let title = NSTextField(labelWithString: chat.title)
        title.font = .systemFont(ofSize: 13, weight: chat.unread ? .semibold : .regular)
        title.textColor = chat.unread ? Theme.text : Theme.text2
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let status = NSTextField(labelWithString: Self.statusText(chat.status, now: now))
        status.font = .systemFont(ofSize: 11.5, weight: chat.status == .running ? .medium : .regular)
        status.textColor = chat.status == .running ? Theme.accent : Theme.text3
        status.setContentHuggingPriority(.required, for: .horizontal)
        status.setContentCompressionResistancePriority(.required, for: .horizontal)
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.layer?.backgroundColor = chat.unread ? Theme.accent.cgColor : NSColor.clear.cgColor
        for subview in [dot, title, status] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            view.heightAnchor.constraint(equalToConstant: 38),
            dot.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            dot.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 38),
            title.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: status.leadingAnchor, constant: -12),
            status.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            status.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        return view
    }

    static func statusText(_ status: FloraChatStatus, now: Date) -> String {
        switch status {
        case .running: return "running"
        case .interrupted: return "interrupted"
        case .updated(let date):
            let seconds = max(0, now.timeIntervalSince(date))
            if seconds < 60 { return "now" }
            if seconds < 3600 { return "\(Int(seconds / 60))m" }
            if seconds < 86_400 { return "\(Int(seconds / 3600))h" }
            if seconds < 7 * 86_400 { return "\(Int(seconds / 86_400))d" }
            let formatter = DateFormatter()
            formatter.dateFormat = "d MMM"
            return formatter.string(from: date)
        }
    }

    @objc private func newChatTapped() { onNewChat?() }
}

final class FloraChatRowView: HoverRowView {
    let chatID: String
    private let open: (String) -> Void

    init(chatID: String, title: String, open: @escaping (String) -> Void) {
        self.chatID = chatID
        self.open = open
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityPerformPress() -> Bool { open(chatID); return true }
    override var acceptsFirstResponder: Bool { true }
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        open(chatID)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 { open(chatID) } else { super.keyDown(with: event) }
    }
}

final class PanelButton: NSButton {
    enum Style { case bordered, filled, quiet }

    let style: Style
    var label: String { didSet { restyle() } }

    init(_ label: String, style: Style, target: AnyObject?, action: Selector?) {
        self.style = style
        self.label = label
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = style == .filled ? Theme.accent.cgColor : NSColor.clear.cgColor
        layer?.borderWidth = style == .bordered ? 1 : 0
        layer?.borderColor = Theme.borderHover.cgColor
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += 16
        size.height += 6
        return size
    }

    override var isEnabled: Bool { didSet { alphaValue = isEnabled ? 1 : 0.4 } }

    private func restyle() {
        let color: NSColor = style == .filled ? Theme.bg : style == .quiet ? Theme.text3 : Theme.text
        attributedTitle = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: style == .filled ? .semibold : .medium),
            .foregroundColor: color])
        setAccessibilityLabel(label.replacingOccurrences(of: "▶ ", with: ""))
    }
}
