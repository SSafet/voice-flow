import Cocoa

final class Paster {
    private var clipboardTurn: Task<Void, Never>?
    private var borrowedClipboard: (original: [NSPasteboardItem], changeCount: Int)?
    private var clipboardReturn: DispatchWorkItem?
    private let pasteboard = Desktop.pasteboard
    private var previousReadSettles = ContinuousClock.now

    func captureTarget() -> PasteTarget? {
        guard let app = Self.appInUse() else {
            vflog("captured paste target: none")
            return nil
        }
        let name = app.localizedName ?? app.bundleIdentifier ?? "unknown"
        vflog("captured paste target: \(name)")
        return PasteTarget(processIdentifier: app.processIdentifier, name: name)
    }

    private static func appInUse() -> NSRunningApplication? {
        let front = Desktop.frontmostApplication
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let typingInVoiceFlow = NSApp.keyWindow.map { !($0.contentView is AnnotationCanvas) } ?? false
        guard front?.processIdentifier == ownPID, !typingInVoiceFlow else { return front }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return FocusHandback.topmostApp(in: windows as? [[String: Any]] ?? [], besides: ownPID)
            .flatMap(NSRunningApplication.init(processIdentifier:))
    }

    func paste(_ text: String, image: PasteImage? = nil, to target: PasteTarget,
               completion: @escaping @MainActor (Bool) -> Void) {
        let previous = clipboardTurn
        clipboardTurn = Task { @MainActor in
            await previous?.value
            let delivered = await deliver(text, image: image, to: target)
            if !delivered {
                pasteboard.clearContents()
                pasteboard.setString(text + (image?.reference ?? ""), forType: .string)
                borrowedClipboard = nil
                vflog("paste not taken; copied instead: \(target.name) [\(target.processIdentifier)]")
            }
            completion(delivered)
        }
    }

    @MainActor private func deliver(_ text: String, image: PasteImage?, to target: PasteTarget) async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: target.processIdentifier),
              !app.isTerminated, await bringToFront(app) else { return false }
        borrowClipboard()
        defer { scheduleClipboardReturn() }
        guard let image else { return await paste(Data(text.utf8), as: .string, into: app) }
        if app.isTerminal { return await paste(Data((text + image.reference).utf8), as: .string, into: app) }
        guard await paste(Data(text.utf8), as: .string, into: app) else { return false }
        if await paste(image.png, as: .png, into: app) { return true }
        return await paste(Data(image.reference.utf8), as: .string, into: app)
    }

    /// ⌘V reaches the app only when it is in front and no Voice Flow window
    /// holds the keyboard: a key nonactivating panel takes the keystroke
    /// while the app stays frontmost, and the paste is never read.
    private func takesKeys(_ app: NSRunningApplication) -> Bool {
        Desktop.frontmostApplication?.processIdentifier == app.processIdentifier
            && (app.processIdentifier == getpid() || NSApp.keyWindow == nil)
    }

    @MainActor private func bringToFront(_ app: NSRunningApplication) async -> Bool {
        if takesKeys(app) { return true }
        Desktop.activate(app)
        for _ in 0..<100 {
            try? await Task.sleep(for: .milliseconds(10))
            if takesKeys(app) {
                try? await Task.sleep(for: .milliseconds(100))
                if takesKeys(app) { return true }
            }
        }
        let front = Desktop.frontmostApplication
        vflog(front?.processIdentifier == app.processIdentifier
              ? "paste: Voice Flow kept the keyboard from \(app.localizedName ?? "the app")"
              : "paste: \(app.localizedName ?? "the app") did not come to the front; front is \(front?.localizedName ?? "none")")
        return false
    }

    @MainActor private func paste(_ data: Data, as type: NSPasteboard.PasteboardType,
                                  into app: NSRunningApplication) async -> Bool {
        try? await Task.sleep(until: previousReadSettles, clock: .continuous)
        guard takesKeys(app) else { return false }
        let content = PastedContent(data)
        let item = NSPasteboardItem()
        item.setDataProvider(content, forTypes: [type])
        write(item)
        Self.pressCommandKey(9, in: app.processIdentifier)
        for _ in 0..<150 {
            try? await Task.sleep(for: .milliseconds(10))
            if content.wasRead {
                previousReadSettles = .now + .milliseconds(150)
                return true
            }
        }
        vflog("paste: \(app.localizedName ?? "the app") did not read the clipboard after ⌘V")
        return false
    }

    private func write(_ item: NSPasteboardItem) {
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.writeObjects([item])
        borrowedClipboard?.changeCount = pasteboard.changeCount
    }

    private func borrowClipboard() {
        clipboardReturn?.cancel()
        if let borrowedClipboard, borrowedClipboard.changeCount == pasteboard.changeCount { return }
        borrowedClipboard = (Self.copies(of: pasteboard), pasteboard.changeCount)
    }

    private func scheduleClipboardReturn() {
        let changeCount = pasteboard.changeCount
        let work = DispatchWorkItem { [self] in
            if pasteboard.changeCount == changeCount { returnClipboard() }
        }
        clipboardReturn = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func returnClipboard() {
        guard let borrowedClipboard else { return }
        Self.restore(borrowedClipboard.original, to: pasteboard)
        self.borrowedClipboard = nil
    }

    @MainActor func selectedText() async -> String? {
        let previous = clipboardTurn
        let selection = Task { @MainActor in
            await previous?.value
            return await copySelection()
        }
        clipboardTurn = Task { _ = await selection.value }
        return await selection.value
    }

    @MainActor private func copySelection() async -> String? {
        for _ in 0..<100 where Self.shortcutKeysAreDown { try? await Task.sleep(for: .milliseconds(10)) }
        let holdsPastedWords = borrowedClipboard?.changeCount == pasteboard.changeCount
        borrowClipboard()
        let unchanged = pasteboard.changeCount
        Self.pressCommandKey(8, in: Desktop.frontmostApplication?.processIdentifier)
        for _ in 0..<100 where pasteboard.changeCount == unchanged { try? await Task.sleep(for: .milliseconds(10)) }
        let copied = pasteboard.changeCount != unchanged
        let text = copied ? pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        if copied || holdsPastedWords { returnClipboard() }
        borrowedClipboard = nil
        return text?.isEmpty == false ? text : nil
    }

    private static var shortcutKeysAreDown: Bool {
        !CGEventSource.flagsState(.hidSystemState)
            .isDisjoint(with: [.maskControl, .maskShift, .maskAlternate, .maskCommand])
    }

    private static func pressCommandKey(_ keyCode: CGKeyCode, in pid: pid_t?) {
        let src = CGEventSource(stateID: .hidSystemState)
        let keyDown = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false)
        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand
        Desktop.post(keyDown, to: pid)
        Desktop.post(keyUp, to: pid)
    }

    private static func copies(of pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        (pasteboard.pasteboardItems ?? []).map { item in
            let clone = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    clone.setData(data, forType: type)
                } else if let string = item.string(forType: type) {
                    clone.setString(string, forType: type)
                }
            }
            return clone
        }
    }

    private static func restore(_ items: [NSPasteboardItem], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        if !items.isEmpty {
            pasteboard.writeObjects(items)
        }
    }
}

struct PasteImage {
    let png: Data
    let reference: String
}

private final class PastedContent: NSObject, NSPasteboardItemDataProvider {
    private let data: Data
    private let lock = NSLock()
    private var read = false

    init(_ data: Data) { self.data = data }

    var wasRead: Bool { lock.withLock { read } }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        item.setData(data, forType: type)
        lock.withLock { read = true }
    }
}

private extension NSRunningApplication {
    var isTerminal: Bool {
        let types = bundleURL.flatMap(Bundle.init(url:))?
            .object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? []
        return types.contains { $0["CFBundleTypeRole"] as? String == "Shell" }
    }
}
