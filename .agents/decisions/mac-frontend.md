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

- Decision: While Voice Flow listens, thinks or reads aloud, the pill grows from its resting 40x14 to 60x21 with 1.9 pt wave lines, a 7.4 pt swing and dots of 2.9 pt radius that never shrink, driven by a square-root voice gain. Draw mode alone keeps the small pill with still coral dots, so it never looks like recording. Continuous capture shows a frame count on the pill and `REC · N frames` on the draw toolbar, whose Record button starts and stops voice + frames.
- Date: 2026-12-11 (60x21), 2026-12-10 (bolder wave, visible recording)
- Source: 2026-12-11, relayed quote about the 84x30 build ("It's much better than before as size, and the transparency is fine. What I want you to do is right now, while I'm talking, I don't want it to grow as much. As it grows."); mcp:8a749d63 2026-12-10T00:00 Sofia, relayed quote ("the animation while I am talking with the three dots is too small. Make them more dynamic and visible. Make the lines a bit more, a bit thicker." and "I'm not sure if it was able to record my dictation and simultaneously create the multiple frames of screenshots while I'm drawing.")
- Replaces: the 84x30 talking pill with 2.4 pt lines, a 10.5 pt swing and 3.6 pt dots, which grew too much. The 52x18 talking pill with thin lines before it was too small to see, so stay between the two.
- Applies to: `WaveDotsStyle`, `WaveDotsModel`, `FloatingIndicator`, `AnnotationToolbar`, `RecordingStatus`
- Enforced by: `tests/wave_dots/main.swift`, `tests/workspace_ui/SettingsTests.swift`, `tests/capture_routing/main.swift`
- Breaks if violated: the talking pill stays at its resting size or grows back to 84x30, the dots shrink while talking, or draw mode shows a moving wave with nothing recording.
- Note: the resting size was 52x18 until 2026-12-11 (see "The pill is clear dark glass and the dots are energy orbs"). The frame count is 10 pt type in a 32 pt badge, so that 120 frames fit beside the dots.

## Settings open on a section switcher with Shortcuts one click away

- Decision: Settings shows one segmented row (Voice, FLORA, Shortcuts, Advanced) and only the chosen section below it. Shortcuts lists all six hotkeys with their keys and a one-line description.
- Date: 2026-12-10
- Source: mcp:8a749d63 2026-12-10T00:00 Sofia, relayed quote ("when I'm scrolling in the settings, it seems laggy. I don't see the keyboard shortcuts anywhere.")
- Applies to: `PanelSettingsView`, `PanelSettingsGroup`, `ShortcutAction`, `MicLevelMonitor`
- Enforced by: `tests/workspace_ui/SettingsTests.swift`
- Breaks if violated: shortcuts sink below the fold again, or the mic meter re-renders the whole form.

## Settings scroll in a plain ScrollView, not a grouped Form

- Decision: The panel's Settings page is a SwiftUI `ScrollView` of dark section cards (`Theme.surface`, `Theme.border`, 12 pt corners, hairline dividers), never `Form` with `.formStyle(.grouped)` or a `List`. Every Settings hosting view uses `sizingOptions = []`, so it fills the fixed panel instead of sizing itself to its content.
- Why: On macOS 27.2.1 the grouped Form in the fixed-size borderless panel scrolled past the last row and then would not scroll back up.
- Date: 2026-12-10
- Source: mcp:8a749d63 2026-12-10, relayed quote ("The scrolling is completely broken in the settings when I scroll down, and then it's making problem when trying to scroll up. It's like it's getting stuck below or scrolling past the visible line, some issue there.")
- Applies to: `PanelSettingsView`, `SettingsCard`, `SettingsPanelController.host`
- Enforced by: `tests/workspace_ui/SettingsTests.swift` (scroll-wheel events in the 440x440 panel reach the bottom and the top again, the page never grows, no collection or table view)
- Breaks if violated: a grouped Form or List comes back inside the panel, or the hosting view sizes itself to its content.
- Open: the Advanced detail pages (Dictation, Read aloud, Runtimes, Watcher, Sync) still use grouped Forms in the larger panel. Safet has not reported their scrolling.

## Long model and voice lists open a fixed-size searchable list

- Decision: The dictation Model row, and the Voice row when a provider has more than ten voices (Gemini's 30), open a 330x300 popover with a search field on top and a scrolling list below. Each row shows the name, the price a minute, a `live` (OpenRouter) or `WebSocket` (Soniox) tag and a tick on the current choice. Search matches every word against name, id, price and tag, so "streaming" finds the Nemotron streaming model and "free" finds free models. The default `openai/gpt-transcribe` stays first.
- Why: The native menu with 37 models grew taller while scrolling from the bottom-anchored panel and trapped upward scrolling.
- Date: 2026-12-10
- Source: mcp:8a749d63 2026-12-10, relayed quotes ("when I open the model picker in settings as well, when I scroll down, the list just becomes longer and I can't scroll up, like it's becoming like a fully opened list." and "I don't see any streaming model.")
- Applies to: `SearchablePicker`, `SearchablePickerList`, `SearchableChoice`, `PanelSettingsView`, `DictationSettingsView`, `VoiceSettingsView`
- Enforced by: `tests/workspace_ui/SettingsTests.swift`
- Breaks if violated: a native menu lists all models again, or the list grows with its content.

## Settings says how each dictation provider streams

- Decision: One line under the dictation Model row says how words arrive: OpenRouter "Sends pieces live while you speak · N models (WebSocket streaming is under Soniox)", Soniox "Real-time WebSocket streaming (Real-time v6)", OpenAI "Uploads whole recording on release", on-device "Runs on this Mac (no network)".
- Why: OpenRouter has no streaming endpoint, but Voice Flow sends every OpenRouter model's audio in pieces while Safet speaks; he could not tell which choice streams.
- Date: 2026-12-10
- Source: mcp:8a749d63 2026-12-10, relayed quote ("And the other thing is I don't see any streaming model.")
- Applies to: `DictationProvider.liveCaption`, `DictationProvider.liveTag`
- Enforced by: `tests/workspace_ui/SettingsTests.swift`
- Breaks if violated: the caption disappears or claims WebSocket streaming for OpenRouter.

## The pill is clear dark glass and the dots are energy orbs

- Decision: The resting pill is 40x14 (dots of 2.3 pt radius, 8.5 pt apart) and clearly see-through: the words behind it can be read through it. In pill and flash modes the capsule sits on an `NSVisualEffectView` (`.hudWindow`, behind-window blur, dark appearance) masked to the capsule and following its frame. In pill mode, at rest and active, that view is faded to 30 percent, so the sharp page shows through a hint of frost. On top: an obsidian tint at about 14 percent. The pill has no outline at rest, while active, with the frame count or as a flash receipt; only the watcher's amber ring draws one, while the watcher records. About 60 percent of the page's contrast comes through. Glass that carries text (a flash receipt, or the pill while it shows the frame count) keeps a denser backing: the material at 90 percent and the tint at about 51 percent. There is no glossy sheen: no top highlight and no bottom shade. The grown card and the reader keep their solid surfaces and borders. Each dot is an energy orb: a cached radial sprite with a hot cream core and a soft corona in the state colour (warm pearl at rest, golden amber for unread, amber or coral while active) that brightens with the voice. Each wave line has a soft halo and a thin hot filament. Orbs and lines sit on a soft dark edge, so they stay visible over a white page without making the glass denser. All `wave_dots` size and motion contracts stay as they were.
- Date: 2026-12-11 (size, clear glass, no outline), 2026-12-10 (glass and orbs)
- Source: 2026-12-11, relayed quote with a screenshot of the resting pill over a dark page of text ("trasparencyyyy and make it smaller"); 2026-12-11, relayed quote about that build ("the transparency is fine" and "we can probably ditch the outline, can't we, of the pill"); mcp:8a749d63 2026-12-10, relayed quote ("Also make the background of the three dots like glass. And the dots themselves should give the feeling of energy balls.")
- Replaces: the 52x18 resting pill on the full `.hudWindow` material with a tint at about 41 percent. That material hides everything behind a pill this small: its 30 pt blur is wider than the pill, and it lays a 40 percent grey fill over the blur. Also the light rim (0.75 pt white at about 24 percent) around the pill and the flash.
- Applies to: `PillGlassView`, `FloatingIndicator`, `EnergyOrb`, `WaveDotsView`
- Enforced by: `tests/wave_dots/main.swift` (40x14 at rest, how much of the page shows through the pill and the flash, glass follows 40x14, 60x21, 92x21 and the flash, hides for the grown card; no outline except the watcher ring; orbs, dark edges, coronas, halos and filaments)
- Breaks if violated: the pill hides the text behind it, goes back to a flat opaque capsule or to 52x18, gets a rim again, the dots vanish over a white page, or they turn into flat circles.
- Note: offscreen proofs cannot capture the window server's blur, so `tests/frontend_proof` renders the app's real glass layers with Core Animation over a drawn page and points the material's backdrop at that page. The `pill-page-*` shots are the ones to judge the glass by.
- Note: the first version also laid a top-to-bottom sheen gradient (a bright top highlight and a dark bottom shade) over the glass. The sheen was removed at the user's request on 2026-12-10 ("can you remove shiny effect from it", about the flash receipt). The pill and flash modes drew it on the shared capsule layer; neither does now. The grown card and the reader hide that layer, so they never showed it.

## Voice Flow never stays frontmost; it returns focus to the previous app

- Decision: Voice Flow is a menu-bar accessory. It takes activation only when Safet opens the panel on purpose (pill click, menu, Settings) or answers an alert, and it gives activation back to the app that was in front as soon as that window closes: by Escape, by a second pill click, by Close, or when a reading starts. A click in another app activates that app; if the click went to no app, such as the menu bar, Voice Flow still gives activation back. The pill, its flash receipts, the grown card and the reader never take the keyboard; only the card's reply composer does while it is open. Draw mode takes the keyboard for its tools, and marks left on screen never do. A dictation pastes only when its app is in front and no Voice Flow window holds the keyboard.
- Why: After the panel hid, Voice Flow stayed the active app, so typing went nowhere and Safet had to click several times before an app took his input. A key Voice Flow panel also took the ⌘V of a dictation, so the paste into T3 Code was "not taken" and only copied.
- Date: 2026-12-10
- Source: 2026-12-10, quote relayed to the fix agent, with a screenshot of the flash "Could not paste into T3 Code (Nightly)" ("Also triggering voiceflow and then clicking anywhere requires multiple clicks to get focus and actually for the app to receive any")
- Applies to: `ChatPanel.hide`, `Desktop.takeFocus`, `Desktop.returnFocus`, `FocusHandback`, `KeyablePanel.takesKeyboard`, `FloatingIndicator`, `AnnotationPanel`, `Paster`
- Enforced by: `tests/desktop_isolation/main.swift` (the handback decision, and every source that activates Voice Flow also gives focus back), `tests/wave_dots/main.swift` (the pill never takes the keyboard outside its composer), `tests/workspace_ui/FocusTests.swift` (the panel stays typable, marks never take the keyboard)
- Breaks if violated: Voice Flow stays frontmost with nothing on screen, clicks elsewhere need several tries, or dictations are copied instead of pasted.
- Open: the physical click sequence (open from the pill, close with a second click or Escape, type in the previous app at once, dictate into it) is not covered by the unit gate and needs a real-click check.
- Note: on 2026-12-10 a click on the panel's gear closed the panel ("Now I can't click the gear icon, the panel hides"). The click-outside monitor treated every mouse-down it saw as a click outside. It now closes the panel only for a click beyond the panel's frame (`ChatPanel.globalMouseDown`, checked by `tests/workspace_ui/FocusTests.swift`), and app.log names the path of each hide (`chat panel: hide() reason=...`).
