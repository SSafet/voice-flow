import Foundation

func vflog(_ message: String) {}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fputs("FAIL: \(message)\n", stderr); exit(1) }
}

private func line(_ text: String) -> Data { Data(text.utf8) }

let server = AgentToolMCPServer(
    name: "voiceflow", url: URL(string: "http://127.0.0.1:4321/internal/mcp")!,
    headers: [.init(name: "Authorization", value: "Bearer tok"),
              .init(name: "X-VoiceFlow-Capability", value: "cap")])
let opened = CodexACPProtocol.sessionParams(
    resumeSessionID: nil, cwd: "/work", instructions: "BE FLORA",
    mcpServers: [server], additionalDirectories: ["/tickets"])
let servers = opened["mcpServers"] as? [[String: Any]] ?? []
let headers = servers.first?["headers"] as? [[String: String]] ?? []
expect(opened["cwd"] as? String == "/work" && opened["sessionId"] == nil
       && NSDictionary(dictionary: opened["systemPrompt"] as? [String: Any] ?? [:])
        == NSDictionary(dictionary: ["mode": "append", "content": [["type": "text", "text": "BE FLORA"]]])
       && opened["additionalDirectories"] as? [String] == ["/tickets"]
       && servers.count == 1 && servers[0]["type"] as? String == "http"
       && servers[0]["name"] as? String == "voiceflow"
       && servers[0]["url"] as? String == "http://127.0.0.1:4321/internal/mcp"
       && headers == [["name": "Authorization", "value": "Bearer tok"],
                      ["name": "X-VoiceFlow-Capability", "value": "cap"]],
       "session/new must carry cwd, the system prompt, the HTTP MCP server with headers, and roots: \(opened)")
let resumed = CodexACPProtocol.sessionParams(
    resumeSessionID: "thr-9", cwd: "/work", instructions: "", mcpServers: [], additionalDirectories: [])
expect(resumed["sessionId"] as? String == "thr-9" && resumed["systemPrompt"] == nil
       && (resumed["mcpServers"] as? [Any])?.isEmpty == true && resumed["additionalDirectories"] == nil,
       "session/resume must name the thread and omit empty optional fields: \(resumed)")

let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])
let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D])
let prompt = CodexACPProtocol.promptParams(sessionID: "thr-1", text: "look", images: [jpeg, png])
let blocks = prompt["prompt"] as? [[String: String]] ?? []
expect(prompt["sessionId"] as? String == "thr-1" && blocks.count == 3
       && blocks[0] == ["type": "text", "text": "look"]
       && blocks[1] == ["type": "image", "mimeType": "image/jpeg", "data": jpeg.base64EncodedString()]
       && blocks[2]["mimeType"] == "image/png",
       "session/prompt must send a text block then base64 image blocks: \(blocks)")
expect(CodexACPProtocol.cancelParams(sessionID: "thr-1") as? [String: String] == ["sessionId": "thr-1"],
       "session/cancel must name the session")
expect(CodexACPProtocol.setConfigParams(sessionID: "s", configID: "mode", value: "permission-profile:vf-workspace")
        as? [String: String] == ["sessionId": "s", "configId": "mode", "value": "permission-profile:vf-workspace"],
       "set_config_option must name session, config id, and value")
let initialize = CodexACPProtocol.initializeParams(version: "9")
expect(initialize["protocolVersion"] as? Int == 1
       && (initialize["clientCapabilities"] as? [String: Any])?["terminal"] as? Bool == false,
       "initialize must speak ACP v1 and offer no client terminal or file system")

expect(CodexACPProtocol.decode(line(#"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"thr-1","update":{"sessionUpdate":"agent_message_chunk","messageId":"m1","content":{"type":"text","text":"po"}}}}"#))
       == .agentText(sessionID: "thr-1", messageID: "m1", text: "po"), "agent_message_chunk decodes to text")
expect(CodexACPProtocol.decode(line(#"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"thr-1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"image","data":"x"}}}}"#))
       == .other(method: "session/update:agent_message_chunk"), "non-text chunks are not text")
expect(CodexACPProtocol.decode(line(#"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"thr-1","update":{"sessionUpdate":"tool_call","toolCallId":"c1","title":"voiceflow_overlay","kind":"other","rawInput":{"server":"voiceflow","tool":"voiceflow_overlay","arguments":{}}}}}"#))
       == .toolCall(sessionID: "thr-1", toolCallID: "c1", title: "voiceflow_overlay", kind: "other",
                    server: "voiceflow", tool: "voiceflow_overlay"), "an MCP tool_call names its server and tool")
expect(CodexACPProtocol.decode(line(#"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"thr-1","update":{"sessionUpdate":"usage_update","used":81000,"size":128000}}}"#))
       == .usage(sessionID: "thr-1", usage: AgentContextUsage(inputTokens: 81_000, contextWindow: 128_000)!),
       "usage_update decodes to context usage")
expect(CodexACPProtocol.decode(line(#"{"jsonrpc":"2.0","id":4,"result":{"stopReason":"end_turn"}}"#))
       == .response(id: 4, error: nil)
       && CodexACPProtocol.stopReason(in: CodexACPProtocol.result(of: line(#"{"id":4,"result":{"stopReason":"cancelled"}}"#))) == "cancelled"
       && CodexACPProtocol.stopReason(in: nil) == "end_turn",
       "a prompt result carries its stop reason")
expect(CodexACPProtocol.decode(line(#"{"jsonrpc":"2.0","id":5,"error":{"code":-32603,"message":"Internal error","data":{"message":"no rollout found for thread id abc"}}}"#))
       == .response(id: 5, error: "Internal error: no rollout found for thread id abc"),
       "an error response keeps the detail Codex put in data")
expect(CodexACPProtocol.decode(line(#"{"jsonrpc":"2.0","id":"r1","method":"fs/read_text_file","params":{}}"#))
       == .clientRequest(id: .text("r1"), method: "fs/read_text_file"), "other agent requests are client requests")
expect(CodexACPProtocol.decode(line("not json")) == nil, "garbage decodes to nil")
expect(CodexACPProtocol.acceptsHTTPMCP(["agentCapabilities": ["mcpCapabilities": ["http": true, "sse": false]]])
       && !CodexACPProtocol.acceptsHTTPMCP(["agentCapabilities": ["mcpCapabilities": ["sse": true]]])
       && !CodexACPProtocol.acceptsHTTPMCP(nil),
       "only an adapter that advertises HTTP MCP may receive the voiceflow server")
expect(CodexCLI.parseVersion("codex-cli 0.174.0\n") == "0.174.0" && CodexCLI.parseVersion("error: nope") == nil,
       "the Codex CLI version is read from `codex --version`")
let manifest = try JSONSerialization.jsonObject(
    with: Data(contentsOf: URL(fileURLWithPath: "runtime/codex-acp/versions.json"))) as? [String: String] ?? [:]
expect(manifest["registryID"] == "codex-acp"
       && manifest["npxPackage"] == "\(manifest["package"] ?? "")@\(manifest["version"] ?? "")",
       "the manifest names the ACP Registry entry and the npx package it pins: \(manifest)")
expect(CodexACPProtocol.currentValue(of: "model", in: ["configOptions": [["id": "model", "currentValue": "gpt-x"]]]) == "gpt-x",
       "session results expose current config values")

let mcpApproval = CodexACPProtocol.decode(line(#"{"jsonrpc":"2.0","id":11,"method":"session/request_permission","params":{"sessionId":"thr-1","_meta":{"is_mcp_tool_approval":true},"toolCall":{"toolCallId":"c1"},"options":[{"optionId":"allow_once","name":"Allow","kind":"allow_once"},{"optionId":"allow_session","name":"Session","kind":"allow_always"},{"optionId":"cancel","name":"Cancel","kind":"reject_once"}]}}"#))
guard case .permission(let approval)? = mcpApproval else { expect(false, "request_permission must decode"); exit(1) }
expect(approval.id == .number(11) && approval.isMCPToolApproval && approval.toolCallID == "c1"
       && approval.server == nil && approval.options.map(\.kind) == ["allow_once", "allow_always", "reject_once"],
       "an MCP approval decodes its flag, tool call, and options")
expect(CodexACPProtocol.plan(approval, knownServer: "voiceflow") == .select(optionID: "allow_once"),
       "a voiceflow MCP approval is allowed once without asking")
expect(CodexACPProtocol.plan(approval, knownServer: "github") == .ask,
       "an approval for any other MCP server goes to the user")
let command = CodexACPProtocol.decode(line(#"{"jsonrpc":"2.0","id":12,"method":"session/request_permission","params":{"sessionId":"thr-1","toolCall":{"toolCallId":"c2","title":"Run curl","rawInput":{"command":"curl https://example.com"}},"options":[{"optionId":"approved","name":"Yes","kind":"allow_once"},{"optionId":"abort","name":"No","kind":"reject_once"}]}}"#))
guard case .permission(let escalation)? = command else { expect(false, "command approval must decode"); exit(1) }
expect(!escalation.isMCPToolApproval && escalation.title == "Run curl"
       && escalation.detail.contains("curl https://example.com")
       && CodexACPProtocol.plan(escalation, knownServer: nil) == .ask,
       "a sandbox escalation is routed to the user with its command")
expect(CodexACPProtocol.optionID(for: .once, in: escalation.options) == "approved"
       && CodexACPProtocol.optionID(for: .reject, in: escalation.options) == "abort"
       && CodexACPProtocol.optionID(for: .reject, in: [CodexACPPermissionOption(id: "never", kind: "reject_always")]) == "never"
       && CodexACPProtocol.optionID(for: .once, in: []) == nil,
       "once maps to allow_once and reject to reject_once, falling back to reject_always")
expect(NSDictionary(dictionary: CodexACPProtocol.permissionResult(optionID: "approved"))
        == NSDictionary(dictionary: ["outcome": ["outcome": "selected", "optionId": "approved"]])
       && NSDictionary(dictionary: CodexACPProtocol.permissionResult(optionID: nil))
        == NSDictionary(dictionary: ["outcome": ["outcome": "cancelled"]]),
       "permission answers are selected or cancelled outcomes")
let empty = CodexACPPermissionRequest(id: .number(1), sessionID: "s", toolCallID: nil, title: "", detail: "",
                                      server: nil, isMCPToolApproval: false, options: [])
expect(CodexACPProtocol.plan(empty, knownServer: nil) == .cancel, "a request with no options is cancelled")

let open = AgentCapabilityDial()
expect(CodexACPPermissionProfile.select(trustProfile: .workspace, dial: open) == .workspace
       && CodexACPPermissionProfile.select(trustProfile: .unattended, dial: open) == .workspace
       && CodexACPPermissionProfile.select(trustProfile: .observe, dial: open) == .observe
       && CodexACPPermissionProfile.select(trustProfile: .workspace, dial: AgentCapabilityDial(reachNetwork: false)) == .workspaceOffline
       && CodexACPPermissionProfile.select(trustProfile: .observe, dial: AgentCapabilityDial(reachNetwork: false)) == .observeOffline
       && CodexACPPermissionProfile.select(trustProfile: .workspace, dial: AgentCapabilityDial(runCommands: false)) == .observe,
       "trust profile and dial choose the Codex permission profile")
expect(CodexACPPermissionProfile.workspace.modeID == "permission-profile:vf-workspace"
       && CodexACPPermissionProfile.restrictive == .observeOffline,
       "permission profiles are selected as ACP modes and the default is the most restrictive")
let launcherText = try String(contentsOfFile: "runtime/codex-acp/codex-launcher.sh", encoding: .utf8)
for profile in CodexACPPermissionProfile.allCases {
    let base = profile == .workspace || profile == .workspaceOffline ? ":workspace" : ":read-only"
    let network = profile == .workspace || profile == .observe
    expect(launcherText.contains("permissions.\(profile.rawValue).extends=\"\(base)\"")
           && launcherText.contains("permissions.\(profile.rawValue).network.enabled=\(network)"),
           "the launcher must define \(profile.rawValue) on \(base) with network \(network)")
}
expect(launcherText.contains("-c 'mcp_servers={}'") && launcherText.contains("-c 'approval_policy=\"on-request\"'")
       && launcherText.contains("-c 'approvals_reviewer=\"user\"'"),
       "the launcher must drop the user's own MCP servers and send every approval to Voice Flow")

expect(CodexACPProtocol.isSessionNotFound("Internal error: no rollout found for thread id x")
       && !CodexACPProtocol.isSessionNotFound("usage limit reached"),
       "a missing rollout is recognized as a gone thread")
expect(CodexACPProtocol.classify("You've hit your usage limit") == .usageLimit("Codex subscription limit reached — You've hit your usage limit")
       && CodexACPProtocol.classify("401 Unauthorized") == .notLoggedIn
       && CodexACPProtocol.classify("model overloaded") == .turnFailed("model overloaded"),
       "turn errors classify into limit, login, and plain failures")
expect(CodexACPProtocol.activityLabel(kind: "execute", server: nil, tool: nil, title: "ls") == "Running a command"
       && CodexACPProtocol.activityLabel(kind: "other", server: "voiceflow", tool: "voiceflow_overlay", title: "x") == "Using voiceflow_overlay",
       "tool calls become activity labels")

let build = VoiceFlowPaths.shared.directory("codex-acp")
try? FileManager.default.removeItem(at: build)
let runtimeDir = build.appendingPathComponent("codex-acp-runtime")
try FileManager.default.createDirectory(at: runtimeDir, withIntermediateDirectories: true)
try Data("console.log(1)\n".utf8).write(to: runtimeDir.appendingPathComponent("codex-acp.mjs"))
try FileManager.default.copyItem(atPath: "runtime/codex-acp/codex-launcher.sh",
                                 toPath: runtimeDir.appendingPathComponent("codex-launcher.sh").path)
try Data(#"{"version":"2.13.0","adapterSHA256":"0000"}"#.utf8).write(to: runtimeDir.appendingPathComponent("versions.json"))
do {
    _ = try CodexACPRuntimeFiles.verify(directory: runtimeDir, node: "/usr/bin/true", codex: "/usr/bin/true")
    expect(false, "a tampered adapter must not verify")
} catch CodexBackendError.runtimeUnavailable(let message) {
    expect(message.contains("SHA-256"), "a tampered adapter must fail its checksum: \(message)")
}
do {
    _ = try CodexACPRuntimeFiles.verify(directory: build.appendingPathComponent("missing"),
                                        node: "/usr/bin/true", codex: "/usr/bin/true")
    expect(false, "a missing adapter must not verify")
} catch CodexBackendError.runtimeUnavailable(let message) {
    expect(message.contains("missing"), "a missing adapter must say so: \(message)")
}

let fakeDir = build.appendingPathComponent("fake-acp")
try FileManager.default.createDirectory(at: fakeDir, withIntermediateDirectories: true)
let logURL = fakeDir.appendingPathComponent("fake-acp.jsonl")
let files = CodexACPRuntimeFiles(
    node: "/usr/bin/python3",
    adapter: URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/tests/codex_acp/fake_agent.py"),
    launcher: fakeDir.appendingPathComponent("codex-launcher.sh"),
    codex: "/opt/codex", version: "fake")
let childEnvironment = files.environment(source: ["PATH": "/usr/bin", "HOME": "/h", "OPENAI_API_KEY": "secret"])
expect(childEnvironment["CODEX_PATH"] == files.launcher.path && childEnvironment["VOICE_FLOW_CODEX_BINARY"] == "/opt/codex"
       && childEnvironment["INITIAL_AGENT_MODE"] == "permission-profile:vf-observe-offline"
       && childEnvironment["PATH"] == "/usr/bin:/usr/bin" && childEnvironment["OPENAI_API_KEY"] == nil,
       "the adapter gets the launcher, the Codex path, the restrictive default mode, and no provider keys: \(childEnvironment)")

func logged() -> [[String: Any]] {
    let text = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
    return text.split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
}

func sent(_ method: String) -> [[String: Any]] {
    logged().filter { $0["method"] as? String == method }.map { $0["params"] as? [String: Any] ?? [:] }
}

final class Recorder {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.withLock { values.append(value) } }
    var all: [String] { lock.withLock { values } }
}

func turn(_ prompt: String, resume: String? = nil, model: String? = "gpt-chosen",
          profile: CodexACPPermissionProfile = .workspace, tools: AgentToolGrant? = nil,
          images: [Data] = []) -> CodexTurn {
    CodexTurn(prompt: prompt, instructions: "BE FLORA", images: images, resumeThread: resume,
              workingDirectory: fakeDir, additionalDirectories: ["/tickets"], model: model,
              reasoningEffort: "low", permissionProfile: profile, tools: tools)
}

func events(_ recorder: Recorder, answer: AgentPermissionResponse = .reject) -> CodexTurnEvents {
    CodexTurnEvents(
        threadStarted: { recorder.add("started:\($0)") },
        activity: { recorder.add("activity:\($0)") },
        text: { recorder.add("text:\($0)") },
        permission: { request in recorder.add("permission:\(request.title)"); return answer })
}

let backend = CodexACPBackend(locateRuntime: { files })
defer { backend.shutdown() }
let toolServer = AgentToolServer(audit: AgentSecurityAudit(url: build.appendingPathComponent("audit.jsonl")))
let grantTurn = UUID()
AgentToolSessionRegistry.shared.prepare(
    turnID: grantTurn,
    environment: AgentToolEnvironment(computer: nil, context: nil,
                                      overlay: { _ in AgentToolOutput(data: ["id": "assistant-agent"]) }, user: nil),
    overrides: [:], dial: AgentCapabilityDial())
let grant = try AgentToolGrant.prepare(turnID: grantTurn, conversationID: "c", assistant: nil,
                                       directory: fakeDir, trustProfile: .workspace, server: toolServer)

let first = Recorder()
let outcome = try await backend.run(turn("draw", tools: grant, images: [jpeg]), events: events(first))
expect(outcome.threadID == "thr-1" && outcome.text == "Hello\n\nWorld image/jpeg"
       && outcome.contextUsage?.inputTokens == 1_200 && outcome.contextUsage?.contextWindow == 128_000,
       "a turn returns the thread, the text split by message, and context usage: \(outcome)")
expect(first.all == ["started:thr-1", "activity:Using voiceflow_overlay", "text:Hel", "text:lo",
                     "text:\n\nWorld image/jpeg"],
       "events stream in order: \(first.all)")
let newSession = sent("session/new").first ?? [:]
let attached = (newSession["mcpServers"] as? [[String: Any]])?.first
let capability = ((attached?["headers"] as? [[String: String]]) ?? []).first { $0["name"] == "X-VoiceFlow-Capability" }?["value"]
expect(attached?["name"] as? String == "voiceflow" && attached?["url"] as? String == toolServer.connection?.mcpEndpoint.absoluteString
       && capability?.isEmpty == false
       && ((newSession["systemPrompt"] as? [String: Any])?["content"] as? [[String: String]])?.first?["text"] == "BE FLORA"
       && newSession["additionalDirectories"] as? [String] == ["/tickets"],
       "the session opens with the voiceflow MCP server, the instructions, and the roots: \(newSession)")
let configured = sent("session/set_config_option").map { "\($0["configId"]!)=\($0["value"]!)" }
expect(configured == ["mode=permission-profile:vf-workspace", "model=gpt-chosen", "reasoning_effort=low"],
       "mode, model, and effort are set before the prompt: \(configured)")
do {
    _ = try AgentToolSessionRegistry.shared.authorize(capability: capability ?? "")
    expect(false, "the capability must not authorize tools after the turn ended")
} catch AgentToolError.unauthorized { }

let second = Recorder()
let reused = try await backend.run(turn("again", resume: "thr-1", model: nil, tools: grant), events: events(second))
expect(reused.threadID == "thr-1" && sent("session/resume").isEmpty && sent("session/new").count == 1,
       "a live thread with the same setup is prompted without reopening")
let reset = sent("session/set_config_option").suffix(3).map { "\($0["configId"]!)=\($0["value"]!)" }
expect(reset == ["mode=permission-profile:vf-workspace", "model=gpt-default", "reasoning_effort=low"],
       "a turn without a chosen model restores the session's default model: \(reset)")

let cold = Recorder()
_ = try await backend.run(turn("resume cold", resume: "thr-cold", tools: grant), events: events(cold))
expect(sent("session/resume").first?["sessionId"] as? String == "thr-cold" && cold.all.first == "started:thr-cold",
       "a thread this process has not opened is resumed by id")

do {
    _ = try await backend.run(turn("x", resume: "gone-1"), events: events(Recorder()))
    expect(false, "a missing thread must fail")
} catch CodexBackendError.threadNotFound(let id) {
    expect(id == "gone-1", "a missing rollout surfaces as threadNotFound")
}

let asked = Recorder()
let answered = try await backend.run(turn("PERMISSION"), events: events(asked, answer: .once))
expect(answered.text == "mcp=allow_once shell=approved" && asked.all.contains("permission:Run curl")
       && !asked.all.contains { $0.hasPrefix("permission:") && !$0.contains("Run curl") },
       "the voiceflow approval is answered without the user and the shell escalation asks once: \(answered.text) \(asked.all)")
let rejected = try await backend.run(turn("PERMISSION"), events: events(Recorder(), answer: .reject))
expect(rejected.text == "mcp=allow_once shell=abort", "a rejected escalation selects reject_once: \(rejected.text)")

_ = try await backend.run(turn("CLIENT"), events: events(Recorder()))
let clientReply = logged().first { ($0["id"] as? Int) == 77 && $0["method"] == nil }
expect((clientReply?["error"] as? [String: Any])?["code"] as? Int == -32601,
       "client requests Voice Flow does not offer are refused")

let failedModel = Recorder()
_ = try await backend.run(turn("ok", model: "bad-model"), events: events(failedModel))
expect(failedModel.all.contains("text:Hel"), "a model the session refuses does not fail the turn")

let waiting = Recorder()
let cancelled = Task { try await backend.run(turn("WAIT"), events: events(waiting)) }
let deadline = Date().addingTimeInterval(5)
while !waiting.all.contains("text:working"), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
let waitingThread = waiting.all.first { $0.hasPrefix("started:") }.map { String($0.dropFirst(8)) } ?? ""
backend.cancel(threadID: waitingThread)
do {
    _ = try await cancelled.value
    expect(false, "a cancelled turn must not complete")
} catch is CancellationError { }
expect(sent("session/cancel").last?["sessionId"] as? String == waitingThread,
       "cancel sends session/cancel for the turn's session")

let taskCancelled = Recorder()
let viaTask = Task { try await backend.run(turn("WAIT"), events: events(taskCancelled)) }
while !taskCancelled.all.contains("text:working"), Date() < deadline.addingTimeInterval(5) {
    try await Task.sleep(nanoseconds: 20_000_000)
}
viaTask.cancel()
do {
    _ = try await viaTask.value
    expect(false, "a task-cancelled turn must not complete")
} catch is CancellationError { }

let early = Recorder()
do {
    _ = try await backend.run(turn("cancelled before prompt"), events: CodexTurnEvents(
        threadStarted: { early.add("started:\($0)"); backend.cancel(threadID: $0) },
        activity: { early.add("activity:\($0)") },
        text: { early.add("text:\($0)") },
        permission: { _ in .reject }))
    expect(false, "a turn cancelled as its thread starts must not run its prompt: \(early.all)")
} catch is CancellationError { }
let earlyThread = early.all.first { $0.hasPrefix("started:") }.map { String($0.dropFirst(8)) } ?? ""
expect(!earlyThread.isEmpty && !sent("session/prompt").contains { $0["sessionId"] as? String == earlyThread },
       "a cancel that arrives while the session is being set up stops the turn before session/prompt")

for index in 0..<9 { _ = try await backend.run(turn("fill \(index)"), events: events(Recorder())) }
let closeDeadline = Date().addingTimeInterval(3)
while sent("session/close").count < 9, Date() < closeDeadline { try await Task.sleep(nanoseconds: 20_000_000) }
expect(sent("session/close").count >= 9, "idle live sessions beyond the cap are closed: \(sent("session/close").count)")

let plainDir = build.appendingPathComponent("fake-acp-no-http")
try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)
try Data().write(to: plainDir.appendingPathComponent("no-http"))
let plain = CodexACPBackend(locateRuntime: {
    CodexACPRuntimeFiles(node: files.node, adapter: files.adapter,
                         launcher: plainDir.appendingPathComponent("codex-launcher.sh"),
                         codex: files.codex, version: "fake")
})
defer { plain.shutdown() }
AgentToolSessionRegistry.shared.prepare(turnID: grantTurn, environment: AgentToolEnvironment())
let plainGrant = try AgentToolGrant.prepare(turnID: grantTurn, conversationID: "c", assistant: nil,
                                            directory: fakeDir, trustProfile: .workspace, server: toolServer)
do {
    _ = try await plain.run(turn("draw", tools: plainGrant), events: events(Recorder()))
    expect(false, "an adapter without HTTP MCP must not run a turn that carries tools")
} catch CodexBackendError.runtimeUnavailable(let message) {
    expect(message.contains("HTTP MCP"), "the refusal must say why: \(message)")
}
let plainText = try await plain.run(turn("no tools"), events: events(Recorder()))
expect(plainText.text.hasPrefix("Hello"), "a turn without tools still runs on such an adapter")

print("codex acp tests passed")
