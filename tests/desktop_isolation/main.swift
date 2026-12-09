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

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "swift")
let sources = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "Desktop.swift" }
expect(sources.count > 50, "the app sources must be readable")
let direct = ["NSPasteboard.general", ".post(tap:", ".tapPostEvent", "postToPid", "NSSound(", "NSSound.beep", "NSApp.activate",
              "app.activate(", "makeKeyAndOrderFront", "showWindow(", ".makeKey()", "CGWarpMouseCursorPosition", "AudioServicesPlay"]
for source in sources {
    let text = try String(contentsOf: source, encoding: .utf8)
    for call in direct {
        expect(!text.contains(call), "\(source.lastPathComponent) must reach the desktop through Desktop, not \(call)")
    }
}

let players = try sources.filter {
    let text = try String(contentsOf: $0, encoding: .utf8)
    return ["AVAudioEngine()", "AVAudioPlayer(", "AVPlayer(", "AVSpeechSynthesizer("].contains(where: text.contains)
}
expect(players.map(\.lastPathComponent) == ["SpeechOutput.swift"],
       "only SpeechOutput, silent in a test build, may open the speakers")

print("desktop isolation tests passed")
