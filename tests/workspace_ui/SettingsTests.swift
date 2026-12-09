import Cocoa
import Combine
import SwiftUI

func runSettingsTests() {
    expect(PanelSettingsGroup.allCases.map(\.title) == ["Voice", "FLORA", "Shortcuts", "Advanced"],
           "Settings opens with one row of four sections")
    let state = PanelSettingsState()
    expect(state.group == .voice, "Settings opens on Voice")

    let kinds: [SettingsStore.HotkeyKind] = ShortcutAction.all.map(\.hotkey)
    expect(ShortcutAction.all.map(\.title) == ["Dictate", "Dictate to Inbox", "Dictate + snapshot",
                                               "Record voice + frames", "Read aloud", "Draw on the screen"],
           "Shortcuts lists all six actions, got \(ShortcutAction.all.map(\.title))")
    expect(Set(kinds.map { "\($0)" }).count == 6, "each shortcut row edits a different hotkey")
    expect(ShortcutAction.all.allSatisfy { !$0.detail.isEmpty && $0.detail.count < 120 },
           "every shortcut explains what it does in one line")

    let settings = SettingsPanelController(liveProbes: false)
    let store = settings.store
    let custom = HotkeySpec(keyCode: 19, modifiers: [.maskControl, .maskShift], label: "⌃⇧2")
    store.setHotkey(.continuousCapture, custom)
    expect(store.hotkeySpec(.continuousCapture).label == "⌃⇧2", "the Shortcuts row shows the configured keys")

    var throttle = MicLevelThrottle()
    var published: [Int] = []
    for frame in 0..<50 {
        let level: Float = frame % 2 == 0 ? 0.9 : 0.1
        if let bars = throttle.accept(level, at: Double(frame) / 50) { published.append(bars) }
    }
    expect(published.count <= 16, "a 50 Hz mic publishes at most 15 times a second, got \(published.count)")
    var steady = MicLevelThrottle()
    let steadyPublishes = (0..<50).compactMap { steady.accept(0.5, at: Double($0) / 50) }
    expect(steadyPublishes == [4], "a steady voice publishes the meter once, got \(steadyPublishes)")
    expect(MicLevelThrottle.bars(for: 0) == 0 && MicLevelThrottle.bars(for: 1) == 8,
           "the meter runs from no bars to all eight")

    let mic = MicLevelMonitor()
    var changes = 0
    let watch = mic.objectWillChange.sink { changes += 1 }
    mic.show(3); mic.show(3); mic.show(5)
    expect(changes == 2 && mic.bars == 5, "the mic meter redraws only when its bar count changes")
    watch.cancel()

    let view = PanelSettingsView(store: store, mic: mic, state: state, onOpenAdvanced: { _ in }, onPairPhone: {})
    let observed = Mirror(reflecting: view).children.first { $0.label == "mic" }.map { "\(type(of: $0.value))" }
    expect(observed == "MicLevelMonitor",
           "the Settings form must not observe the mic level, so mic ticks never rebuild it (got \(observed ?? "nil"))")

    let toolbar = AnnotationToolbar()
    var recordTaps = 0
    toolbar.onRecord = { recordTaps += 1 }
    toolbar.recordShortcutLabel = "⌃⇧2"
    toolbar.prepare()
    expect(toolbar.recordTitle == "● Record" && toolbar.recordEnabled, "the draw toolbar offers Record when idle")
    toolbar.setRecording(badge: RecordingStatus.voiceAndFrames(3).badge, stoppable: true)
    expect(toolbar.recordTitle == "■ REC · 3 frames" && toolbar.recordEnabled,
           "the draw toolbar shows live frames and stops on click (got \(toolbar.recordTitle))")
    toolbar.setRecording(badge: RecordingStatus.voice.badge, stoppable: false)
    expect(toolbar.recordTitle == "● REC · voice" && !toolbar.recordEnabled,
           "a held dictation shows on the toolbar and cannot be stopped from it")
    toolbar.setRecording(badge: nil, stoppable: true)
    if let button = descendantButtons(of: toolbar.contentView).first(where: { $0.title == "● Record" }) {
        button.performClick(nil)
    }
    expect(recordTaps == 1, "Record on the toolbar reaches the continuous capture toggle")
    print("PASS: settings sections, shortcuts, mic meter isolation, draw toolbar recording status")
}

private func descendantButtons(of view: NSView?) -> [NSButton] {
    guard let view else { return [] }
    return ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { descendantButtons(of: $0) }
}
