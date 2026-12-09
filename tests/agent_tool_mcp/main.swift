import Foundation

func vflog(_ message: String) {}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fputs("FAIL: \(message)\n", stderr); exit(1) }
}

let root = VoiceFlowPaths.shared.directory("assistants/tool-mcp")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
let shot = root.appendingPathComponent("shot.jpg")
try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: shot)

final class OverlayRecorder {
    private let lock = NSLock()
    private var calls: [[String: Any]] = []
    func record(_ value: [String: Any]) { lock.withLock { calls.append(value) } }
    var recorded: [[String: Any]] { lock.withLock { calls } }
}
let overlays = OverlayRecorder()
let environment = AgentToolEnvironment(
    computer: { _ in AgentToolOutput(data: ["path": shot.path, "width": 4, "height": 4], imagePath: shot.path) },
    context: nil,
    overlay: { arguments in
        overlays.record(arguments)
        return AgentToolOutput(data: ["id": "assistant-agent", "owner": "test"])
    },
    user: nil)

let turnID = UUID()
AgentToolSessionRegistry.shared.prepare(
    turnID: turnID, environment: environment,
    overrides: [.computerControl: .deny], dial: AgentCapabilityDial(reachNetwork: false))
let server = AgentToolServer(audit: AgentSecurityAudit(url: VoiceFlowPaths.shared.file("mcp-audit.jsonl")))
let grant = try AgentToolGrant.prepare(
    turnID: turnID, conversationID: "conversation-mcp", assistant: nil,
    directory: root, trustProfile: .workspace, server: server)
expect(grant.policy.decision(for: .computerControl) == .deny
       && grant.policy.dial.reachNetwork == false
       && grant.policy.decision(for: .overlayWrite) == .allow,
       "the grant must carry the prepared overrides, the dial, and the trust profile")
let capability = try AgentToolGrant.newCapability()
let mcp = grant.mcpServer(capability: capability)
expect(mcp.name == "voiceflow" && mcp.url.path == "/internal/mcp"
       && mcp.headers == [.init(name: "Authorization", value: "Bearer \(grant.connection.token)"),
                          .init(name: "X-VoiceFlow-Capability", value: capability)],
       "the MCP server entry must name voiceflow, the private route, the bearer, and the capability")

func post(_ body: [String: Any], headers: [AgentToolMCPServer.Header]) async -> (Int?, [String: Any]) {
    var request = URLRequest(url: mcp.url)
    request.httpMethod = "POST"
    request.timeoutInterval = 3
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    for header in headers { request.setValue(header.value, forHTTPHeaderField: header.name) }
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    do {
        let (data, response) = try await URLSession.shared.data(for: request)
        let object = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return ((response as? HTTPURLResponse)?.statusCode, object)
    } catch { return (nil, [:]) }
}

func rpc(_ id: Int, _ method: String, _ params: [String: Any] = [:],
         headers: [AgentToolMCPServer.Header] = mcp.headers) async -> (Int?, [String: Any]) {
    await post(["jsonrpc": "2.0", "id": id, "method": method, "params": params], headers: headers)
}

func result(_ response: (Int?, [String: Any])) -> [String: Any] {
    response.1["result"] as? [String: Any] ?? [:]
}

func text(_ response: (Int?, [String: Any])) -> String {
    ((result(response)["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
}

let initialized = await rpc(1, "initialize", ["protocolVersion": "2025-06-18"])
expect(initialized.0 == 200
       && result(initialized)["protocolVersion"] as? String == "2025-06-18"
       && (result(initialized)["serverInfo"] as? [String: Any])?["name"] as? String == "voiceflow"
       && (result(initialized)["capabilities"] as? [String: Any])?["tools"] != nil,
       "initialize must answer with the tools capability: \(initialized)")

let notified = await post(["jsonrpc": "2.0", "method": "notifications/initialized"], headers: mcp.headers)
expect(notified.0 == 202, "a notification must be acknowledged with 202: \(String(describing: notified.0))")

let listed = await rpc(2, "tools/list")
let tools = result(listed)["tools"] as? [[String: Any]] ?? []
expect(tools.compactMap { $0["name"] as? String } == AgentToolCatalog.tools.map(\.name),
       "tools/list must return the catalog in order")
expect(tools.first { $0["name"] as? String == "voiceflow_overlay" }?["description"] as? String
       == AgentToolCatalog.tools.first { $0.name == "voiceflow_overlay" }?.description
       && (tools.first?["inputSchema"] as? [String: Any])?["type"] as? String == "object",
       "tools/list must carry the catalog's descriptions and JSON schemas")

let wrongBearer = await rpc(3, "tools/list", headers: [
    .init(name: "Authorization", value: "Bearer wrong"), mcp.headers[1]])
expect(wrongBearer.0 == 401, "a wrong bearer must be refused with 401: \(String(describing: wrongBearer.0))")

func bodyless(_ method: String, headers: [AgentToolMCPServer.Header]) async -> (Int?, String?) {
    var request = URLRequest(url: mcp.url)
    request.httpMethod = method
    request.timeoutInterval = 3
    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    for header in headers { request.setValue(header.value, forHTTPHeaderField: header.name) }
    guard let (_, response) = try? await URLSession.shared.data(for: request),
          let http = response as? HTTPURLResponse else { return (nil, nil) }
    return (http.statusCode, http.value(forHTTPHeaderField: "Allow"))
}
let stream = await bodyless("GET", headers: mcp.headers)
expect(stream.0 == 405 && stream.1 == "POST",
       "the SSE probe Claude Code sends after initialize must get 405 with Allow POST: \(stream)")
let closing = await bodyless("DELETE", headers: mcp.headers)
expect(closing.0 == 405 && closing.1 == "POST",
       "a session DELETE must get 405 with Allow POST: \(closing)")
let anonymousStream = await bodyless("GET", headers: [])
expect(anonymousStream.0 == 401, "a GET without the bearer must be refused with 401: \(anonymousStream)")

let circle: [String: Any] = [
    "operation": "annotate",
    "payload": ["items": [["type": "circle", "center": [400, 300], "radius": 40, "color": "red"]]],
]
let beforeTurn = await rpc(4, "tools/call", ["name": "voiceflow_overlay", "arguments": circle])
expect(result(beforeTurn)["isError"] as? Bool == true && text(beforeTurn).contains("Unauthorized")
       && overlays.recorded.isEmpty,
       "tools/call before the turn registers its capability must be unauthorized: \(beforeTurn)")

let unknown = await rpc(5, "tools/call", ["name": "voiceflow_overlay", "arguments": circle],
                        headers: [mcp.headers[0], .init(name: "X-VoiceFlow-Capability", value: "forged")])
expect(result(unknown)["isError"] as? Bool == true && overlays.recorded.isEmpty,
       "an unknown capability must not reach a tool")

AgentToolSessionRegistry.shared.register(AgentToolSession(
    conversationID: "opencode", runID: UUID(), runtimeSessionID: "ses_open", runtimeMessageID: nil,
    directory: root, assistant: nil, policy: AgentPermissionPolicy(profile: .workspace),
    expiresAt: Date().addingTimeInterval(60), environment: environment))
let crossTransport = await rpc(6, "tools/call", ["name": "voiceflow_overlay", "arguments": circle],
                               headers: [mcp.headers[0], .init(name: "X-VoiceFlow-Capability", value: "ses_open")])
expect(result(crossTransport)["isError"] as? Bool == true && overlays.recorded.isEmpty,
       "an OpenCode runtime session id must not authorize the MCP route")
AgentToolSessionRegistry.shared.remove(runtimeSessionID: "ses_open")

let expiredCapability = try AgentToolGrant.newCapability()
AgentToolSessionRegistry.shared.register(grant.session(capability: expiredCapability, lifetime: -1))
let expired = await rpc(7, "tools/call", ["name": "voiceflow_overlay", "arguments": circle],
                        headers: grant.mcpServer(capability: expiredCapability).headers)
expect(result(expired)["isError"] as? Bool == true && text(expired).contains("expired")
       && overlays.recorded.isEmpty,
       "an expired capability must be refused: \(expired)")

let duringTurn = await AgentToolSessionRegistry.shared.withSession(grant.session(capability: capability)) {
    let drawn = await rpc(8, "tools/call", ["name": "voiceflow_overlay", "arguments": circle])
    let screenshot = await rpc(9, "tools/call", ["name": "voiceflow_computer", "arguments": ["action": "screenshot"]])
    let control = await rpc(10, "tools/call", ["name": "voiceflow_computer",
                                               "arguments": ["action": "left_click", "coordinate": [1, 2]]])
    let invalid = await rpc(11, "tools/call", ["name": "voiceflow_overlay", "arguments": ["operation": "paint"]])
    return (drawn, screenshot, control, invalid)
}
expect(result(duringTurn.0)["isError"] == nil && text(duringTurn.0).contains("assistant-agent"),
       "tools/call during the turn must run the dispatcher: \(duringTurn.0)")
let drawnPayload = overlays.recorded.first?["payload"] as? [String: Any]
let drawnItem = (drawnPayload?["items"] as? [[String: Any]])?.first
expect(overlays.recorded.count == 1 && overlays.recorded[0]["operation"] as? String == "annotate"
       && drawnItem?["type"] as? String == "circle" && drawnItem?["center"] as? [Int] == [400, 300],
       "the overlay handler must receive the exact annotate call")
let screenshotContent = result(duringTurn.1)["content"] as? [[String: Any]] ?? []
expect(screenshotContent.count == 2 && screenshotContent[1]["type"] as? String == "image"
       && screenshotContent[1]["mimeType"] as? String == "image/jpeg"
       && screenshotContent[1]["data"] as? String == Data([0xFF, 0xD8, 0xFF, 0xD9]).base64EncodedString(),
       "a screenshot result must attach the image for the model: \(screenshotContent)")
expect(result(duringTurn.2)["isError"] as? Bool == true && text(duringTurn.2).contains("denied"),
       "the prepared overrides must gate tools on the MCP route: \(duringTurn.2)")
expect(result(duringTurn.3)["isError"] as? Bool == true && text(duringTurn.3).contains("Invalid tool arguments"),
       "dispatcher validation errors must come back as tool errors: \(duringTurn.3)")

let afterTurn = await rpc(12, "tools/call", ["name": "voiceflow_overlay", "arguments": circle])
expect(result(afterTurn)["isError"] as? Bool == true && text(afterTurn).contains("Unauthorized")
       && overlays.recorded.count == 1,
       "tools/call after the turn ended must be unauthorized: \(afterTurn)")

let unknownMethod = await rpc(13, "resources/list")
expect((unknownMethod.1["error"] as? [String: Any])?["code"] as? Int == -32601,
       "an unknown JSON-RPC method must be a method-not-found error")

server.stop()
print("agent tool MCP tests passed (built without MCP.swift, so the route cannot reach MCPSessionRegistry)")
