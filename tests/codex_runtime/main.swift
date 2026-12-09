import Foundation

func vflog(_ message: String) {}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

let codexEnvironment = CodexCLI.sanitizedEnvironment(source: [
    "PATH": "/usr/bin", "HOME": "/tmp/home", "CODEX_HOME": "/tmp/codex",
    "OPENAI_API_KEY": "secret", "ANTHROPIC_API_KEY": "secret", "MCP_TOKEN": "secret",
])
expect(codexEnvironment == [
    "PATH": "/usr/bin", "HOME": "/tmp/home", "CODEX_HOME": "/tmp/codex",
], "Codex child inherited a non-allowlisted environment value")
expect(AgentModelSelection.codex(model: "", reasoningEffort: "") == nil
       && AgentModelSelection.codex(model: "gpt-6-astra", reasoningEffort: nil)?.model == "gpt-6-astra",
       "the codex selection must carry a chosen model and stay nil when nothing is chosen")
expect(CodexModelCatalog.visibleSlugs(from: Data(#"{"models":[{"slug":"gpt-6-astra","visibility":"list"},{"slug":"gpt-reserve","visibility":"hide"},{"slug":"gpt-5.5"}]}"#.utf8))
       == ["gpt-6-astra", "gpt-5.5"],
       "the Codex model catalog must list visible slugs in the CLI's order")

final class FakeCodex: CodexTurnRunning {
    enum Script {
        case reply
        case block
        case blockBeforeThread
        case goneOnResume
        case permission
    }

    private let lock = NSLock()
    private var recordedTurns: [CodexTurn] = []
    private var recordedCancels: [String] = []
    private var releases: [CheckedContinuation<Void, Never>] = []
    var script: Script = .reply
    var shutDown = false

    var turns: [CodexTurn] { lock.withLock { recordedTurns } }
    var cancels: [String] { lock.withLock { recordedCancels } }
    var waiting: Int { lock.withLock { releases.count } }

    func release() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { releases.removeAll() }
            return releases
        }
        waiting.forEach { $0.resume() }
    }

    func cancel(threadID: String) { lock.withLock { recordedCancels.append(threadID) } }
    func shutdown() { shutDown = true }

    func run(_ turn: CodexTurn, events: CodexTurnEvents) async throws -> CodexTurnOutcome {
        lock.withLock { recordedTurns.append(turn) }
        switch script {
        case .reply:
            events.threadStarted("codex-new")
            events.activity("Using voiceflow_overlay")
            events.text("first ")
            events.text("second")
            return CodexTurnOutcome(text: "first second", threadID: "codex-new",
                contextUsage: AgentContextUsage(inputTokens: 80_000, outputTokens: 500, contextWindow: 128_000))
        case .block, .blockBeforeThread:
            if script == .block { events.threadStarted("thr-live") }
            await withCheckedContinuation { continuation in lock.withLock { releases.append(continuation) } }
            if script == .blockBeforeThread { events.threadStarted("thr-late") }
            return CodexTurnOutcome(text: "done", threadID: script == .block ? "thr-live" : "thr-late",
                                    contextUsage: nil)
        case .goneOnResume:
            if let thread = turn.resumeThread { throw CodexBackendError.threadNotFound(thread) }
            events.threadStarted("codex-fresh")
            return CodexTurnOutcome(text: "fresh reply", threadID: "codex-fresh", contextUsage: nil)
        case .permission:
            events.threadStarted("thr-ask")
            let answer = await events.permission(AgentPermissionRequest(
                id: "thr-ask:901", title: "Run curl", detail: "curl https://example.com"))
            return CodexTurnOutcome(text: "answer=\(answer.rawValue)", threadID: "thr-ask", contextUsage: nil)
        }
    }
}

final class EventLog {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.withLock { values.append(value) } }
    var all: [String] { lock.withLock { values } }

    func emit(_ event: AgentRuntimeEvent) {
        switch event {
        case .started(let id): add("started:\(id)")
        case .activity(let label): add("activity:\(label)")
        case .textDelta(_, let delta): add("delta:\(delta)")
        case .completed(let text): add("completed:\(text)")
        case .permission(let request): add("permission:\(request.title)")
        case .usage(let usage): add("usage:\(usage.contextUsage?.tokens ?? 0)")
        case .failed(let failure): add("failed:\(failure.code)")
        case .interrupted: add("interrupted")
        }
    }
}

let workspace = VoiceFlowPaths.shared.directory("codex-runtime")
try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
let toolServer = AgentToolServer(audit: AgentSecurityAudit(url: workspace.appendingPathComponent("audit.jsonl")))

func request(prompt: String = "Do the task", instructions: String = "PERSONA_AND_SKILLS",
             trust: AgentTrustProfile = .workspace, model: AgentModelSelection? = nil,
             prior: [AssistantHistoryMessage] = [], screenshots: [Data] = [],
             dial: AgentCapabilityDial = AgentCapabilityDial()) -> AgentTurnRequest {
    let turnID = UUID()
    AgentToolSessionRegistry.shared.prepare(
        turnID: turnID, environment: AgentToolEnvironment(computer: nil, context: nil, overlay: nil, user: nil),
        overrides: [:], dial: dial)
    return AgentTurnRequest(
        turnID: turnID, conversationID: "conversation-a", assistant: nil,
        priorMessages: prior, prompt: prompt, screenshots: screenshots,
        workingDirectory: workspace, extraWritableRoots: ["/tmp/allowed"], trustProfile: trust,
        model: model, instructions: instructions)
}

let fake = FakeCodex()
let runtime = CodexAgentRuntime(backend: fake, toolServer: toolServer)
expect(runtime.capabilities.nativeTools && runtime.capabilities.permissions && runtime.capabilities.images
       && !runtime.capabilities.externalMCP,
       "Codex must advertise its native tools and permission prompts")

let first = request(model: AgentModelSelection(provider: "openai", model: "gpt-5.6-luna", reasoningEffort: "low"),
                    screenshots: [Data([1, 2, 3])])
let binding = RuntimeBinding(
    externalSessionID: "codex-old", syncedThroughMessageID: UUID(),
    state: .clean, instructionFingerprint: AgentInstructionEncoding.fingerprint(first.instructions))
let firstLog = EventLog()
let result = try await runtime.run(first, binding: binding, emit: firstLog.emit)
let sent = fake.turns.last!
expect(sent.prompt == "Do the task" && sent.instructions == "PERSONA_AND_SKILLS" && sent.images.count == 1
       && sent.resumeThread == "codex-old" && sent.workingDirectory == workspace
       && sent.additionalDirectories == ["/tmp/allowed"] && sent.model == "gpt-5.6-luna"
       && sent.reasoningEffort == "low" && sent.permissionProfile == .workspace,
       "the adapter must pass the prompt, instructions, images, resume, roots, model, effort, and profile")
let grant = sent.tools
let server = grant?.mcpServer(capability: "cap")
expect(grant?.conversationID == "conversation-a" && grant?.runID == first.turnID
       && server?.name == "voiceflow" && server?.url == toolServer.connection?.mcpEndpoint
       && server?.headers.first?.value == "Bearer \(toolServer.connection?.token ?? "")",
       "every Codex turn must carry the private voiceflow tool server for its conversation and run")
expect(result.externalSessionID == "codex-new" && result.text == "first second"
       && result.usage?.contextUsage?.tokens == 80_500,
       "the adapter must return the thread, the text, and the measured context")
expect(firstLog.all == ["started:codex-new", "activity:Using voiceflow_overlay", "delta:first ", "delta:second",
                        "usage:80500", "completed:first second"],
       "normalized runtime event order changed: \(firstLog.all)")

_ = try await runtime.run(request(trust: .observe), binding: nil, emit: { _ in })
expect(fake.turns.last?.permissionProfile == .observe, "an observe trust profile must run read-only")
_ = try await runtime.run(request(dial: AgentCapabilityDial(reachNetwork: false)), binding: nil, emit: { _ in })
expect(fake.turns.last?.permissionProfile == .workspaceOffline, "the network switch must reach the Codex profile")
_ = try await runtime.run(request(trust: .unattended, dial: AgentCapabilityDial(runCommands: false)),
                          binding: nil, emit: { _ in })
expect(fake.turns.last?.permissionProfile == .observe, "the commands switch must make Codex read-only")

await runtime.cancel(turnID: first.turnID)
expect(fake.cancels.isEmpty, "a cancel after the turn ended must not reach the backend")

for script in [FakeCodex.Script.block, .blockBeforeThread] {
    let blocking = FakeCodex()
    blocking.script = script
    let blockingRuntime = CodexAgentRuntime(backend: blocking, toolServer: toolServer)
    let live = request(prompt: "long task")
    let task = Task { try await blockingRuntime.run(live, binding: nil, emit: { _ in }) }
    while blocking.waiting == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
    await blockingRuntime.cancel(turnID: live.turnID)
    if script == .block {
        expect(blocking.cancels == ["thr-live"], "cancel must target exactly the turn's thread: \(blocking.cancels)")
    } else {
        expect(blocking.cancels.isEmpty, "a cancel before the thread exists must wait for it")
    }
    blocking.release()
    _ = try? await task.value
    if script == .blockBeforeThread {
        expect(blocking.cancels == ["thr-late"], "a queued cancel must apply once the thread is known: \(blocking.cancels)")
    }
}

let gone = FakeCodex()
gone.script = .goneOnResume
let goneRuntime = CodexAgentRuntime(backend: gone, toolServer: toolServer)
let goneRequest = request(prompt: "follow-up", instructions: "FRESH_IDENTITY", prior: [
    AssistantHistoryMessage(role: .user, text: "earlier question"),
    AssistantHistoryMessage(role: .assistant, text: "earlier answer"),
])
let goneLog = EventLog()
let goneResult = try await goneRuntime.run(goneRequest, binding: RuntimeBinding(
    externalSessionID: "codex-old", state: .clean,
    instructionFingerprint: AgentInstructionEncoding.fingerprint(goneRequest.instructions)), emit: goneLog.emit)
expect(gone.turns.map(\.resumeThread) == ["codex-old", nil], "the adapter must retry once without the dead thread")
expect(gone.turns[1].prompt.contains("earlier answer") && gone.turns[1].prompt.hasSuffix("follow-up")
       && gone.turns.allSatisfy { $0.instructions == "FRESH_IDENTITY" && !$0.prompt.contains("FRESH_IDENTITY") }
       && gone.turns[1].tools != nil,
       "the fresh start must carry the handoff, the instructions, and the tools")
expect(goneResult.externalSessionID == "codex-fresh" && goneLog.all.contains("activity:Resuming from history")
       && goneLog.all.contains("started:codex-fresh"),
       "the fresh thread must become the binding")

let edited = request(prompt: "NEW_TASK", instructions: "UPDATED_PERSONA", prior: [
    AssistantHistoryMessage(role: .user, text: "CANONICAL_QUESTION"),
    AssistantHistoryMessage(role: .assistant, text: "CANONICAL_ANSWER"),
])
_ = try await runtime.run(edited, binding: binding, emit: { _ in })
expect(fake.turns.last?.resumeThread == nil && fake.turns.last?.instructions == "UPDATED_PERSONA"
       && fake.turns.last?.prompt.contains("CANONICAL_ANSWER") == true
       && fake.turns.last?.prompt.hasSuffix("NEW_TASK") == true
       && fake.turns.last?.prompt.contains("UPDATED_PERSONA") == false,
       "instruction changes must reseed with current instructions and canonical context")

let asking = FakeCodex()
asking.script = .permission
let askingRuntime = CodexAgentRuntime(backend: asking, toolServer: toolServer)
let asked = EventLog()
await AgentPermissionBroker.shared.setHandler { prompt in
    asked.add("prompt:\(prompt.id):\(prompt.conversationID):\(prompt.title)")
    Task { await AgentPermissionBroker.shared.resolve(id: prompt.id, response: .once) }
}
let askRequest = request(prompt: "fetch")
let allowed = try await askingRuntime.run(askRequest, binding: nil, emit: asked.emit)
expect(allowed.text == "answer=once"
       && asked.all.contains("permission:Run curl")
       && asked.all.contains("prompt:codex:thr-ask:901:conversation-a:Run curl"),
       "a Codex escalation must reach the app's permission broker and carry its answer back: \(asked.all)")
await AgentPermissionBroker.shared.setHandler(nil)
let rejected = try await askingRuntime.run(request(prompt: "fetch"), binding: nil, emit: { _ in })
expect(rejected.text == "answer=reject", "with no one to ask, a Codex escalation is rejected")

final class Throwing: CodexTurnRunning {
    func run(_ turn: CodexTurn, events: CodexTurnEvents) async throws -> CodexTurnOutcome {
        throw CodexBackendError.usageLimit("limit")
    }
    func cancel(threadID: String) {}
    func shutdown() {}
}
let failureLog = EventLog()
do {
    _ = try await CodexAgentRuntime(backend: Throwing(), toolServer: toolServer)
        .run(request(), binding: nil, emit: failureLog.emit)
    expect(false, "a backend failure must fail the turn")
} catch let failure as AgentRuntimeFailure {
    expect(failure.code == "codex_turn_failed" && failureLog.all == ["failed:codex_turn_failed"],
           "backend failures surface as one codex_turn_failed event")
}

runtime.shutdown()
expect(fake.shutDown, "shutdown must reach the backend")
print("codex runtime tests passed")
