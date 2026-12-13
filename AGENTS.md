# Voice Flow

A native macOS menu-bar app for **voice dictation**, **text-to-speech**, and an
**on-device screen agent**. The UI is hand-built AppKit (with a couple of SwiftUI
windows). Dictation sends each recording to OpenRouter in pieces cut at pauses while
the user speaks (Soniox, which streams, and OpenAI are options in Settings); the optional on-device models run
in a bundled Python backend driven over a subprocess pipe. How a dictation is
recorded, sent, pasted and recovered: docs/architecture/dictation.md (read before
changing capture, transcription or paste).

## Conventions

- **Minimal, surgical edits.** This is a personal daily-use app; scope changes
  tightly and avoid touching unrelated subsystems (dictation capture, the agent
  loop, hotkeys, permissions).
- All UI is dark (`Theme` palette). Prefer the existing `Theme.*` colors and
  reuse `HoverCardView` / `FlippedView` for lists.
- `TTSController`, `TTSRequest`, voices/presets are the single TTS engine — drive
  it through `ChatPanel`'s TTS passthroughs, not by duplicating controls.

## Read aloud

`TTSController` speaks one sentence at a time through a `SpeechSource`.
`SpeechRouter` (`swift/SpeechStream.swift`) sends each `SpeechLine` to the
provider that the line carries. A reading takes its provider, model and voice
from the settings when it starts, and keeps them until it ends.

- **OpenAI** (`SpeechStream`) keeps one warm Realtime WebSocket. The model is
  the speech system agent's model, and the voice is `tts_voice`. `SpeechPrompt`
  gives the model a role prompt and examples, so that it reads the text and
  does not answer it.
- **OpenRouter** (`OpenRouterSpeech`, `swift/OpenRouterSpeech.swift`,
  catalog in `swift/OpenRouterSpeechCatalog.swift`) posts each line to
  OpenRouter's `POST /api/v1/audio/speech` with `response_format: pcm` and
  `stream_format: audio`. `PCMStreamNormalizer` parses `Content-Type` / WAV
  headers and resamples any non-24 kHz, stereo, or big-endian stream cleanly to
  canonical 24 kHz mono s16le PCM. The text goes in `input`; `instructions` is
  sent only for models that advertise style support (such as Gemini, Qwen, and
  Fish), and empty `voice` is omitted for prompt-driven models. `warm` sends an
  authenticated `GET /api/v1/key` to open the HTTPS connection. The chosen
  model is `gemini_speech_model` (key kept for settings compatibility),
  per-model voices persist in `openrouter_speech_voices` (mirrored to
  `gemini_speech_voice`; local phone sync sends those keys only for
  `google/gemini*` models so Android stays on a supported model), and the key
  is `agent_api_key`.
  Up to `SpeechProvider.parallelLines` (3) sentences generate at once, and
  `SpeechSentencer.splitLongLead` splits overlong opening sentences at an early
  clause break so first audio arrives sooner while the rest generates in
  parallel. `app.log` records each sentence's first-audio and whole time
  (`tts: sentence k/n …`). In QA builds, `VOICE_FLOW_QA_OPENROUTER_SPEECH_URL`
  replaces the API base URL (`https://openrouter.ai/api/v1`).

Both providers share `tts_speed` and `tts_instructions`. Speed is the local
playback rate in `SpeechOutput`, bypassing `AVAudioUnitTimePitch` at `1.0×`
for bit-exact clean audio and applying anti-clipping headroom + de-click ramps
when time-stretching or streaming. A voice that the chosen model does not have
falls back to that model's chosen voice (`TTSRequest.normalized`). The panel's
Settings → Voice → Read aloud card holds the provider, searchable OpenRouter
model picker (cached 24 h from `/api/v1/audio/speech/models` + pricing, tagged
`fast` for low-latency models), per-model voice with a Preview button, speed
(0.05× steps so `1.0×` is exact, click readout to reset), and style (when
supported by the chosen model). `SpeechProvider` (`swift/SpeechProviders.swift`)
and `OpenRouterSpeechCatalog` list the models, prices and voices. Failure
messages name the provider, and a key failure names the service that issued
the key (`SpeechFailure.message`). The proof is `--unit --only speech_playback`,
which runs both providers against loopback fakes.

## Build & run

```bash
uv sync                 # once — creates .venv with the Python backend deps
./install.sh            # compiles swift/*.swift → "/Applications/Voice Flow.app", codesigns
./install.sh --relaunch # same, then restarts a running Voice Flow on the new build
open "/Applications/Voice Flow.app"
./uninstall.sh          # remove
./scripts/test-agent-harness.sh --unit     # deterministic compile + unit/contracts
./scripts/test-agent-harness.sh --unit --only inbox  # fast single-suite check (no gate evidence)
./scripts/test-agent-harness.sh --live     # plus real Codex + pinned OpenCode smoke
./scripts/test-agent-harness.sh --e2e      # plus isolated signed-app computer QA
```

`install.sh` compiles every file in `swift/` into one binary and prefers a stable
**Developer ID** signing identity so macOS keeps TCC / Keychain grants across
rebuilds (falls back to ad-hoc, which resets permissions each build). It
builds and signs a staging bundle next to the destination and swaps it in
with two renames, so a running app is never killed (it keeps the previous
build until relaunched) and a failed build leaves the installed app intact.

`--nightly` adds a two-hour three-agent soak. `--release` runs the complete
gate plus the four-hour soak and emits audited evidence for every ID in
`tests/capabilities.json` through `tests/test_registry.json`.
Full-gate evidence requires successful execution receipts and an unchanged
source fingerprint. See `tests/README.md` for targeted checks and evidence semantics.

## Dual-runtime Assistant harness

Voice Flow owns the Assistant contract and canonical transcript. Each
conversation can select **Codex** or **OpenCode** between turns; Settings sets
only the default for new conversations. Codex remains a first-class rollback
path. A legacy `codexThreadId` expands into a dirty Codex runtime binding, so
the next turn safely reseeds from canonical history without losing rollback
readability.

OpenCode 1.17.11 is checksum-pinned in `runtime/opencode/versions.json`, copied
into the signed app, and run as one supervised `--pure` loopback server per
trust profile. Its XDG roots are isolated under the Voice Flow config root,
auto-update/sharing/subagents are disabled, concurrent cold starts coalesce,
and stop/cancel terminates the process tree. Long-lived provider credentials
stay in Keychain: a rotating loopback model-gateway token is all OpenCode sees.
The pinned tool SDK and Zod are bundled as a verified, architecture-independent
asset. Generated config trees link to a shared extracted copy before OpenCode
loads tools; first turns do not depend on npm downloads. See
`runtime/opencode/README.md` for provenance and reproduction.

Assistant folders remain canonical for persona, bounded `memory/core.md` and
`memory/ledger.md`, and selected `skills/<name>/SKILL.md`. Voice Flow projects
only selected skills and five narrow first-party tools into OpenCode:
`voiceflow_computer`, `voiceflow_context`, `voiceflow_overlay`,
`voiceflow_user`, and `voiceflow_memory`. These tools use a private rotating
capability endpoint and never enter the public MCP session registry. External
integrations remain deny-by-default MCP selections.

The **Agents** surface owns durable background work. Jobs, runs, leases,
heartbeats, retries, trigger idempotency, concurrency keys, budgets, maximum
runtime, cancellation, and visible blocked/failure results live in
`agent-jobs.sqlite`. Initial caps are three global agents, three OpenCode runs,
two Codex runs, and one active run per conversation/concurrency key.
Settings and each OpenCode automation use the same searchable, cached
OpenRouter model catalog. The user chooses a model and budget; Voice Flow reads
that model's context/output limits from the provider catalog and writes them
into OpenCode's private custom-provider config automatically.

Quick type-check without installing:

```bash
swiftc swift/*.swift -framework Cocoa -framework AVFoundation -framework CoreGraphics \
  -framework ApplicationServices -framework Accelerate -framework Security \
  -framework ScreenCaptureKit -sdk "$(xcrun --show-sdk-path)" -O -suppress-warnings -o /tmp/vf
```

## Runtimes

Three runtimes answer assistant turns and automations (`AgentRuntimeKind`):
**Codex** (ChatGPT subscription, over ACP: one long-lived pinned
`codex-acp` adapter under Node per owner — the assistant and the automations
executor — which runs the standalone Codex CLI's app-server and ends on quit;
see `runtime/codex-acp/README.md`. The continuity router and speech cleanup
still run their own one-shot `codex exec`), **Claude
Code** (Claude subscription; `claude -p` per turn, sessions resumed by id,
model from `claude_code_model`, effort from the shared ladder, permission
mode from the trust profile: observe → plan, workspace → acceptEdits,
unattended → bypassPermissions), and **OpenCode** (OpenRouter key, kernel
sandbox below). Codex and Claude Code rely on their CLIs' own sandboxes and
permission systems, like Codex always has; their CLIs must be signed in
(`codex login`, `claude` → /login) — Settings → Assistant shows the state.
All three runtimes get the same Voice Flow tools (`AgentToolCatalog`), so the
assistant can draw on the live screen. OpenCode loads them as projected tool
files. Codex (ACP `session/new`) and Claude Code (`--mcp-config`) reach them
as the private `voiceflow` HTTP MCP server at `/internal/mcp` on
`AgentToolServer`, with the server bearer and a per-session capability that
authorizes calls only while a turn runs. Codex selects one of four permission
profiles per turn from the trust profile and the dial. It allows its own
voiceflow tool calls without asking and sends every other approval to
`AgentPermissionBroker`. A foreground drawing makes its owner the active
overlay session, so it is visible at once.

Agent containment (the kernel sandbox, egress proxy, app-side OpenCode updates and the dial): docs/architecture/agent-containment.md (read before changing containment).

## Data workspace (VF-64)

Data sources, automations and assistants live under the panel's Settings →
Advanced (`AdvancedSurface` in `swift/PanelRoute.swift`), each as its own page
with Back to Settings.

`DataSourceStore` / `SourceCollector` own a separate local registry and immutable
copies (`sources-registry.json`, `source-collection-status.json`,
`source-snapshots/`). Do not put user configuration under `sources/`: install.sh
owns and replaces that directory. Collection runs independently of the desktop
watcher: public HTTP websites, local text folders, EML/mbox exported-email folders,
and read projections of existing Voice Flow stores. Failed refreshes preserve the
last successful snapshot; skipped/limited content is visible.

`SourcesView` owns connection, inspection/history, source guidance, and recovery.
Assistant definitions and automation jobs persist explicit `selectedSourceIDs`
and `sourceAccessMode`. New automation forms copy the assistant selection once;
subsequent assistant changes never widen saved jobs. `AgentSourceContext` freezes
selected data and authored guidance for each turn. Missing sources fail visibly.

`reviewCopies` uses `SourceReviewRuntime`, an app-owned OpenRouter model request
through ModelGateway. No Codex/OpenCode process or action tools are started in
this mode. Normal mode retains existing runtime permissions; selecting a source
alone is not a security boundary. Source-review turns dirty runtime bindings so
returning to the normal runtime reseeds canonical history.

Design and proof map: `design/vf64/implementation-and-proof.md`.

## Primary surface: the ChatPanel

Mac frontend decisions (Mock 1, no numbered sessions, wave-dots, the reader):
`.agents/decisions/mac-frontend.md` (read before changing the pill, panel or
read aloud).

The main window is **`ChatPanel`** (`swift/Panel.swift`), a borderless panel
that grows out of the pill (`FloatingIndicator`). `PanelRoute`
(`swift/PanelRoute.swift`) is the only navigation: `floraList`,
`floraThread`, `inbox`, `settings`, `readAloud` and `advanced(...)`, with one
size table (compact for the list, Inbox, Settings and Read aloud, larger for a
thread and the Advanced pages). The top bar shows two tabs (FLORA, Inbox) and
three icons (Draw, Read aloud, Settings) plus Close; sub-pages show `‹ Back`
and a title.

- **FLORA** lists recent FLORA conversations, newest first, unread rows
  bright, with `+ New chat`. MCP sessions never appear here. A row opens the
  flat thread view from `AgentsView` with the session bar composer (access
  mode, attach, mic, snap; runtime, model, effort, Send/Stop). Model choices
  are per runtime: `codex_model`, `claude_code_model` (aliases resolved by
  `ClaudeModelCatalog` into `claude-models.json`), `agent_model`
  (OpenRouter). The composer's pick is stored on the conversation
  (`preferredModels`); the Settings value is the default.
- **Inbox** shows dictation history (`DictationsView`, `swift/UI.swift`) with
  All / Kept / Failed / No words chips. A row click copies its text. A row whose
  audio is still there offers Play and Send again on hover. Recordings that were
  never delivered (`PendingAudioStore`) are pinned on top with Play, Send
  again and Discard.
- **Settings** is the single settings surface (the menu bar's `Settings…`
  opens it): Dictation, Read aloud, FLORA, Shortcuts & Phone Sync, and an
  Advanced list (assistants and system agents, automations, data sources,
  next queue, runtimes, watcher, sync). The SYSTEM agents (continuity router,
  speech cleanup, speech; `SystemAgentStore`, `swift/SystemAgents.swift`)
  keep editable model, reasoning and leading brief, resolved at call time,
  with **Test now** per row.
- **Read aloud** is the paste-and-play `TTSView`; playback shows in the
  reader on the pill.

`AgentsView.refresh()` memoizes on identical row inputs, and an open thread
keeps its message rows across rebuilds (`threadRowCache`). Behavioral proof
lives in `tests/workspace_ui/`; run it with `--unit --only workspace_ui`.
Offscreen renders of the real views: `./scripts/render-frontend-proof.sh <dir>`.

## Hotkey-driven agent flows (no panel required)

The agent is meant to be driven by hotkeys, with the ChatPanel closed:

- **Dictate** (hold): voice → transcript. With a concrete assistant/session
  conversation visibly open, it goes there; otherwise it pastes into the app
  that owned focus when capture began.
- **Toggle Dictate to Inbox** (double-press): the same Dictate pipeline with
  external delivery disabled, so the result is kept in Dictations/Inbox.
- **Dictate + snapshot** (hold): Dictate plus one screenshot frozen at hotkey
  release. Outside a conversation it pastes the words, then the image.
- **Draw while dictating**: the Annotate keys join a running dictation, and the
  words arrive with the marked-up screenshot.
- **Continuous dictate + snapshots** (toggle): records the mic continuously
  and buffers deduped screenshots (`CaptureScheduler`, plus a forced shot
  whenever annotate mode ends); on stop, everything becomes a **capture
  bundle** on disk (`CaptureStore`, see below) and follows the same contextual
  route.
- Overlapping bindings: the Dictate hold is exactly its keys
  (`HotkeyManager.cancelsOnOtherKeys`). Any other key or added modifier while
  it is down (`Control+Shift` → `Control+Shift+1`, or another app's
  `Control+Shift+Command+4`) makes it a shortcut, whatever the elapsed time:
  a hold under 2 s is discarded silently (no paste, Inbox entry or flash), a
  longer one ends and keeps its words in the Inbox only
  (`CaptureHoldPolicy.afterOtherKey`). Lifting the extra modifier does not
  start a new dictation until the keys are let go. The draw keys are the
  exception: under 0.6 s they are the draw chord, later they join the
  dictation. In draw mode keys are drawing tools, so only a key within 0.6 s
  of the press discards it (`HotkeyPrecedence` / `HotkeyManager.onCancel`).
- Routing is capability-first: `CaptureRun` (`swift/CaptureRouting.swift`)
  freezes a UUID, visible conversation, pending interaction, and explicit
  paste target when capture begins. Screenshot/transcription callbacks join by
  UUID, so later UI/session/app changes cannot reroute an earlier result.
- A plain Dictate whose leading wake name resolves to FLORA runs a bounded
  binary continuity preflight (`AssistantContinuityClassifier`): reuse only
  the current FLORA conversation or create a fresh one, never select history.
  A conversation an automation owns (each run resumes that thread) or one the
  user completed is ineligible for an ambient wake turn — `acceptsWakeTurns`
  is false, so the preflight returns *new* without a model call. Typing into
  an open thread stays explicit and still goes there.
  FLORA then appears as the stable local `assistant:flora` picker session.
  Closed-panel turns show only working/new-message receipts and unread state;
  the prompt and reply grow only after the user explicitly selects FLORA.
- **The pill IS the whole surface**. `FloatingIndicator` is a 40×14 clear dark
  glass pill (`PillGlassView`: the page behind stays readable through it, a flash
  receipt or the frame count gets a denser backing; no outline, only the watcher's amber ring) whose three energy-orb dots are a `WaveDotsView` (`swift/WaveDots.swift`): quiet
  at rest, the middle dot amber while anything is unread, and two bold wave
  lines weaving through the dots while listening, drawing while recording,
  thinking or speaking. Then the pill eases out to 60×21
  (`WaveDotsStyle.pillActive`); the mic level comes from `AudioRecorder.level`
  through a square-root voice gain. Draw mode with nothing recording keeps the
  small pill with still coral dots (`.marking`). While continuous capture runs
  the pill also shows a coral frame count (`RecordingStatus`), and the draw
  toolbar shows Record / `REC · N frames`, which starts or stops voice + frames. Its modes are `pill`, `flash` (one-line receipts,
  `flashMessage`), `grown` (`showGrown`: a push stack or a FLORA preview with
  title, text, ask hint and speaker/trash/✕) and `reader` (below). There are
  no numbered sessions. Pushes queue **per session** (`sessionPushes`; each
  `SessionPush` carries a `seen`/`spoken`/`done` cursor; a stack holds ≤8
  active pushes, the thread is capped at 40; calls with no `Mcp-Session-Id`
  fold into a shared "anonymous" session; identical re-sends collapse) and
  never take the screen on arrival: the user gets a one-line receipt and the
  amber dot. A click on the pill while a push is unread grows the newest
  unread stack; otherwise it toggles the panel. Audio never auto-plays; the
  grown card's speaker reads its stack aloud. ✕ closes and keeps (asks stay
  pending), trash consumes the stack (`markStackDone`) and disconnects the
  session.
- **The reader** (`ReaderView`, `ReaderModel` in `swift/Reader.swift`) is the
  one read-aloud surface for every source (FLORA replies, read-selection, the
  panel's Read aloud, push stacks, the HTTP API). It grows up from the pill,
  shows the whole text in a 1-4 line viewport with the spoken sentence bright,
  follows the voice until the user scrolls by hand (then a **Current** button
  returns), and skips to any clicked sentence. Its strip holds the wave dots,
  the title, Pause/Resume, `− 1.1x +` (0.1x steps, persists `tts_speed`) and
  Stop. It stays up while playing or paused and folds back when the reading
  ends. Proof: `--unit --only reader` and `--unit --only speech_playback`.
- With voice replies on (speaker toggle), `AgentReplySpeaker` (`swift/TTS.swift`)
  cuts the streaming reply at sentence boundaries into
  `TTSController.beginLiveSpeech/feedLiveSpeech/endLiveSpeech`, so speech starts
  before the reply finishes. A press of the read-aloud hotkey pauses speech, a hold stops it;
  starting any recording barges in and silences playback.
- Escape commits a pending annotation text note, then exits annotate mode; it
  stays the panic button while the agent is acting.

Annotate mode key map (tools, colours, size dial, undo, text notes, persistence): docs/architecture/annotation-keys.md (read before changing annotate mode).

## MCP server — Voice Flow as Claude Code's interaction layer

`LocalAPIServer` (port 8792) also serves **MCP over Streamable HTTP** at
`http://127.0.0.1:8792/mcp` (`MCPServer` in `swift/MCP.swift`; registered once
via `claude mcp add -s user -t http voice-flow http://127.0.0.1:8792/mcp` —
Settings → Assistant shows connection status and copies that command;
`MCPServer.lastActivity` tracks the most recent client request).
Codex registers the same server with `codex mcp add voice-flow --url http://127.0.0.1:8792/mcp` (syntax checked 2026-11-19).
Tool handlers live in `AppDelegate.handleMCPTool` (`App.swift`); they run on
background HTTP threads and hop to main for UI.

**Sessions**: each Claude Code or Codex instance gets an `Mcp-Session-Id` on
initialize (`MCPSessionRegistry` in `MCP.swift`), but **connecting is not
engaging**: a session stays invisible (no unread dot, not
voice-target-eligible) until its first user-facing tool call —
`report_to_user`, `wait_for_message`, or an overlay tool
(`engagingMCPTools` in `App.swift`; `MCPSession.engaged`). First engagement
claims the voice target only when no engaged session holds it — an active
target is never stolen. Sessions name themselves via `set_session_name`
(silent, no UI; server instructions + a one-time nudge on the first
*engaging* tool result push Claude or Codex to call it; unnamed sessions show as
"Claude #N"). `DELETE /mcp` closes one; sessions silent for 2 h are pruned
as ghosts (a live one self-heals — its next request is re-adopted by
`touch()`). **Unread messages outlive everything**: a session that ends or
expires with active (not-done) pushes stays readable as a ghost stack (sticky label kept from when it was alive, else derived from
its newest push), and stacks persist in `pushes.json` across app restarts;
the 60 s sweep never deletes an unread, pending, or connected stack — it
drops empty queues, prunes orphan overlays/labels, re-targets off dead
entries, and repaints the unread dot. Fully-consumed
disconnected stacks (every push done) are history and
are bounded to the newest 40 (`pruneConsumedHistory`); the sweep rewrites
`pushes.json` only when it actually dropped something.
Capture hotkeys feed only the
**visibly open conversation** (`ChatPanel.conversationFocus`, or the grown
pill's concrete push session). `AppDelegate.targetSessionId` (set by
`setTargetSession` when a stack grows or a session first engages) decides
whose overlays render; it does not route a capture by itself. The current
FLORA conversation is addressed as `assistant:<slug>` without entering
`MCPSessionRegistry`, `sessionPushes`, the MCP inbox, or overlay ownership;
its transcript and unread cursor stay in `AssistantHistoryStore`.
**Overlays
are session-scoped** (`"session"` field, stamped by the tools): only the
active session's elements render; a background session's overlay triggers
a transient note instead of drawing over the user. The inbox is per-session
(`InboxMessage.session`; nil = any session may drain it), and ask bubbles
are labeled with the asking session when several are connected. 14 tools
in three groups (plus `set_session_name` above):

**Talking with the user**
- `report_to_user` — the ONE messaging tool: `summary` + `details`
  (schema-required context), optional `question` which **blocks** until the
  human answers (`PendingInteraction` semaphore; the unified capture delivery
  path and `sendTypedMessage` route the answer to it; timeout up
  to 4 h). Reply modes: Dictate, Dictate + snapshot, typing, or a whole
  continuous-capture demonstration.
- `check_messages` / `wait_for_message` — the async path. A contextual capture
  routed to a session is delivered live to a listening target (parked in `wait_for_message`),
  otherwise **queued in the target session's `MessageInbox`**
  (`swift/Inbox.swift`, `inbox.json`) and surfaced by the piggyback nudge
  on its next *voice-flow* call. The reply channel agents are steered to —
  mid-task or after their turn ends — is backgrounding `vf listen --attach
  <session-id>` (the `communicate-with-user` skill's script — that script is not installed on this Mac, checked 2026-11-19; `wait_for_message` is the working fallback): the task
  completes with the user's words and re-invokes the agent.
- `get_latest_capture` / `list_captures` / `get_recent_dictations`,
  `take_screenshot` (fixed ≤1440-px geometry via `CaptureStore.shotGeometry`,
  includes the cursor position in image space).

**Showing the user — file-backed overlays (`swift/Overlay.swift`)**
Every on-screen element is a live JSON file in
`~/.config/voice-flow/overlays/` (schema written to `_schema.md` there).
`OverlayManager` polls at 0.5 s and re-renders on any change, so MCP tools
and direct file edits are equivalent; deleting a file (or the panel's ✕)
removes the element. Types: `guide` (step list, done/active/pending),
`panel` (heading/text/code/bullets blocks), `annotations` (circle, arrow,
label, rect, line — click-through, coordinates in take_screenshot pixels).
Tools: `show_guide` / `update_guide` / `show_panel` / `annotate_screen` /
`clear_annotations` / `remove_overlay` / `list_overlays`.

**Voice** is on demand only: the user plays any agent message aloud by
re-selecting the session or via the speaker icon (there is no agent-side
auto-play tool; `speak` was folded into `report_to_user`).

## Capture bundles (`~/.config/voice-flow/captures/<id>/`)

A continuous capture writes every deduped frame live via `CaptureStore`
(`swift/Capture.swift`): `frames/frame-NN-tXXXs.jpg`, then `transcript.md` +
`meta.json` when transcription lands (bundles pruned to 40; ad-hoc shots in
`captures/shots/`). On continuous-capture end the bundle follows its frozen
contextual route. Claude Code or Codex can also pull bundles through the MCP tools.

## Workflow watcher (`~/.config/voice-flow/watcher/`)

The ambient watcher (pill right-click toggle, or Settings → Advanced →
Workflow watcher: interval / idle pause / retention sliders + review actions; `WorkflowWatcher` in `swift/Watcher.swift`, `watcher_*` settings; a
faint amber pill ring shows while it records) ticks every 5 s (configurable)
while the user is active (input within the last 90 s, screen unlocked): one
metadata line — frontmost app, window title, browser-tab URL
(per-browser AppleScript; needs the one-time Automation grant) — appended to
`<yyyy-mm-dd>/activity.jsonl`, plus a deduped ≤1568-px screenshot, plus — when
a body camera is picked in Settings → Watcher (`watcher_camera_id`,
`CameraGrabber`) — a motion-deduped ≤960-px `cam-*.jpg` of the user. Day
folders are pruned to the newest 30. A LaunchAgent
(`~/Library/LaunchAgents/com.voiceflow.watcher-analyze.plist`, 21:37 nightly)
runs headless Claude Code (`claude -p`, under `sandbox-exec`) against `watcher/ANALYZE.md`, which aggregates the
log by script (never raw into context), maintains the observations ledger
(`ledger.md`, patterns suggested only after 3+ sightings on 2+ days), writes
`reviews/<day>.md`, and surfaces suggestions via the MCP overlay tools. The
user-level `/screenwatch` skill (`~/.claude/skills/screenwatch/` and
`~/.codex/skills/screenwatch/`) is the on-demand analyze/optimize/status
version. The out-of-app pieces — the
LaunchAgent plist, `ANALYZE.md` + its `.claude/settings.json` tool grants, and
the `/screenwatch` skill — are vendored in the repo's `watcher/` directory and
deployed by `install.sh` (see `watcher/README.md`); edit them there, the
deployed copies are build outputs.

## Persistent data (`~/.config/voice-flow/`)

Opt-in Atika metadata sync lives in `CloudSync*.swift` and Android's `Cloud*`
modules. Settings → Sync selects cloud or LAN transport; selecting cloud pauses
LAN sync. Dedicated typed DTOs carry pasted/kept Inbox text, settled Assistant
messages with parent links, vocabulary, model ID and cleanup preference. Never
reuse the LAN/provider-key payload or native runtime encoders for cloud data.
Cloud arrival does not start an agent. Continuing one selected cloud branch
creates a fresh local conversation without runtime IDs, grants or jobs.

The macOS `cloud-sync.sqlite` stores partitioned portable records, immutable
outbox operations, conflicts and a transactional cursor. `cloud-sync-intents/`
closes the native JSON/SQLite save gap; `cloud-sync-backups/` retains original
imports and identity maps; `cloud-sync-review/` retains unsupported records.
Refresh credentials have a separate Keychain service. Preserve source ownership
across account switches and keep UI eviction separate from explicit tombstones.
Proof and exact scope: `design/cloud-sync/implementation-and-proof.md`.
The deterministic checks are `--unit --only cloud_sync` and
`--unit --only cloud_sync_bridge`; the actual Atika HTTP fixture is a separate
synthetic integration check documented in that proof file.

- `settings.json` — `UserSettings` (hotkeys, read-aloud provider, voices, model, speed and instructions, agent model, …).
- `annotations.json` — versioned annotation marks and text drafts for crash recovery.
- `pending-audio/` — every recording until its words are delivered (`PendingAudioStore`).
- `kept-audio/` — delivered recordings and those without speech, for `keep_audio_days` (30) days (`KeptAudioStore`). Never synced.
- `dictations.json` — dictation history (`[HistoryEntry]`, JSON), written by
  `DictationsView` on each new dictation (60 rows at a time; the newest 200 are stored, and every older row whose audio is still kept). An unreadable file is renamed to `dictations.unreadable-<time>.json`. Survives restarts.
- `messages.json` — every agent push (`[AgentMessageEntry]`: time, session,
  text, isAsk), written by `MessagesView` (same caps). Write-only archive — no
  tab renders it.
- `assistant-sessions.json` — versioned in-app Assistant conversations: ordered
  user/assistant/note messages, per-runtime bindings/cursors, preferred runtime,
  titles, and turn state. Restored on launch so Assistant sessions remain selectable/resumable;
  the first upgraded launch imports only Codex rollouts carrying Voice Flow's
  explicit Assistant preamble and removes empty scaffold drafts.
- `pushes.json` — the live per-session push stacks (`sessionPushes`), saved on
  every mutation so unread messages survive app restarts as ghost entries.
- `inbox.json` — queued contextual-capture messages for Claude or Codex (`MessageInbox`).
- `system-agents.json` — per-agent overrides for the three system agents
  (`SystemAgentStore`); only what differs from the shipped default is written,
  and the file is re-read on change, so a hand edit works like the panel.
- `overlays/*.json` — live on-screen elements (`OverlayManager`); `_schema.md` documents the format.
- `queue/queue.json` — the **next queue** (`NextQueue`, `swift/Queue.swift`): the
  user's small "what's next" list, rendered as a `system`-flagged overlay panel
  that resurfaces briefly at transition moments (app-switch burst, idle-return,
  content change, slow clock; positions rotate top-right/center/left). When the
  queue is empty it nudges once per sitting ("Empty — what's next?", up for
  `show_seconds`, then gone on its own); only the explicit menu "show" keeps
  the Empty panel up. The file is the API — FLORA (codex: direct
  edit via writable root; OpenCode: `voiceflow_queue` tool), Claude sessions,
  and the user edit it directly; `queue/_schema.md` documents it, and
  `queue/config.json` overrides the surfacing tunables. Never auto-populate it:
  the user plans it himself. Settings → Assistant toggle (`queue_enabled`);
  ✕ on a filled panel backs off 10 min; the Empty nudge, closed or timed
  out, stays down for the rest of that sitting — it returns only after the
  user has been away ≥ `idle_resume_minutes` (or on relaunch), never on the
  30-min clock (`emptyNagSuppressed`; the log showed 315 dismissals of the
  old persistent panel against two fills in a month). The whole feature is a side-attachment —
  delete `swift/Queue.swift` plus ~20 wiring lines to remove it.
- `watcher/` — ambient workflow log (`WorkflowWatcher`): per-day `activity.jsonl` + deduped frames, plus `ANALYZE.md` / `ledger.md` / `reviews/` for the nightly review.
- `agent-jobs.sqlite` — durable agent jobs, runs, leases, retries, costs, and trigger dedupe.
- `agent-security.jsonl` — redacted permission/security decisions for private agent tools.
- `runtime/opencode/<trust-profile>/` — generated private config/XDG roots and bounded runtime logs; never provider credentials.
- `app.log` — `vflog` output.
- Soniox, OpenAI and OpenRouter (agent) API keys live in the **Keychain** (`KeychainStore`, one account per `APIKeyAccount`), not on disk.

Module map: docs/architecture/module-map.md (read before cross-module changes).
