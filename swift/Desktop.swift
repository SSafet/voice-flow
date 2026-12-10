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
        handOver(to: app)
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
        handOver(to: app)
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

extension Desktop {
    /// Activation is cooperative since macOS 14: an active Voice Flow yields
    /// to the app first, or the request may be ignored.
    fileprivate static func handOver(to app: NSRunningApplication) {
        if NSApp.isActive {
            NSApp.yieldActivation(to: app)
            if app.activate(from: .current, options: []) { return }
        }
        app.activate(options: [])
    }

    /// Activates Voice Flow for a window the person is about to type in, and
    /// returns the app to give focus back to when that window closes.
    static func takeFocus(returningTo earlier: pid_t?) -> pid_t? {
        let lease = FocusHandback.lease(keeping: earlier,
                                        front: frontmostApplication?.processIdentifier, ownPID: getpid())
        activateSelf()
        return lease
    }

    /// Gives activation back once Voice Flow no longer has a window in use
    /// (.agents/decisions/mac-frontend.md). It runs on a later turn, after
    /// AppKit has moved the key window and any clicked app has activated.
    static func returnFocus(to previous: pid_t?, after delay: TimeInterval = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let ownPID = getpid()
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            let inUse = NSApp.modalWindow != nil || NSApp.keyWindow?.isVisible == true
            guard let pid = FocusHandback.target(
                voiceFlowActive: NSApp.isActive, voiceFlowWindowInUse: inUse, previous: previous, ownPID: ownPID,
                isRunning: { NSRunningApplication(processIdentifier: $0)?.isTerminated == false },
                topmost: FocusHandback.topmostApp(in: windows as? [[String: Any]] ?? [], besides: ownPID)),
                  let app = NSRunningApplication(processIdentifier: pid) else { return }
            activate(app)
        }
    }
}

/// Voice Flow is a menu-bar accessory. It holds activation only while the
/// person works in one of its windows, and then the app that was in front
/// gets it back.
enum FocusHandback {
    /// The app to return to: the earlier one while Voice Flow already holds
    /// focus, otherwise the app in front now. Never Voice Flow itself.
    static func lease(keeping earlier: pid_t?, front: pid_t?, ownPID: pid_t) -> pid_t? {
        if let front, front != ownPID { return front }
        return earlier
    }

    /// The app that gets activation back, or nil when Voice Flow keeps it:
    /// it is not active, or one of its windows still has the keyboard
    /// (an open panel, the Permissions window, an alert). A previous app that
    /// quit falls back to the app whose window is on top.
    static func target(voiceFlowActive: Bool, voiceFlowWindowInUse: Bool, previous: pid_t?, ownPID: pid_t,
                       isRunning: (pid_t) -> Bool, topmost: pid_t?) -> pid_t? {
        guard voiceFlowActive, !voiceFlowWindowInUse else { return nil }
        if let previous, previous != ownPID, isRunning(previous) { return previous }
        return topmost == ownPID ? nil : topmost
    }

    /// The owner of the frontmost normal-level window that is not Voice
    /// Flow's, from a front-to-back `CGWindowListCopyWindowInfo` list.
    static func topmostApp(in windows: [[String: Any]], besides ownPID: pid_t) -> pid_t? {
        windows.first {
            $0[kCGWindowLayer as String] as? Int == 0 && $0[kCGWindowOwnerPID as String] as? pid_t != ownPID
        }?[kCGWindowOwnerPID as String] as? pid_t
    }
}
