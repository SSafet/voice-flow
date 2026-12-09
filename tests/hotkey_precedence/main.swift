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
dictateKeys.onArm = { log.append("arm") }
dictateKeys.onDisarm = { log.append("disarm") }
dictateKeys.onPress = { log.append("dictate") }
dictateKeys.onRelease = { log.append("release") }
dictateKeys.onCancel = { log.append("yield") }
snapKeys.onPress = { log.append("snap") }
drawKeys.onPress = { log.append("draw") }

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
private func sequence(_ steps: () -> Void) -> [String] { log = []; steps(); return log }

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
expect(sequence { pressDictate(); hold(0.7); tap(48); releaseDictate() } == ["arm", "dictate", "release"],
       "a stray key must not end a dictation that is under way")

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
