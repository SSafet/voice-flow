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

model.setMode(.thinking)
settle(&model, level: 1, seconds: 2)
check(abs(model.envelope - 0.42) < 0.01, "thinking ignores the mic and holds a steady drift")
let phaseBefore = model.phase
settle(&model, level: 0, seconds: 0.5)
check(model.phase != phaseBefore, "thinking keeps drifting")

model.setMode(.rest)
check(model.animates, "returning to rest eases the wave out instead of cutting it")
settle(&model, level: 1, seconds: 3)
check(model.envelope < 0.01, "the wave fades out at rest")
check(!model.animates, "the animation stops once the wave has faded")

model.setMode(.paused)
check(!model.animates, "paused reading holds still")

let bounds = CGRect(x: 0, y: 0, width: 52, height: 18)
let centers = WaveDotsModel.dotCenters(in: bounds, spacing: 11)
check(centers.map(\.x) == [15, 26, 37] && centers.allSatisfy { $0.y == 9 }, "three dots sit centred in the 52x18 pill")

var weaving = WaveDotsModel()
weaving.setMode(.speaking)
settle(&weaving, level: 0.8, seconds: 1)
let (a, b) = weaving.curves(in: bounds, spacing: 11, amplitude: 6, samples: 48)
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
    check(abs(pa[index].y - 9) < 0.001 && abs(pb[index].y - 9) < 0.001,
          "both lines pass through dot \(index / 24 + 1)")
}
let spread = zip(pa, pb).map { abs($0.y - $1.y) }.max() ?? 0
check(spread > 2, "the two lines weave apart between the dots")
check(pa.allSatisfy { abs($0.y - 9) <= 9 } && pb.allSatisfy { abs($0.y - 9) <= 9 }, "the wave stays inside the pill height")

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
check(pill(.idle, annotating: true) == .drawing, "annotate mode on its own shows the drawing wave")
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

if failures > 0 { print("\(failures) failure(s)"); exit(1) }
print("wave_dots: all checks passed")
