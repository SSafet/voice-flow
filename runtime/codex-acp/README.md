# Bundled Codex ACP adapter

Voice Flow runs Codex turns over the Agent Client Protocol (ACP). The adapter is
the npm package `@agentclientprotocol/codex-acp`. Its `dist/index.js` is one
self-contained file with no dependencies. `versions.json` pins the package
version, the tarball's npm integrity, the tarball's SHA-256 and the adapter's
SHA-256. `CODEX-ACP-LICENSE` is the package's Apache-2.0 license, copied
unchanged.

`scripts/prepare-codex-acp-runtime.sh DESTINATION` downloads the tarball once
into `~/Library/Caches/VoiceFlow/codex-acp`. It checks both tarball digests and
downloads again on a mismatch. It extracts only the adapter, the license and
`package.json`, and refuses a wrong version, a different license or a different
adapter digest. `install.sh` and the QA installer copy the result into the
signed app at `Contents/Resources/Runtime/CodexACP`. At run time,
`CodexACPRuntimeFiles.verify` checks the adapter's SHA-256 again before Node
starts it. `VOICE_FLOW_CODEX_ACP_RUNTIME` points a headless test at a prepared
directory instead.

The adapter starts `$CODEX_PATH app-server`. Voice Flow sets `CODEX_PATH` to
`codex-launcher.sh`, which runs the user's own Codex CLI with these settings:

- `mcp_servers={}`: the user's own MCP servers stay out of assistant turns.
  Voice Flow sends only its private `voiceflow` server in `session/new`.
- `approval_policy="on-request"` and `approvals_reviewer="user"`: every
  approval reaches Voice Flow as an ACP `session/request_permission`, whatever
  the user's own Codex config says. Voice Flow allows its own `voiceflow` MCP
  tools once per call without asking, because their policy is enforced by the
  tool server. It sends every other request to the app's permission prompt,
  where only allow-once and reject are offered.
- Four permission profiles, `vf-workspace`, `vf-workspace-offline`,
  `vf-observe` and `vf-observe-offline`. Voice Flow selects one per turn as the
  ACP `mode`, from the trust profile and the capability dial
  (`CodexACPPermissionProfile.select`). Until a turn selects a mode, the
  adapter starts in the most restrictive one (`INITIAL_AGENT_MODE`).

Node.js is required at run time (`brew install node`). Settings → Assistant
reports a missing Node or adapter as a degraded Codex runtime.

`tests/codex_acp` drives `CodexACPBackend` against a scripted fake agent. The
live harness (`--live`) runs real Codex turns through the bundled adapter.
