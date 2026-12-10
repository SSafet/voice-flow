import Cocoa
import CoreGraphics

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

// Dictate = Left Shift while Control is required: effective Control+Shift.
let dictate = HotkeySpec(
    keyCode: 56, modifiers: [.maskControl], label: "⌃⇧")
let snap = HotkeySpec(
    keyCode: 18, modifiers: [.maskControl, .maskShift], label: "⌃⇧1")
let unrelated = HotkeySpec(
    keyCode: 18, modifiers: [.maskControl, .maskAlternate], label: "⌃⌥1")
let modifierDescendant = HotkeySpec(
    keyCode: 58, modifiers: [.maskControl, .maskShift], label: "⌃⇧⌥")
let duplicatePhysicalSide = HotkeySpec(
    keyCode: 60, modifiers: [.maskControl], label: "⌃⇧")

expect(HotkeyPrecedence.descendant(snap, supersedes: dictate),
       "Control+Shift+1 must supersede modifier-only Control+Shift")
expect(!HotkeyPrecedence.descendant(unrelated, supersedes: dictate),
       "a chord missing Shift must not supersede Control+Shift")
expect(HotkeyPrecedence.descendant(modifierDescendant, supersedes: dictate),
       "an additional modifier must be treated as a longer chord")
expect(!HotkeyPrecedence.descendant(duplicatePhysicalSide, supersedes: dictate),
       "an equivalent modifier-only binding is a conflict, not a descendant")
expect(!HotkeyPrecedence.descendant(dictate, supersedes: snap),
       "a regular-key binding cannot be a modifier-only ancestor")

private let controlShift: CGEventFlags = [.maskControl, .maskShift]
private let dictateKeys = HotkeyManager(spec: dictate)
private let snapKeys = HotkeyManager(spec: snap)
private let drawKeys = HotkeyManager(spec: HotkeySpec(keyCode: 50, modifiers: controlShift, label: "⌃⇧`"))
drawKeys.joinsHeldPrefix = true
private let inboxKeys = HotkeyManager(spec: dictate)
inboxKeys.allowsHandsFreeDoublePress = true
private var log: [String] = []
private var handsFree: [Bool] = []
inboxKeys.onHandsFree = { handsFree.append($0) }
dictateKeys.cancelsOnOtherKeys = true  // as App.setupHotkeys wires the Dictate keys
private var armedAt = Date()
private var otherKeyOutcome: String?
dictateKeys.onArm = { log.append("arm"); armedAt = Date() }
dictateKeys.onDisarm = { log.append("disarm") }
dictateKeys.onPress = { log.append("dictate") }
dictateKeys.onRelease = { log.append("release") }
dictateKeys.onCancel = {
    log.append("yield")
    // What AppDelegate.yieldCaptureToLongerChord does with the capture.
    otherKeyOutcome = "\(CaptureHoldPolicy.afterOtherKey(heldFor: Date().timeIntervalSince(armedAt)))"
}
snapKeys.onPress = { log.append("snap") }
drawKeys.onPress = {
    log.append("draw")
    // AppDelegate: while draw mode has the keyboard, keys are drawing tools.
    dictateKeys.cancelsOnOtherKeys = false
}

private func send(_ keyCode: CGKeyCode, _ flags: CGEventFlags, modifier: Bool = false, down: Bool = true) {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down)!
    if modifier { event.type = .flagsChanged }
    event.flags = flags
    [dictateKeys, snapKeys, drawKeys, inboxKeys, recordKeys].forEach { _ = $0.handleEvent(event) }
}
private func hold(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
private func pressDictate() { send(59, .maskControl, modifier: true); send(56, controlShift, modifier: true) }
private func releaseDictate() { send(56, .maskControl, modifier: true); send(59, [], modifier: true); hold(0.05) }
private func tap(_ keyCode: CGKeyCode) { send(keyCode, controlShift); send(keyCode, controlShift, down: false) }
private func sequence(_ steps: () -> Void) -> [String] {
    log = []
    otherKeyOutcome = nil
    dictateKeys.cancelsOnOtherKeys = true
    steps()
    return log
}

private let recordKeys = HotkeyManager(spec: HotkeySpec(keyCode: 19, modifiers: controlShift, label: "⌃⇧2"))
recordKeys.onPress = { log.append("record") }
expect(sequence { pressDictate(); hold(0.7); tap(50); hold(0.2); releaseDictate() }
        == ["arm", "dictate", "draw", "release"], "the draw keys join a dictation that is under way")
expect(sequence { pressDictate(); tap(50); hold(0.2); releaseDictate() } == ["arm", "disarm", "draw"],
       "the draw chord opens draw mode and never starts a dictation, however long it is held")
expect(sequence { pressDictate(); hold(0.2); tap(50); hold(0.6); releaseDictate() } == ["arm", "dictate", "yield", "draw"],
       "a draw chord whose Dictate keys landed a beat early discards that dictation instead of closing draw on release")
expect(sequence { pressDictate(); tap(50); releaseDictate(); hold(0.1); pressDictate(); hold(0.3); releaseDictate() }
        == ["arm", "disarm", "draw", "arm", "dictate", "release"], "Dictate pressed again inside draw mode records")
expect(sequence { pressDictate(); tap(50); releaseDictate(); hold(0.1); pressDictate(); tap(19); releaseDictate() }
        == ["arm", "disarm", "draw", "arm", "disarm", "record"], "voice and frames start from draw mode")
expect(sequence { pressDictate(); hold(0.2); tap(18); releaseDictate() }
        == ["arm", "dictate", "yield", "snap"], "another chord takes over from the dictation")
expect(sequence { pressDictate(); hold(0.02); releaseDictate() } == ["arm", "disarm"],
       "a quick tap must turn the microphone off again")
expect(sequence { pressDictate(); hold(0.02); dictateKeys.updateSpec(dictate); hold(0.3); releaseDictate() }.contains("disarm"),
       "changing the shortcut while it is held must turn the microphone off")

expect(sequence { pressDictate(); hold(0.2); tap(48); tap(48); releaseDictate() } == ["arm", "dictate", "yield"],
       "another app's shortcut on the same modifiers is not a dictation")
expect(sequence { pressDictate(); hold(0.7); tap(48); releaseDictate() } == ["arm", "dictate", "yield"]
        && otherKeyOutcome == "discard",
       "Control+Shift+Tab after 0.7 s is another app's shortcut, so the dictation is discarded")

// Chords that start with the Dictate keys, typed at a normal human pace.
private let controlShiftCommand: CGEventFlags = [.maskControl, .maskShift, .maskCommand]
private func addCommand() { send(55, controlShiftCommand, modifier: true) }
private func liftCommand() { send(55, controlShift, modifier: true) }
private func tapWithCommand(_ keyCode: CGKeyCode) {
    send(keyCode, controlShiftCommand); send(keyCode, controlShiftCommand, down: false)
}

let commandFour = sequence {
    pressDictate(); hold(1.0); addCommand(); hold(0.15); tapWithCommand(21); hold(0.1)
    liftCommand(); hold(0.5); releaseDictate()
}
print("control_shift_command_4_after_1s: \(commandFour) outcome=\(otherKeyOutcome ?? "none")")
expect(commandFour == ["arm", "dictate", "yield"] && otherKeyOutcome == "discard",
       "Control+Shift then Command+4 after 1.0 s is a screenshot shortcut: discard, and lifting Command does not dictate again")

let snapAfterPause = sequence { pressDictate(); hold(0.9); tap(18); hold(0.05); releaseDictate() }
print("control_shift_1_after_0_9s: \(snapAfterPause) outcome=\(otherKeyOutcome ?? "none")")
expect(snapAfterPause == ["arm", "dictate", "yield", "snap"] && otherKeyOutcome == "discard",
       "Control+Shift then 1 after 0.9 s takes a snapshot and discards the dictation")

let plainHold = sequence { pressDictate(); hold(3.0); releaseDictate() }
print("control_shift_held_3s: \(plainHold) outcome=\(otherKeyOutcome ?? "none")")
expect(plainHold == ["arm", "dictate", "release"] && otherKeyOutcome == nil
        && CaptureHoldPolicy.isDictation(heldFor: 3.0, pressedWithChord: false),
       "Control+Shift held alone for 3 s is a dictation")

let drawWhileTalking = sequence {
    pressDictate(); hold(1.0); tap(50); hold(0.1); tap(15); hold(0.2); releaseDictate()
}
print("control_shift_backtick_draw_while_dictating: \(drawWhileTalking) outcome=\(otherKeyOutcome ?? "none")")
expect(drawWhileTalking == ["arm", "dictate", "draw", "release"] && otherKeyOutcome == nil,
       "the draw keys join the dictation, and drawing-tool keys do not end it")

let talkThenShortcut = sequence { pressDictate(); hold(2.5); tap(48); hold(0.05); releaseDictate() }
print("control_shift_talk_2_5s_then_tab: \(talkThenShortcut) outcome=\(otherKeyOutcome ?? "none")")
expect(talkThenShortcut == ["arm", "dictate", "yield"] && otherKeyOutcome == "keepInInbox",
       "a shortcut after 2.5 s of talking keeps the words in the Inbox and never pastes them")

UserSettings.shared.doubleTapMs = 300
handsFree = []
hold(0.4)
pressDictate(); hold(0.5); releaseDictate()
pressDictate(); hold(0.1); releaseDictate()
hold(0.4)
pressDictate(); hold(0.1); releaseDictate()
pressDictate(); hold(0.5); releaseDictate()
expect(handsFree.isEmpty, "a dictation close to another press must not start hands-free recording")
hold(0.4)
pressDictate(); hold(0.05); releaseDictate()
pressDictate(); hold(0.05); releaseDictate()
expect(handsFree == [true], "two quick taps start hands-free recording")

print("hotkey precedence tests passed")
