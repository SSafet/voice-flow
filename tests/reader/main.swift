import Cocoa

var failures = 0
func check(_ condition: Bool, _ message: String) {
    if condition { print("ok   \(message)") } else { failures += 1; print("FAIL \(message)") }
}

func spin(_ seconds: Double) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

let paragraphLead = ReaderModel(paragraphs: [["Short opener."], ["Second paragraph begins here."]])
check(paragraphLead.ranges.count == 2, "paragraph readers keep both sentences")

let essay: [[String]] = [
    ["The bridge opened at dawn.", "Cyclists crossed first, then the buses."],
    ["By noon the river was busy 🚤 with ferries.", "Nobody missed the old detour."],
]

var model = ReaderModel(paragraphs: essay)
let text = model.text as NSString
check(model.sentenceCount == 4, "every sentence gets a range")
check(model.ranges.enumerated().allSatisfy { text.substring(with: $1) == essay.flatMap { $0 }[$0] },
      "each range covers exactly its sentence, emoji included")
check(model.text.contains("buses.\n\nBy noon"), "paragraphs are separated by a blank line")
check(model.current == nil && model.scroll == .following, "a new reader follows and has no current sentence")

check(model.handle(.tappedCharacter(0)) == .skip(to: 0), "a click on the first character skips to the first sentence")
let lastRange = model.ranges[3]
check(model.handle(.tappedCharacter(lastRange.location + lastRange.length - 1)) == .skip(to: 3),
      "a click on the last character skips to the last sentence")
check(model.handle(.tappedCharacter(model.ranges[0].location + model.ranges[0].length)) == .none,
      "a click on the space between sentences skips nowhere")
check(model.handle(.tappedCharacter(model.ranges[1].location + model.ranges[1].length + 1)) == .none,
      "a click on the paragraph gap skips nowhere")
check(model.handle(.tappedCharacter(text.length + 5)) == .none, "a click past the end skips nowhere")
check(model.handle(.tappedCharacter(model.ranges[2].location + 30)) == .skip(to: 2),
      "a click after an emoji maps to its sentence")

check(model.handle(.chunkChanged(1)) == .followCurrent && model.current == 1, "a new sentence is followed")
check(model.handle(.chunkChanged(9)) == .none && model.current == 1, "an unknown sentence is ignored")
check(model.handle(.userScrolled) == .none && model.scroll == .browsing, "a manual scroll pauses following")
check(model.handle(.chunkChanged(2)) == .none && model.current == 2 && model.scroll == .browsing,
      "while browsing the current sentence moves but the view does not")
check(model.showsCurrentControl(currentVisible: false), "Current shows while browsing away from the spoken sentence")
check(!model.showsCurrentControl(currentVisible: true), "Current hides when the spoken sentence is in view")
check(model.handle(.returnToCurrent) == .followCurrent && model.scroll == .following, "Current returns to following")
check(!model.showsCurrentControl(currentVisible: false), "Current never shows while following")
_ = model.handle(.userScrolled)
check(model.handle(.tappedCharacter(model.ranges[3].location)) == .skip(to: 3) && model.scroll == .following,
      "a click on a sentence while browsing skips there and follows again")

var live = ReaderModel(paragraphs: [["First streamed sentence."]])
_ = live.handle(.chunkChanged(0))
_ = live.handle(.userScrolled)
let before = live.text
check(live.update(paragraphs: [["First streamed sentence.", "Second one arrives."]]) == .appended(" Second one arrives."),
      "a live sentence is appended, not swapped")
check(live.text == before + " Second one arrives.", "the appended text extends the old text")
check(live.scroll == .browsing && live.current == 0, "a live append keeps browsing and the current sentence")
check(live.update(paragraphs: [["First streamed sentence.", "Second one arrives."], ["New paragraph."]])
        == .appended("\n\nNew paragraph."), "a new live paragraph is appended after a blank line")
check(live.update(paragraphs: live.paragraphs) == .unchanged, "the same sentences change nothing")
check(live.update(paragraphs: [["Something else entirely."]]) == .replaced && live.scroll == .following,
      "different text replaces the reader and follows again")

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

let long = (1...30).map { index in
    ["Sentence \(index) talks about the harbour, the tide tables and the evening ferry schedule."]
}.reduce(into: [[String]]()) { result, item in
    if result.isEmpty || result[result.count - 1].count == 3 { result.append(item) } else { result[result.count - 1] += item }
}
let reader = ReaderView(frame: .zero)
let host = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 600, height: 400),
                    styleMask: [.borderless], backing: .buffered, defer: true)
host.isReleasedWhenClosed = false
host.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
host.contentView?.addSubview(reader)
var resizes: [NSSize] = []
reader.onResize = { resizes.append($0) }
var skips: [(Int, Int)] = []
var speeds: [Double] = []
var toggles = 0
var stops = 0
reader.onSkip = { skips.append(($0, $1)) }
reader.onSpeed = { speeds.append($0) }
reader.onToggle = { toggles += 1 }
reader.onStop = { stops += 1 }

func state(_ current: Int?, reading: Int = 1, paragraphs: [[String]] = long, playback: WaveDotsMode = .speaking) -> ReaderState {
    ReaderState(reading: reading, title: "FLORA", paragraphs: paragraphs, current: current, playback: playback, speed: 1.1)
}

func pointInWindow(ofSentence index: Int) -> NSPoint {
    let range = NSRange(location: reader.model.ranges[index].location + 2, length: 1)
    let layout = reader.textView.layoutManager!
    let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
    let box = layout.boundingRect(forGlyphRange: glyphs, in: reader.textView.textContainer!)
    return reader.textView.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
}

func click(at point: NSPoint) {
    let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                   windowNumber: host.windowNumber, context: nil, eventNumber: 0,
                                   clickCount: 1, pressure: 1)!
    reader.textView.mouseDown(with: event)
}

func wheel(_ pixels: Int32) {
    let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: pixels, wheel2: 0, wheel3: 0)!
    reader.scrollView.scrollWheel(with: NSEvent(cgEvent: cg)!)
}

func onWholeLine() -> Bool {
    reader.scrollTop.truncatingRemainder(dividingBy: ReaderView.lineHeight) == 0
}

check(!host.isVisible, "the test window is never shown")
reader.apply(state(0))
check(reader.scrollView.frame.height == ReaderView.lineHeight * 4, "the viewport is exactly four lines")
check(reader.frame.width == 440 && reader.scrollView.frame.height >= 88 && reader.scrollView.frame.height <= 116,
      "the reader is 440 pt wide with a 4 line viewport for a long text")
check(resizes.last == reader.frame.size, "the reader reports its new size to its host")
check(reader.scrollTop == 0 && reader.isSentenceVisible(0), "a reading opens at its first sentence")
check(reader.textView.textStorage?.attribute(.foregroundColor, at: reader.model.ranges[0].location, effectiveRange: nil) as? NSColor == Theme.text,
      "the spoken sentence is bright")
check(reader.textView.textStorage?.attribute(.foregroundColor, at: reader.model.ranges[1].location, effectiveRange: nil) as? NSColor == Theme.text3,
      "every other sentence is dim")
let wrapsBefore = reader.textView.layoutManager!.usedRect(for: reader.textView.textContainer!).height

reader.apply(state(14))
spin(0.5)
check(reader.isSentenceVisible(14) && reader.model.scroll == .following,
      "auto-scroll brings the spoken sentence into view and never counts as a manual scroll")
check(onWholeLine(), "auto-scroll rests on a whole line")
check(reader.textView.layoutManager!.usedRect(for: reader.textView.textContainer!).height == wrapsBefore,
      "moving the bright sentence never reflows the text")
check(!reader.isCurrentControlVisible, "Current stays hidden while following")

wheel(-400)
check(reader.model.scroll == .browsing, "a wheel or trackpad scroll pauses following")
spin(0.5)
check(onWholeLine(), "a manual scroll settles on a whole line")
let browsedTop = reader.scrollTop
reader.apply(state(15))
spin(0.5)
check(reader.scrollTop == browsedTop, "while browsing the spoken sentence never pulls the view")
check(reader.isSentenceVisible(15) || reader.isCurrentControlVisible, "Current appears when the spoken sentence is out of view")
if !reader.isSentenceVisible(15) {
    check(reader.isCurrentControlVisible, "Current shows while browsing away")
    reader.currentButton.performClick(nil)
    spin(0.5)
    check(reader.model.scroll == .following && reader.isSentenceVisible(15) && !reader.isCurrentControlVisible,
          "Current scrolls back to the spoken sentence and follows again")
}

wheel(-400)
spin(0.4)
let target = (0..<reader.model.sentenceCount).first { reader.isSentenceVisible($0) && $0 != 15 }!
click(at: pointInWindow(ofSentence: target))
check(skips.last.map { $0 == (1, target) } == true, "a click on a visible sentence asks to skip to it, got \(skips)")
check(reader.model.scroll == .following, "a click on a sentence follows again")
let gapIndex = reader.model.ranges[target].location + reader.model.ranges[target].length
let layout = reader.textView.layoutManager!
let gapGlyph = layout.glyphRange(forCharacterRange: NSRange(location: gapIndex, length: 1), actualCharacterRange: nil)
let gapBox = layout.boundingRect(forGlyphRange: gapGlyph, in: reader.textView.textContainer!)
let skipCount = skips.count
click(at: reader.textView.convert(NSPoint(x: gapBox.midX, y: gapBox.midY), to: nil))
check(skips.count == skipCount, "a click on the space between sentences skips nowhere")

let growing = [["One streamed line of the reply."]]
reader.apply(state(0, reading: 2, paragraphs: growing))
check(reader.model.sentenceCount == 1 && reader.scrollTop == 0 && reader.model.scroll == .following,
      "a new reading resets to its top and follows")
check(reader.lines == 1 && reader.scrollView.frame.height == ReaderView.lineHeight,
      "a one-line text gets a one-line reader")
let shortHeight = reader.frame.height
let more = (1...12).map { "Streamed line number \($0) adds a little more to the answer." }
reader.apply(state(0, reading: 2, paragraphs: [growing[0] + more]))
check(reader.lines == 4 && reader.frame.height > shortHeight && resizes.last == reader.frame.size,
      "a growing reply grows the reader up to four lines")
wheel(-200)
spin(0.4)
let liveTop = reader.scrollTop
reader.apply(state(0, reading: 2, paragraphs: [growing[0] + more + ["A final streamed line lands."]]))
spin(0.3)
check(reader.model.scroll == .browsing && reader.scrollTop == liveTop, "live appends keep browsing and the scroll")

reader.apply(state(0, reading: 2, paragraphs: [growing[0] + more], playback: .paused))
check(reader.dots.mode == .paused && reader.playButton.accessibilityLabel() == "Resume", "paused shows Resume and quiet dots")
reader.apply(state(0, reading: 2, paragraphs: [growing[0] + more], playback: .thinking))
check(reader.dots.mode == .thinking && reader.playButton.accessibilityLabel() == "Pause", "generating shows the thinking dots")
check(reader.speedLabel.stringValue == "1.1x", "speed reads 1.1x")
check(ReaderView.speedText(1.2000000000000002) == "1.2x" && ReaderView.speedText(1) == "1.0x"
      && ReaderView.speedText(0.95000000000000007) == "0.95x", "speed shows 0.1x steps cleanly without hiding 0.95x as 1.0x")
reader.slowerButton.performClick(nil)
reader.fasterButton.performClick(nil)
reader.playButton.performClick(nil)
reader.stopButton.performClick(nil)
check(speeds == [-0.1, 0.1] && toggles == 1 && stops == 1, "speed, pause and stop controls reach the player")
check(reader.titleLabel.stringValue == "FLORA · Generating…", "while the voice is generating the strip says so")
reader.apply(state(0, reading: 2, paragraphs: [growing[0] + more], playback: .speaking))
check(reader.titleLabel.stringValue == "FLORA", "the strip names the source once the voice speaks")

reader.apply(state(20, reading: 3))
spin(0.5)
check(reader.model.scroll == .following, "a fresh reading follows")
let clip = reader.scrollView.contentView
clip.setBoundsOrigin(NSPoint(x: 0, y: max(0, reader.scrollTop - ReaderView.lineHeight * 6)))
reader.scrollView.reflectScrolledClipView(clip)
check(reader.model.scroll == .browsing, "dragging the scroller pauses following like a wheel")
check(reader.isCurrentControlVisible == !reader.isSentenceVisible(20), "Current appears at once after a scroller drag")

wheel(-120)
if reader.isCurrentControlVisible { reader.currentButton.performClick(nil) }
spin(0.6)
check(reader.model.scroll == .following && reader.isSentenceVisible(20),
      "Current right after a wheel is not undone by the line settle")

let scroller = reader.scrollView.verticalScroller as! ReaderScroller
func drag(to top: CGFloat) {
    clip.setBoundsOrigin(NSPoint(x: 0, y: top))
    reader.scrollView.reflectScrolledClipView(clip)
}

reader.apply(state(0, reading: 5))
spin(0.3)
reader.apply(state(6, reading: 5))
scroller.onTracking?(true)
let dragTo = reader.scrollTop + 7
drag(to: dragTo)
spin(0.5)
check(reader.scrollTop == dragTo && reader.model.scroll == .browsing,
      "a scroller drag during a glide stops the glide, got \(reader.scrollTop) for \(dragTo)")
scroller.onTracking?(false)
spin(0.7)
check(onWholeLine(), "the view settles on a whole line when the drag ends")

wheel(-60)
spin(0.12)
scroller.onTracking?(true)
let dragAfterWheel = reader.scrollTop + 5
drag(to: dragAfterWheel)
spin(0.5)
check(reader.scrollTop == dragAfterWheel,
      "a scroller drag right after a wheel is not pulled by the line settle, got \(reader.scrollTop) for \(dragAfterWheel)")
NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: reader.scrollView)
drag(to: dragAfterWheel + 3)
spin(0.5)
check(reader.scrollTop == dragAfterWheel + 3, "the live scroll a drag starts does not arm the line settle")
scroller.onTracking?(false)
spin(0.7)
check(onWholeLine(), "a drag after a wheel settles on a whole line when it ends")

let tall = [[(1...12).map { "word\($0) of one very long sentence" }.joined(separator: " ") + "."]]
reader.apply(state(0, reading: 4, paragraphs: tall))
check(reader.isSentenceVisible(0), "a sentence taller than the viewport counts as visible")
wheel(-Int32(ReaderView.lineHeight))
spin(0.5)
check(reader.isSentenceVisible(0) && !reader.isCurrentControlVisible,
      "scrolling inside a tall sentence keeps it visible and Current hidden")

// The highlight walks a multi-paragraph reading sentence by sentence, as the
// player announces each one. Every spoken sentence must be in view and the
// reader must keep following: layout changes are never a manual scroll.
let walk: [[String]] = (1...4).map { paragraph in
    (1...4).map { "Paragraph \(paragraph) sentence \($0) says something about the morning ferry and the tide." }
}
reader.apply(state(0, reading: 6, paragraphs: walk))
spin(0.3)
var lost: [Int] = []
for sentence in 0..<16 {
    reader.apply(state(sentence, reading: 6, paragraphs: walk))
    spin(0.35)
    if reader.model.scroll != .following || !reader.isSentenceVisible(sentence) || reader.model.current != sentence {
        lost.append(sentence)
    }
}
check(lost.isEmpty, "the reader follows every sentence of a multi-paragraph reading, lost \(lost)")
check(!reader.isCurrentControlVisible, "Current never appears while the reader follows")

if failures > 0 {
    print("reader tests: \(failures) failed")
    exit(1)
}
print("reader tests passed")
exit(0)
