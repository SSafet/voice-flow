# Voice Flow module map

## Module map (`swift/`)

| File | Key types | Responsibility |
|------|-----------|----------------|
| `main.swift` | — | Entry point: `NSApplication` + `AppDelegate`. |
| `App.swift` | `AppDelegate` | Owns & wires everything: components, hotkeys, capability-first capture/delivery, TTS flow, agent session, windows. Its members are internal (not `private`) where the three extension files below need them. |
| `App+MCPTools.swift` | `extension AppDelegate` | `handleMCPTool` and every MCP tool handler (talking, overlays, captures); runs on HTTP threads, hops to main for UI. |
| `App+AgentsDataSource.swift` | `extension AppDelegate: AgentsDataSource` | The panel's window onto sessions, threads, assistants, automations, system agents: rows, details, actions. |
| `App+QA.swift` | `extension AppDelegate` (QA build only) | The `/__qa/*` control endpoints the signed test build serves for `tests/e2e_agent_harness.py`. |
| `CaptureRouting.swift` | `CaptureRun`, `CaptureRouter`, `CaptureCorrelation` | Immutable per-run capability/route state and UUID-based async callback correlation. |
| `CaptureClipboard.swift` | `CaptureClipboard` | One-item plain/HTML/RTFD serialization for copying capture text with embedded image evidence. |
| `WindowPlacement.swift` | `PanelAnchor`, `AnchoredPanelPlacement` | Same-display pill→ChatPanel geometry with visible-frame clamping. |
| `Core.swift` | `UserSettings`, `KeychainStore`, `HotkeyManager`, `BackendBridge`, `HotkeySpec` | Settings, Keychain, global hotkeys, on-device transcription bridge (Python subprocess). |
| `AudioRecorder.swift` | `AudioRecorder`, `RecordedAudio` | One object per recording, written to disk while it runs. |
| `OpenAITranscriber.swift` | `OpenAITranscriber`, `TranscriptionFailure` | Sends a recording to `gpt-transcribe` and names each failure in plain words. |
| `OpenAIBilling.swift` | `OpenAIBilling` | The error codes that mean the account is out of credits. |
| `PendingAudio.swift` | `PendingAudioStore`, `PendingRecording`, `KeptAudioStore`, `KeptRecording` | Recordings that were not delivered yet, with their status and screenshot, and the audio kept for a while after delivery. |
| `Paster.swift` | `Paster`, `PasteImage` | Pastes words and a picture into an app, and reads the selected text. |
| `Desktop.swift` | `Desktop` | The only route to the clipboard, posted keys, focus and system sounds. Test builds are cut off from all four. |
| `UI.swift` | `Theme`, `MenuBarManager`, `FloatingIndicator`, `MessagesView`, `DictationsView`, `TTSView`, `HoverCardView`, `KeyRecorderButton` | Menu bar, pill, the Inbox (dictations) and Speech surfaces, and the store-only `MessagesView`. |
| `Panel.swift` | `ChatPanel`, `KeyablePanel`, `ChatTab` | The primary floating panel, its tabs, and the header; routes assistant state into `AgentsView` rather than rendering a chat itself. |
| `ReplyBubble.swift` | `ReplyBubble` | Facade over the pill's grown surface (no window of its own) — forwards messages/asks/streaming to `FloatingIndicator`. |
| `Capture.swift` | `CaptureStore`, `CaptureSummary`, `CaptureBundleMeta` | Capture bundles on disk (session frames + transcript) and ad-hoc screenshot saving. |
| `Inbox.swift` | `MessageInbox`, `InboxMessage` | Persistent queue of contextual-capture messages for Claude or Codex (check/wait semantics). |
| `Queue.swift` | `NextQueue`, `QueueItem` | The next queue: file-backed what's-next list, its overlay projection, and the transition-moment resurfacing policy. |
| `Watcher.swift` | `WorkflowWatcher` | Ambient 5 s screen/app log feeding the nightly workflow review. |
| `Overlay.swift` | `OverlayManager`, `OverlayDoc`, `OverlayShape`, `OverlayBlock` | File-backed on-screen elements: guides, info panels, annotation shapes; watches `overlays/*.json`. |
| `MCP.swift` | `MCPServer` | MCP Streamable-HTTP endpoint + tool catalog for Claude Code. |
| `Agent.swift` | `AgentSession`, `ComputerControl` | Foreground assistant turns: prepares each turn and hands it to the selected runtime, plus the screen-control implementation both runtimes call. |
| `AgentRuntime*.swift`, `CodexAgentRuntime.swift`, `OpenCodeAgentRuntime.swift` | `AgentRuntime`, `AgentTurnRequest`, `RuntimeBinding`, `ProcessTree` | Runtime-neutral turn contract, canonical event/result types, process-tree termination, and Codex/OpenCode adapters. |
| `OpenCodeSupervisor.swift`, `OpenCodeHTTPClient.swift` | `OpenCodeSupervisor`, `OpenCodeConnection`, `OpenCodeHTTPClient` | Pinned authenticated server lifecycle, isolated config, SSE/HTTP normalization, cancellation, restart, and process-tree cleanup. |
| `OpenCodeUpdater.swift` | `OpenCodeUpdater`, `OpenCodeVersion`, `StagedOpenCodeRuntime` | App-side OpenCode updates: verified download, sealed staging dir, no self-update. |
| `ModelGateway.swift` | `ModelGatewayServer`, `ModelGatewayCredentials` | Loopback OpenAI-compatible credential boundary, model/budget/token limits, and redaction. |
| `AgentTools.swift`, `AgentToolServer.swift`, `AgentPermissionPolicy.swift` | `AgentToolCatalog`, `AgentToolDispatcher`, `AgentToolSessionRegistry`, `AgentToolGrant`, `AgentPermissionPolicy` | The private Voice Flow tools, defined once. It covers strict schemas and session capabilities, the OpenCode projection, the private MCP route for Codex and Claude Code, permissions, and audit. |
| `AgentCapabilities.swift`, `AgentPromptComposer.swift` | `AgentMemoryStore`, `AgentSkillStore`, `AgentPromptComposer` | Bounded memory revisions, selected-skill validation/projection, and runtime-parity prompt layers. |
| `AgentJobStore.swift`, `AgentSupervisor.swift`, `AgentRuntimeJobExecutor.swift` | `AgentJobStore`, `AgentSupervisor`, `AgentRuntimeJobExecutor` | SQLite jobs/runs/events, leases, fair concurrency, retries, budgets, triggers, and durable background execution. |
| `AgentsView.swift` | `AgentsView` | Assistant threads, runtime selector, durable job status, create/cancel/delete controls. |
| `SystemAgents.swift` | `SystemAgentStore`, `SystemAgentKind`, `SystemAgentSpec` | The three fixed app-owned agents (continuity router, speech cleanup, speech): specs, overrides, call-time resolution. |
| `Sandbox.swift` | `AgentSandboxPolicy`, `AgentSandbox`, `AgentSandboxSettings` | The Seatbelt profile the agent runtime runs under — the real security boundary. |
| `EgressProxy.swift` | `EgressProxyServer`, `EgressPolicy`, `EgressLog` | Loopback CONNECT proxy: the agent's only route out, logged by destination host. |
| `VoiceFlowPaths.swift`, `QAControl.swift` | `VoiceFlowPaths`, `QAEventRecorder` | Config-root isolation plus the compile-time-absent QA authority/event plane. |
| `AssistantContinuity.swift` | `AssistantContinuityClassifier`, `LocalAssistantSessionAdapter` | Ephemeral current-vs-new wake routing and the stable local picker identity for FLORA. |
| `AssistantHistory.swift` | `AssistantHistoryStore`, `AssistantConversation`, `AssistantHistoryMessage` | Atomic local history and resume metadata for selectable in-app Assistant sessions. |
| `Composer.swift` | `ComposerView`, `ComposerControls` | The one message input, styled as a session bar and pinned under the thread (never inside the scroll): image chips, auto-growing text, and a bottom row — left: access mode (Observe · Workspace · Full access = the capability dial), + attach images, mic (dictate into this thread), snap; right: spinner + live status, runtime (Codex · OpenCode · Claude Code), model (Codex's own catalog / Claude's fable-opus-sonnet-haiku aliases with learned versions / OpenRouter), reasoning effort, and Send that becomes Stop while a turn runs. It stays up during the turn so a draft is kept. Assistant threads configure the bar; MCP threads get the plain one. Do not hand-build another. |
| `Codex.swift` | `CodexCLI`, `CodexBackendError`, `CodexModelCatalog`, `CodexRolloutUsage` | Codex CLI discovery (never an app-bundled copy), login and version, the child-environment allowlist, the model catalog and rollout usage. |
| `CodexACP.swift` | `CodexACPBackend`, `CodexACPProtocol`, `CodexACPRuntimeFiles`, `CodexACPPermissionProfile` | The Codex backend: one long-lived pinned `codex-acp` adapter speaking ACP over stdio. It handles session/new and session/resume with the voiceflow HTTP MCP server and system prompt, mode/model/effort config, streamed chunks, permission requests, and session/cancel. Live sessions are reused, and a gone thread surfaces as `threadNotFound`. |
| `ClaudeCode.swift` | `ClaudeCodeAgentRuntime`, `ClaudeCodeProtocol` | Claude-subscription turns via `claude -p` with stream-json in/out (session id per conversation, `--resume`, base64 images on stdin, `--permission-mode` from the trust profile, `--effort` from the shared ladder, the private voiceflow MCP server through a 0600 per-turn `--mcp-config` file). |
| `Annotation.swift` | `AnnotationOverlay` | Draw-on-screen overlay, one panel and canvas per display. `takeDrawing` hands the marks to a dictation. |
| `Settings.swift` | `SettingsStore`, `SettingsWindowController`, `PermissionsWindowController`, `KeyRecorderView` | SwiftUI settings & permissions windows. |
| `ScreenCapture.swift` | `ScreenCapture`, `CaptureScheduler`, `ImageUtils` | ScreenCaptureKit screenshots for the agent. |
| `TTS.swift` | `TTSController`, `TTSRequest`, `TTSStatusSnapshot`, `AgentReplySpeaker`, `LocalAPIServer`, `OpenAITTSVoices` | Text-to-speech engine: one run at a time (incl. live-fed streaming speech), ended as finished, stopped or failed + a localhost HTTP control API. |
| `SpeechStream.swift` | `SpeechStream`, `SpeechPrompt`, `SpeechLine`, `SpeechFailure` | Verbatim reading through `gpt-realtime-2.1-mini` on one warm WebSocket, one response per sentence. |
| `SpeechOutput.swift` | `SpeechOutput` | Plays the received samples: pause, seek, local speed change, sound-device changes. Never opens the device in a test build (`VOICE_FLOW_QA`, `VOICE_FLOW_SILENT_OUTPUT`). |
