import Cocoa

/// Voice Flow's windows take the keyboard only where the person types: the
/// panel and draw mode. Marks left on screen never take it, and the panel
/// stays typable. The pill's own rule is in tests/wave_dots.
func runFocusTests() {
    let workspace = ChatPanel()
    let panel = workspace.qaContentView.window
    expect(panel?.canBecomeKey == true, "the panel opened on purpose still takes the keyboard for the composer")
    expect(workspace.returnsFocusTo == nil, "a panel that never took focus has no app to return to")
    workspace.hide()
    expect(workspace.returnsFocusTo == nil, "a hidden panel holds no focus")

    let marks = AnnotationPanel(contentRect: NSRect(x: -10_000, y: -10_000, width: 40, height: 40),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    marks.ignoresMouseEvents = true
    expect(!marks.canBecomeKey, "click-through marks never take the keyboard from the app in front")
    marks.ignoresMouseEvents = false
    expect(marks.canBecomeKey, "draw mode takes the keyboard for its tools")
    print("PASS: panel typable, focus released on hide, marks never key")
}
