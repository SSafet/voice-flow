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

    runKeptAudioTests(panel)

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

private func runKeptAudioTests(_ panel: ChatPanel) {
    let inbox = panel.qaInboxView
    func keepAudio(daysAgo: Double = 0) -> UUID {
        let id = UUID()
        PendingAudioStore.save(pcm: Data(count: 32_000), runId: id)
        try! FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-daysAgo * 86_400)],
            ofItemAtPath: PendingAudioStore.directory().appendingPathComponent("\(id.uuidString).wav").path)
        KeptAudioStore.keep(runId: id, days: 30)
        panel.reloadKeptRecordings()
        return id
    }
    func card(_ text: String) -> InboxCard? {
        descendants(of: inbox).compactMap { $0 as? InboxCard }.first { $0.textLabel?.stringValue == text }
    }
    func texts() -> [String] { DictationsView.recentEntries(limit: .max).map(\.text) }

    let spoken = UUID(), heard = keepAudio()
    panel.addDictation(text: "First try at the words", time: "11:00", destination: .pasted, audio: [heard])
    panel.addDictation(text: "Words from the phone", time: "11:01", destination: .kept, seen: true)
    panel.addDictation(text: "Words whose audio is gone", time: "11:02", destination: .pasted, audio: [spoken])
    panel.reloadKeptRecordings()
    expect(card("Words from the phone")?.playButton == nil && card("Words whose audio is gone")?.playButton == nil,
           "a row without its audio on this Mac offers no Play or Send again")
    var played: [UUID] = [], sent: ([UUID], String?)?
    panel.onPlayAudio = { played = $0 }
    panel.onSendAudioAgain = { sent = ($0, $1) }
    guard let row = card("First try at the words"), let play = row.playButton, let again = row.sendAgainButton else {
        return expect(false, "a row with its audio offers Play and Send again")
    }
    expect(play.isHidden && again.isHidden, "the row stays plain until the pointer is on it")
    row.setHovered(true)
    inbox.layoutSubtreeIfNeeded()
    expect(!play.isHidden && !again.isHidden && row.hoverAction?.isHidden == false, "a hovered row shows its actions")
    let textEnd = row.textLabel!.convert(row.textLabel!.bounds, to: row).maxX
    expect(textEnd <= play.convert(play.bounds, to: row).minX && row.textLabel!.bounds.width > 60,
           "the words end before the actions and stay readable, got width \(row.textLabel!.bounds.width)")
    play.performClick(nil)
    again.performClick(nil)
    let firstID = DictationsView.recentEntries(limit: .max).first { $0.text == "First try at the words" }?.id
    expect(played == [heard] && sent?.0 == [heard] && sent?.1 == firstID, "Play and Send again use that row's recording")
    panel.showAudio(playing: heard, sending: [heard])
    row.setHovered(false)
    expect(play.title == "Stop" && again.title == "Sending…" && !again.isEnabled && !play.isHidden,
           "the row says what is going on, also without the pointer")
    panel.showAudio(playing: nil, sending: [])
    expect(play.title == "Play" && again.isEnabled && play.isHidden, "the row goes back to plain")

    panel.addSentAgain(text: "Second try at the words", audio: [heard], from: firstID)
    expect(texts().first == "Second try at the words" && texts().contains("First try at the words"),
           "Send again puts the new words in a new row on top and keeps the first ones")
    expect(card("Second try at the words")?.sentAgainLabel?.stringValue == "Sent again"
           && card("First try at the words")?.sentAgainLabel == nil, "only the new row is marked as sent again")

    let fresh = UUID()
    PendingAudioStore.save(pcm: Data(count: 32_000), runId: fresh)
    panel.addDictation(text: "Words just delivered", time: "11:03", destination: .pasted, audio: [fresh])
    let built = card("Words just delivered")
    KeptAudioStore.keep(runId: fresh, days: 30)
    panel.reloadKeptRecordings()
    expect(built?.playButton != nil && card("Words just delivered") === built, "a dictation builds the list once, with its actions")
    KeptAudioStore.remove([fresh])
    panel.reloadKeptRecordings()
    expect(card("Words just delivered")?.playButton == nil, "the actions go with the audio")
    inbox.deleteEntry(id: DictationsView.recentEntries(limit: 1)[0].id!)

    let second = DictationsView.recentEntries(limit: 1)[0]
    inbox.deleteEntry(id: second.id!)
    expect(!texts().contains("Second try at the words") && KeptAudioStore.pcm(runId: heard) != nil,
           "audio that another row still uses stays")
    inbox.deleteEntry(id: firstID!)
    expect(!texts().contains("First try at the words") && KeptAudioStore.pcm(runId: heard) == nil,
           "deleting a row deletes its audio")

    let silent = keepAudio()
    expect(!descendants(of: inbox).contains { ($0 as? NSButton)?.identifier?.rawValue == silent.uuidString },
           "a recording without words is not pinned on top")
    inbox.select(.wordless)
    inbox.layoutSubtreeIfNeeded()
    var deleted: [UUID] = []
    sent = nil
    played = []
    panel.onDeleteAudio = { deleted = $0 }
    let buttons = descendants(of: inbox).compactMap { $0 as? PanelButton }
    expect(buttons.map(\.label) == ["▶ Play", "Send again", "Delete"], "No words offers Play, Send again and Delete")
    buttons.forEach { $0.performClick(nil) }
    expect(played == [silent] && sent?.0 == [silent] && sent?.1 == nil && deleted == [silent],
           "a recording without words can be heard, sent again and deleted")
    panel.reloadKeptRecordings()
    let retry = descendants(of: inbox).compactMap { $0 as? PanelButton }.first { $0.label == "Send again" }
    expect(retry?.isEnabled == true, "a recording without words can be sent again after a try that failed")
    KeptAudioStore.remove([silent])
    inbox.select(.all)

    let old = keepAudio(daysAgo: 29)
    panel.addDictation(text: "Old words with audio", time: "08:00", destination: .pasted, audio: [old])
    panel.addDictation(text: "Old words without audio", time: "08:01", destination: .pasted)
    for index in 0..<260 { panel.addDictation(text: "Filler \(index)", time: "12:00", destination: .pasted) }
    expect(texts().contains("Old words with audio") && !texts().contains("Old words without audio") && texts().count == 201,
           "a row stays past the history limit while its audio is kept, got \(texts().count) rows")
    let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 440, height: 380),
                          styleMask: [.borderless], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let frame = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 380))
    window.contentView = frame
    frame.addSubview(inbox)
    inbox.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        inbox.topAnchor.constraint(equalTo: frame.topAnchor), inbox.bottomAnchor.constraint(equalTo: frame.bottomAnchor),
        inbox.leadingAnchor.constraint(equalTo: frame.leadingAnchor), inbox.trailingAnchor.constraint(equalTo: frame.trailingAnchor),
    ])
    frame.layoutSubtreeIfNeeded()
    expect(card("Old words with audio") == nil, "the list starts with its newest page only")
    let scroll = descendants(of: inbox).compactMap { $0 as? NSScrollView }.first!
    for _ in 0..<6 {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.documentView!.frame.height - 100))
        frame.layoutSubtreeIfNeeded()
    }
    expect(card("Old words with audio")?.playButton != nil, "scrolling down reaches the oldest row that has audio")
    KeptAudioStore.remove([old])
    panel.addDictation(text: "One more", time: "12:01", destination: .pasted)
    expect(!texts().contains("Old words with audio"), "the row goes once its audio is gone")
    inbox.removeFromSuperview()
    inbox.translatesAutoresizingMaskIntoConstraints = true
    inbox.frame = NSRect(x: 0, y: 0, width: 440, height: 380)

    let store = SettingsStore(liveProbes: false)
    _ = keepAudio()
    let undelivered = UUID()
    PendingAudioStore.save(pcm: Data(count: 32_000), runId: undelivered)
    PendingAudioStore.mark(.failed("offline"), runId: undelivered)
    store.reloadKeptAudio()
    expect(KeptAudioRows.summary(store.keptAudio) == "1 recording · 32 KB", "Settings says how much audio is kept")
    store.deleteKeptAudio()
    expect(KeptAudioStore.recordings().isEmpty && PendingAudioStore.pcm(runId: undelivered) != nil,
           "Delete all deletes kept audio and no recording that was not delivered")
    PendingAudioStore.remove(runId: undelivered)
    _ = keepAudio(daysAgo: 10)
    store.setKeepAudioDays(7)
    expect(KeptAudioStore.recordings().isEmpty && UserSettings.shared.keepAudioDays == 7, "a shorter time applies at once")
    store.setKeepAudioDays(30)

    let history = VoiceFlowPaths.shared.file("dictations.json")
    let broken = Data("[{\"text\":\"cut off".utf8)
    try! broken.write(to: history)
    inbox.reloadSavedEntries()
    panel.addDictation(text: "After the accident", time: "14:00", destination: .pasted)
    let aside = try! FileManager.default.contentsOfDirectory(at: VoiceFlowPaths.shared.configRoot, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.hasPrefix("dictations.unreadable-") }
    expect(aside.count == 1 && (try? Data(contentsOf: aside[0])) == broken && texts() == ["After the accident"],
           "a history that cannot be read is put aside, and the next dictation does not overwrite it")
}
