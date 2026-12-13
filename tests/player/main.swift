import Foundation

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

// ── sentence splitting ───────────────────────────────────

let plain = SpeechSentencer.sentences(of:
    "Deployed to staging and everything is green. Migration finished in forty seconds! Ready for review?")
expect(plain.count == 3, "three sentences split at . ! ? (got \(plain.count): \(plain))")
expect(plain[0] == "Deployed to staging and everything is green.", "first sentence keeps its punctuation")
expect(plain[2] == "Ready for review?", "trailing sentence flushes")

let decimals = SpeechSentencer.sentences(of:
    "The build uses version 1.2 of the runtime and pi is 3.14 which is fine. A second sentence follows here.")
expect(decimals.count == 2, "decimals like 1.2 and 3.14 never split a sentence (got \(decimals.count))")

let newlines = SpeechSentencer.sentences(of:
    "First line is long enough to stand alone\nSecond line also long enough to stand alone")
expect(newlines.count == 2, "newlines split once chunks are long enough (got \(newlines.count))")

let tiny = SpeechSentencer.sentences(of: "OK. Sure. Done. That is everything working as intended.")
expect(tiny.joined(separator: " ").contains("everything working"), "no text is lost when merging")

let long = SpeechSentencer.sentences(of:
    String(repeating: "word ", count: 200).trimmingCharacters(in: .whitespaces))
expect(long.count >= 2, "an unpunctuated run force-splits at the max length")
expect(long.allSatisfy { $0.count <= SpeechSentencer.maxLength }, "no chunk exceeds the max length")

expect(SpeechSentencer.sentences(of: "   \n  ").isEmpty, "whitespace-only input yields nothing")

// ── queue map ────────────────────────────────────────────

let map = PlaybackQueueMap(counts: [2, 3, 1])
expect(map.totalChunks == 6, "total chunks sum")
expect(map.itemCount == 3, "item count")
expect(map.position(ofChunk: 0) == (0, 0), "chunk 0 = first item, first sentence")
expect(map.position(ofChunk: 1) == (0, 1), "chunk 1 = first item, second sentence")
expect(map.position(ofChunk: 2) == (1, 0), "chunk 2 crosses into the second item")
expect(map.position(ofChunk: 5) == (2, 0), "last chunk = third item")
expect(map.position(ofChunk: 99) == (2, 0), "out-of-range clamps to the last position")
expect(map.firstChunk(ofItem: 0) == 0, "first item starts at 0")
expect(map.firstChunk(ofItem: 2) == 5, "third item starts after 2+3")
expect(map.completedItems(beforeChunk: 2) == 1, "one item completed once the voice is in item 2")
expect(map.completedItems(beforeChunk: 0) == 0, "nothing completed at the start")

print("player tests passed")

// ── playhead → sentence (sync fix: UI follows PLAYBACK, not generation) ──

let boundaries: [(chunk: Int, frame: Int64)] = [(0, 0), (1, 48_000), (2, 120_000)]
expect(QueuedPlayback.chunk(atFrame: 0, boundaries: boundaries) == 0, "playhead at 0 = first sentence")
expect(QueuedPlayback.chunk(atFrame: 47_999, boundaries: boundaries) == 0, "still first just before the boundary")
expect(QueuedPlayback.chunk(atFrame: 48_000, boundaries: boundaries) == 1, "crossing the boundary advances")
expect(QueuedPlayback.chunk(atFrame: 999_999, boundaries: boundaries) == 2, "far past the last boundary = last sentence")
expect(QueuedPlayback.chunk(atFrame: 100, boundaries: []) == nil, "no boundaries yet = no position")
let afterSkip: [(chunk: Int, frame: Int64)] = [(5, 0), (6, 30_000)]
expect(QueuedPlayback.chunk(atFrame: 10, boundaries: afterSkip) == 5, "after a skip the playhead maps into the new chunk numbering")

// ── push selection (VF-53: listening starts from the latest) ──

typealias PSI = PushSpeechSelection.Item
func item(spoken: Bool = false, answered: Bool = false, done: Bool = false) -> PSI {
    PSI(spoken: spoken, answered: answered, done: done)
}

let freshTail = PushSpeechSelection.selection(for: [
    item(spoken: true), item(), item(),
])
expect(freshTail.indices == [1, 2] && !freshTail.replay,
       "unheard pushes play in order, spoken ones are skipped")

let doneScoped = PushSpeechSelection.selection(for: [
    item(done: true), item(done: true), item(),
])
expect(doneScoped.indices == [2] && !doneScoped.replay,
       "done history never re-enters a fresh read")

let trashedThenNew = PushSpeechSelection.selection(for: [
    item(spoken: true, done: true), item(spoken: true, done: true), item(),
])
expect(trashedThenNew.indices == [2] && !trashedThenNew.replay,
       "a new push after a trashed stack reads alone")

let caughtUp = PushSpeechSelection.selection(for: [
    item(spoken: true), item(spoken: true), item(spoken: true),
])
expect(caughtUp.indices == [2] && caughtUp.replay,
       "caught up: replay is the NEWEST push only, not the archive from the top")

let allDone = PushSpeechSelection.selection(for: [
    item(spoken: true, done: true), item(spoken: true, done: true),
])
expect(allDone.indices == [1] && allDone.replay,
       "all retired: replay re-reads just the newest retired push")

let answeredOnly = PushSpeechSelection.selection(for: [
    item(answered: true), item(),
])
expect(answeredOnly.indices == [1] && !answeredOnly.replay,
       "answered pushes are consumed for the voice")

expect(PushSpeechSelection.selection(for: []).indices.isEmpty,
       "empty stack selects nothing")

print("push selection tests passed")

func transport(_ playback: TransportPlayback, presses: Int) -> [TransportGesture.Action] {
    var gesture = TransportGesture()
    var state = playback
    var actions: [TransportGesture.Action] = []
    func perform(_ action: TransportGesture.Action?) {
        guard let action else { return }
        actions.append(action)
        switch action {
        case .read: state = .starting
        case .pause: state = .paused
        case .resume, .skip: state = .playing
        case .stop: state = .idle
        }
    }
    for _ in 0..<presses {
        perform(gesture.pressed(state))
        perform(gesture.released())
    }
    perform(gesture.settled())
    return actions
}

var firstPress = TransportGesture()
expect(firstPress.pressed(.playing) == .pause, "one press silences on key down")
expect(firstPress.heldDown(.paused) == .stop && firstPress.released() == nil, "holding stops")
expect(transport(.idle, presses: 1) == [.read], "one press reads without waiting")
expect(transport(.idle, presses: 2) == [.read], "a double press while idle reads once")
expect(transport(.starting, presses: 1) == [.stop], "a press before any sound cancels")
expect(transport(.playing, presses: 1) == [.pause], "one press pauses")
expect(transport(.playing, presses: 2) == [.pause, .skip(1)], "two presses go to the next sentence")
expect(transport(.playing, presses: 3) == [.pause, .skip(-1)], "three presses go back")
expect(transport(.paused, presses: 1) == [.resume], "one press resumes")
expect(transport(.paused, presses: 2) == [.resume, .pause, .skip(1)], "two presses from pause go to the next sentence")

let essay = SpeechSentencer.paragraphs(of: """
Heading line

The first paragraph opens here. It carries a second sentence too.
\r
Second paragraph starts after a blank line. And it ends right here.
""")
expect(essay.count == 3, "blank lines separate paragraphs (got \(essay.count): \(essay))")
expect(essay[0] == ["Heading line"], "a short paragraph stays its own paragraph")
expect(essay[1].count == 2 && essay[2].count == 2, "each paragraph keeps its sentences")
expect(essay.flatMap { $0 }.joined(separator: " ").contains("It carries a second sentence too."),
       "no text is lost between paragraphs")
expect(SpeechSentencer.paragraphs(of: "\n\n  \n").isEmpty, "blank text has no paragraphs")
expect(SpeechSentencer.paragraphs(of: "One line only, long enough to stand.") == [["One line only, long enough to stand."]],
       "text without blank lines is one paragraph")

let shortLead = SpeechSentencer.splitLongLead([["Short opening sentence, stays intact."]])
expect(shortLead == [["Short opening sentence, stays intact."]], "short opening sentences are not split")

let longLeadText = "When you select a long paragraph in another app, Voice Flow sends the first clause right away so speech starts sooner while the rest generates in parallel."
let splitLead = SpeechSentencer.splitLongLead([[longLeadText]])
expect(splitLead.count == 1 && splitLead[0].count == 2,
       "a long opening sentence splits at an early clause break (got \(splitLead))")
expect(splitLead[0][0] == "When you select a long paragraph in another app,",
       "opening clause stops cleanly at the comma (got \(splitLead[0][0]))")
expect(splitLead[0].joined(separator: " ") == longLeadText,
       "joining the split clauses reproduces the exact original text")

let strongPunctLead = "First clause is long enough to start immediately; and then the second clause follows right behind it without waiting for the entire paragraph."
let splitStrong = SpeechSentencer.splitLongLead([[strongPunctLead]])
expect(splitStrong[0].count == 2 && splitStrong[0][0].hasSuffix(";"),
       "strong punctuation like semicolons is preferred for lead splitting")

let unpunctuatedLead = String(repeating: "word ", count: 30).trimmingCharacters(in: .whitespaces)
expect(SpeechSentencer.splitLongLead([[unpunctuatedLead]]) == [[unpunctuatedLead]],
       "an unpunctuated long opening sentence is not split mid-phrase")

let essayContext = PlayerContext(source: .text(title: "Read aloud"), reading: 1,
                                 sentences: [["A one.", "A two."], ["B one."]])
essayContext.absorb(live: ["A one.", "A two.", "B one."])
expect(essayContext.sentences == [["A one.", "A two."], ["B one."]], "a full live queue keeps the paragraphs")
essayContext.absorb(live: ["A one.", "A two.", "B one.", "B two."])
expect(essayContext.sentences == [["A one.", "A two."], ["B one.", "B two."]],
       "live growth joins the last paragraph and keeps the earlier ones")
expect(essayContext.map.position(ofChunk: 2) == (item: 1, sentence: 0), "chunks still map onto their paragraph")
let emptyContext = PlayerContext(source: .assistantReply(title: "FLORA"), reading: 2, sentences: [])
emptyContext.absorb(live: ["First streamed line."])
expect(emptyContext.sentences == [["First streamed line."]], "an empty reply takes its first streamed line")

print("transport gesture tests passed")
