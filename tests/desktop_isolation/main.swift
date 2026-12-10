import Cocoa

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

expect(Desktop.pasteboard.name != .general, "a test build must never hold the shared clipboard")
expect(Desktop.eventDestination(nil, testWindow: nil) == nil, "events without a target are dropped")
expect(Desktop.eventDestination(4242, testWindow: nil) == nil, "another app never receives keys")
expect(Desktop.eventDestination(4242, testWindow: "4243") == nil, "only the named test window receives keys")
expect(Desktop.eventDestination(0, testWindow: "0") == nil, "process 0 is never a target")
expect(Desktop.eventDestination(4242, testWindow: "4242") == 4242, "the test window receives keys")
expect(Desktop.eventDestination(getpid(), testWindow: nil) == getpid(), "a test build may send keys to itself")
expect(!Desktop.allowsFocus(optedIn: nil, idleSeconds: 9_999), "focus needs an explicit opt-in")
expect(!Desktop.allowsFocus(optedIn: "1", idleSeconds: 599), "focus is refused once the user is back")
expect(Desktop.allowsFocus(optedIn: "1", idleSeconds: 600), "focus is allowed on an idle Mac")
expect(Desktop.sound("Tink") == nil, "a test build plays no system sound")

// Voice Flow never stays frontmost: it gives activation back to the app that
// was in front when one of its windows took it.
let me: pid_t = 100, editor: pid_t = 200, browser: pid_t = 300
expect(FocusHandback.lease(keeping: nil, front: editor, ownPID: me) == editor,
       "opening the panel remembers the app in front")
expect(FocusHandback.lease(keeping: editor, front: me, ownPID: me) == editor,
       "reopening while Voice Flow is in front keeps the first app")
expect(FocusHandback.lease(keeping: editor, front: browser, ownPID: me) == browser,
       "an open from another app returns to that app")
expect(FocusHandback.lease(keeping: nil, front: me, ownPID: me) == nil, "Voice Flow never returns focus to itself")
func target(active: Bool = true, inUse: Bool = false, previous: pid_t? = editor,
            running: Bool = true, topmost: pid_t? = browser) -> pid_t? {
    FocusHandback.target(voiceFlowActive: active, voiceFlowWindowInUse: inUse, previous: previous, ownPID: me,
                         isRunning: { _ in running }, topmost: topmost)
}
expect(target() == editor, "a hidden panel gives activation back to the app that was in front")
expect(target(active: false) == nil, "a click that already activated another app is left alone")
expect(target(inUse: true) == nil, "Voice Flow keeps activation while one of its windows has the keyboard")
expect(target(running: false) == browser, "a quit app falls back to the app whose window is on top")
expect(target(previous: nil) == browser, "a hotkey flow with no recorded app returns to the top window's app")
expect(target(previous: nil, topmost: nil) == nil, "with no other app there is nothing to return to")
expect(target(previous: me, topmost: me) == nil, "Voice Flow is never its own return target")
func window(_ pid: pid_t, layer: Int) -> [String: Any] {
    [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer]
}
expect(FocusHandback.topmostApp(in: [window(7, layer: 25), window(me, layer: 0), window(editor, layer: 0)],
                                besides: me) == editor,
       "the top app is the first normal window that is not Voice Flow's")

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "swift")
let sources = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "Desktop.swift" }
expect(sources.count > 50, "the app sources must be readable")
let direct = ["NSPasteboard.general", ".post(tap:", ".tapPostEvent", "postToPid", "NSSound(", "NSSound.beep", "NSApp.activate",
              "app.activate(", "yieldActivation", "makeKeyAndOrderFront", "showWindow(", ".makeKey()",
              "CGWarpMouseCursorPosition", "AudioServicesPlay"]
for source in sources {
    let text = try String(contentsOf: source, encoding: .utf8)
    for call in direct {
        expect(!text.contains(call), "\(source.lastPathComponent) must reach the desktop through Desktop, not \(call)")
    }
    if text.contains("Desktop.takeFocus(") || text.contains("Desktop.activateSelf(") {
        expect(text.contains("Desktop.returnFocus("),
               "\(source.lastPathComponent) activates Voice Flow, so it must also give focus back")
    }
}

let players = try sources.filter {
    let text = try String(contentsOf: $0, encoding: .utf8)
    return ["AVAudioEngine()", "AVAudioPlayer(", "AVPlayer(", "AVSpeechSynthesizer("].contains(where: text.contains)
}
expect(players.map(\.lastPathComponent) == ["SpeechOutput.swift"],
       "only SpeechOutput, silent in a test build, may open the speakers")

print("desktop isolation tests passed")
