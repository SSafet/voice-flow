import Cocoa

// UI-independent helpers normally supplied by Core/UI.swift.
func vflog(_ message: String) { print(message) }
extension NSColor {
    convenience init(r: Int, g: Int, b: Int) {
        self.init(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255,
                  blue: CGFloat(b) / 255, alpha: 1)
    }
}
func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}
let crashWriter = CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--crash-writer"
let root = crashWriter ? URL(fileURLWithPath: CommandLine.arguments[2])
    : FileManager.default.temporaryDirectory.appendingPathComponent("annotation-tests-\(UUID())")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let store = AnnotationStore(url: root.appendingPathComponent("annotations.json"))
let app = NSApplication.shared
final class TestPanel: NSPanel { override var canBecomeKey: Bool { true } }
let window = TestPanel(contentRect: NSRect(x: -10000, y: -10000, width: 800, height: 600),
                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
let canvas = AnnotationCanvas(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
window.contentView = canvas
window.makeKeyAndOrderFront(nil)
expect(app.keyWindow === window, "test panel did not become key")
let editMenu = NSMenu(title: "Edit")
let menuUndo = editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
menuUndo.keyEquivalentModifierMask = [.command]
let menuRedo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
menuRedo.keyEquivalentModifierMask = [.command, .shift]
func menuKey(redo: Bool = false) {
    if redo {
        editMenu.update()
        expect(menuRedo.isEnabled, "native Redo menu was disabled")
        editMenu.performActionForItem(at: 1)
        return
    }
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                modifierFlags: redo ? [.command, .shift] : [.command],
                                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                characters: "z", charactersIgnoringModifiers: "z",
                                isARepeat: false, keyCode: 6)!
    expect(editMenu.performKeyEquivalent(with: event), "menu shortcut was not handled (redo=\(redo))")
}
canvas.isEditing = true
canvas.onContentChanged = { try! store.save(canvas.recoverableItems) }
func mouse(_ type: NSEvent.EventType, _ x: CGFloat = 100, _ y: CGFloat = 200) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                       timestamp: 0, windowNumber: window.windowNumber, context: nil,
                       eventNumber: 1, clickCount: 1, pressure: 1)!
}
func startText(_ text: String) -> AnnotationTextEditor {
    canvas.tool = .text
    canvas.mouseDown(with: mouse(.leftMouseDown))
    let editor = canvas.subviews.compactMap { $0 as? AnnotationTextEditor }.first!
    editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    editor.breakUndoCoalescing()
    // Let AppKit close its event group naturally before invoking the menu.
    RunLoop.current.run(until: Date().addingTimeInterval(0.002))
    return editor
}
func savedText() throws -> String? {
    if case let .text(string, _, _, _, _, _)? = try store.load().last { return string }
    return nil
}

// A separate process dies with an open draft, without shutdown or a flush.
if crashWriter {
    canvas.tool = .pen
    canvas.mouseDown(with: mouse(.leftMouseDown))
    canvas.mouseDragged(with: mouse(.leftMouseDragged, 120, 220))
    canvas.mouseUp(with: mouse(.leftMouseUp, 150, 250))
    _ = startText("draft survived SIGKILL")
    kill(getpid(), SIGKILL)
    exit(2)
}

// Real NSTextView editing: drafts are already on disk before commit or shutdown.
autoreleasepool {
    let editor = startText("first line\nunfinished second line")
    expect(try! savedText() == editor.string, "uncommitted draft was not saved")
    expect(editor.undoManager !== window.undoManager, "text undo leaked into window manager")
    expect(editor.undoManager?.canUndo == true, "live editor lost native text Undo")
    menuKey()
    expect(editor.string.isEmpty, "native text Undo failed")
    expect(try! store.load().isEmpty, "text Undo failed to checkpoint the empty draft")
    menuKey(redo: true)
    expect(try! savedText() == editor.string, "text Redo did not checkpoint")
    canvas.fontSize = 32
    canvas.color = NSColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 0.9)
    let undo = editor.undoManager!
    editor.cancelOperation(nil) // Escape commits.
    expect(canvas.items.count == 1 && editor.superview == nil, "Escape did not commit/detach")
    expect(!undo.canUndo && !undo.canRedo, "detached editor left stale undo targets")
    expect(window.firstResponder === canvas, "focus stayed on detached editor")
}
menuKey()
expect(canvas.items.isEmpty && (try! store.load()).isEmpty, "mark Undo did not persist")
menuKey(redo: true)
expect(canvas.items.count == 1, "mark Redo failed")
if case let .text(text, origin, color, size, width, _) = try store.load()[0] {
    expect(text == "first line\nunfinished second line" && size == 32 && width == 440,
           "snapshot lost text/typography")
    expect(origin.x == 100 && abs(color.alphaComponent - 0.9) < 0.001, "snapshot lost geometry/color")
} else { fatalError("text changed kind") }

// Many editor lifetimes, undo/redo, and an independent neighboring editor.
let neighbor = NSTextView(frame: .zero)
window.contentView?.addSubview(neighbor)
neighbor.allowsUndo = true
neighbor.insertText("unrelated", replacementRange: NSRange(location: NSNotFound, length: 0))
neighbor.breakUndoCoalescing()
let neighboringUndo = neighbor.undoManager!
for _ in 0..<30 {
    autoreleasepool {
        let editor = startText("next note")
        let manager = editor.undoManager!
        canvas.commitPendingText()
        expect(!manager.canUndo, "stale Undo survived commit")
    }
    canvas.undo()
    canvas.redo(nil)
}
expect(neighboringUndo.canUndo, "annotation cleanup erased another editor's Undo")

// Clear discards an active draft; Done/commit cannot resurrect it later.
autoreleasepool {
    let editor = startText("must stay cleared")
    let undo = editor.undoManager!
    canvas.clear()
    canvas.commitPendingText()
    canvas.redo(nil)
    expect(!undo.canUndo && editor.superview == nil, "Clear retained the live editor")
    expect(canvas.items.isEmpty && (try! store.load()).isEmpty, "Clear resurrected data")
}

// Keyboard control: tools, colours, sizes, undo/redo/clear — never while typing.
func key(_ chars: String, keyCode: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                 windowNumber: window.windowNumber, context: nil, characters: chars,
                                 charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode)!
    canvas.keyDown(with: event)
}
func shiftMouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [.shift],
                       timestamp: 0, windowNumber: window.windowNumber, context: nil,
                       eventNumber: 1, clickCount: 1, pressure: 1)!
}
func drag(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
    canvas.mouseDown(with: mouse(.leftMouseDown, x1, y1))
    canvas.mouseDragged(with: mouse(.leftMouseDragged, (x1 + x2) / 2, (y1 + y2) / 2))
    canvas.mouseUp(with: mouse(.leftMouseUp, x2, y2))
}
canvas.clear()
canvas.tool = .pen; canvas.size = .medium; canvas.color = AnnotationColors[0]
var selectionChanges = 0
canvas.onSelectionChanged = { selectionChanges += 1 }
key("a"); expect(canvas.tool == .arrow, "A did not pick the arrow tool")
key("3"); expect(canvas.color == AnnotationColors[2], "3 did not pick the third colour")
key("9"); expect(canvas.color == AnnotationColors[2], "an unbound digit changed the colour")
key("]"); expect(canvas.size == .large, "] did not step the size up")
key("]"); expect(canvas.size == .large, "size stepped past large")
key("["); key("["); expect(canvas.size == .small, "[ did not step the size down")
expect(selectionChanges == 5, "toolbar sync fired \(selectionChanges) times, expected 5")
key("r")
canvas.mouseDown(with: mouse(.leftMouseDown, 100, 100))
canvas.mouseDragged(with: shiftMouse(.leftMouseDragged, 200, 150))
canvas.mouseUp(with: shiftMouse(.leftMouseUp, 200, 150))
if case let .shape(kind, from, to, _, width) = canvas.items[0] {
    let side = to.x - from.x  // the canvas is flipped: window y runs the other way
    expect(kind == .rect && from == canvas.convert(NSPoint(x: 100, y: 100), from: nil)
           && side == 100 && abs(to.y - from.y) == side,
           "shift did not constrain the rectangle to a square: \(from) → \(to)")
    expect(width == AnnotationSize.small.penWidth, "shape ignored the size dial")
} else { fatalError("rectangle changed kind") }
expect(try! store.load().count == 1, "completed shape was duplicated")
key("a")
canvas.mouseDown(with: mouse(.leftMouseDown, 0, 0))
canvas.mouseUp(with: mouse(.leftMouseUp, 1, 1))
expect(canvas.items.count == 1, "a click without a drag produced a shape")
key("h"); drag(50, 400, 250, 400)
if case let .highlight(_, _, width) = canvas.items[1] {
    expect(width == AnnotationSize.small.highlightWidth, "highlighter ignored the size dial")
} else { fatalError("highlight changed kind") }
key("n")
canvas.mouseDown(with: mouse(.leftMouseDown, 300, 300)); canvas.mouseUp(with: mouse(.leftMouseUp, 300, 300))
canvas.mouseDown(with: mouse(.leftMouseDown, 340, 300)); canvas.mouseUp(with: mouse(.leftMouseUp, 340, 300))
func numbers() -> [Int] {
    canvas.items.compactMap { if case let .number(value, _, _, _) = $0 { return value }; return nil }
}
expect(numbers() == [1, 2], "number stamps did not count up: \(numbers())")
canvas.undo()
canvas.mouseDown(with: mouse(.leftMouseDown, 380, 300)); canvas.mouseUp(with: mouse(.leftMouseUp, 380, 300))
expect(numbers() == [1, 2], "the counter did not follow undo: \(numbers())")
key("e")
let countBeforeErase = canvas.items.count
canvas.mouseDown(with: mouse(.leftMouseDown, 302, 298))
expect(canvas.items.count == countBeforeErase - 1 && numbers() == [2], "eraser did not remove only the mark under the click")
canvas.mouseDown(with: mouse(.leftMouseDown, 700, 550))
expect(canvas.items.count == countBeforeErase - 1, "eraser removed something on an empty click")
canvas.undo()
expect(numbers() == [1, 2], "undo did not put the erased mark back in order: \(numbers())")
canvas.mouseDown(with: mouse(.leftMouseDown, 150, 100))  // on the square's top edge
expect(canvas.items.count == countBeforeErase - 1, "eraser missed the rectangle edge")
canvas.undo()
let countBeforeClear = canvas.items.count
key("\u{8}", keyCode: 51, [.command])
expect(canvas.items.isEmpty, "⌘⌫ did not clear")
key("z", keyCode: 6, [.command])
expect(canvas.items.count == countBeforeClear, "⌘Z did not undo Clear")
key("z", keyCode: 6, [.command, .shift])
expect(canvas.items.isEmpty, "⇧⌘Z did not redo Clear")
key("z", keyCode: 6, [.command])
key("\u{8}", keyCode: 51)
expect(canvas.items.count == countBeforeClear - 1, "⌫ did not undo the last mark")
key("z", keyCode: 6, [.command, .shift])
expect(canvas.items.count == countBeforeClear, "⇧⌘Z did not redo after ⌫")
autoreleasepool {
    let editor = startText("typed")
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                 windowNumber: window.windowNumber, context: nil, characters: "p",
                                 charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35)!
    editor.keyDown(with: event)
    expect(canvas.tool == .text && editor.string == "typedp", "a tool key fired while typing a note")
    canvas.commitPendingText()
}
// The text box: opaque, outlined, draggable by its header, resizable by its
// corner, with A−/A+ and ⌘[ ⌘] stepping the shared size dial.
autoreleasepool {
    canvas.size = .medium
    let editor = startText("boxed note")
    let chrome = canvas.subviews.compactMap { $0 as? AnnotationTextChrome }.first!
    expect(!editor.drawsBackground, "text area is not see-through")
    let layout = editor.textLayout!
    expect(layout.style == .halo && layout.haloBlur >= 2 && layout.haloColor == NSColor.white,
           "typed text has no white halo")
    expect(canvas.subviews.firstIndex(of: chrome)! < canvas.subviews.firstIndex(of: editor)!,
           "chrome sits above the editor")
    func chromeMouse(_ type: NSEvent.EventType, _ chromePoint: NSPoint, dx: CGFloat = 0, dy: CGFloat = 0) -> NSEvent {
        var canvasPoint = chrome.convert(chromePoint, to: canvas)
        canvasPoint.x += dx; canvasPoint.y += dy
        let windowPoint = canvas.convert(canvasPoint, to: nil)
        return NSEvent.mouseEvent(with: type, location: windowPoint, modifierFlags: [], timestamp: 0,
                                  windowNumber: window.windowNumber, context: nil,
                                  eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    let originBefore = editor.frame.origin
    let header = NSPoint(x: 60, y: 10)
    chrome.mouseDown(with: chromeMouse(.leftMouseDown, header))
    chrome.mouseDragged(with: chromeMouse(.leftMouseDragged, header, dx: 40, dy: 30))
    chrome.mouseUp(with: chromeMouse(.leftMouseUp, header, dx: 40, dy: 30))
    expect(editor.frame.origin == CGPoint(x: originBefore.x + 40, y: originBefore.y + 30),
           "header drag did not move the box: \(editor.frame.origin) vs \(originBefore)")
    expect(chrome.frame == AnnotationTextChrome.frame(around: editor.frame), "chrome did not follow the editor")
    let widthBefore = editor.frame.width
    let corner = NSPoint(x: chrome.handleRect.midX, y: chrome.handleRect.midY)
    chrome.mouseDown(with: chromeMouse(.leftMouseDown, corner))
    chrome.mouseDragged(with: chromeMouse(.leftMouseDragged, corner, dx: -60, dy: 20))
    chrome.mouseUp(with: chromeMouse(.leftMouseUp, corner, dx: -60, dy: 20))
    expect(editor.frame.width == widthBefore - 60, "corner drag did not resize the box: \(editor.frame.width)")
    expect(editor.frame.height >= editor.minSize.height && editor.minSize.height > editor.font!.pointSize + 12,
           "corner drag did not make the box taller")
    let bigger = chrome.rect(for: .bigger)
    chrome.mouseDown(with: chromeMouse(.leftMouseDown, NSPoint(x: bigger.midX, y: bigger.midY)))
    expect(editor.font?.pointSize == 18 && canvas.size == .medium, "A+ did not step the text ladder: \(editor.font?.pointSize ?? 0)")
    expect(layout.haloBlur == AnnotationCanvas.haloBlur(forPointSize: 18), "halo did not follow the text size")
    let cmdBracket = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, characters: "[",
                                      charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33)!
    editor.keyDown(with: cmdBracket)
    expect(editor.font?.pointSize == 16 && editor.string == "boxed note", "⌘[ did not step the size down without typing")
    for _ in 0..<20 { editor.keyDown(with: cmdBracket) }
    expect(editor.font?.pointSize == 8, "text could not get down to 8 pt: \(editor.font?.pointSize ?? 0)")
    for _ in 0..<6 { chrome.mouseDown(with: chromeMouse(.leftMouseDown, NSPoint(x: bigger.midX, y: bigger.midY))) }
    expect(editor.font?.pointSize == 16, "ladder did not climb back to 16: \(editor.font?.pointSize ?? 0)")
    let movedOrigin = editor.frame.origin, movedWidth = editor.frame.width
    let done = chrome.rect(for: .done)
    chrome.mouseDown(with: chromeMouse(.leftMouseDown, NSPoint(x: done.midX, y: done.midY)))
    expect(editor.superview == nil && chrome.superview == nil, "✓ did not commit and remove the box")
    if case let .text(text, origin, _, pointSize, width, style) = canvas.items.last! {
        expect(text == "boxed note" && origin == movedOrigin && width == movedWidth && pointSize == 16 && style == .halo,
               "committed note lost the moved/resized geometry")
    } else { fatalError("boxed note changed kind") }
}
// Halo ↔ plate: ⌘B while typing, the Aa button in the header, B on the canvas;
// the choice is sticky, persists per note, and old files read as halo.
autoreleasepool {
    canvas.size = .medium
    let editor = startText("plated note")
    let chrome = canvas.subviews.compactMap { $0 as? AnnotationTextChrome }.first!
    let cmdB = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                                windowNumber: window.windowNumber, context: nil, characters: "b",
                                charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11)!
    editor.keyDown(with: cmdB)
    expect(editor.textLayout?.style == .plate && chrome.textStyle == .plate && editor.string == "plated note",
           "⌘B did not switch the open note to a plate")
    expect(editor.textContainerInset.width >= 3 && editor.textContainerInset.height >= 2,
           "plate left no padding around the text: \(editor.textContainerInset)")
    // The plate really paints under the text in the live editor.
    let editorRep = editor.bitmapImageRepForCachingDisplay(in: editor.bounds)!
    editor.cacheDisplay(in: editor.bounds, to: editorRep)
    let corner = editorRep.colorAt(x: 2, y: Int(editorRep.pixelsHigh / 2))!.usingColorSpace(.sRGB)!
    expect(corner.alphaComponent > 0.5 && corner.redComponent < 0.3, "no dark plate under the typed text: \(corner)")
    let plateButton = chrome.rect(for: .plate)
    let click = NSEvent.mouseEvent(with: .leftMouseDown, location: canvas.convert(chrome.convert(
        NSPoint(x: plateButton.midX, y: plateButton.midY), to: canvas), to: nil), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    chrome.mouseDown(with: click)
    expect(editor.textLayout?.style == .halo, "Aa button did not switch back to the halo")
    chrome.mouseDown(with: click)
    expect(editor.textLayout?.style == .plate, "Aa button did not switch to the plate again")
    let origin = editor.frame.origin
    canvas.commitPendingText()
    if case let .text(_, _, _, _, _, style) = canvas.items.last! {
        expect(style == .plate, "committed note lost its plate")
    } else { fatalError("plated note changed kind") }
    if case let .text(_, _, _, _, _, style)? = try! store.load().last {
        expect(style == .plate, "plate did not round-trip through the store")
    } else { fatalError("stored plated note changed kind") }
    // The committed note paints its plate at the same place the editor did.
    let canvasRep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds)!
    canvas.cacheDisplay(in: canvas.bounds, to: canvasRep)
    let scale = CGFloat(canvasRep.pixelsWide) / canvas.bounds.width  // retina-backed offscreen bitmap
    let committed = canvasRep.colorAt(x: Int((origin.x + 2) * scale), y: Int((origin.y + 8) * scale))!.usingColorSpace(.sRGB)!
    expect(committed.alphaComponent > 0.5 && committed.redComponent < 0.3,
           "committed note has no plate where the editor had one: \(committed)")
    expect(canvas.textStyle == .plate, "text style is not sticky")
    canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil, characters: "b",
                                          charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11)!)
    expect(canvas.textStyle == .halo && canvas.tool == .text, "B on the canvas did not toggle the style")
    // A snapshot written before the style existed decodes as halo.
    let legacyStore = AnnotationStore(url: root.appendingPathComponent("legacy.json"))
    try! Data("""
    {"version":2,"items":[{"text":{"_0":"old note","_1":[10,20],"_2":{"red":1,"green":0,"blue":0,"alpha":1},"_3":16,"_4":300}}]}
    """.utf8).write(to: legacyStore.url)
    if case let .text(text, _, _, _, _, style)? = try! legacyStore.load().first {
        expect(text == "old note" && style == .halo, "legacy note did not decode as halo")
    } else { fatalError("legacy note did not load") }
}
let roundTrip = try store.load()
expect(roundTrip.count == canvas.items.count, "new mark kinds did not round-trip: \(roundTrip.count)")
canvas.clear()
canvas.onSelectionChanged = nil
canvas.tool = .pen; canvas.size = .medium

canvas.tool = .pen
var saves = 0
let saveCanvas = canvas.onContentChanged
canvas.onContentChanged = { saves += 1; saveCanvas?() }
canvas.mouseDown(with: mouse(.leftMouseDown))
canvas.mouseDragged(with: mouse(.leftMouseDragged, 120, 220))
expect(saves == 0, "drawing must not write to disk on every mouse move")
canvas.mouseUp(with: mouse(.leftMouseUp, 150, 250))
expect(try! store.load().count == 1, "completed stroke was duplicated")
if case let .stroke(points, _, _) = try store.load()[0] {
    expect(points.count == 3, "stroke geometry did not round-trip")
} else { fatalError("stroke changed kind") }

// Simulate abrupt process loss: a fresh store reads the draft without a flush.
autoreleasepool { _ = startText("recover after crash") }
let freshStore = AnnotationStore(url: store.url)
expect(try! freshStore.load().count == 2, "restart lost stroke or uncommitted draft")
let restored = AnnotationOverlay(store: freshStore)
expect(restored.hasContent && !restored.isEditing, "launch did not restore click-through marks")
restored.clear()
expect(try! freshStore.load().isEmpty, "restored Clear did not save")
try Data("corrupt".utf8).write(to: store.url)
let corrupt = AnnotationOverlay(store: freshStore)
expect(!corrupt.hasContent, "corrupt snapshot fabricated marks")
expect(try! FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.contains("unreadable-") },
       "unreadable snapshot was not preserved")
let killedRoot = root.appendingPathComponent("killed-process")
let writer = Process()
writer.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
writer.arguments = ["--crash-writer", killedRoot.path]
try writer.run()
writer.waitUntilExit()
expect(writer.terminationReason == .uncaughtSignal && writer.terminationStatus == SIGKILL,
       "crash recovery probe did not exit abruptly")
let recovered = try AnnotationStore(url: killedRoot.appendingPathComponent("annotations.json")).load()
expect(recovered.count == 2, "hard-killed process lost drawings or draft")
if case let .text(text, _, _, _, _, _) = recovered[1] {
    expect(text == "draft survived SIGKILL", "hard-killed process lost draft text")
} else { fatalError("hard-killed draft changed kind") }
do {
    let dictating = AnnotationCanvas(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
    let host = NSPanel(contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 400),
                       styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    host.contentView = dictating
    host.orderFrontRegardless()
    dictating.isEditing = true
    dictating.tool = .rect
    dictating.color = .red
    func drag(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ flags: NSEvent.ModifierFlags) {
        host.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: flags,
                                          timestamp: 0, windowNumber: host.windowNumber, context: nil,
                                          eventNumber: 1, clickCount: 1, pressure: 1)!)
    }
    func box(_ flags: NSEvent.ModifierFlags) -> (from: CGPoint, to: CGPoint)? {
        drag(.leftMouseDown, 50, 350, flags)
        drag(.leftMouseDragged, 250, 300, flags)
        drag(.leftMouseUp, 250, 300, flags)
        guard case let .shape(_, from, to, _, _)? = dictating.items.last else { return nil }
        return (from, to)
    }
    expect(box([.control, .shift])?.to == CGPoint(x: 250, y: 100),
           "drawing with the dictation keys held must follow the pointer")
    expect(box([.shift])?.to == CGPoint(x: 250, y: 250), "Shift alone still makes a square")

    let marks = NSBitmapImageRep(cgImage: dictating.image(scale: 2)!)
    expect(marks.pixelsWide == 800 && marks.pixelsHigh == 800, "marks are drawn at the display's scale")
    expect(marks.colorAt(x: 300, y: 100)!.redComponent > 0.9, "a mark lands where it was drawn")
    expect(marks.colorAt(x: 300, y: 4)!.alphaComponent == 0, "the editing frame and cursor ring are left out")

    dictating.tool = .pen
    drag(.leftMouseDown, 50, 50, [.control, .shift])
    drag(.leftMouseDragged, 90, 90, [.control, .shift])
    dictating.completeMark()
    expect(dictating.items.count == 3, "a stroke still being drawn when the keys come up is in the picture")
    drag(.leftMouseUp, 90, 90, [])
    expect(dictating.items.count == 3, "that stroke is not added twice")
}
do {
    let store = AnnotationStore(url: root.appendingPathComponent("sent.json"))
    let lowest = DisplayTopology.displays.map(\.frame.height).min()!
    let mark = AnnotationItem.stroke(points: [CGPoint(x: 20, y: lowest / 2), CGPoint(x: 60, y: lowest / 2)],
                                     color: .red, width: 5)
    try store.save([mark])
    let overlay = AnnotationOverlay(store: store)
    let drawing = overlay.takeDrawing()
    expect(drawing != nil && !overlay.hasContent && (try! store.load()).isEmpty, "marks leave the screen with the dictation")
    expect(overlay.takeDrawing() == nil, "marks are sent once")
    overlay.putBack(drawing!)
    expect(overlay.hasContent && (try! store.load()).first?.anchor == mark.anchor,
           "marks come back in place when nothing was sent")
    overlay.clear()
}

print("annotation regression tests passed (including native menu routing and SIGKILL recovery)")
