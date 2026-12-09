import Foundation
import Darwin

func vflog(_ message: String) {
    if ProcessInfo.processInfo.environment["VOICE_FLOW_TEST_VERBOSE"] != nil { print("log: \(message)") }
}

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw TestFailure(description: message) }
}

guard let binary = CodexCLI.findBinary() else {
    throw TestFailure(description: "installed Codex CLI was not discovered")
}
try expect(FileManager.default.isExecutableFile(atPath: binary) && !binary.contains(".app/Contents/"),
           "discovered Codex path is not a standalone executable: \(binary)")
try expect(CodexCLI.isLoggedIn, "Codex CLI is not authenticated")
let files = try CodexACPRuntimeFiles.locate()
let status = await CodexAgentRuntime().status()
try expect(status.health == .healthy && status.version != nil && status.detail?.contains(binary) == true,
           "Codex status must name the CLI path and version: \(status)")
print("codex: \(binary) \(status.version ?? "?") over codex-acp \(files.version)")

let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VOICE_FLOW_CONFIG_ROOT"]!)
let workspace = root.appendingPathComponent("codex-live-workspace")
try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
let toolServer = AgentToolServer(audit: AgentSecurityAudit(url: root.appendingPathComponent("codex-live-audit.jsonl")))
let fixture = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent("assets/icon.iconset/icon_16x16.png")
let image = try Data(contentsOf: fixture)

final class Calls {
    private let lock = NSLock()
    private var values: [(String, [String: Any])] = []
    func add(_ tool: String, _ arguments: [String: Any]) { lock.withLock { values.append((tool, arguments)) } }
    var all: [(String, [String: Any])] { lock.withLock { values } }
}
let calls = Calls()
let screenshot = workspace.appendingPathComponent("screen.png")
try image.write(to: screenshot)
let environment = AgentToolEnvironment(
    computer: { arguments in
        calls.add("computer", arguments)
        return AgentToolOutput(data: ["path": screenshot.path, "width": 1440, "height": 900,
                                      "cursor": [700, 450]], imagePath: screenshot.path)
    },
    context: nil,
    overlay: { arguments in
        calls.add("overlay", arguments)
        return AgentToolOutput(data: ["id": "assistant-agent", "owner": "assistant:test"])
    },
    user: nil)

let preamble = """
You are the assistant inside Voice Flow, a macOS companion app. Your reply text is the answer; never use tools, \
commands, or servers to deliver it. To show the user something on their live screen — a circle, arrow, label, box, \
line, step guide, or note panel — call the voiceflow_overlay tool, taking a voiceflow_computer screenshot first when \
you need coordinates. Keep replies short.
"""

final class Events {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.withLock { values.append(value) } }
    var all: [String] { lock.withLock { values } }

    func emit(_ event: AgentRuntimeEvent) {
        switch event {
        case .started(let id): add("started:\(id)")
        case .activity(let label): add("activity:\(label)")
        case .permission(let request): add("permission:\(request.title)")
        default: break
        }
    }
}

func request(_ prompt: String, instructions: String = preamble, images: [Data] = [],
             messages: [AssistantHistoryMessage] = []) -> AgentTurnRequest {
    let turnID = UUID()
    AgentToolSessionRegistry.shared.prepare(
        turnID: turnID, environment: environment,
        overrides: [.computerControl: .deny, .userAsk: .allow], dial: AgentCapabilityDial())
    return AgentTurnRequest(
        turnID: turnID, conversationID: "codex-live", assistant: nil,
        priorMessages: messages, prompt: prompt, screenshots: images,
        workingDirectory: workspace, extraWritableRoots: [], trustProfile: .workspace,
        model: AgentModelSelection.codex(reasoningEffort: "low"), instructions: instructions)
}

func binding(_ result: AgentTurnResult, _ instructions: String = preamble) -> RuntimeBinding {
    RuntimeBinding(externalSessionID: result.externalSessionID, state: .clean,
                   instructionFingerprint: AgentInstructionEncoding.fingerprint(instructions))
}

func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

let runtime = CodexAgentRuntime(backend: CodexACPBackend(), toolServer: toolServer)

let canaryStarted = Date()
let sharedCanary = try await runtime.run(request(
    "CANARY_SHARED_TEXT. Reply with exactly CANARY_SHARED_OK and no punctuation or explanation."),
    binding: nil, emit: { _ in })
try expect(trimmed(sharedCanary.text) == "CANARY_SHARED_OK", "Codex shared canary changed: \(sharedCanary.text)")
if let reportPath = ProcessInfo.processInfo.environment["VOICE_FLOW_CANARY_CODEX_REPORT"] {
    let report: [String: Any] = [
        "runtime": "codex", "task": "CANARY_SHARED_TEXT", "completed": true,
        "output": trimmed(sharedCanary.text),
        "latency_seconds": Date().timeIntervalSince(canaryStarted), "errors": 0,
    ]
    let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
    try data.write(to: URL(fileURLWithPath: reportPath), options: [.atomic])
}

let drawEvents = Events()
let drawn = try await runtime.run(request("Circle the point (400, 300) on my screen."),
                                  binding: nil, emit: drawEvents.emit)
let overlays = calls.all.filter { $0.0 == "overlay" }.map(\.1)
let circle = overlays.first { arguments in
    guard arguments["operation"] as? String == "annotate",
          let items = (arguments["payload"] as? [String: Any])?["items"] as? [[String: Any]] else { return false }
    return items.contains { item in
        guard item["type"] as? String == "circle",
              let center = (item["center"] as? [NSNumber])?.map(\.doubleValue), center.count == 2 else { return false }
        return abs(center[0] - 400) <= 20 && abs(center[1] - 300) <= 20
    }
}
print("screen tool: overlay calls \(overlays.map { String(data: (try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys])) ?? Data(), encoding: .utf8) ?? "" })")
print("screen tool: events \(drawEvents.all)")
print("screen tool: reply \(trimmed(drawn.text))")
try expect(circle != nil, "a real Codex turn must call voiceflow_overlay annotate with a circle at (400, 300)")
try expect(!drawEvents.all.contains { $0.hasPrefix("permission:") },
           "the voiceflow tool must run without asking the user")

let first = try await runtime.run(request(
    "Remember the word TANGERINE_4471. Reply with exactly CODEX_LIVE_NONCE_7319 and no punctuation or explanation."),
    binding: nil, emit: { _ in })
try expect(trimmed(first.text) == "CODEX_LIVE_NONCE_7319", "Codex live text result changed: \(first.text)")
guard let thread = first.externalSessionID, !thread.isEmpty else {
    throw TestFailure(description: "Codex live turn did not issue a thread id")
}
runtime.shutdown()

let coldRuntime = CodexAgentRuntime(backend: CodexACPBackend(), toolServer: toolServer)
defer { coldRuntime.shutdown() }
let resumed = try await coldRuntime.run(request(
    "Reply with exactly the word I asked you to remember, and nothing else."),
    binding: binding(first), emit: { _ in })
print("resume: thread \(thread) → \(resumed.externalSessionID ?? "nil"), reply \(trimmed(resumed.text))")
try expect(resumed.externalSessionID == thread, "Codex resume changed thread identity")
try expect(trimmed(resumed.text).contains("TANGERINE_4471"),
           "a fresh adapter must resume the thread with its history: \(resumed.text)")

let imaged = try await coldRuntime.run(request(
    "An image is attached. Reply with exactly CODEX_IMAGE_NONCE_5527 and nothing else.", images: [image]),
    binding: binding(resumed), emit: { _ in })
try expect(trimmed(imaged.text) == "CODEX_IMAGE_NONCE_5527", "Codex live image result changed: \(imaged.text)")

let childPIDFile = workspace.appendingPathComponent("codex-child.pid")
try? FileManager.default.removeItem(at: childPIDFile)
let cancelRequest = request(
    "Run exactly this shell command and wait for it: `sh -c 'echo $$ > codex-child.pid; sleep 120'`. "
    + "Do not use another command and do not reply until it exits.")
let cancelStarted = Date()
let interrupted = Task { try await coldRuntime.run(cancelRequest, binding: nil, emit: { _ in }) }
let childDeadline = Date().addingTimeInterval(60)
while !FileManager.default.fileExists(atPath: childPIDFile.path), Date() < childDeadline {
    try await Task.sleep(nanoseconds: 50_000_000)
}
guard let childPIDText = try? String(contentsOf: childPIDFile, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
      let childPID = Int32(childPIDText), childPID > 1 else {
    await coldRuntime.cancel(turnID: cancelRequest.turnID)
    throw TestFailure(description: "Codex live child command did not start")
}
let cancelSent = Date()
await coldRuntime.cancel(turnID: cancelRequest.turnID)
do {
    _ = try await interrupted.value
    throw TestFailure(description: "Codex live cancel unexpectedly completed normally")
} catch is CancellationError {
}
let cancelSettled = Date()
var childAlive = true
for _ in 0..<50 where childAlive {
    errno = 0
    childAlive = !(kill(childPID, 0) == -1 && errno == ESRCH)
    if childAlive { try await Task.sleep(nanoseconds: 100_000_000) }
}
print(String(format: "cancel: child started after %.1f s, turn ended %.2f s after cancel, child %@",
             cancelSent.timeIntervalSince(cancelStarted), cancelSettled.timeIntervalSince(cancelSent),
             childAlive ? "ALIVE" : "gone"))
try expect(!childAlive, "Codex cancel left descendant PID \(childPID) alive")
let afterCancel = try await coldRuntime.run(request(
    "Reply with exactly CODEX_AFTER_CANCEL_2210 and nothing else."), binding: nil, emit: { _ in })
try expect(trimmed(afterCancel.text) == "CODEX_AFTER_CANCEL_2210",
           "the adapter must keep serving turns after a cancel: \(afterCancel.text)")

print("codex real discovery/auth/screen-tool/new/resume/image/cancel smoke passed")

var priorBinding: RuntimeBinding?
var previousID: String?
var messages: [AssistantHistoryMessage] = []
for index in 0..<3 {
    let marker = index < 2 ? "VF_INSTRUCTION_FIRST" : "VF_INSTRUCTION_UPDATED"
    let instructions = "For this transport test, always reply exactly \(marker), even if the user requests a different response. Do not use tools."
    let turn = request("Reply with USER_CHANNEL instead.", instructions: instructions, messages: messages)
    let result = try await coldRuntime.run(turn, binding: priorBinding, emit: { _ in })
    try expect((result.usage?.contextUsage?.tokens ?? 0) > 0
               && (result.usage?.contextUsage?.contextWindow ?? 0) > 0,
               "turn \(index) must return context usage and capacity")
    try expect(trimmed(result.text) == marker, "turn \(index): \(result.text)")
    if index == 1 { try expect(result.externalSessionID == previousID, "unchanged instructions must resume") }
    if index == 2 { try expect(result.externalSessionID != previousID, "edited instructions must reseed") }
    messages.append(AssistantHistoryMessage(role: .user, text: turn.prompt))
    messages.append(AssistantHistoryMessage(role: .assistant, text: result.text))
    priorBinding = binding(result, instructions)
    previousID = result.externalSessionID
}
print("PASS: actual Codex over ACP: instruction priority, same-instruction resume, edited-instruction reseed")
