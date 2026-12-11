import Cocoa

var failures = 0
func check(_ condition: Bool, _ message: String) {
    if condition { print("ok   \(message)") } else { failures += 1; print("FAIL \(message)") }
}

func settle(_ model: inout WaveDotsModel, level: Float, seconds: Double) {
    for _ in 0..<Int(seconds * 60) { model.step(dt: 1.0 / 60.0, level: level) }
}

var model = WaveDotsModel()
check(!model.animates, "a resting pill does not animate")
check(model.envelope == 0, "a resting pill draws no wave")

model.setMode(.listening)
check(model.animates, "dictating starts the wave")
settle(&model, level: 0, seconds: 1)
let quiet = model.envelope
settle(&model, level: 1, seconds: 1)
let loud = model.envelope
check(quiet > 0.15, "a silent mic still shows a calm listening wave")
check(loud > quiet + 0.5, "a loud mic raises the wave")

var jitter = model
var steps: [Float] = []
for frame in 0..<60 {
    jitter.step(dt: 1.0 / 60.0, level: frame % 2 == 0 ? 1 : 0)
    steps.append(jitter.envelope)
}
let largestJump = zip(steps, steps.dropFirst()).map { abs($1 - $0) }.max() ?? 0
check(largestJump < 0.3, "an alternating mic level moves the wave smoothly (largest frame jump \(largestJump))")

var speaking = WaveDotsModel()
speaking.setMode(.listening)
settle(&speaking, level: 0.3, seconds: 1)
check(speaking.envelope > 0.65, "an ordinary speaking voice (level 0.3) drives a lively wave (got \(speaking.envelope))")
check(WaveDotsModel.voiceGain(0.3) > 0.3 && WaveDotsModel.voiceGain(0.3) < 1,
      "the voice gain lifts quiet and ordinary speech without clipping it")
var snappy = WaveDotsModel()
snappy.setMode(.listening)
settle(&snappy, level: 0, seconds: 1)
let restingEnvelope = snappy.envelope
for _ in 0..<3 { snappy.step(dt: 1.0 / 60.0, level: 1) }
check(snappy.envelope - restingEnvelope > 0.4, "a syllable lifts the wave within three frames")
let peak = snappy.envelope
for _ in 0..<3 { snappy.step(dt: 1.0 / 60.0, level: 0) }
check(snappy.envelope > restingEnvelope + 0.2 && snappy.envelope < peak, "the wave falls back smoothly between syllables")
check(snappy.growth > 0.99, "dictating grows the pill to its active size")

model.setMode(.thinking)
settle(&model, level: 1, seconds: 2)
check(abs(model.envelope - 0.5) < 0.01, "thinking ignores the mic and holds a steady drift")
let phaseBefore = model.phase
settle(&model, level: 0, seconds: 0.5)
check(model.phase != phaseBefore, "thinking keeps drifting")

model.setMode(.rest)
check(model.animates, "returning to rest eases the wave out instead of cutting it")
settle(&model, level: 1, seconds: 3)
check(model.envelope < 0.01, "the wave fades out at rest")
check(model.growth < 0.01, "the pill shrinks back to its resting size")
check(!model.animates, "the animation stops once the wave has faded")

model.setMode(.paused)
check(!model.animates, "paused reading holds still")

let rest = WaveDotsStyle.pillRest, active = WaveDotsStyle.pillActive
check(rest.size == CGSize(width: 40, height: 14), "the resting pill stays 40x14")
check(active.size == CGSize(width: 60, height: 21), "the active pill is 60x21")
check(abs(rest.spacing / rest.size.width - 11.0 / 52) < 0.01 && abs(rest.dotRadius / rest.size.width - 3.0 / 52) < 0.002,
      "the resting dots and their spacing scale with the pill")
check(active.size.width >= rest.size.width * 1.4 && active.size.height >= rest.size.height * 1.4,
      "the active pill still visibly grows from the resting one (got \(active.size))")
check(active.lineWidth >= 1.8 && active.lineWidth <= 2.1, "the active wave lines are 1.8-2.1 pt thick")
check(active.amplitude >= 7 && active.amplitude <= 8, "the active wave swings 7-8 pt")
check(active.dotRadius >= rest.dotRadius * 1.2, "the active dots are bolder than the resting ones")
check(active.amplitude * 1.2 + active.lineWidth / 2 <= active.size.height / 2,
      "the loudest wave stays inside the active pill")
check(rest.blended(to: active, by: 0) == rest && rest.blended(to: active, by: 1) == active,
      "the pill style eases between rest and active")

var marking = WaveDotsModel()
marking.setMode(.marking)
settle(&marking, level: 1, seconds: 1)
check(marking.envelope == 0 && marking.growth == 0 && !marking.animates,
      "draw mode without a recording holds still dots, so it never looks like recording")

let bounds = CGRect(origin: .zero, size: rest.size)
let centers = WaveDotsModel.dotCenters(in: bounds, spacing: rest.spacing)
check(centers.map(\.x) == [11.5, 20, 28.5] && centers.allSatisfy { $0.y == 7 }, "three dots sit centred in the 40x14 pill")

var weaving = WaveDotsModel()
weaving.setMode(.speaking)
settle(&weaving, level: 0.8, seconds: 1)
let (a, b) = weaving.curves(in: bounds, spacing: rest.spacing, amplitude: rest.amplitude, samples: 48)
func points(_ path: CGPath) -> [CGPoint] {
    var result: [CGPoint] = []
    path.applyWithBlock { element in
        if element.pointee.type == .moveToPoint || element.pointee.type == .addLineToPoint {
            result.append(element.pointee.points[0])
        }
    }
    return result
}
let pa = points(a), pb = points(b)
check(pa.count == 49 && pb.count == 49, "each wave line is sampled across the dots")
for index in [0, 24, 48] {
    check(abs(pa[index].y - 7) < 0.001 && abs(pb[index].y - 7) < 0.001,
          "both lines pass through dot \(index / 24 + 1)")
}
let spread = zip(pa, pb).map { abs($0.y - $1.y) }.max() ?? 0
check(spread > 2, "the two lines weave apart between the dots")
check(pa.allSatisfy { abs($0.y - 7) <= 7 } && pb.allSatisfy { abs($0.y - 7) <= 7 }, "the wave stays inside the pill height")

func tts(_ phase: TTSPlaybackPhase, _ message: String = "") -> TTSStatusSnapshot {
    TTSStatusSnapshot(phase: phase, message: message, currentTime: 0, duration: 0, hasAudio: true)
}
func pill(_ state: AppState, annotating: Bool = false, agent: AgentActivity = .idle,
          tts snapshot: TTSStatusSnapshot? = nil) -> WaveDotsMode {
    PillVisual.mode(state: state, annotating: annotating, agent: agent, tts: snapshot)
}
check(pill(.idle) == .rest, "an idle app shows the resting dots")
check(pill(.loading) == .rest, "booting shows the resting dots")
check(pill(.done) == .rest, "a delivered dictation returns to rest")
check(pill(.recording) == .listening, "holding Dictate shows the listening wave")
check(pill(.handsFree) == .listening, "hands-free dictation shows the listening wave")
check(pill(.recording, annotating: true) == .drawing, "drawing while dictating shows the drawing wave")
check(pill(.idle, annotating: true) == .marking, "annotate mode on its own shows still coral dots")
check(pill(.processing) == .thinking, "transcribing a dictation shows the thinking drift")
for activity in [AgentActivity.thinking, .responding, .acting] {
    check(pill(.idle, agent: activity) == .thinking, "FLORA \(activity.rawValue) shows the thinking drift")
}
check(pill(.idle, tts: tts(.generating)) == .thinking, "preparing speech shows the thinking drift")
check(pill(.idle, tts: tts(.playing)) == .speaking, "reading aloud shows the speaking wave")
check(pill(.idle, tts: tts(.ready, "Paused")) == .paused, "paused reading holds the paused dots")
check(pill(.idle, tts: tts(.ready, "Ready")) == .rest, "finished reading returns to rest")
check(pill(.recording, tts: tts(.playing)) == .listening, "dictating outranks reading aloud")
check(pill(.idle, agent: .thinking, tts: tts(.playing)) == .thinking, "FLORA working outranks reading aloud")

typealias Push = AppDelegate.SessionPush
let base = Date(timeIntervalSince1970: 1_000_000)
let pushes: [String: [Push]] = [
    "older": [Push(at: base, title: "A", text: "first", hint: nil, isAsk: false)],
    "newer": [Push(at: base.addingTimeInterval(60), title: "B", text: "second", hint: nil, isAsk: false)],
    "read": [Push(at: base.addingTimeInterval(120), title: "C", text: "seen", hint: nil, isAsk: false, seen: true)],
    "asking": [Push(at: base.addingTimeInterval(30), title: "D asks", text: "which one?", hint: nil, isAsk: true, seen: true)],
    "answered": [Push(at: base.addingTimeInterval(200), title: "E asks", text: "ok?", hint: nil, isAsk: true, seen: true, answer: "yes")],
    "retired": [Push(at: base.addingTimeInterval(300), title: "F", text: "old", hint: nil, isAsk: false, done: true)],
]
check(PillVisual.unreadSessions(pushes) == ["newer", "asking", "older"],
      "a pill click grows the newest unread stack first (got \(PillVisual.unreadSessions(pushes)))")
check(PillVisual.unread(pushes: [:], assistantUnseen: false, pendingAsk: false) == false,
      "nothing waiting keeps the middle dot quiet")
check(PillVisual.unread(pushes: pushes, assistantUnseen: false, pendingAsk: false),
      "an unread push lights the middle dot")
check(PillVisual.unread(pushes: [:], assistantUnseen: true, pendingAsk: false),
      "an unread FLORA reply lights the middle dot")
check(PillVisual.unread(pushes: [:], assistantUnseen: false, pendingAsk: true),
      "a blocked question lights the middle dot")
check(!PillVisual.unread(pushes: ["read": pushes["read"]!, "retired": pushes["retired"]!],
                         assistantUnseen: false, pendingAsk: false),
      "read and retired stacks leave the middle dot quiet")

check(AudioRecorder.meterLevel(rms: 0) == 0, "a silent mic reads as no level")
check(AudioRecorder.meterLevel(rms: 0.0001) == 0, "room noise below -50 dB reads as no level")
check(AudioRecorder.meterLevel(rms: 0.5) == 1, "a loud voice reads as full level")
let speech = [0.005, 0.01, 0.03, 0.1].map { AudioRecorder.meterLevel(rms: Float($0)) }
check(zip(speech, speech.dropFirst()).allSatisfy { $0 < $1 } && speech.allSatisfy { $0 > 0 && $0 < 1 },
      "speech levels rise smoothly with loudness (\(speech))")

let view = WaveDotsView(frame: NSRect(origin: .zero, size: active.size))
view.activeStyle = .pillActive
func named(_ name: String) -> [CALayer] { view.layer!.sublayers!.filter { $0.name == name } }
func dotRadii() -> [CGFloat] { named("orb").map { $0.bounds.width / 2 } }
func coronaOpacity() -> [Float] { named("orb-corona").map(\.opacity) }
let restRadii = dotRadii()
let restGlow = coronaOpacity()
check(named("orb").count == 3 && named("orb-corona").count == 3, "three energy orbs, each with its own corona")
check(named("orb").allSatisfy { $0.contents != nil } && named("orb-corona").allSatisfy { $0.contents != nil },
      "orbs and coronas draw from cached sprites")
check(zip(named("orb"), named("orb-corona")).allSatisfy { $1.bounds.width > $0.bounds.width * 1.8 },
      "each corona glows well past its orb")
let order = view.layer!.sublayers!.compactMap(\.name)
check(order.lastIndex(of: "wave")! < order.firstIndex(of: "orb")! && order.lastIndex(of: "wave-halo")! < order.firstIndex(of: "wave")!,
      "halos sit under the lines and the orbs sit on top (\(order))")
check(named("orb-shade").count == 3 && zip(named("orb"), named("orb-shade")).allSatisfy {
    $1.contents != nil && $1.position == $0.position && $1.bounds.width > $0.bounds.width * 1.4
}, "every orb sits on a soft dark edge, so it keeps its outline on a white page")
check(order.lastIndex(of: "orb-shade")! < order.firstIndex(of: "orb-corona")! && order.lastIndex(of: "wave-shade")! < order.firstIndex(of: "wave-halo")!,
      "the dark edges sit under the glow")
view.mode = .listening
view.advance(by: 1, level: 0.9)
for _ in 0..<60 { view.advance(by: 1.0 / 60.0, level: 0.9) }
let loudRadii = dotRadii()
check(zip(restRadii, loudRadii).allSatisfy { $1 >= $0 && $1 >= active.dotRadius },
      "the dots never shrink while talking (rest \(restRadii), loud \(loudRadii))")
check(loudRadii.allSatisfy { $0 <= active.dotRadius * 1.15 }, "the orbs pulse gently, not balloon (\(loudRadii))")
check(zip(restGlow, coronaOpacity()).allSatisfy { $1 > $0 + 0.3 }, "a loud voice brightens every corona (\(restGlow) to \(coronaOpacity()))")
let strokes = named("wave").compactMap { $0 as? CAShapeLayer }
check(strokes.count == 2 && strokes.map(\.lineWidth).max() == active.lineWidth,
      "the talking wave draws at the active line width")
let glowing = view.layer!.sublayers!.compactMap { $0 as? CAShapeLayer }
check(glowing.allSatisfy { $0.lineCap == .round }, "the wave lines have round caps")
check(named("wave-halo").allSatisfy { ($0 as! CAShapeLayer).lineWidth > active.lineWidth * 2 && $0.opacity > 0.9 },
      "each line carries a soft energy halo")
check(named("wave-core").allSatisfy { ($0 as! CAShapeLayer).lineWidth < active.lineWidth / 2 },
      "each line has a thin hot filament inside")
check(named("wave-halo").count == 2 && named("wave-core").count == 2, "both lines glow")

let indicator = FloatingIndicator()
let surface = indicator.qaBuildSurface()
func pillSize() -> (Int, Int) { (indicator.qaState["width"] as? Int ?? 0, indicator.qaState["height"] as? Int ?? 0) }
check(pillSize() == (40, 14), "the pill rests at 40x14 (got \(pillSize()))")
func glass() -> CGRect? { indicator.qaGlassFrame }
check(glass().map { $0.size == rest.size } == true, "glass sits behind the resting pill")
let glassView = surface.subviews.first { $0 is PillGlassView }!
/// How much of the page shows sharp through the glass: the faded material and
/// the tint each hide their share.
func pageShowing(_ glass: PillGlassView.Glass) -> CGFloat { (1 - glass.frost) * (1 - glass.tint.alphaComponent) }
func frost(_ glass: PillGlassView.Glass) -> Bool { abs(glassView.alphaValue - glass.frost) < 0.001 }
check(frost(PillGlassView.clear) && pageShowing(PillGlassView.clear) >= 0.55,
      "what is behind the resting pill shows through it (\(pageShowing(PillGlassView.clear)))")
check(PillGlassView.clear.frost >= 0.15, "the clear glass keeps a hint of frost")
/// The capsule's skin and the amber watcher ring are the only layers that could outline the pill.
func outlines() -> [CALayer] {
    func all(_ layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(all) }
    return all(surface.layer!).filter { layer in
        var parent: CALayer? = layer
        while let current = parent {
            if current.isHidden || current.opacity == 0 { return false }
            parent = current.superlayer
        }
        return layer.borderWidth > 0
    }
}
check(outlines().isEmpty, "the resting pill has no outline")
indicator.setWatcherActive(true)
check(outlines().count == 1, "the watcher's amber ring is the only outline the pill can show")
indicator.setWatcherActive(false)
check(pageShowing(PillGlassView.dense) < 0.1, "a receipt's backing is dense enough to read its text")
indicator.setState(.recording)
indicator.qaAdvanceWave(seconds: 1, level: 0.5)
check(pillSize() == (60, 21), "dictating grows the pill to 60x21 (got \(pillSize()))")
check(glass().map { $0.size == active.size } == true, "the glass grows with the active pill (\(String(describing: glass())))")
check(frost(PillGlassView.clear), "the active pill is as clear as the resting one")
check(outlines().isEmpty, "the active pill has no outline")
indicator.setRecording(.voiceAndFrames(3))
check(pillSize() == (92, 21), "continuous capture widens the pill for its frame count (got \(pillSize()))")
check(glass().map { $0.width == 92 } == true, "the glass covers the frame count too")
check(frost(PillGlassView.dense), "the glass is denser while it carries the frame count")
check(outlines().isEmpty, "the pill with a frame count has no outline")
check(indicator.qaState["recording_badge"] as? String == "● 3", "the pill shows how many frames were recorded")
indicator.setRecording(.voiceAndFrames(4))
check(indicator.qaState["recording_badge"] as? String == "● 4", "the frame count updates live")
indicator.setRecording(.voiceAndFrames(120))
func textLayers(_ layer: CALayer) -> [CATextLayer] {
    (layer as? CATextLayer).map { [$0] } ?? (layer.sublayers ?? []).flatMap(textLayers)
}
let badge = textLayers(surface.layer!).first { $0.string as? String == "● 120" }!
let badgeText = ("● 120" as NSString).size(withAttributes: [.font: badge.font as! NSFont])
let lastDot = WaveDotsModel.dotCenters(in: CGRect(origin: .zero, size: active.size), spacing: active.spacing)[2].x
check(badgeText.width <= badge.frame.width && badge.frame.maxX - badgeText.width > lastDot + active.dotRadius * 1.1
          && badge.frame.minY >= 0 && badge.frame.maxY <= active.size.height,
      "a count of 120 frames fits the pill beside the dots (\(badgeText) in \(badge.frame))")
indicator.setRecording(.off)
check(frost(PillGlassView.clear), "the glass clears again when the frame count leaves")
indicator.setState(.idle)
indicator.qaAdvanceWave(seconds: 2, level: 0)
check(pillSize() == (40, 14), "the pill shrinks back to 40x14 at rest (got \(pillSize()))")
check(indicator.qaState["recording_badge"] as? String == "", "the frame badge leaves with the recording")
indicator.flashMessage("FLORA · working", seconds: 30)
RunLoop.current.run(until: Date().addingTimeInterval(0.4))
check(glass().map { $0.height == 26 } == true, "a flash receipt sits on the same glass (\(String(describing: glass())))")
check(frost(PillGlassView.dense), "a flash receipt gets the denser backing")
check(outlines().isEmpty, "a flash receipt has no outline")
indicator.setAgentActivity(.thinking)
indicator.collapseNow()
check(pillSize().0 >= 60 && pillSize().1 >= 21,
      "a flash folding into the active pill never clips it mid-collapse (got \(pillSize()))")
RunLoop.current.run(until: Date().addingTimeInterval(0.4))
indicator.qaAdvanceWave(seconds: 1, level: 0)
check(pillSize() == (60, 21), "the collapse settles on the active pill (got \(pillSize()))")
check(frost(PillGlassView.clear), "the glass is clear again once the flash folds back")
indicator.setAgentActivity(.idle)
indicator.qaAdvanceWave(seconds: 2, level: 0)
indicator.setAnnotating(true)
indicator.qaAdvanceWave(seconds: 1, level: 0)
check(pillSize() == (40, 14) && indicator.qaState["wave_mode"] as? String == "marking",
      "draw mode alone keeps the small still pill")

indicator.setAnnotating(false)
indicator.showGrown(FloatingIndicator.GrownSpec(title: "t", text: "a grown card"))
check(glass() == nil, "the grown card keeps its own solid surface, no glass")
indicator.flashMessage("FLORA · new reply", seconds: 30)
RunLoop.current.run(until: Date().addingTimeInterval(0.4))
check(glass().map { $0.height == 26 && $0.minX == 0 } == true,
      "a flash over an open card settles its glass on the flash capsule (\(String(describing: glass())))")
indicator.collapseNow()
RunLoop.current.run(until: Date().addingTimeInterval(0.4))
indicator.showGrown(FloatingIndicator.GrownSpec(title: "t", text: "a grown card"))
indicator.hideGrown()
RunLoop.current.run(until: Date().addingTimeInterval(0.4))
check(glass() == CGRect(origin: .zero, size: rest.size),
      "the glass settles on the resting pill after the card folds back (\(String(describing: glass())))")
indicator.showReader(ReaderState(reading: 1, title: "FLORA", paragraphs: [["One sentence."]], current: 0,
                                 playback: .speaking, speed: 1.1))
check(glass() == nil, "the reader keeps its own surface, no glass")
indicator.hideReader()
check(glass().map { $0.minX > 10 && (abs($0.width - rest.size.width) < 0.5 || abs($0.width - 84) < 0.5) } == true,
      "the glass reappears on the capsule at once, without sliding in (\(String(describing: glass())))")
RunLoop.current.run(until: Date().addingTimeInterval(0.4))
indicator.qaAdvanceWave(seconds: 2, level: 0)
check(glass() == CGRect(origin: .zero, size: rest.size),
      "after the reader the glass settles on the resting pill (\(String(describing: glass())))")
indicator.flashMessage("first receipt", seconds: 30)
indicator.flashMessage("a second, longer receipt replaces it", seconds: 30)
RunLoop.current.run(until: Date().addingTimeInterval(0.05))
indicator.collapseNow()
RunLoop.current.run(until: Date().addingTimeInterval(0.6))
indicator.qaAdvanceWave(seconds: 2, level: 0)
check(glass() == CGRect(origin: .zero, size: rest.size),
      "interrupted flashes still leave the glass on the resting pill (\(String(describing: glass())))")
check(glassView.hitTest(NSPoint(x: 10, y: 5)) == nil, "the glass never takes the pill's clicks")

// Focus: a click on the pill, a flash, a card or the reader must never take
// the keyboard from the app in front, or that app's typing and the ⌘V of a
// dictation paste land in Voice Flow. Only the card's reply composer may.
func takesKeyboard() -> Bool { indicator.qaState["takes_keyboard"] as? Bool ?? true }
check(indicator.qaState["key_only_if_needed"] as? Bool == true, "a click on the pill does not make it the key window")
check(!takesKeyboard(), "the resting pill never takes the keyboard")
indicator.setState(.recording)
check(!takesKeyboard(), "the dictating pill never takes the keyboard")
indicator.setState(.idle)
indicator.flashMessage("Could not paste", seconds: 30)
check(!takesKeyboard(), "a flash receipt never takes the keyboard")
indicator.collapseNow()
indicator.showGrown(FloatingIndicator.GrownSpec(title: "t", text: "a grown card"))
check(!takesKeyboard(), "a grown card never takes the keyboard")
indicator.qaTapType()
check(takesKeyboard(), "the reply composer may take the keyboard while it is open")
indicator.hideGrown()
check(!takesKeyboard(), "folding the card ends the composer's keyboard")
indicator.showReader(ReaderState(reading: 2, title: "FLORA", paragraphs: [["One sentence."]], current: 0,
                                 playback: .speaking, speed: 1.1))
check(!takesKeyboard(), "the reader never takes the keyboard, its buttons and text still take clicks")
indicator.hideReader()

if failures > 0 { print("\(failures) failure(s)"); exit(1) }
print("wave_dots: all checks passed")
