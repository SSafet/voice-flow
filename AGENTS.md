# Voice Flow

A native macOS menu-bar app for **voice dictation**, **text-to-speech**, and an
**on-device screen agent**. The UI is hand-built AppKit (with a couple of SwiftUI
windows). Dictation sends each recording to OpenRouter on release (Soniox, which
streams while the user speaks, and OpenAI are options in Settings); the optional on-device models run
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
- **Gemini (OpenRouter)** (`OpenRouterSpeech`, `swift/OpenRouterSpeech.swift`)
  posts each line to OpenRouter's `POST /api/v1/audio/speech` with
  `response_format: pcm` and `stream_format: audio`. It plays the raw 16-bit
  little-endian 24 kHz mono PCM as it arrives. The text goes in `input`, which
  Gemini reads word for word. The style goes in `instructions`, which OpenRouter
  sends to Gemini as `speech_metadata.style`, so the style is never spoken.
  `warm` sends an authenticated `GET /api/v1/key` to open the HTTPS connection.
  The model is `gemini_speech_model`, and the voice is `gemini_speech_voice`.
  The key is the OpenRouter key (`agent_api_key`), which the Assistant and
  dictation also use. In QA builds, `VOICE_FLOW_QA_OPENROUTER_SPEECH_URL`
  replaces the API base URL (`https://openrouter.ai/api/v1`).

Both providers share `tts_speed` and `tts_instructions`. Speed is the local
playback rate in `SpeechOutput`, so it costs nothing. A voice that the chosen
provider does not have falls back to that provider's chosen voice
(`TTSRequest.normalized`). Settings → Voice holds the provider, the key, the
model with its price per minute, the voice with a Preview button, the speed
and the style. `SpeechProvider` (`swift/SpeechProviders.swift`) lists the
models, prices and voices. Failure messages name the provider, and a key
failure names the service that issued the key (`SpeechFailure.message`). The proof is `--unit --only speech_playback`, which
runs both providers against loopback fakes.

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

The main ChatPanel now uses a persistent workspace sidebar: Now, Inbox, Threads,
Data, Assistants, Automations, Speech, Settings. Default size is 920×680 points,
clamped to the pill display; the small layout is 720×540. The notification pill
is unchanged. Settings embeds the same SettingsStore-backed controls in the panel.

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

The app's main window is **`ChatPanel`** (`swift/Panel.swift`) — a borderless
floating panel anchored to the little pill (`FloatingIndicator`). Its persistent
sidebar is **Now · Inbox · Queue · Threads · Data · Assistants · Automations ·
Speech · Settings** (`WorkspaceDestination`). `ChatTab` remains an internal Inbox/Agents
routing adapter; it is not the visible navigation.

- **Inbox** — everything the user said, with a destination: the dictation
  history (`DictationsView` in `swift/UI.swift`), filtered by destination chips.
- **Agents** — every agent talking to the user (`AgentsView` in
  `swift/AgentsView.swift`): one row per MCP session plus the assistant;
  opening a row shows that session's thread. The assistant conversation is
  **that same thread view** — the only assistant surface: its header row
  composer is a session bar pinned under the thread: access mode (the
  capability dial as one word), + attach, mic, snap on the left; live status,
  runtime (Codex · OpenCode · Claude Code), model, reasoning effort (the one
  shared setting), and Send/Stop on the right — and it stays up while the
  turn runs, so a draft typed meanwhile is kept. Model choices are per
  runtime: `codex_model` (from `~/.codex/models_cache.json`),
  `claude_code_model` (the CLI's aliases fable · opus · sonnet · haiku; the
  version each alias ran last is learned from every turn's `system/init`
  event into `claude-models.json` — `ClaudeModelCatalog` — and shown as
  "Fable · claude-fable-5-1"; the file also records the CLI binary's
  identity, and when the CLI changes the app re-resolves every alias in
  the background with one minimal turn each, logs it to app.log, and
  relabels the open picker), `agent_model` (OpenRouter). The composer's
  pick is stored on the conversation (`preferredModels`); the Settings
  value is the default and shows as "Default (…)". `ChatPanel` no longer owns a chat of its own; it routes
  (`openAssistantConversation`, `setActivity`, `addNote` → a 6 s strip).
  `AgentsDestination.navigation` retains **Now · Threads · Setup** for standalone
  callers; the primary panel uses the workspace sidebar. The panel starts on **Now**,
  which answers "what is here for me?": NEEDS YOU (asks, blocked/failed
  automations), RUNNING NOW, and UNREAD (open threads with unseen output,
  newest first — `AgentsNowSnapshot` in `swift/AgentsNavigation.swift`).
  "All clear" appears only when all three are empty; the Now badge still
  counts asks/blocks only. **Assistants** includes the SYSTEM agents;
  In standalone mode the `.automations` destination still exists for deep links and lights the Setup item.
  **Automations** is a separate workspace destination. The automation
  search field and filter chips appear only from 6 automations up.
  `AgentsView.refresh()` memoizes: on a read surface (destination, thread,
  search) identical row inputs skip the rebuild (`RefreshInputs`), so the
  ~20 refresh call sites cost nothing when nothing changed. When a thread
  does rebuild, its message rows persist across rebuilds keyed by message
  id (`threadRowCache` / `ThreadMessageRow`, updated in place; scoped to
  the open thread) — a 31-message thread rebuilds in ~12 ms instead of ~40.
  The panel header's voice-replies / computer-control / Clear icons act on
  the assistant conversation and show only while it is on screen
  (`ChatPanel.updateHeaderScope`); Search, Annotate, and Close remain in the
  header, and Settings stays in the sidebar.
  The **Assistants** destination also carries a **SYSTEM** section: the three
  agents the app runs on its own behalf — continuity router, speech cleanup,
  and speech (`SystemAgentStore`, `swift/SystemAgents.swift`). Identities are
  fixed (no create/delete); model, reasoning, and the leading instructions
  brief are editable, and every call site resolves its config at call time so
  a change lands on the next run with no restart. The delimited data blocks
  and JSON schema around the brief stay in code — dropping them would turn
  each turn into a silent fallback. Each row's **Test now** runs the real path
  once and reports what came back. The speech agent's instructions are the
  existing `tts_instructions` setting, not a second copy.

**Speech** shows `TTSView` (paste text and play it through the shared TTS engine)
from the sidebar, retaining the prior destination for return navigation.
`MessagesView` (`swift/UI.swift`) still exists but is
store-only — it writes the `messages.json` archive and is never added to the
view hierarchy. The menu-bar "Dictation History" item and the pill's context
menu open the panel on the Inbox tab.

Rows expose individual accessible actions and accept Return/Space. Same-thread
refresh keeps the mounted composer and its undo/selection state. The composer's
access/runtime/model/effort choices and Send/Stop share one bottom row; live
activity appears above it, and attachments scroll horizontally. Setup forms keep
independent drafts with their original revisions, and explicit Reload saved
actions recover from conflicts. Behavioral proof lives in `tests/workspace_ui/`; run it with `--unit --only workspace_ui`.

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
- Overlapping bindings use longest-match precedence: if a modifier-only
  capture hotkey is held and a configured chord extends it (for example
  `Control+Shift` → `Control+Shift+1`), a prefix run held for
  less than 0.6 s is discarded and only the longer capability starts (`HotkeyPrecedence` / `HotkeyManager.onCancel`).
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
- **The pill IS the whole surface** (design spec: `design/pill-states.html`;
  one shape, nothing overlaid, dots never move). `FloatingIndicator` has four
  modes — `pill` (collapsed 52×18; middle dot grows to 9px and carries the
  active session number), `flash` (one-line receipts/errors,
  `flashMessage`), `picker` (`showPicker`: "sessions" + a numbered dot per
  session, active lit / pending amber, active name trailing; ⌃⌥1–9 or menu;
  collapses after ~4s, on any other hotkey, or click-anywhere), and `grown`
  (`showGrown`: amber title, selectable text, ask hint line, speaker/trash/✕
  icon cluster, live dots in the bottom band; streamed replies grow it live).
  Pushes queue **per session** (`sessionPushes`; each `SessionPush` carries
  a `seen`/`spoken`/`done` consumption cursor — a stack holds ≤8 ACTIVE
  pushes, overflow ages into done history, whole thread capped at 40;
  tool calls arriving with no `Mcp-Session-Id` are folded into a shared
  "anonymous" registry session so even degraded clients get a picker dot;
  consecutive identical re-sends collapse into one entry) and NEVER take
  the screen on arrival, no matter whose session: the user gets a one-line
  receipt ("name · new message — ⌃⌥N") plus the small pulsing unread ring
  around the number dot (`setUnreadIndicator`) until viewed. Reading happens
  by switching onto the session — ⌃⌥1–9 grows its whole stack (older pushes
  dim, newest bright; persists until ✕ while unseen, 5 s re-preview when
  already seen; `deliverPush`/`showPushStack` in `App.swift`) — or anytime
  in the panel's Agents tab, where each session is a persistent thread.
  Audio never auto-plays:
  re-selecting the already-active session reads its stack aloud
  (`double_select_speak` setting, toggle in Settings → Assistant), and the
  grown view's speaker icon does the same. `ReplyBubble` is now only a facade forwarding to the pill: ✕
  closes-and-keeps (asks stay pending, stacks survive; a "N sessions
  waiting" receipt flashes if others queued meanwhile), trash consumes
  the stack (`markStackDone`: done history, still readable in the panel's
  Agents thread until ✓-completed there) and disconnects the session
  (cancels a waiting ask, drops the picker dot — a live session re-adopts
  on its next call), speaker reads aloud.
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
engaging**: a session stays invisible (no picker dot, no ⌃⌥ slot, not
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
expires with active (not-done) pushes stays in the picker as a readable
ghost entry (sticky label kept from when it was alive, else derived from
its newest push), and stacks persist in `pushes.json` across app restarts;
the 60 s sweep never deletes an unread, pending, or connected stack — it
drops empty queues, prunes orphan overlays/labels, re-targets off dead
entries, and repaints the number dot / unread ring. Fully-consumed
disconnected stacks (every push done) are history under Threads → Done and
are bounded to the newest 40 (`pruneConsumedHistory`); the sweep rewrites
`pushes.json` only when it actually dropped something.
Capture hotkeys feed only the
**visibly open conversation** (`ChatPanel.conversationFocus`, or the grown
pill's concrete push session); `AppDelegate.targetSessionId`, changed via
`setTargetSession`, switchable with **⌃⌥1–9** or the menu bar's "Voice
Goes To" submenu, does not route a capture by itself. The submenu lists the
same `pickerSessions()` order/numbering. Switching grows the pill into the session's
push stack (or the one-line picker when it has none); the middle dot
carries the active session's number; re-selecting the current session
while its stack shows reads it aloud (`double_select_speak`). The current
FLORA conversation joins this projection through `assistant:<slug>` without
entering `MCPSessionRegistry`, `sessionPushes`, the MCP inbox, or overlay
ownership; its transcript and unread cursor stay in `AssistantHistoryStore`.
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
contextual route; the menu bar keeps the manual **Copy Capture Prompt**
fallback. Claude Code or Codex can also pull bundles through the MCP tools.

## Workflow watcher (`~/.config/voice-flow/watcher/`)

The ambient watcher (menu bar → "Workflow Watcher" submenu — live frame count,
toggle, Run Review Now, open latest review / data folder — pill right-click, or
the Settings → Watcher tab: interval / idle pause / retention sliders + review
actions; `WorkflowWatcher` in `swift/Watcher.swift`, `watcher_*` settings; a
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
- `dictations.json` — dictation history (`[HistoryEntry]`, JSON), written by
  `DictationsView` on each new dictation (render cap 60, store cap 200). Survives restarts.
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
