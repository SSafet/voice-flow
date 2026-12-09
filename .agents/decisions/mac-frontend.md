# Mac frontend

## Mock 1 is the Mac frontend direction

- Decision: The Mac app follows Mock 1, "The Perfected 3 Dots": everything grows out of the three-dot pill and folds back into it, on a solid obsidian surface (`#0D0E11`, `#13151A`) with a warm amber accent (`#F0A83C`). The 920x680 nine-destination sidebar is replaced by a compact panel above the pill with two tabs (FLORA, Inbox) and three utility icons (Draw, Read aloud, Settings). Settings live in that panel as one surface.
- Why: Safet chose Mock 1 out of three mocks.
- Date: 2026-12-09
- Source: mcp:8a749d63 2026-12-09T18:31Z ("I want Mock 1 but I want the animations changed to be closer to [assets/icon_symbol_512.png] menu tray icon like the wave lines connecting the dots.")
- Applies to: `FloatingIndicator`, `ChatPanel`, `PanelRoute`, the in-panel Settings, `MenuBarManager`
- Enforced by: unenforced
- Partly checked by: `tests/workspace_ui/main.swift` (panel routes and geometry)
- Breaks if violated: the sidebar, extra tabs or the brown translucent pill come back.
- Note: relayed by the Chief thread for the voice-flow-vision board, which quoted Safet's message. The hex values come from the Mock 1 source he picked (`mocks-v2-publish/styles.css`).

## No numbered sessions, FLORA recent chats only

- Decision: "Let's remove the 1-9 sessions and just work with Flora recent chat." The pill has no session numbers, no picker and no unread ring per session, and Ctrl+Option+1-9 switching is gone. The panel's FLORA tab lists recent FLORA chats, newest first, with no MCP session rows.
- Date: 2026-12-09
- Source: mcp:8a749d63 2026-12-09T18:31Z ("Let's remove the 1-9 sessions and just work with Flora recent chat.")
- Applies to: `FloatingIndicator`, `AppDelegate` session targeting, the FLORA tab
- Enforced by: unenforced
- Partly checked by: `tests/workspace_ui/main.swift` (FLORA list shows no MCP rows)
- Breaks if violated: numbers or a session picker reappear on the pill or in the panel.
- Replaces: the July 2026 rule that session slots are nine numbered slots on Ctrl+Option+1-9.
- Open: MCP sessions still deliver pushes and asks in the backend. With the picker gone, a click on the pill while a push is unread opens the newest unread stack. Safet has not seen that rule yet.

## The dots animate as wave lines connecting them

- Decision: While Voice Flow listens, thinks or reads aloud, two smooth wave lines weave through the three dots, like the menu-bar symbol `assets/icon_symbol_512.png`. At rest the dots are quiet; the middle dot turns amber for an unread reply.
- Date: 2026-12-09
- Source: mcp:8a749d63 2026-12-09T18:31Z ("I want the animations changed to be closer to [assets/icon_symbol_512.png] menu tray icon like the wave lines connecting the dots.")
- Applies to: `WaveDotsView`, `WaveDotsModel`, the pill and the reader's transport strip
- Enforced by: `tests/wave_dots/main.swift`
- Breaks if violated: the old bouncing, equalizer or breathing dot animations come back.

## Read aloud shows 3-4 scrollable lines and skips where you click

- Decision: "implement the read aloud to show 3-4 lines of text and be able to scroll it so I can read what Im listening or stop and skip to where I care about." The reader shows the whole text in a 3-4 line viewport, follows the spoken sentence, stops following when Safet scrolls by hand, and skips to any sentence he clicks.
- Why: "Pantrella has that and Trine has it, but trine is a bit buggy."
- Date: 2026-12-09
- Source: mcp:8a749d63 2026-12-09T18:31Z ("Also implement the read aloud to show 3-4 lines of text and be able to scroll it so I can read what Im listening or stop and skip to where I care about. Pantrella has that and Trine has it, but trine is a bit buggy.")
- Applies to: `ReaderView`, `ReaderModel`, `TTSController.skipQueuedSpeech(to:)`
- Enforced by: unenforced
- Partly checked by: `tests/speech_playback/main.swift` (seek and stale-audio races)
- Breaks if violated: the viewport fights a manual scroll, a skip plays stale audio, or the text is a single line again.

## The active pill is bigger and bolder, and recording is always visible

- Decision: While Voice Flow listens, thinks or reads aloud, the pill grows from 52x18 to 84x30 with 2.4 pt wave lines, a 10.5 pt swing and dots that never shrink, driven by a square-root voice gain. Draw mode alone keeps the small pill with still coral dots, so it never looks like recording. Continuous capture shows a frame count on the pill and `REC · N frames` on the draw toolbar, whose Record button starts and stops voice + frames.
- Date: 2026-12-10
- Source: mcp:8a749d63 2026-12-10T00:00 Sofia, relayed quote ("the animation while I am talking with the three dots is too small. Make them more dynamic and visible. Make the lines a bit more, a bit thicker." and "I'm not sure if it was able to record my dictation and simultaneously create the multiple frames of screenshots while I'm drawing.")
- Applies to: `WaveDotsStyle`, `WaveDotsModel`, `FloatingIndicator`, `AnnotationToolbar`, `RecordingStatus`
- Enforced by: `tests/wave_dots/main.swift`, `tests/workspace_ui/SettingsTests.swift`, `tests/capture_routing/main.swift`
- Breaks if violated: the talking pill shrinks back to 52x18, the dots shrink while talking, or draw mode shows a moving wave with nothing recording.

## Settings open on a section switcher with Shortcuts one click away

- Decision: Settings shows one segmented row (Voice, FLORA, Shortcuts, Advanced) and only the chosen section below it. Shortcuts lists all six hotkeys with their keys and a one-line description.
- Date: 2026-12-10
- Source: mcp:8a749d63 2026-12-10T00:00 Sofia, relayed quote ("when I'm scrolling in the settings, it seems laggy. I don't see the keyboard shortcuts anywhere.")
- Applies to: `PanelSettingsView`, `PanelSettingsGroup`, `ShortcutAction`, `MicLevelMonitor`
- Enforced by: `tests/workspace_ui/SettingsTests.swift`
- Breaks if violated: shortcuts sink below the fold again, or the mic meter re-renders the whole form.
