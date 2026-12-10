import Cocoa

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Annotation Overlay — the screen as a whiteboard
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Independent of agent sessions: the user can mark up the screen at any
//  time, take their time, and the marks simply stay on screen. Because
//  they're real windows, they are visible in every screenshot the agent
//  receives — no extra plumbing.
//
//  While annotate mode is on, the keyboard drives everything so the mouse can
//  stay on the thing being marked: P/H/L/A/R/C/N/T/E pick a tool, 1–6 a
//  colour, [ and ] the size, ⌘Z/⇧⌘Z undo/redo, ⌫ undoes the last mark, ⌘⌫
//  clears (undoable), Escape commits a note and leaves. Typing inside a text
//  note never reaches these bindings — the editor is first responder.

let AnnotationColors: [NSColor] = [
    NSColor(r: 255, g: 82, b: 82),    // red
    NSColor(r: 255, g: 194, b: 75),   // amber
    NSColor(r: 92, g: 214, b: 120),   // green
    NSColor(r: 86, g: 156, b: 255),   // blue
    NSColor(r: 232, g: 96, b: 220),   // magenta
    NSColor(r: 250, g: 250, b: 250),  // white
]
private let AnnotationColorNames = ["Red", "Amber", "Green", "Blue", "Magenta", "White"]

/// One size dial drives every tool, so S/M/L means the same thing whether the
/// user is drawing, highlighting, stamping numbers, or typing.
enum AnnotationSize: Int, Codable, CaseIterable {
    case small, medium, large

    var penWidth: CGFloat { [3, 5, 8][rawValue] }
    var highlightWidth: CGFloat { [14, 22, 32][rawValue] }
    var fontSize: CGFloat { [10, 16, 28][rawValue] }
    var badgeDiameter: CGFloat { [24, 30, 38][rawValue] }
    var label: String { ["S", "M", "L"][rawValue] }
    var name: String { ["Small", "Medium", "Large"][rawValue] }

    static func closest(fontSize: CGFloat) -> AnnotationSize {
        allCases.min(by: { abs($0.fontSize - fontSize) < abs($1.fontSize - fontSize) }) ?? .medium
    }
}

enum AnnotationShapeKind: String, Codable {
    case line, arrow, rect, ellipse
}

/// How a note reads on top of whatever is under it. A hard outline cannot
/// work below ~14 pt: any stroke wide enough to see fills the one-pixel gaps
/// between and inside the letters. So the default is a soft halo (a blurred
/// shadow in the contrast colour, the way subtitles and map labels do it),
/// and a dark plate behind the text is the switch for the busiest backgrounds.
enum AnnotationTextStyle: String, Codable, CaseIterable {
    case halo, plate

    var toggled: AnnotationTextStyle { self == .halo ? .plate : .halo }
    var name: String { self == .halo ? "Halo" : "Plate" }
}

enum AnnotationItem {
    case stroke(points: [CGPoint], color: NSColor, width: CGFloat)
    case highlight(points: [CGPoint], color: NSColor, width: CGFloat)
    case shape(kind: AnnotationShapeKind, from: CGPoint, to: CGPoint, color: NSColor, width: CGFloat)
    case number(value: Int, center: CGPoint, color: NSColor, diameter: CGFloat)
    case text(string: String, origin: CGPoint, color: NSColor, fontSize: CGFloat, width: CGFloat,
              style: AnnotationTextStyle)

    var anchor: CGPoint {
        switch self {
        case let .stroke(points, _, _), let .highlight(points, _, _): return points.last ?? .zero
        case let .shape(_, from, to, _, _): return CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
        case let .number(_, center, _, _): return center
        case let .text(_, origin, _, _, _, _): return origin
        }
    }

    func moved(by offset: CGPoint) -> AnnotationItem {
        func move(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + offset.x, y: point.y + offset.y) }
        switch self {
        case let .stroke(points, color, width):
            return .stroke(points: points.map(move), color: color, width: width)
        case let .highlight(points, color, width):
            return .highlight(points: points.map(move), color: color, width: width)
        case let .shape(kind, from, to, color, width):
            return .shape(kind: kind, from: move(from), to: move(to), color: color, width: width)
        case let .number(value, center, color, diameter):
            return .number(value: value, center: move(center), color: color, diameter: diameter)
        case let .text(string, origin, color, fontSize, width, style):
            return .text(string: string, origin: move(origin), color: color, fontSize: fontSize,
                         width: width, style: style)
        }
    }
}

/// Plain, versioned data: never archive AppKit views or their undo targets.
struct AnnotationSnapshot: Codable {
    static let currentVersion = 2

    struct Color: Codable {
        let red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat
        init(_ color: NSColor) {
            let rgb = color.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            red = rgb.redComponent; green = rgb.greenComponent
            blue = rgb.blueComponent; alpha = rgb.alphaComponent
        }
        var value: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
    }
    enum Item: Codable {
        case stroke([CGPoint], Color, CGFloat)
        case highlight([CGPoint], Color, CGFloat)
        case shape(AnnotationShapeKind, CGPoint, CGPoint, Color, CGFloat)
        case number(Int, CGPoint, Color, CGFloat)
        case text(String, CGPoint, Color, CGFloat, CGFloat, AnnotationTextStyle?)
        init(_ item: AnnotationItem) {
            switch item {
            case let .stroke(points, color, width): self = .stroke(points, Color(color), width)
            case let .highlight(points, color, width): self = .highlight(points, Color(color), width)
            case let .shape(kind, from, to, color, width): self = .shape(kind, from, to, Color(color), width)
            case let .number(value, center, color, diameter): self = .number(value, center, Color(color), diameter)
            case let .text(text, origin, color, size, width, style):
                self = .text(text, origin, Color(color), size, width, style)
            }
        }
        var value: AnnotationItem {
            switch self {
            case let .stroke(points, color, width): return .stroke(points: points, color: color.value, width: width)
            case let .highlight(points, color, width): return .highlight(points: points, color: color.value, width: width)
            case let .shape(kind, from, to, color, width):
                return .shape(kind: kind, from: from, to: to, color: color.value, width: width)
            case let .number(value, center, color, diameter):
                return .number(value: value, center: center, color: color.value, diameter: diameter)
            case let .text(text, origin, color, size, width, style):
                return .text(string: text, origin: origin, color: color.value, fontSize: size, width: width,
                             style: style ?? .halo)
            }
        }
    }
    var version = AnnotationSnapshot.currentVersion
    let items: [Item]
}

final class AnnotationStore {
    let url: URL
    init(url: URL = VoiceFlowPaths.shared.file("annotations.json")) { self.url = url }

    func load() throws -> [AnnotationItem] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let snapshot = try JSONDecoder().decode(AnnotationSnapshot.self, from: Data(contentsOf: url))
        guard snapshot.version == AnnotationSnapshot.currentVersion else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return snapshot.items.map(\.value)
    }

    func save(_ items: [AnnotationItem]) throws {
        let data = try JSONEncoder().encode(AnnotationSnapshot(items: items.map(AnnotationSnapshot.Item.init)))
        try data.write(to: url, options: .atomic)
    }
}

struct AnnotationDrawing {
    let display: DisplayContext
    let marks: CGImage
    fileprivate let items: [AnnotationItem]
}

final class AnnotationOverlay {
    var onEditingChanged: ((Bool) -> Void)?
    var onSaveError: (() -> Void)?
    var onRecordToggle: (() -> Void)?
    var recordShortcutLabel = "" { didSet { toolbar?.recordShortcutLabel = recordShortcutLabel } }
    private var recording: (badge: String?, stoppable: Bool) = (nil, true)

    private struct Surface {
        let display: DisplayContext
        let panel: AnnotationPanel
        let canvas: AnnotationCanvas
    }

    private(set) var isEditing = false
    private var surfaces: [Surface] = []
    private weak var lastUsedCanvas: AnnotationCanvas?
    private var toolbar: AnnotationToolbar?
    private let store: AnnotationStore
    private var reportedSaveFailure = false

    init(store: AnnotationStore = AnnotationStore()) {
        self.store = store
        do {
            let restored = try store.load()
            if !restored.isEmpty {
                prepareSurfaces()
                for item in restored {
                    let home = surfaces.first { $0.canvas.bounds.contains(item.moved(by: offset(of: $0, by: -1)).anchor) }
                        ?? surfaces.first
                    if let home { home.canvas.items.append(item.moved(by: offset(of: home, by: -1))) }
                }
                showMarks()
                vflog("annotate: restored \(restored.count) marks")
            }
        } catch {
            // Preserve unreadable data before a later edit writes a new snapshot.
            let backup = store.url.appendingPathExtension("unreadable-\(UUID().uuidString)")
            do { try FileManager.default.copyItem(at: store.url, to: backup) }
            catch { vflog("annotate: could not preserve unreadable snapshot: \(error)") }
            vflog("annotate: could not restore snapshot: \(error)")
        }
    }

    private func offset(of surface: Surface, by sign: CGFloat) -> CGPoint {
        let desktop = DisplayTopology.virtualFrame(for: surfaces.map(\.display.frame))
        return CGPoint(x: sign * (surface.display.frame.minX - desktop.minX),
                       y: sign * (desktop.maxY - surface.display.frame.maxY))
    }

    private func save() {
        do {
            try store.save(surfaces.flatMap { surface in
                surface.canvas.recoverableItems.map { $0.moved(by: offset(of: surface, by: 1)) }
            })
            reportedSaveFailure = false
        } catch {
            if !reportedSaveFailure {
                vflog("annotate: autosave failed: \(error)")
                onSaveError?()
                reportedSaveFailure = true
            }
        }
    }

    var hasContent: Bool { surfaces.contains { !$0.canvas.items.isEmpty } }

    func toggleEditing() {
        if isEditing { endEditing() } else { beginEditing() }
    }

    func beginEditing() {
        guard !isEditing else { return }
        vflog("annotate: beginEditing")
        prepareSurfaces()
        isEditing = true
        for surface in surfaces {
            surface.panel.ignoresMouseEvents = false
            surface.canvas.isEditing = true
            surface.panel.orderFrontRegardless()
        }
        showToolbar()
        let pointed = DisplayTopology.underMouse?.id
        Desktop.focus((surfaces.first { $0.display.id == pointed } ?? surfaces.first)?.panel)
        onEditingChanged?(true)
    }

    func endEditing() {
        guard isEditing else { return }
        isEditing = false
        toolbar?.hide()
        for surface in surfaces {
            surface.canvas.completeMark()
            surface.canvas.isEditing = false
            surface.panel.ignoresMouseEvents = true
            surface.panel.orderOut(nil)
        }
        showMarks()
        onEditingChanged?(false)
    }

    private func showMarks() {
        for surface in surfaces {
            surface.canvas.needsDisplay = true
            if surface.canvas.items.isEmpty {
                surface.panel.orderOut(nil)
            } else {
                surface.panel.orderFrontRegardless()
            }
        }
    }

    var windowNumbers: Set<Int> {
        Set((surfaces.map(\.panel) + [toolbar?.panel].compactMap { $0 }).map(\.windowNumber))
    }

    var toolbarWindowNumbers: Set<Int> {
        Set([toolbar?.panel].compactMap { $0?.windowNumber })
    }

    func setRecording(badge: String?, stoppable: Bool) {
        recording = (badge, stoppable)
        toolbar?.setRecording(badge: badge, stoppable: stoppable)
    }

    func takeDrawing() -> AnnotationDrawing? {
        surfaces.forEach { $0.canvas.completeMark() }
        let drawn = surfaces.filter { !$0.canvas.items.isEmpty }
        guard let surface = drawn.first(where: { $0.canvas === lastUsedCanvas }) ?? drawn.first,
              let marks = surface.canvas.image(scale: surface.display.backingScaleFactor) else { return nil }
        let drawing = AnnotationDrawing(display: surface.display, marks: marks, items: surface.canvas.items)
        surface.canvas.replaceItems([])
        if !isEditing { showMarks() }
        return drawing
    }

    func putBack(_ drawing: AnnotationDrawing) {
        guard let surface = surfaces.first(where: { $0.display.id == drawing.display.id }) else { return }
        surface.canvas.replaceItems(drawing.items + surface.canvas.items)
        if !isEditing { showMarks() }
    }

    func clear() {
        surfaces.forEach { $0.canvas.clear() }
        if !isEditing { showMarks() }
    }

    private func prepareSurfaces() {
        let displays = DisplayTopology.displays
        guard displays != surfaces.map(\.display) else { return }
        let previous = surfaces
        surfaces = displays.map { display in
            let known = previous.first { $0.display.id == display.id }
            let panel = known?.panel ?? makePanel()
            let canvas = known?.canvas ?? makeCanvas()
            panel.contentView = canvas
            panel.setFrame(display.frame, display: false)
            panel.makeFirstResponder(canvas)
            return Surface(display: display, panel: panel, canvas: canvas)
        }
        previous.filter { old in !displays.contains { $0.id == old.display.id } }.forEach { $0.panel.close() }
    }

    private func makePanel() -> AnnotationPanel {
        let panel = AnnotationPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.onEscape = { [weak self] in self?.endEditing() }
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        return panel
    }

    private func makeCanvas() -> AnnotationCanvas {
        let canvas = AnnotationCanvas(frame: .zero)
        canvas.onRequestEndEditing = { [weak self] in self?.endEditing() }
        canvas.onContentChanged = { [weak self] in self?.save() }
        canvas.onSelectionChanged = { [weak self, weak canvas] in canvas.map { self?.shareSelection(of: $0) } }
        canvas.onMouseDown = { [weak self, weak canvas] in
            guard let self, let canvas else { return }
            self.lastUsedCanvas = canvas
            self.surfaces.forEach { if $0.canvas !== canvas { $0.canvas.commitPendingText() } }
        }
        return canvas
    }

#if VOICE_FLOW_QA
    func qaDrag(from start: NSPoint, to end: NSPoint, tool: AnnotationTool) {
        guard let surface = surfaces.first else { return }
        surface.canvas.tool = tool
        for (type, point) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [.control, .shift], timestamp: 0,
                               windowNumber: surface.panel.windowNumber, context: nil, eventNumber: 1,
                               clickCount: 1, pressure: 1).map(surface.panel.sendEvent)
        }
    }
#endif

    private func shareSelection(of source: AnnotationCanvas) {
        for canvas in surfaces.map(\.canvas) where canvas !== source {
            if canvas.tool != source.tool { canvas.tool = source.tool }
            if canvas.color != source.color { canvas.color = source.color }
            if canvas.size != source.size { canvas.size = source.size }
            if canvas.textStyle != source.textStyle { canvas.textStyle = source.textStyle }
        }
        toolbar?.sync(tool: source.tool, color: source.color, size: source.size)
    }

    private var activeCanvas: AnnotationCanvas? { lastUsedCanvas ?? surfaces.first?.canvas }

    private func showToolbar() {
        if toolbar == nil {
            toolbar = AnnotationToolbar()
            toolbar?.onToolChanged = { [weak self] tool in self?.activeCanvas?.tool = tool }
            toolbar?.onColorChanged = { [weak self] color in self?.activeCanvas?.color = color }
            toolbar?.onSizeChanged = { [weak self] size in self?.activeCanvas?.size = size }
            toolbar?.onUndo = { [weak self] in self?.activeCanvas?.undo() }
            toolbar?.onRedo = { [weak self] in self?.activeCanvas?.redo(nil) }
            toolbar?.onClear = { [weak self] in self?.clear() }
            toolbar?.onDone = { [weak self] in self?.endEditing() }
            toolbar?.onRecord = { [weak self] in self?.onRecordToggle?() }
            toolbar?.recordShortcutLabel = recordShortcutLabel
            toolbar?.setRecording(badge: recording.badge, stoppable: recording.stoppable)
        }
        toolbar?.show()
        activeCanvas.map(shareSelection)
    }
}

// A borderless panel that can take keyboard focus (for the text tool)
// without activating the app. Escape exits annotate mode no matter which
// view is first responder.
final class AnnotationPanel: NSPanel {
    var onEscape: (() -> Void)?
    /// Draw mode takes the keyboard for its tools. Marks left on screen are
    /// click-through and must never take it from the app in front.
    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}

// ── Canvas ──────────────────────────────────────────────

enum AnnotationTool: CaseIterable {
    case pen, highlighter, line, arrow, rect, ellipse, number, text, eraser

    var key: String {
        switch self {
        case .pen: return "p"
        case .highlighter: return "h"
        case .line: return "l"
        case .arrow: return "a"
        case .rect: return "r"
        case .ellipse: return "c"
        case .number: return "n"
        case .text: return "t"
        case .eraser: return "e"
        }
    }

    var name: String {
        switch self {
        case .pen: return "Draw"
        case .highlighter: return "Highlight"
        case .line: return "Line"
        case .arrow: return "Arrow"
        case .rect: return "Rectangle"
        case .ellipse: return "Circle"
        case .number: return "Number"
        case .text: return "Text"
        case .eraser: return "Eraser"
        }
    }

    var symbol: String {
        switch self {
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .number: return "1.circle"
        case .text: return "textformat"
        case .eraser: return "eraser"
        }
    }

    var shapeKind: AnnotationShapeKind? {
        switch self {
        case .line: return .line
        case .arrow: return .arrow
        case .rect: return .rect
        case .ellipse: return .ellipse
        default: return nil
        }
    }

    static func forKey(_ key: String) -> AnnotationTool? {
        allCases.first { $0.key == key }
    }
}

final class AnnotationCanvas: NSView, NSUserInterfaceValidations {
    var items: [AnnotationItem] = []
    var tool: AnnotationTool = .pen {
        didSet {
            guard tool != oldValue else { return }
            window?.invalidateCursorRects(for: self)
            onSelectionChanged?()
            invalidateCursorRing()
        }
    }
    var color: NSColor = AnnotationColors[0] {
        didSet {
            if let editor = textEditor { styleEditor(editor) }
            textChrome?.color = color
            onContentChanged?()
            onSelectionChanged?()
            invalidateCursorRing()
        }
    }
    var size: AnnotationSize = .medium {
        didSet {
            fontSize = size.fontSize
            if let editor = textEditor { styleEditor(editor) }
            onContentChanged?()
            onSelectionChanged?()
            invalidateCursorRing()
        }
    }
    /// Sticky like colour and size: the next note uses it, an open one restyles.
    var textStyle: AnnotationTextStyle = .halo {
        didSet {
            guard textStyle != oldValue else { return }
            if let editor = textEditor { styleEditor(editor) }
            textChrome?.textStyle = textStyle
            onContentChanged?()
            onSelectionChanged?()
        }
    }

    func toggleTextStyle() { textStyle = textStyle.toggled }
    /// Text size in points. The dial's S/M/L sets it; A−/A+ and ⌘[ / ⌘] walk
    /// a finer ladder so a note can be a caption or a headline.
    static let textSizeLadder: [CGFloat] = [8, 9, 10, 11, 12, 14, 16, 18, 20, 24, 28, 32, 40, 48]
    var fontSize: CGFloat = AnnotationSize.medium.fontSize {
        didSet {
            guard fontSize != oldValue else { return }
            if let editor = textEditor { styleEditor(editor) }
            onContentChanged?()
            invalidateCursorRing()
        }
    }

    func stepTextSize(_ delta: Int) {
        let ladder = Self.textSizeLadder
        let current = ladder.enumerated().min(by: { abs($0.element - fontSize) < abs($1.element - fontSize) })?.offset ?? 0
        let next = max(0, min(ladder.count - 1, current + delta))
        fontSize = ladder[next]
    }
    var isEditing = false {
        didSet {
            window?.invalidateCursorRects(for: self)
            if !isEditing { cursorPoint = nil }
            needsDisplay = true
        }
    }
    var onRequestEndEditing: (() -> Void)?
    var onMouseDown: (() -> Void)?
    var onContentChanged: (() -> Void)?
    /// Tool, colour, or size changed (from a key or programmatically).
    var onSelectionChanged: (() -> Void)?

    private enum Edit {
        case add(AnnotationItem)
        case remove(AnnotationItem, Int)
        case clear([AnnotationItem])
    }

    private var activeStroke: [CGPoint] = []
    private var activeShape: (from: CGPoint, to: CGPoint)?
    private var textEditor: AnnotationTextEditor?
    private var textEditorOrigin: CGPoint = .zero
    private var textChrome: AnnotationTextChrome?
    private var editorFrameObserver: NSObjectProtocol?
    private var undoStack: [Edit] = []
    private var redoStack: [Edit] = []
    private var cursorPoint: CGPoint?
    private var trackingArea: NSTrackingArea?

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var recoverableItems: [AnnotationItem] {
        var result = items
        if let editor = textEditor, !editor.string.isEmpty {
            result.append(.text(string: editor.string, origin: textEditorOrigin,
                                color: editor.textColor ?? color,
                                fontSize: editor.font?.pointSize ?? fontSize,
                                width: editor.frame.width,
                                style: editor.textLayout?.style ?? textStyle))
        }
        return result
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    // Receive the first click even when the overlay isn't the key window —
    // without this, the first stroke is silently swallowed.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        guard isEditing else { return }
        addCursorRect(bounds, cursor: tool == .text ? .iBeam : .crosshair)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    // ── Keys ────────────────────────────────────────────

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {  // Escape ends annotate mode
            onRequestEndEditing?()
            return
        }
        guard isEditing else { super.keyDown(with: event); return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command)
        let shift = flags.contains(.shift)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if event.keyCode == 51 {  // Backspace
            if command { clear() } else { undo() }
            return
        }
        if command {
            if chars == "z" { if shift { redo(nil) } else { undo() } }
            return  // other ⌘ combos belong to the menu bar, never to a tool
        }
        if let tool = AnnotationTool.forKey(chars) {
            self.tool = tool
            return
        }
        if let index = Int(chars), (1...AnnotationColors.count).contains(index) {
            color = AnnotationColors[index - 1]
            return
        }
        switch chars {
        case "[": stepSize(-1)
        case "]": stepSize(1)
        case "b": toggleTextStyle()
        default: break  // swallow silently: a drawing surface has no beep to give
        }
    }

    private func stepSize(_ delta: Int) {
        let next = size.rawValue + delta
        guard let stepped = AnnotationSize(rawValue: next) else { return }
        size = stepped
    }

    // ── Mouse ───────────────────────────────────────────

    override func mouseMoved(with event: NSEvent) {
        guard isEditing else { return }
        moveCursor(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        moveCursor(to: nil)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEditing else { return }
        onMouseDown?()
        commitPendingText()
        let point = convert(event.locationInWindow, from: nil)
        switch tool {
        case .pen, .highlighter:
            activeStroke = [point]
        case .line, .arrow, .rect, .ellipse:
            activeShape = (point, point)
        case .number:
            let value = (items.compactMap { item -> Int? in
                if case let .number(value, _, _, _) = item { return value }
                return nil
            }.max() ?? 0) + 1
            append(.number(value: value, center: point, color: color, diameter: size.badgeDiameter))
        case .text:
            beginTextEntry(at: point)
        case .eraser:
            erase(at: point)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEditing else { return }
        let point = convert(event.locationInWindow, from: nil)
        moveCursor(to: point)
        if let shape = activeShape {
            let constrained = Self.constrains(event)
            activeShape = (shape.from, constrained ? Self.constrain(from: shape.from, to: point, kind: tool.shapeKind) : point)
            needsDisplay = true
            return
        }
        guard !activeStroke.isEmpty else { return }
        activeStroke.append(point)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isEditing else { return }
        let point = convert(event.locationInWindow, from: nil)
        if let shape = activeShape {
            let end = Self.constrains(event)
                ? Self.constrain(from: shape.from, to: point, kind: tool.shapeKind) : point
            activeShape = nil
            if hypot(end.x - shape.from.x, end.y - shape.from.y) >= 3, let item = makeShapeItem(from: shape.from, to: end) {
                append(item)
            } else {
                needsDisplay = true
            }
            return
        }
        guard !activeStroke.isEmpty else { return }
        append(makeFreehandItem(activeStroke + [point]))
        activeStroke = []
    }

    private static func constrains(_ event: NSEvent) -> Bool {
        event.modifierFlags.contains(.shift) && !event.modifierFlags.contains(.control)
    }

    private func makeFreehandItem(_ points: [CGPoint]) -> AnnotationItem {
        tool == .highlighter
            ? .highlight(points: points, color: color, width: size.highlightWidth)
            : .stroke(points: points, color: color, width: size.penWidth)
    }

    private func makeShapeItem(from: CGPoint, to: CGPoint) -> AnnotationItem? {
        guard let kind = tool.shapeKind else { return nil }
        return .shape(kind: kind, from: from, to: to, color: color, width: size.penWidth)
    }

    /// Shift: lines and arrows snap to 45°, rectangles become squares,
    /// ellipses become circles.
    static func constrain(from: CGPoint, to: CGPoint, kind: AnnotationShapeKind?) -> CGPoint {
        let dx = to.x - from.x, dy = to.y - from.y
        switch kind {
        case .line?, .arrow?:
            let angle = atan2(dy, dx)
            let snapped = (angle / (.pi / 4)).rounded() * (.pi / 4)
            let length = hypot(dx, dy)
            return CGPoint(x: from.x + cos(snapped) * length, y: from.y + sin(snapped) * length)
        case .rect?, .ellipse?:
            let side = max(abs(dx), abs(dy))
            return CGPoint(x: from.x + side * (dx < 0 ? -1 : 1), y: from.y + side * (dy < 0 ? -1 : 1))
        case nil:
            return to
        }
    }

    // ── Edits, undo, redo ───────────────────────────────

    private func append(_ item: AnnotationItem) {
        items.append(item)
        undoStack.append(.add(item))
        redoStack.removeAll()
        needsDisplay = true
        onContentChanged?()
    }

    private func erase(at point: CGPoint) {
        guard let index = items.lastIndex(where: { Self.hitTest($0, at: point) }) else { return }
        let item = items.remove(at: index)
        undoStack.append(.remove(item, index))
        redoStack.removeAll()
        needsDisplay = true
        onContentChanged?()
    }

    func undo() {
        if let editor = textEditor {
            editor.undoManager?.undo()
            return
        }
        guard let edit = undoStack.popLast() else { return }
        switch edit {
        case .add:
            _ = items.popLast()
        case let .remove(item, index):
            items.insert(item, at: min(index, items.count))
        case let .clear(saved):
            items = saved
        }
        redoStack.append(edit)
        needsDisplay = true
        onContentChanged?()
    }

    @objc func undo(_ sender: Any?) { undo() }
    @objc func redo(_ sender: Any?) {
        if let editor = textEditor {
            editor.undoManager?.redo()
            return
        }
        guard let edit = redoStack.popLast() else { return }
        switch edit {
        case let .add(item):
            items.append(item)
        case let .remove(_, index):
            if items.indices.contains(index) { items.remove(at: index) }
        case .clear:
            items.removeAll()
        }
        undoStack.append(edit)
        needsDisplay = true
        onContentChanged?()
    }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(undo(_:)) {
            return textEditor?.undoManager?.canUndo ?? canUndo
        }
        if item.action == #selector(redo(_:)) {
            return textEditor?.undoManager?.canRedo ?? canRedo
        }
        return true
    }

    /// Drops everything, drafts included; one ⌘Z brings the completed marks back.
    func clear() {
        discardTextEditor()
        activeStroke.removeAll()
        activeShape = nil
        if !items.isEmpty {
            undoStack.append(.clear(items))
        }
        items.removeAll()
        redoStack.removeAll()
        needsDisplay = true
        onContentChanged?()
    }

    func replaceItems(_ replacement: [AnnotationItem]) {
        items = replacement
        undoStack.removeAll()
        redoStack.removeAll()
        needsDisplay = true
        onContentChanged?()
    }

    func image(scale: CGFloat) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(bounds.width * scale), height: Int(bounds.height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: bounds.height * scale)
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        items.forEach(render)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    // ── Text entry ──────────────────────────────────────

    private func beginTextEntry(at point: CGPoint) {
        let fontSize = self.fontSize
        let editorWidth = min(440, max(180, bounds.width - point.x - 24))
        let editor = AnnotationTextEditor.make(frame: NSRect(
            x: point.x, y: point.y - fontSize * 0.7,
            width: editorWidth, height: fontSize + 12
        ))
        editor.backgroundColor = .clear
        editor.drawsBackground = false  // only the box line and handles show
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.allowsUndo = true
        editor.textContainer?.lineFragmentPadding = Self.lineFragmentPadding
        editor.textContainer?.widthTracksTextView = true
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        let inset = Self.textInset(style: textStyle, pointSize: fontSize)
        editor.minSize = NSSize(width: editorWidth, height: fontSize + inset.height * 2 + 8)
        editor.maxSize = NSSize(width: editorWidth, height: bounds.height - point.y)
        editor.onCommit = { [weak self] in self?.commitPendingText() }
        editor.onChange = { [weak self] in self?.onContentChanged?() }
        editor.onSizeStep = { [weak self] delta in self?.stepTextSize(delta) }
        editor.onStyleToggle = { [weak self] in self?.toggleTextStyle() }
        styleEditor(editor)

        // The box around the note: drag it by the header, resize it by the
        // corner, step the text size, or tick it done — all without leaving
        // the keyboard-free flow of writing on top of things.
        let chrome = AnnotationTextChrome(frame: AnnotationTextChrome.frame(around: editor.frame))
        chrome.color = color
        chrome.textStyle = textStyle
        chrome.onMove = { [weak self] delta in self?.moveTextBox(by: delta) }
        chrome.onResize = { [weak self] delta in self?.resizeTextBox(by: delta) }
        chrome.onSizeStep = { [weak self] delta in self?.stepTextSize(delta) }
        chrome.onStyleToggle = { [weak self] in self?.toggleTextStyle() }
        chrome.onDone = { [weak self] in self?.commitPendingText() }
        addSubview(chrome)
        addSubview(editor)
        editor.postsFrameChangedNotifications = true
        editorFrameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: editor, queue: .main
        ) { [weak self] _ in self?.layoutTextChrome() }
        window?.makeFirstResponder(editor)
        textEditor = editor
        textChrome = chrome
        textEditorOrigin = editor.frame.origin
        cursorPoint = nil
        needsDisplay = true
    }

    /// Glyphs in the live colour with the halo or plate under them, so a note
    /// reads on top of anything while the box itself stays see-through.
    private func styleEditor(_ editor: AnnotationTextEditor) {
        let attributes = Self.textAttributes(color: color, pointSize: fontSize)
        editor.font = Self.annotationFont(ofSize: fontSize)
        editor.textColor = color
        editor.insertionPointColor = color
        editor.typingAttributes = attributes
        if let storage = editor.textStorage, storage.length > 0 {
            storage.addAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
        if let layout = editor.textLayout {
            Self.configure(layout, style: textStyle, color: color, pointSize: fontSize)
        }
        // Room for the halo's blur or the plate's padding, the same amount the
        // committed renderer leaves, so the note does not shift on commit.
        editor.textContainerInset = Self.textInset(style: textStyle, pointSize: fontSize)
        editor.sizeToFit()
        editor.needsDisplay = true
    }

    static func textAttributes(color: NSColor, pointSize: CGFloat) -> [NSAttributedString.Key: Any] {
        [.font: annotationFont(ofSize: pointSize), .foregroundColor: color]
    }

    static let lineFragmentPadding: CGFloat = 3

    /// The halo's spread in points: soft enough never to close a counter,
    /// wide enough to darken the background around a headline.
    static func haloBlur(forPointSize pointSize: CGFloat) -> CGFloat {
        max(2, pointSize * 0.14)
    }

    /// White halo (dark only when the text itself is white).
    static func haloColor(for color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let luminance = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
        return luminance > 0.85 ? NSColor(r: 30, g: 28, b: 26) : .white
    }

    /// Space between the text and the edge of its box: the halo needs room to
    /// fade, the plate needs padding to look like a label.
    static func textInset(style: AnnotationTextStyle, pointSize: CGFloat) -> NSSize {
        switch style {
        case .halo:
            let blur = haloBlur(forPointSize: pointSize)
            return NSSize(width: ceil(max(0, blur - lineFragmentPadding)), height: ceil(max(2, blur)))
        case .plate:
            return NSSize(width: ceil(max(3, pointSize * 0.25)), height: ceil(max(2, pointSize * 0.18)))
        }
    }

    /// One configuration for the live editor and the committed renderer.
    static func configure(_ layout: AnnotationTextLayoutManager, style: AnnotationTextStyle,
                          color: NSColor, pointSize: CGFloat) {
        layout.style = style
        layout.haloColor = haloColor(for: color)
        layout.haloBlur = haloBlur(forPointSize: pointSize)
        let inset = textInset(style: style, pointSize: pointSize)
        layout.plateReach = NSSize(width: inset.width + lineFragmentPadding, height: inset.height)
    }

    private func layoutTextChrome() {
        guard let editor = textEditor, let chrome = textChrome else { return }
        chrome.frame = AnnotationTextChrome.frame(around: editor.frame)
        chrome.needsDisplay = true
    }

    private func moveTextBox(by delta: CGPoint) {
        guard let editor = textEditor else { return }
        let frame = editor.frame
        let origin = CGPoint(
            x: max(0, min(bounds.width - frame.width, frame.minX + delta.x)),
            y: max(AnnotationTextChrome.headerHeight + 4, min(bounds.height - frame.height, frame.minY + delta.y))
        )
        editor.setFrameOrigin(origin)
        editor.maxSize = NSSize(width: frame.width, height: bounds.height - origin.y)
        textEditorOrigin = origin
        layoutTextChrome()
        onContentChanged?()
    }

    private func resizeTextBox(by delta: CGSize) {
        guard let editor = textEditor else { return }
        let frame = editor.frame
        let width = max(120, min(bounds.width - frame.minX, frame.width + delta.width))
        let inset = Self.textInset(style: textStyle, pointSize: fontSize)
        let minHeight = max(fontSize + inset.height * 2 + 8, editor.minSize.height + delta.height)
        editor.minSize = NSSize(width: width, height: minHeight)
        editor.maxSize = NSSize(width: width, height: max(minHeight, bounds.height - frame.minY))
        editor.setFrameSize(NSSize(width: width, height: max(minHeight, frame.height)))
        editor.sizeToFit()
        layoutTextChrome()
        onContentChanged?()
    }

    func completeMark() {
        if activeStroke.count > 1 { append(makeFreehandItem(activeStroke)) }
        if let shape = activeShape, hypot(shape.to.x - shape.from.x, shape.to.y - shape.from.y) >= 3,
           let item = makeShapeItem(from: shape.from, to: shape.to) { append(item) }
        activeStroke = []
        activeShape = nil
        commitPendingText()
    }

    func commitPendingText() {
        guard let editor = textEditor else { return }
        let string = editor.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = textEditorOrigin
        let itemColor = editor.textColor ?? color
        let pointSize = editor.font?.pointSize ?? fontSize
        let width = editor.frame.width
        let style = editor.textLayout?.style ?? textStyle
        discardTextEditor()
        if !string.isEmpty {
            append(.text(string: string, origin: origin, color: itemColor, fontSize: pointSize, width: width,
                         style: style))
            return
        }
        needsDisplay = true
        onContentChanged?()
    }

    private func discardTextEditor() {
        guard let editor = textEditor else { return }
        // Undo operations contain non-owning AppKit text targets. They must not
        // escape this editor's lifetime or be invoked after it is detached.
        editor.onChange = nil
        editor.onCommit = nil
        editor.breakUndoCoalescing()
        window?.makeFirstResponder(self)
        editor.undoManager?.removeAllActions()
        editor.allowsUndo = false
        if let observer = editorFrameObserver { NotificationCenter.default.removeObserver(observer) }
        editorFrameObserver = nil
        editor.removeFromSuperview()
        textChrome?.removeFromSuperview()
        textChrome = nil
        textEditor = nil
    }

    // ── Cursor ring ─────────────────────────────────────

    /// Diameter of the ring that previews the active colour and width.
    private var cursorRingDiameter: CGFloat {
        switch tool {
        case .pen, .line, .arrow, .rect, .ellipse: return size.penWidth + 6
        case .highlighter: return size.highlightWidth
        case .number: return size.badgeDiameter
        case .text: return fontSize * 0.7
        case .eraser: return 18
        }
    }

    private func cursorRingRect(at point: CGPoint) -> NSRect {
        let d = cursorRingDiameter + 6
        return NSRect(x: point.x - d / 2, y: point.y - d / 2, width: d, height: d)
    }

    private func moveCursor(to point: CGPoint?) {
        guard point != cursorPoint else { return }
        if let old = cursorPoint { setNeedsDisplay(cursorRingRect(at: old)) }
        cursorPoint = point
        if let point { setNeedsDisplay(cursorRingRect(at: point)) }
    }

    private func invalidateCursorRing() {
        guard let point = cursorPoint else { return }
        setNeedsDisplay(cursorRingRect(at: point).insetBy(dx: -40, dy: -40))
    }

    // ── Drawing ─────────────────────────────────────────

    static func annotationFont(ofSize size: CGFloat) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: .semibold)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isEditing { drawEditingFrame() }
        for item in items {
            render(item)
        }
        if activeStroke.count > 1 {
            render(makeFreehandItem(activeStroke))
        }
        if let shape = activeShape, let item = makeShapeItem(from: shape.from, to: shape.to) {
            render(item)
        }
        if isEditing, textEditor == nil, let point = cursorPoint {
            drawCursorRing(at: point)
        }
    }

    /// A thin amber frame inside every display says "annotate mode is on"
    /// without the toolbar having to be in view.
    private func drawEditingFrame() {
        guard let window else { return }
        for display in DisplayTopology.displays {
            let local = convert(window.convertFromScreen(display.frame), from: nil)
            let path = NSBezierPath(rect: local.insetBy(dx: 1.5, dy: 1.5))
            path.lineWidth = 3
            NSColor(r: 255, g: 194, b: 75).withAlphaComponent(0.55).setStroke()
            path.stroke()
        }
    }

    private func drawCursorRing(at point: CGPoint) {
        let d = cursorRingDiameter
        let rect = NSRect(x: point.x - d / 2, y: point.y - d / 2, width: d, height: d)
        let ring = NSBezierPath(ovalIn: rect)
        NSColor.black.withAlphaComponent(0.45).setStroke()
        ring.lineWidth = 3.5
        ring.stroke()
        color.setStroke()
        ring.lineWidth = 1.5
        ring.stroke()
        if tool == .highlighter {
            color.withAlphaComponent(0.25).setFill()
            ring.fill()
        }
    }

    private static func smoothPath(_ points: [CGPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            if let last = points.last { path.line(to: last) }
            return path
        }
        // Quadratic curves through segment midpoints, promoted to cubics.
        for index in 1..<(points.count - 1) {
            let control = points[index]
            let start = path.currentPoint
            let end = CGPoint(x: (points[index].x + points[index + 1].x) / 2,
                              y: (points[index].y + points[index + 1].y) / 2)
            let c1 = CGPoint(x: start.x + 2 / 3 * (control.x - start.x), y: start.y + 2 / 3 * (control.y - start.y))
            let c2 = CGPoint(x: end.x + 2 / 3 * (control.x - end.x), y: end.y + 2 / 3 * (control.y - end.y))
            path.curve(to: end, controlPoint1: c1, controlPoint2: c2)
        }
        path.line(to: points[points.count - 1])
        return path
    }

    /// Colour on top of a soft black halo: the mark reads on any background.
    private static func strokeWithHalo(_ path: NSBezierPath, color: NSColor, width: CGFloat) {
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        NSColor.black.withAlphaComponent(0.35).setStroke()
        path.lineWidth = width + 2
        path.stroke()
        color.setStroke()
        path.lineWidth = width
        path.stroke()
    }

    static func shapePath(kind: AnnotationShapeKind, from: CGPoint, to: CGPoint, width: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        switch kind {
        case .line:
            path.move(to: from)
            path.line(to: to)
        case .arrow:
            let headLength = max(14, width * 3.5)
            let angle = atan2(to.y - from.y, to.x - from.x)
            let spread: CGFloat = .pi / 7
            let shaftEnd = CGPoint(x: to.x - cos(angle) * headLength * 0.6,
                                   y: to.y - sin(angle) * headLength * 0.6)
            path.move(to: from)
            path.line(to: shaftEnd)
            let left = CGPoint(x: to.x - cos(angle - spread) * headLength, y: to.y - sin(angle - spread) * headLength)
            let right = CGPoint(x: to.x - cos(angle + spread) * headLength, y: to.y - sin(angle + spread) * headLength)
            path.move(to: left)
            path.line(to: to)
            path.line(to: right)
            path.close()
        case .rect:
            path.appendRect(NSRect(x: min(from.x, to.x), y: min(from.y, to.y),
                                   width: abs(to.x - from.x), height: abs(to.y - from.y)))
        case .ellipse:
            path.appendOval(in: NSRect(x: min(from.x, to.x), y: min(from.y, to.y),
                                       width: abs(to.x - from.x), height: abs(to.y - from.y)))
        }
        return path
    }

    private func render(_ item: AnnotationItem) {
        switch item {
        case .stroke(let points, let strokeColor, let width):
            guard points.count > 1 else { return }
            Self.strokeWithHalo(Self.smoothPath(points), color: strokeColor, width: width)

        case .highlight(let points, let highlightColor, let width):
            guard points.count > 1 else { return }
            let path = Self.smoothPath(points)
            path.lineCapStyle = .square
            path.lineJoinStyle = .round
            path.lineWidth = width
            highlightColor.withAlphaComponent(0.4).setStroke()
            path.stroke()

        case .shape(let kind, let from, let to, let shapeColor, let width):
            let path = Self.shapePath(kind: kind, from: from, to: to, width: width)
            Self.strokeWithHalo(path, color: shapeColor, width: width)
            if kind == .arrow {
                shapeColor.setFill()
                path.fill()
            }

        case .number(let value, let center, let badgeColor, let diameter):
            let rect = NSRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
            let circle = NSBezierPath(ovalIn: rect)
            NSColor.black.withAlphaComponent(0.35).setStroke()
            circle.lineWidth = 3
            circle.stroke()
            badgeColor.setFill()
            circle.fill()
            let label = "\(value)" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: diameter * 0.55, weight: .bold),
                .foregroundColor: Self.contrastingText(on: badgeColor),
            ]
            let labelSize = label.size(withAttributes: attributes)
            label.draw(at: CGPoint(x: center.x - labelSize.width / 2, y: center.y - labelSize.height / 2),
                       withAttributes: attributes)

        case .text(let string, let origin, let textColor, let pointSize, let width, let style):
            // Same geometry as the editor: its inset, its padding, its width,
            // drawn from its origin — so a committed note wraps and looks
            // exactly like it did while typing.
            let inset = Self.textInset(style: style, pointSize: pointSize)
            let rect = NSRect(
                x: origin.x + inset.width, y: origin.y + inset.height,
                width: width - inset.width * 2, height: max(bounds.height - origin.y, 40)
            )
            let storage = NSTextStorage(string: string, attributes: Self.textAttributes(color: textColor, pointSize: pointSize))
            let layout = AnnotationTextLayoutManager()
            Self.configure(layout, style: style, color: textColor, pointSize: pointSize)
            storage.addLayoutManager(layout)
            let container = NSTextContainer(containerSize: rect.size)
            container.lineFragmentPadding = Self.lineFragmentPadding
            layout.addTextContainer(container)
            let range = layout.glyphRange(for: container)
            layout.drawPlate(forGlyphRange: range, at: rect.origin)
            layout.drawGlyphs(forGlyphRange: range, at: rect.origin)
        }
    }

    private static func contrastingText(on color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let luminance = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
        return luminance > 0.6 ? NSColor(r: 30, g: 28, b: 26) : .white
    }

    // ── Hit testing (eraser) ────────────────────────────

    static func hitTest(_ item: AnnotationItem, at point: CGPoint) -> Bool {
        switch item {
        case let .stroke(points, _, width):
            return distance(from: point, toPolyline: points) <= width / 2 + 6
        case let .highlight(points, _, width):
            return distance(from: point, toPolyline: points) <= width / 2 + 4
        case let .shape(kind, from, to, _, width):
            let outline: [CGPoint]
            switch kind {
            case .line, .arrow:
                outline = [from, to]
            case .rect:
                outline = [from, CGPoint(x: to.x, y: from.y), to, CGPoint(x: from.x, y: to.y), from]
            case .ellipse:
                let center = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
                let rx = abs(to.x - from.x) / 2, ry = abs(to.y - from.y) / 2
                outline = (0...48).map { step -> CGPoint in
                    let angle = CGFloat(step) / 48 * 2 * .pi
                    return CGPoint(x: center.x + cos(angle) * rx, y: center.y + sin(angle) * ry)
                }
            }
            return distance(from: point, toPolyline: outline) <= width / 2 + 6
        case let .number(_, center, _, diameter):
            return hypot(point.x - center.x, point.y - center.y) <= diameter / 2 + 2
        case let .text(string, origin, _, pointSize, width, style):
            let inset = textInset(style: style, pointSize: pointSize)
            let bounding = NSString(string: string).boundingRect(
                with: NSSize(width: width - (inset.width + lineFragmentPadding) * 2, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin],
                attributes: [.font: annotationFont(ofSize: pointSize)]
            )
            return NSRect(x: origin.x, y: origin.y, width: width,
                          height: bounding.height + inset.height * 2 + 2).contains(point)
        }
    }

    static func distance(from point: CGPoint, toPolyline points: [CGPoint]) -> CGFloat {
        guard let first = points.first else { return .infinity }
        if points.count == 1 { return hypot(point.x - first.x, point.y - first.y) }
        var best = CGFloat.infinity
        for index in 0..<(points.count - 1) {
            best = min(best, distance(from: point, toSegment: points[index], points[index + 1]))
        }
        return best
    }

    private static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        let projection = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
        return hypot(p.x - projection.x, p.y - projection.y)
    }
}

// Multiline text entry for the text tool. Return adds a line; Escape (or
// clicking elsewhere) commits the note.
final class AnnotationTextEditor: NSTextView {
    var onCommit: (() -> Void)?
    var onChange: (() -> Void)?
    /// ⌘B while typing flips halo ↔ plate.
    var onStyleToggle: (() -> Void)?
    var textLayout: AnnotationTextLayoutManager? { layoutManager as? AnnotationTextLayoutManager }

    override func draw(_ dirtyRect: NSRect) {
        if let layout = textLayout, let container = textContainer {
            layout.drawPlate(forGlyphRange: layout.glyphRange(for: container), at: textContainerOrigin)
        }
        super.draw(dirtyRect)
    }

    /// A TextKit 1 stack with the halo/plate layout manager.
    static func make(frame: NSRect) -> AnnotationTextEditor {
        let storage = NSTextStorage()
        let layout = AnnotationTextLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(containerSize: NSSize(width: frame.width, height: .greatestFiniteMagnitude))
        layout.addTextContainer(container)
        return AnnotationTextEditor(frame: frame, textContainer: container)
    }
    /// ⌘[ / ⌘] while typing step the shared size dial.
    var onSizeStep: ((Int) -> Void)?
    private lazy var textUndoManager: UndoManager = {
        let manager = UndoManager()
        for name in [NSNotification.Name.NSUndoManagerDidUndoChange, NSNotification.Name.NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(undoFinished),
                                                   name: name, object: manager)
        }
        return manager
    }()
    override var undoManager: UndoManager? { textUndoManager }

    // AppKit can call didChangeText before an undo operation has finished
    // restoring storage. Checkpoint the final text after the group completes.
    @objc private func undoFinished(_ notification: Notification) { onChange?() }

    override func didChangeText() {
        super.didChangeText()
        if !textUndoManager.isUndoing && !textUndoManager.isRedoing { onChange?() }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {  // Escape commits the note, stays in annotate mode
            onCommit?()
            return
        }
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "[": onSizeStep?(-1); return
            case "]": onSizeStep?(1); return
            case "b": onStyleToggle?(); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCommit?()
    }
}

/// Draws every glyph run twice: a stroke-only pass in the outline colour,
/// then the normal fill on top. Unlike the `.strokeWidth` attribute, this
/// keeps the letter shapes intact and the outline fully outside them.
/// Draws the note's backing: a soft halo under every glyph, or one dark
/// rounded plate under the whole paragraph. Shared by the live editor and the
/// committed renderer so both look identical.
final class AnnotationTextLayoutManager: NSLayoutManager {
    static let plateColor = NSColor(white: 0.08, alpha: 0.82)

    var style: AnnotationTextStyle = .halo
    var haloColor: NSColor = .white
    var haloBlur: CGFloat = 2
    /// How far the plate reaches beyond the text's used rect on each side.
    var plateReach = NSSize(width: 6, height: 3)

    /// Called explicitly by the editor and the renderer before the glyphs:
    /// NSTextView skips the layout manager's background pass when it draws no
    /// background of its own.
    func drawPlate(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        guard style == .plate, let plate = plateRect(forGlyphRange: glyphsToShow, at: origin) else { return }
        Self.plateColor.setFill()
        let radius = min(plateReach.width, plate.height / 2)
        NSBezierPath(roundedRect: plate, xRadius: radius, yRadius: radius).fill()
    }

    func plateRect(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) -> NSRect? {
        guard glyphsToShow.length > 0, let container = textContainers.first,
              let text = textStorage?.string as NSString? else { return nil }
        // Glyph bounds line by line, not line-fragment used rects (those start
        // at the container edge, before the line padding), and without each
        // line's trailing whitespace: a newline's bounds run to the container
        // edge and would stretch a wrapped note's plate across the whole box.
        var bounds = NSRect.null
        enumerateLineFragments(forGlyphRange: glyphsToShow) { _, _, _, lineGlyphs, _ in
            var range = NSIntersectionRange(lineGlyphs, glyphsToShow)
            while range.length > 0 {
                let last = self.characterIndexForGlyph(at: range.location + range.length - 1)
                guard let scalar = Unicode.Scalar(text.character(at: last)),
                      CharacterSet.whitespacesAndNewlines.contains(scalar) else { break }
                range.length -= 1
            }
            guard range.length > 0 else { return }
            bounds = bounds.union(self.boundingRect(forGlyphRange: range, in: container))
        }
        guard !bounds.isNull, !bounds.isEmpty else { return nil }
        return bounds.insetBy(dx: -plateReach.width, dy: -plateReach.height).offsetBy(dx: origin.x, dy: origin.y)
    }

    override func showCGGlyphs(_ glyphs: UnsafePointer<CGGlyph>, positions: UnsafePointer<CGPoint>, count glyphCount: Int,
                               font: NSFont, textMatrix: CGAffineTransform, attributes: [NSAttributedString.Key: Any],
                               in CGContext: CGContext) {
        if style == .halo, haloBlur > 0 {
            // A blurred shadow with no offset, stacked for density: it darkens
            // (or lightens) the surroundings without a hard edge, so the gaps
            // between and inside small letters stay open.
            CGContext.saveGState()
            CGContext.setShadow(offset: .zero, blur: haloBlur, color: haloColor.withAlphaComponent(0.92).cgColor)
            CGContext.setTextDrawingMode(.fill)
            for _ in 0..<3 {
                super.showCGGlyphs(glyphs, positions: positions, count: glyphCount, font: font,
                                   textMatrix: textMatrix, attributes: attributes, in: CGContext)
            }
            CGContext.restoreGState()
        }
        CGContext.setTextDrawingMode(.fill)
        super.showCGGlyphs(glyphs, positions: positions, count: glyphCount, font: font,
                           textMatrix: textMatrix, attributes: attributes, in: CGContext)
    }
}

// ── Text box chrome ─────────────────────────────────────

/// The see-through frame around a note being written: a white box line, a
/// header to drag it by, A− / A+ / Aa (plate) / ✓ buttons, and a corner handle that
/// resizes the box. Sits under the editor in the canvas, so the editor keeps
/// every click inside itself.
final class AnnotationTextChrome: NSView {
    enum Button: CaseIterable { case smaller, bigger, plate, done }

    static let headerHeight: CGFloat = 22
    static let pad: CGFloat = 4
    static let handle: CGFloat = 14
    private static let buttonWidth: CGFloat = 26

    var color: NSColor = AnnotationColors[0] { didSet { needsDisplay = true } }
    var textStyle: AnnotationTextStyle = .halo { didSet { needsDisplay = true } }
    var onMove: ((CGPoint) -> Void)?
    var onResize: ((CGSize) -> Void)?
    var onSizeStep: ((Int) -> Void)?
    var onStyleToggle: (() -> Void)?
    var onDone: (() -> Void)?

    private enum Drag { case move, resize }
    private var drag: Drag?
    private var lastPoint: CGPoint = .zero

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        removeAllToolTips()
        let tips: [Button: String] = [
            .smaller: "Smaller text (⌘[)", .bigger: "Bigger text (⌘])",
            .plate: "Plate behind the text (⌘B; B on the canvas)", .done: "Done (Escape)",
        ]
        for button in Button.allCases { addToolTip(rect(for: button), owner: tips[button]! as NSString, userData: nil) }
    }

    static func frame(around editor: NSRect) -> NSRect {
        NSRect(x: editor.minX - pad, y: editor.minY - headerHeight - pad,
               width: editor.width + pad * 2,
               height: editor.height + headerHeight + pad * 2 + handle)
    }

    func rect(for button: Button) -> NSRect {
        let index = CGFloat(Button.allCases.firstIndex(of: button) ?? 0)
        let count = CGFloat(Button.allCases.count)
        return NSRect(x: bounds.width - Self.pad - (count - index) * Self.buttonWidth,
                      y: 1, width: Self.buttonWidth, height: Self.headerHeight - 2)
    }

    var handleRect: NSRect {
        NSRect(x: bounds.width - Self.handle - 2, y: bounds.height - Self.handle - 2,
               width: Self.handle, height: Self.handle)
    }

    override func draw(_ dirtyRect: NSRect) {
        // No fill: only the line, with the same soft dark halo every mark has,
        // so a white line still reads on a white page.
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 6, yRadius: 6)
        NSColor.black.withAlphaComponent(0.35).setStroke()
        box.lineWidth = 3.5
        box.stroke()
        NSColor.white.setStroke()
        box.lineWidth = 1.5
        box.stroke()

        // Header: grip dots on the left, the buttons on the right.
        let dim = NSColor.white.withAlphaComponent(0.9)
        let glyphOutline: [NSAttributedString.Key: Any] = [
            .strokeColor: NSColor.black.withAlphaComponent(0.6), .strokeWidth: -6.0,
        ]
        dim.setFill()
        for row in 0..<2 {
            for column in 0..<3 {
                NSBezierPath(ovalIn: NSRect(x: 10 + CGFloat(column) * 5, y: 7 + CGFloat(row) * 5,
                                            width: 2.5, height: 2.5)).fill()
            }
        }
        let labelAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: dim,
        ].merging(glyphOutline) { current, _ in current }
        ("drag" as NSString).draw(at: NSPoint(x: 30, y: 4), withAttributes: labelAttributes)
        let captions: [Button: (String, CGFloat)] = [
            .smaller: ("A−", 11), .bigger: ("A+", 13), .plate: ("Aa", 10), .done: ("✓", 13),
        ]
        for button in Button.allCases {
            let (caption, fontSize) = captions[button]!
            var attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
                .foregroundColor: NSColor.white,
            ].merging(glyphOutline) { current, _ in current }
            let size = (caption as NSString).size(withAttributes: attributes)
            let target = rect(for: button)
            if button == .plate {
                // The control shows its own effect: "Aa" sits on a plate when
                // the plate is on, and floats free when it is off.
                let plate = NSRect(x: target.midX - size.width / 2 - 4, y: target.midY - size.height / 2 - 1,
                                   width: size.width + 8, height: size.height + 2)
                if textStyle == .plate {
                    NSColor.white.withAlphaComponent(0.92).setFill()
                    NSBezierPath(roundedRect: plate, xRadius: 4, yRadius: 4).fill()
                    attributes[.foregroundColor] = NSColor(r: 30, g: 28, b: 26)
                    attributes[.strokeWidth] = 0
                } else {
                    NSColor.white.withAlphaComponent(0.6).setStroke()
                    let outline = NSBezierPath(roundedRect: plate.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
                    outline.lineWidth = 1
                    outline.setLineDash([2, 2], count: 2, phase: 0)
                    outline.stroke()
                }
            }
            (caption as NSString).draw(at: NSPoint(x: target.midX - size.width / 2, y: target.midY - size.height / 2),
                                       withAttributes: attributes)
        }

        // Corner handle: two diagonal grip lines.
        let handle = handleRect
        for offset in [4.0, 9.0] as [CGFloat] {
            let line = NSBezierPath()
            line.move(to: NSPoint(x: handle.maxX - 2, y: handle.maxY - offset))
            line.line(to: NSPoint(x: handle.maxX - offset, y: handle.maxY - 2))
            NSColor.black.withAlphaComponent(0.5).setStroke()
            line.lineWidth = 3
            line.stroke()
            NSColor.white.setStroke()
            line.lineWidth = 1.5
            line.stroke()
        }
    }

    override func resetCursorRects() {
        addCursorRect(NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight), cursor: .openHand)
        addCursorRect(handleRect, cursor: .crosshair)
    }

    // Deltas are measured in the canvas so the chrome's own movement never
    // feeds back into the drag.
    private func canvasPoint(_ event: NSEvent) -> CGPoint {
        superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        for button in Button.allCases where rect(for: button).contains(point) {
            switch button {
            case .smaller: onSizeStep?(-1)
            case .bigger: onSizeStep?(1)
            case .plate: onStyleToggle?()
            case .done: onDone?()
            }
            return
        }
        drag = handleRect.contains(point) ? .resize : .move
        lastPoint = canvasPoint(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let point = canvasPoint(event)
        let delta = CGPoint(x: point.x - lastPoint.x, y: point.y - lastPoint.y)
        lastPoint = point
        switch drag {
        case .move: onMove?(delta)
        case .resize: onResize?(CGSize(width: delta.x, height: delta.y))
        }
    }

    override func mouseUp(with event: NSEvent) {
        drag = nil
    }
}

// ── Toolbar ─────────────────────────────────────────────

/// A draggable HUD strip: icon on top, its key underneath, so the bindings
/// teach themselves. Lands on the display under the mouse; once the user has
/// dragged it somewhere it stays there while it remains on a screen.
final class AnnotationToolbar {
    var onToolChanged: ((AnnotationTool) -> Void)?
    var onColorChanged: ((NSColor) -> Void)?
    var onSizeChanged: ((AnnotationSize) -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onClear: (() -> Void)?
    var onDone: (() -> Void)?
    var onRecord: (() -> Void)?
    var recordShortcutLabel = "" { didSet { recordCaption?.stringValue = recordShortcutLabel; paintRecord() } }

    private static let accent = NSColor(r: 255, g: 194, b: 75)
    private static let recordRed = NSColor(r: 255, g: 92, b: 77)
    private static let height: CGFloat = 54

    private(set) var panel: NSPanel?
    private var toolButtons: [AnnotationTool: NSButton] = [:]
    private var colorButtons: [NSButton] = []
    private var sizeButtons: [NSButton] = []
    private var lastAutoOrigin: NSPoint?
    private var recordButton: NSButton?
    private var recordCaption: NSTextField?
    private(set) var recordBadge: String?
    private(set) var recordStoppable = true

    /// The strip's content, for offscreen rendering in tests and proofs.
    var contentView: NSView? { panel?.contentView }

    var recordTitle: String { recordButton?.title ?? "" }
    var recordEnabled: Bool { recordButton != nil && (recordBadge == nil || recordStoppable) }

    func prepare() {
        if panel == nil { build() }
    }

    func setRecording(badge: String?, stoppable: Bool) {
        recordBadge = badge
        recordStoppable = stoppable
        paintRecord()
    }

    private func paintRecord() {
        guard let recordButton else { return }
        let live = recordBadge != nil
        let title = recordBadge.map { (recordStoppable ? "■ " : "● ") + $0 } ?? "● Record"
        recordButton.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: live ? NSColor.white : Self.recordRed,
        ])
        recordButton.layer?.backgroundColor = (live ? Self.recordRed.withAlphaComponent(0.85)
                                                    : NSColor.white.withAlphaComponent(0.1)).cgColor
        let key = recordShortcutLabel.isEmpty ? "" : " (\(recordShortcutLabel))"
        recordButton.toolTip = live
            ? (recordStoppable ? "Stop recording and send\(key)" : "Recording your voice. Finish the dictation to send it")
            : "Record your voice and a frame whenever the screen changes\(key)"
    }

    func show() {
        prepare()
        position()
        panel?.orderFront(nil)
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func sync(tool: AnnotationTool, color: NSColor, size: AnnotationSize) {
        select(tool: tool)
        select(color: color)
        select(size: size)
    }

    private func position() {
        guard let panel, let display = DisplayTopology.underMouse ?? DisplayTopology.primary else { return }
        let movedByUser = lastAutoOrigin != nil && panel.frame.origin != lastAutoOrigin
        let stillVisible = DisplayTopology.displays.contains { $0.visibleFrame.intersects(panel.frame) }
        if movedByUser && stillVisible { return }
        let frame = display.visibleFrame
        let origin = NSPoint(x: frame.midX - panel.frame.width / 2,
                             y: frame.maxY - panel.frame.height - 12)
        panel.setFrameOrigin(origin)
        lastAutoOrigin = origin
    }

    private func build() {
        let height = Self.height
        let newPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        newPanel.level = .floating + 1
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.isMovableByWindowBackground = true
        newPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        newPanel.isReleasedWhenClosed = false

        let background = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 600, height: height))
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 14
        background.layer?.masksToBounds = true

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: background.centerYAnchor),
        ])

        for tool in AnnotationTool.allCases {
            let button = iconButton(symbol: tool.symbol, action: #selector(toolTapped(_:)),
                                    tip: "\(tool.name) (\(tool.key.uppercased()))")
            button.tag = AnnotationTool.allCases.firstIndex(of: tool) ?? 0
            toolButtons[tool] = button
            stack.addArrangedSubview(captioned(button, key: tool.key.uppercased()))
        }

        stack.addArrangedSubview(divider())

        for (index, swatch) in AnnotationColors.enumerated() {
            let button = NSButton(title: "", target: self, action: #selector(colorTapped(_:)))
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.backgroundColor = swatch.cgColor
            button.layer?.cornerRadius = 8
            button.tag = index
            button.toolTip = "\(AnnotationColorNames[index]) (\(index + 1))"
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 16).isActive = true
            button.heightAnchor.constraint(equalToConstant: 16).isActive = true
            colorButtons.append(button)
            stack.addArrangedSubview(captioned(button, key: "\(index + 1)", width: 24))
        }

        stack.addArrangedSubview(divider())

        for size in AnnotationSize.allCases {
            let button = NSButton(title: "", target: self, action: #selector(sizeTapped(_:)))
            button.isBordered = false
            button.wantsLayer = true
            let dot: CGFloat = [7, 10, 14][size.rawValue]
            button.layer?.backgroundColor = NSColor.white.cgColor
            button.layer?.cornerRadius = dot / 2
            button.tag = size.rawValue
            button.toolTip = "\(size.name) ([ and ] step)"
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: dot).isActive = true
            button.heightAnchor.constraint(equalToConstant: dot).isActive = true
            sizeButtons.append(button)
            stack.addArrangedSubview(captioned(button, key: size.label, width: 24))
        }

        stack.addArrangedSubview(divider())

        stack.addArrangedSubview(captioned(
            iconButton(symbol: "arrow.uturn.backward", action: #selector(undoTapped), tip: "Undo (⌘Z, ⌫)"), key: "⌘Z"))
        stack.addArrangedSubview(captioned(
            iconButton(symbol: "arrow.uturn.forward", action: #selector(redoTapped), tip: "Redo (⇧⌘Z)"), key: "⇧⌘Z"))
        stack.addArrangedSubview(captioned(
            iconButton(symbol: "trash", action: #selector(clearTapped), tip: "Clear all (⌘⌫, undoable)"), key: "⌘⌫"))

        stack.addArrangedSubview(divider())

        let record = NSButton(title: "", target: self, action: #selector(recordTapped))
        record.isBordered = false
        record.wantsLayer = true
        record.layer?.cornerRadius = 11
        record.setAccessibilityLabel("Record voice and frames")
        record.translatesAutoresizingMaskIntoConstraints = false
        record.widthAnchor.constraint(equalToConstant: 118).isActive = true
        record.heightAnchor.constraint(equalToConstant: 22).isActive = true
        recordButton = record
        let recordColumn = captioned(record, key: recordShortcutLabel, width: 122)
        recordCaption = (recordColumn as? NSStackView)?.arrangedSubviews.last as? NSTextField
        stack.addArrangedSubview(recordColumn)
        paintRecord()

        let doneButton = NSButton(title: "Done", target: self, action: #selector(doneTapped))
        doneButton.bezelStyle = .rounded
        doneButton.controlSize = .small
        doneButton.toolTip = "Leave annotate mode (Escape)"
        stack.addArrangedSubview(captioned(doneButton, key: "esc", width: 60))

        newPanel.contentView = background
        newPanel.setContentSize(NSSize(width: stack.fittingSize.width, height: height))
        background.frame = NSRect(origin: .zero, size: newPanel.frame.size)
        panel = newPanel
    }

    private func iconButton(symbol: String, action: Selector, tip: String) -> NSButton {
        let button = NSButton(title: "", target: self, action: action)
        button.isBordered = false
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        button.imagePosition = .imageOnly
        button.contentTintColor = .white
        button.toolTip = tip
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    /// Control on top, its key printed underneath.
    private func captioned(_ control: NSView, key: String, width: CGFloat = 30) -> NSView {
        let caption = NSTextField(labelWithString: key)
        caption.font = .monospacedSystemFont(ofSize: 8, weight: .medium)
        caption.textColor = NSColor.white.withAlphaComponent(0.55)
        caption.alignment = .center
        let column = NSStackView(views: [control, caption])
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 1
        column.translatesAutoresizingMaskIntoConstraints = false
        column.widthAnchor.constraint(equalToConstant: width).isActive = true
        return column
    }

    private func divider() -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.25).cgColor
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: 1).isActive = true
        view.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return view
    }

    private func select(tool: AnnotationTool) {
        for (candidate, button) in toolButtons {
            let selected = candidate == tool
            button.contentTintColor = selected ? Self.accent : .white
            button.layer?.backgroundColor = selected
                ? NSColor.white.withAlphaComponent(0.16).cgColor : NSColor.clear.cgColor
        }
    }

    private func select(color: NSColor) {
        for button in colorButtons {
            let isSelected = AnnotationColors[button.tag] == color
            button.layer?.borderWidth = isSelected ? 2.5 : 0
            button.layer?.borderColor = NSColor.white.cgColor
            button.layer?.transform = isSelected
                ? CATransform3DMakeScale(1.15, 1.15, 1) : CATransform3DIdentity
        }
    }

    private func select(size: AnnotationSize) {
        for button in sizeButtons {
            let isSelected = button.tag == size.rawValue
            button.layer?.backgroundColor = (isSelected ? Self.accent : NSColor.white.withAlphaComponent(0.7)).cgColor
        }
    }

    @objc private func toolTapped(_ sender: NSButton) {
        let tool = AnnotationTool.allCases[sender.tag]
        select(tool: tool)
        onToolChanged?(tool)
    }

    @objc private func colorTapped(_ sender: NSButton) {
        let color = AnnotationColors[sender.tag]
        select(color: color)
        onColorChanged?(color)
    }

    @objc private func sizeTapped(_ sender: NSButton) {
        guard let size = AnnotationSize(rawValue: sender.tag) else { return }
        select(size: size)
        onSizeChanged?(size)
    }

    @objc private func undoTapped() { onUndo?() }
    @objc private func redoTapped() { onRedo?() }
    @objc private func clearTapped() { onClear?() }
    @objc private func doneTapped() { onDone?() }
    @objc private func recordTapped() {
        guard recordEnabled else { return }
        onRecord?()
    }
}
