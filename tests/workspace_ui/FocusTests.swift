import Cocoa

/// Voice Flow's windows take the keyboard only where the person types: the
/// panel and draw mode. Marks left on screen never take it, and the panel
/// stays typable. The pill's own rule is in tests/wave_dots.
func runFocusTests() {
    let workspace = ChatPanel()
    let panel = workspace.qaContentView.window
    expect(panel?.canBecomeKey == true, "the panel opened on purpose still takes the keyboard for the composer")
    expect(workspace.returnsFocusTo == nil, "a panel that never took focus has no app to return to")
    workspace.hide(.close)
    expect(workspace.returnsFocusTo == nil, "a hidden panel holds no focus")

    let marks = AnnotationPanel(contentRect: NSRect(x: -10_000, y: -10_000, width: 40, height: 40),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    marks.ignoresMouseEvents = true
    expect(!marks.canBecomeKey, "click-through marks never take the keyboard from the app in front")
    marks.ignoresMouseEvents = false
    expect(marks.canBecomeKey, "draw mode takes the keyboard for its tools")
    runClickOutsideTests()
    print("PASS: panel typable, focus released on hide, marks never key")
}

/// The click-outside monitor also sees clicks on the panel's own controls.
/// Those keep the panel open; only a click beyond its frame closes it. The
/// panel sits far off every screen, so nothing shows on the desktop.
private func runClickOutsideTests() {
    let workspace = ChatPanel()
    let offscreen = NSRect(x: -40_000, y: -40_000, width: 2_000, height: 2_000)
    workspace.panelAnchorProvider = {
        PanelAnchor(frame: NSRect(origin: NSPoint(x: -39_000, y: -39_900), size: WaveDotsStyle.pillRest.size), visibleFrame: offscreen)
    }
    workspace.show(focusInput: false)
    expect(workspace.isVisible, "the panel opens for the click test")
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    func screenPoint(of label: String) -> NSPoint? {
        guard let button = descendants(workspace.qaContentView).compactMap({ $0 as? NSButton })
            .first(where: { $0.accessibilityLabel() == label && $0.window != nil }),
              let window = button.window else { return nil }
        let inWindow = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        return window.convertPoint(toScreen: inWindow)
    }
    for label in ["Settings", "Draw on the screen", "Read aloud", "Open FLORA", "Open Inbox"] {
        guard let point = screenPoint(of: label) else {
            expect(false, "the top bar shows \(label)")
            return
        }
        workspace.globalMouseDown(at: point)
        expect(workspace.isVisible, "a click on \(label) keeps the panel open")
        expect(workspace.route == .floraList, "a click seen by the monitor does not change the page")
    }
    guard let gear = screenPoint(of: "Settings") else { return }
    workspace.globalMouseDown(at: NSPoint(x: gear.x, y: gear.y + 200))
    expect(!workspace.isVisible, "a click above the panel closes it")
    workspace.globalMouseDown(at: gear)
    expect(!workspace.isVisible, "a hidden panel ignores later clicks")
}
