import Cocoa

private func descendants(of view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap { descendants(of: $0) }
}

private func session(_ id: String, _ name: String, minutesAgo: Double, unread: Bool = false,
                     kind: AgentSessionKind = .assistant) -> AgentSessionRow {
    AgentSessionRow(id: id, kind: kind, name: name, preview: "", time: "",
                    updatedAt: Date().addingTimeInterval(-minutesAgo * 60), owner: "FLORA", unread: unread,
                    pendingAsk: false, live: false, running: false, archived: false, completed: false, ghost: false)
}

func runPanelTests() {
    let source = WorkspaceEditorDataSource()
    source.sessions = [
        session("older", "Draft the newsletter", minutesAgo: 90),
        session("mcp-1", "Claude build session", minutesAgo: 1, unread: true, kind: .mcp),
        session("newest", "Plan the product demo", minutesAgo: 3, unread: true),
        session("middle", "Pack for the weekend", minutesAgo: 30),
    ]
    source.threadDetail = AgentThreadDetail(
        id: AgentsThreadID(source: .assistant, value: "newest"), title: "Plan the product demo", owner: "FLORA",
        state: "idle", messages: [], archived: false, live: false, pendingAsk: false, canReply: true,
        canSpeak: true, canComplete: true, canDelete: true, claimsContextualFocus: true, readOnlyReason: nil,
        linkedAutomationCount: 0, runtime: .codex)

    let panel = ChatPanel()
    panel.agentsDataSource = source
    let settings = SettingsPanelController(liveProbes: false)
    panel.setSettingsView(settings.view)
    var requestedPages: [AdvancedSurface] = []
    panel.advancedPageProvider = { surface in
        requestedPages.append(surface)
        return settings.page(surface)
    }
    settings.onOpenAdvanced = { panel.open(.advanced($0)) }

    expect(panel.route == .floraList, "the panel must start on the FLORA chat list")
    let rows = panel.qaFloraList.rows
    expect(rows.map(\.id) == ["newest", "middle", "older"],
           "FLORA lists only assistant chats, newest first, got \(rows.map(\.id))")
    expect(rows.map(\.unread) == [true, false, false], "unread FLORA chats must be marked")

    panel.open(.floraThread("newest"))
    expect(panel.route == .floraThread("newest"), "opening a chat must route to its thread")
    expect(PanelGeometry.size(for: panel.route) == PanelGeometry.expandedSize, "a thread uses the expanded size")
    panel.goBack()
    expect(panel.route == .floraList, "Back from a thread must return to the FLORA list")

    panel.open(.inbox)
    panel.open(.settings)
    panel.goBack()
    expect(panel.route == .inbox, "Back from Settings returns to the tab it was opened from")

    let inbox = panel.qaInboxView
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("voice-flow-test-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    inbox.pasteboard = pasteboard
    panel.addDictation(text: "Pasted note about the stand-up", time: "09:40", destination: .pasted, seen: true)
    panel.addDictation(text: "Kept idea for the landing page", time: "10:05", destination: .kept, seen: false)
    let recordingID = UUID()
    var played: UUID?, retried: UUID?, discarded: UUID?
    panel.onPlayRecording = { played = $0 }
    panel.onRetryRecording = { retried = $0 }
    panel.onDeleteRecording = { discarded = $0 }
    panel.setUndeliveredRecordings([PendingRecording(id: recordingID, recordedAt: Date(), seconds: 12,
                                                     status: .failed("Timed out"), screenshot: nil)])
    inbox.frame = NSRect(x: 0, y: 0, width: 440, height: 380)
    inbox.layoutSubtreeIfNeeded()

    func cards() -> [InboxCard] { descendants(of: inbox).compactMap { $0 as? InboxCard } }
    func recordingButtons() -> [PanelButton] { descendants(of: inbox).compactMap { $0 as? PanelButton } }
    expect(cards().count == 2, "All shows every dictation")
    let actions = recordingButtons()
    expect(actions.map(\.label) == ["▶ Play", "Send again", "Discard"],
           "a failed recording offers Play, Send again and Discard, got \(actions.map(\.label))")
    let pinnedTop = actions[0].convert(actions[0].bounds, to: inbox).minY
    let firstCardTop = cards().map { $0.convert($0.bounds, to: inbox).minY }
    expect(firstCardTop.allSatisfy { inbox.isFlipped ? $0 > pinnedTop : $0 < pinnedTop },
           "failed recordings are pinned above every dictation")
    for button in actions { button.performClick(nil) }
    expect(played == recordingID && retried == recordingID && discarded == recordingID,
           "each recording action reaches the pending-audio recovery path")

    inbox.select(.kept)
    inbox.layoutSubtreeIfNeeded()
    expect(cards().map { $0.textLabel?.stringValue ?? "" } == ["Kept idea for the landing page"],
           "Kept shows only kept dictations")
    expect(recordingButtons().isEmpty, "Kept hides failed recordings")
    inbox.select(.failed)
    inbox.layoutSubtreeIfNeeded()
    expect(cards().isEmpty && recordingButtons().count == 3, "Failed shows only failed recordings")
    inbox.select(.all)
    inbox.layoutSubtreeIfNeeded()

    guard let pastedCard = cards().first(where: { $0.textLabel?.stringValue == "Pasted note about the stand-up" }) else {
        expect(false, "the pasted dictation row is missing")
        return
    }
    expect(pastedCard.accessibilityPerformPress(), "a dictation row must accept Press")
    expect(pasteboard.string(forType: .string) == "Pasted note about the stand-up",
           "clicking a row copies its text to the pasteboard")
    expect(pastedCard.copiedLabel?.isHidden == false, "copying shows a visible confirmation")

    // Hover: one row at a time shows Continue in place of its time, and the
    // text ends before it. Entering another row clears the previous one.
    guard let keptCard = cards().first(where: { $0 !== pastedCard }),
          let keptText = keptCard.textLabel, let keptAction = keptCard.hoverAction else {
        expect(false, "the kept dictation row is missing")
        return
    }
    keptCard.setHovered(true)
    inbox.layoutSubtreeIfNeeded()
    let textEnd = keptText.convert(keptText.bounds, to: keptCard).maxX
    let actionStart = keptAction.convert(keptAction.bounds, to: keptCard).minX
    expect(!keptAction.isHidden && keptCard.timeLabel?.isHidden == true && textEnd <= actionStart,
           "a hovered row shows Continue after its text, got text end \(textEnd), Continue at \(actionStart)")
    pastedCard.setHovered(true)
    expect(keptAction.isHidden && keptCard.timeLabel?.isHidden == false
           && keptCard.layer?.backgroundColor == NSColor.clear.cgColor,
           "entering another row clears the previous row's hover")
    pastedCard.setHovered(false)

    inbox.select(.failed)
    panel.setUndeliveredRecordings([])
    inbox.layoutSubtreeIfNeeded()
    let emptyTexts = descendants(of: inbox).compactMap { ($0 as? NSTextField)?.stringValue }
    expect(emptyTexts.contains("No failed recordings") && !emptyTexts.contains("No dictations yet"),
           "an empty Failed filter says no recordings failed, got \(emptyTexts)")
    inbox.select(.all)
    inbox.layoutSubtreeIfNeeded()

    // A row with a screenshot or capture reads like a plain row: the icon at
    // the leading edge, the text right after it, the time at the trailing edge.
    panel.addDictation(text: "Screen capture (11 frames)", time: "10:20", destination: .kept, seen: true,
                       attachments: ["frame-1.jpg", "frame-2.jpg"], captureId: "capture")
    inbox.layoutSubtreeIfNeeded()
    guard let captureCard = cards().first(where: { $0.textLabel?.stringValue == "Screen capture (11 frames)" }),
          let captureText = captureCard.textLabel, let captureTime = captureCard.timeLabel,
          let plainTime = pastedCard.timeLabel,
          let icon = descendants(of: captureCard).first(where: { $0 is NSImageView }) else {
        expect(false, "the capture row, its icon or its time is missing")
        return
    }
    // Alignment rects: a label's frame reaches 2 pt past its text on each side.
    func edges(_ view: NSView, in card: NSView) -> NSRect {
        view.superview.map { $0.convert(view.alignmentRect(forFrame: view.frame), to: card) } ?? .zero
    }
    let iconFrame = edges(icon, in: captureCard)
    let textFrame = edges(captureText, in: captureCard)
    let plainTextStart = pastedCard.textLabel.map { edges($0, in: pastedCard).minX } ?? -1
    let captureTimeEnd = edges(captureTime, in: captureCard).maxX
    let plainTimeEnd = edges(plainTime, in: pastedCard).maxX
    expect(abs(iconFrame.minX - plainTextStart) < 0.5 && iconFrame.width <= 20,
           "the capture icon sits at the row's leading edge, got \(iconFrame), plain text at \(plainTextStart)")
    expect(textFrame.minX - iconFrame.maxX <= 10,
           "the capture text starts right after its icon, got icon \(iconFrame), text \(textFrame)")
    expect(edges(captureTime, in: captureCard).minX - textFrame.maxX <= 10,
           "the capture text fills the row up to its time, got text \(textFrame)")
    expect(abs(captureTimeEnd - plainTimeEnd) < 0.5,
           "times line up across rows, got \(captureTimeEnd) and \(plainTimeEnd)")

    expect(Set(AdvancedSurface.allCases) == [.assistants, .automations, .sources, .queue, .runtimes,
                                             .dictation, .readAloud, .watcher, .sync],
           "Advanced reaches every surface that left the top level")

    settings.onOpenAdvanced?(.runtimes)
    expect(panel.route == .advanced(.runtimes), "an Advanced row opens its page in the panel")
    expect(requestedPages == [.runtimes], "Advanced pages are built when first opened")
    panel.goBack()
    expect(panel.route == .settings, "Back from an Advanced page returns to Settings")

    let menu = MenuBarManager.makeMenu(target: nil).items.filter { !$0.isSeparatorItem }.map(\.title)
    expect(menu == ["Voice Flow — Loading…", "Open Voice Flow", "Annotate Screen", "Pair Phone",
                    "Permissions…", "Settings…", "Quit Voice Flow"],
           "the menu bar keeps only status, open, annotate, pair, permissions, settings and quit, got \(menu)")
    print("PASS: panel routes, FLORA list, inbox filters, recording recovery, copy, settings groups and menu")
}
