import Cocoa

enum Desktop {
#if VOICE_FLOW_QA
    static let idleBeforeFocus: TimeInterval = 600
    private static let environment = ProcessInfo.processInfo.environment
    static let pasteboard = NSPasteboard(name: NSPasteboard.Name(
        environment["VOICE_FLOW_QA_PASTEBOARD"] ?? "voice-flow-qa-\(getpid())"))

    static func eventDestination(_ requested: pid_t?, testWindow: String?) -> pid_t? {
        guard let requested, requested > 0 else { return nil }
        return requested == getpid() || String(requested) == testWindow ? requested : nil
    }

    static func allowsFocus(optedIn: String?, idleSeconds: TimeInterval) -> Bool {
        optedIn == "1" && idleSeconds >= idleBeforeFocus
    }

    private static var mayTakeFocus: Bool {
        let idle = [CGEventType.mouseMoved, .leftMouseDown, .rightMouseDown, .keyDown, .flagsChanged, .scrollWheel]
            .map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
        return allowsFocus(optedIn: environment["VOICE_FLOW_QA_FOCUS"], idleSeconds: idle)
    }

    static func post(_ event: CGEvent?, to pid: pid_t?) {
        guard let destination = eventDestination(pid, testWindow: environment["VOICE_FLOW_QA_PASTE_PID"]) else { return }
        event?.postToPid(destination)
    }

    static var frontmostApplication: NSRunningApplication? {
        environment["VOICE_FLOW_QA_PASTE_PID"].flatMap(pid_t.init).flatMap(NSRunningApplication.init(processIdentifier:))
            ?? NSWorkspace.shared.frontmostApplication
    }

    static func activate(_ app: NSRunningApplication) {
        guard mayTakeFocus, eventDestination(app.processIdentifier, testWindow: environment["VOICE_FLOW_QA_PASTE_PID"]) != nil
        else { return }
        app.activate(options: [])
    }

    static func activateSelf() {
        if mayTakeFocus { NSApp.activate(ignoringOtherApps: true) }
    }

    static func focus(_ window: NSWindow?) {
        if mayTakeFocus { window?.makeKeyAndOrderFront(nil) }
    }

    static func sound(_ name: String) -> NSSound? { nil }
    static func beep() {}
#else
    static let pasteboard = NSPasteboard.general
    static var frontmostApplication: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }

    static func post(_ event: CGEvent?, to pid: pid_t?) {
        event?.post(tap: .cghidEventTap)
    }

    static func activate(_ app: NSRunningApplication) {
        app.activate(options: [])
    }

    static func activateSelf() {
        NSApp.activate(ignoringOtherApps: true)
    }

    static func focus(_ window: NSWindow?) {
        window?.makeKeyAndOrderFront(nil)
    }

    static func sound(_ name: String) -> NSSound? { NSSound(named: name) }
    static func beep() { NSSound.beep() }
#endif
}
