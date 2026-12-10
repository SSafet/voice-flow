import Foundation

final class PendingInteraction {
    let sessionId: String?
    init(sessionId: String?) { self.sessionId = sessionId }
}

struct CaptureSummary {
    let id: String
}

struct DisplayContext {}
struct AnnotationDrawing {}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

let paste = PasteTarget(processIdentifier: 42, name: "Editor")
if case .paste(let target) = CaptureRouter.resolve(
    policy: .contextual, focus: .none, pasteTarget: paste, pendingInteraction: nil) {
    expect(target == paste, "context-free Dictate must retain its exact paste target")
} else {
    expect(false, "context-free Dictate must paste")
}

if case .assistant = CaptureRouter.resolve(
    policy: .contextual, focus: .assistant, pasteTarget: paste, pendingInteraction: nil) {
    // expected
} else {
    expect(false, "visible assistant must outrank the external paste target")
}

let matching = PendingInteraction(sessionId: "A")
if case .session(let id, let interaction) = CaptureRouter.resolve(
    policy: .contextual, focus: .session("A"), pasteTarget: paste,
    pendingInteraction: matching) {
    expect(id == "A", "session route must freeze the visible ID")
    expect(interaction === matching, "matching ask must be frozen with the session")
} else {
    expect(false, "visible session must resolve to an exact session route")
}

let other = PendingInteraction(sessionId: "B")
if case .session(let id, let interaction) = CaptureRouter.resolve(
    policy: .contextual, focus: .session("A"), pasteTarget: nil,
    pendingInteraction: other) {
    expect(id == "A" && interaction == nil, "background ask must not hijack visible session A")
} else {
    expect(false, "visible session A must remain selected")
}

if case .historyOnly = CaptureRouter.resolve(
    policy: .historyOnly, focus: .session("A"), pasteTarget: paste,
    pendingInteraction: matching) {
    // expected
} else {
    expect(false, "toggle Dictate must remain history-only in every visible context")
}

let r1 = UUID(), r2 = UUID()
var run1 = CaptureRun(id: r1, capability: .dictate, route: .historyOnly,
                      startedAt: Date(), snapshot: .notNeeded)
var run2 = CaptureRun(id: r2, capability: .snapshot, route: .paste(paste),
                      startedAt: Date(), snapshot: .pending)
run1.phase = .awaitingTranscription
run2.phase = .awaitingTranscription
let runs = [r1: run1, r2: run2]
expect(CaptureCorrelation.resolve(requestId: r2.uuidString, runs: runs) == r2,
       "explicit R2 result must resolve to R2 even when R1 stopped first")
expect(CaptureCorrelation.resolve(requestId: r1.uuidString, runs: runs) == r1,
       "explicit R1 result must resolve independently")
expect(CaptureCorrelation.resolve(requestId: nil, runs: runs) == nil,
       "ID-less result must never guess between two pending runs")
expect(CaptureCorrelation.resolve(requestId: nil, runs: [r1: run1]) == r1,
       "legacy ID-less result may resolve only when exactly one run is pending")

expect(!CaptureStopPolicy.permits(active: .continuous, requestedBy: .dictate),
       "Dictate release must not stop an active continuous capture")
expect(!CaptureStopPolicy.permits(active: .continuous, requestedBy: .snapshot),
       "Snapshot release must not stop an active continuous capture")
expect(CaptureStopPolicy.permits(active: .continuous, requestedBy: .continuous),
       "Continuous toggle must stop its own active capture")
expect(CaptureStopPolicy.permits(active: .continuous, requestedBy: nil),
       "explicit internal stop requests may stop the active capture")

expect(GrownConversationFocus.resolve(routesToAssistant: true, sessionId: nil) == .assistant,
       "a grown Assistant reply must keep contextual dictation in the Assistant conversation")
expect(GrownConversationFocus.resolve(routesToAssistant: false, sessionId: "session-1") == .session("session-1"),
       "a grown MCP push stack must keep its session route")
expect(GrownConversationFocus.resolve(routesToAssistant: false, sessionId: nil) == .none,
       "an unrelated grown notice must not become Assistant context")

expect(!CaptureHoldPolicy.isDictation(heldFor: 0.2, pressedWithChord: false), "a tap is not a dictation")
expect(CaptureHoldPolicy.isDictation(heldFor: 0.4, pressedWithChord: false), "one short word is a dictation")
expect(!CaptureHoldPolicy.isDictation(heldFor: 0.5, pressedWithChord: true), "opening draw mode is not a dictation")
expect(CaptureHoldPolicy.isDictation(heldFor: 5, pressedWithChord: true), "drawing during a dictation keeps it")
expect(CaptureHoldPolicy.afterOtherKey(heldFor: 1.0) == .discard,
       "a shortcut typed at a normal pace on the Dictate keys leaves no dictation")
expect(CaptureHoldPolicy.afterOtherKey(heldFor: 2.5) == .keepInInbox,
       "a shortcut after a real talk keeps the words in the Inbox")

func pasteRun(_ start: TimeInterval, _ phase: CaptureRunPhase) -> CaptureRun {
    var run = CaptureRun(id: UUID(), capability: .dictate, route: .paste(paste),
                         startedAt: Date(timeIntervalSince1970: start), snapshot: .notNeeded)
    run.phase = phase
    return run
}
let later = pasteRun(2, .ready)
for phase in [CaptureRunPhase.recording, .awaitingTranscription, .ready] {
    let earlier = pasteRun(1, phase)
    expect(CaptureDeliveryOrder.mustWait(later, runs: [earlier.id: earlier, later.id: later], drawing: false),
           "words must be pasted in the order they were spoken")
}
for phase in [CaptureRunPhase.delivering, .delivered, .failed] {
    let earlier = pasteRun(1, phase)
    expect(!CaptureDeliveryOrder.mustWait(later, runs: [earlier.id: earlier, later.id: later], drawing: false),
           "a finished or failed dictation must not hold back the next one")
}
expect(CaptureDeliveryOrder.mustWait(later, runs: [later.id: later], drawing: true),
       "a paste must wait while draw mode has the keyboard")
var marked = CaptureRun(id: UUID(), capability: .dictate, route: .paste(paste), startedAt: Date(), snapshot: .pending)
marked.transcript = "look here"
expect(!marked.isReadyToDeliver, "words wait for the marked-up screenshot")
marked.snapshot = .unavailable
expect(marked.isReadyToDeliver, "words are still delivered when the screenshot fails")

expect(RecordingStatus.of(capability: nil, frames: 9) == .off && RecordingStatus.off.badge == nil,
       "nothing recording shows no REC badge")
expect(RecordingStatus.of(capability: .dictate, frames: 9).badge == "REC · voice",
       "a dictation shows that the voice is recording")
expect(RecordingStatus.of(capability: .snapshot, frames: 0) == .voice, "Dictate + snapshot records the voice")
expect(RecordingStatus.of(capability: .continuous, frames: 1).badge == "REC · 1 frame",
       "continuous capture counts a single frame")
expect(RecordingStatus.of(capability: .continuous, frames: 12).badge == "REC · 12 frames",
       "continuous capture counts its frames")
expect(RecordingStatus.of(capability: .continuous, frames: 0).frames == 0 && RecordingStatus.voice.frames == nil,
       "only continuous capture carries a frame count")
print("capture routing tests passed")
