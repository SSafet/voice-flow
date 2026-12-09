import Foundation
import Darwin
import CryptoKit

enum CodexACPPermissionProfile: String, CaseIterable, Equatable {
    case workspace = "vf-workspace"
    case workspaceOffline = "vf-workspace-offline"
    case observe = "vf-observe"
    case observeOffline = "vf-observe-offline"

    static let restrictive = CodexACPPermissionProfile.observeOffline

    static func select(trustProfile: AgentTrustProfile, dial: AgentCapabilityDial) -> CodexACPPermissionProfile {
        let readOnly = trustProfile == .observe || !dial.runCommands
        switch (readOnly, dial.reachNetwork) {
        case (true, true): return .observe
        case (true, false): return .observeOffline
        case (false, true): return .workspace
        case (false, false): return .workspaceOffline
        }
    }

    var modeID: String { "permission-profile:" + rawValue }
}

enum CodexACPRequestID: Equatable {
    case number(Int)
    case text(String)

    init?(_ value: Any?) {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            self = .number(number.intValue)
        } else if let text = value as? String {
            self = .text(text)
        } else {
            return nil
        }
    }

    var json: Any {
        switch self {
        case .number(let value): return value
        case .text(let value): return value
        }
    }
}

struct CodexACPPermissionOption: Equatable {
    let id: String
    let kind: String
}

struct CodexACPPermissionRequest: Equatable {
    let id: CodexACPRequestID
    let sessionID: String
    let toolCallID: String?
    let title: String
    let detail: String
    let server: String?
    let isMCPToolApproval: Bool
    let options: [CodexACPPermissionOption]
}

enum CodexACPPermissionPlan: Equatable {
    case select(optionID: String)
    case ask
    case cancel
}

enum CodexACPMessage: Equatable {
    case response(id: Int, error: String?)
    case agentText(sessionID: String, messageID: String?, text: String)
    case toolCall(sessionID: String, toolCallID: String, title: String, kind: String?,
                  server: String?, tool: String?)
    case usage(sessionID: String, usage: AgentContextUsage)
    case permission(CodexACPPermissionRequest)
    case clientRequest(id: CodexACPRequestID, method: String)
    case other(method: String)
}

enum CodexACPProtocol {
    static let protocolVersion = 1
    static let clientName = "voice-flow"

    static func decode(_ line: Data) -> CodexACPMessage? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return nil
        }
        guard let method = object["method"] as? String else {
            guard let id = object["id"] as? Int else { return nil }
            let error = object["error"] as? [String: Any]
            let message = error.map { error -> String in
                let text = error["message"] as? String ?? "Codex ACP request failed."
                let detail = (error["data"] as? [String: Any])?["message"] as? String
                    ?? error["data"] as? String
                return detail.map { "\(text): \($0)" } ?? text
            }
            return .response(id: id, error: message)
        }
        let params = object["params"] as? [String: Any] ?? [:]
        if let id = CodexACPRequestID(object["id"]) {
            guard method == "session/request_permission" else {
                return .clientRequest(id: id, method: method)
            }
            return .permission(permissionRequest(id: id, params: params))
        }
        guard method == "session/update",
              let sessionID = params["sessionId"] as? String,
              let update = params["update"] as? [String: Any],
              let kind = update["sessionUpdate"] as? String else {
            return .other(method: method)
        }
        switch kind {
        case "agent_message_chunk":
            let content = update["content"] as? [String: Any] ?? [:]
            guard content["type"] as? String == "text", let text = content["text"] as? String else {
                return .other(method: "session/update:\(kind)")
            }
            return .agentText(sessionID: sessionID, messageID: update["messageId"] as? String, text: text)
        case "tool_call":
            let input = update["rawInput"] as? [String: Any] ?? [:]
            return .toolCall(
                sessionID: sessionID, toolCallID: update["toolCallId"] as? String ?? "",
                title: update["title"] as? String ?? "", kind: update["kind"] as? String,
                server: input["server"] as? String, tool: input["tool"] as? String)
        case "usage_update":
            guard let used = AgentContextUsage.count(update["used"]),
                  let usage = AgentContextUsage(
                    inputTokens: used, outputTokens: nil,
                    contextWindow: AgentContextUsage.count(update["size"])) else {
                return .other(method: "session/update:\(kind)")
            }
            return .usage(sessionID: sessionID, usage: usage)
        default:
            return .other(method: "session/update:\(kind)")
        }
    }

    static func result(of line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line) as? [String: Any])?["result"] as? [String: Any]
    }

    static func stopReason(in result: [String: Any]?) -> String {
        result?["stopReason"] as? String ?? "end_turn"
    }

    static func acceptsHTTPMCP(_ initializeResult: [String: Any]?) -> Bool {
        let capabilities = initializeResult?["agentCapabilities"] as? [String: Any]
        return (capabilities?["mcpCapabilities"] as? [String: Any])?["http"] as? Bool == true
    }

    static func currentValue(of configID: String, in result: [String: Any]?) -> String? {
        let options = result?["configOptions"] as? [[String: Any]] ?? []
        return options.first { $0["id"] as? String == configID }?["currentValue"] as? String
    }

    private static func permissionRequest(id: CodexACPRequestID, params: [String: Any]) -> CodexACPPermissionRequest {
        let toolCall = params["toolCall"] as? [String: Any] ?? [:]
        let input = toolCall["rawInput"] as? [String: Any] ?? [:]
        let meta = params["_meta"] as? [String: Any] ?? [:]
        let options = (params["options"] as? [[String: Any]] ?? []).compactMap { option -> CodexACPPermissionOption? in
            guard let id = option["optionId"] as? String, let kind = option["kind"] as? String else { return nil }
            return CodexACPPermissionOption(id: id, kind: kind)
        }
        let detail = input["command"].map { String(describing: $0) }
            ?? input["description"] as? String
            ?? (toolCall["content"] as? [[String: Any]])?.compactMap {
                ($0["content"] as? [String: Any])?["text"] as? String
            }.joined(separator: "\n")
            ?? ""
        return CodexACPPermissionRequest(
            id: id, sessionID: params["sessionId"] as? String ?? "",
            toolCallID: toolCall["toolCallId"] as? String,
            title: toolCall["title"] as? String ?? "Codex permission",
            detail: String(AgentSecretPolicy.redacted(detail).prefix(2_048)),
            server: input["serverName"] as? String ?? input["server"] as? String,
            isMCPToolApproval: meta["is_mcp_tool_approval"] as? Bool ?? false,
            options: options)
    }

    static func plan(_ request: CodexACPPermissionRequest, knownServer: String?) -> CodexACPPermissionPlan {
        let server = request.server ?? knownServer
        if request.isMCPToolApproval, server == AgentToolGrant.serverName {
            return optionID(for: .once, in: request.options).map { .select(optionID: $0) } ?? .cancel
        }
        return request.options.isEmpty ? .cancel : .ask
    }

    static func optionID(for response: AgentPermissionResponse,
                         in options: [CodexACPPermissionOption]) -> String? {
        let kinds = response == .once ? ["allow_once"] : ["reject_once", "reject_always"]
        for kind in kinds {
            if let option = options.first(where: { $0.kind == kind }) { return option.id }
        }
        return nil
    }

    static func permissionResult(optionID: String?) -> [String: Any] {
        guard let optionID else { return ["outcome": ["outcome": "cancelled"]] }
        return ["outcome": ["outcome": "selected", "optionId": optionID]]
    }

    static func initializeParams(version: String) -> [String: Any] {
        [
            "protocolVersion": protocolVersion,
            "clientCapabilities": [
                "fs": ["readTextFile": false, "writeTextFile": false],
                "terminal": false,
            ],
            "clientInfo": ["name": clientName, "title": "Voice Flow", "version": version],
        ]
    }

    static func mcpServerJSON(_ server: AgentToolMCPServer) -> [String: Any] {
        [
            "type": "http",
            "name": server.name,
            "url": server.url.absoluteString,
            "headers": server.headers.map { ["name": $0.name, "value": $0.value] },
        ]
    }

    static func sessionParams(resumeSessionID: String?, cwd: String, instructions: String,
                              mcpServers: [AgentToolMCPServer],
                              additionalDirectories: [String]) -> [String: Any] {
        var params: [String: Any] = [
            "cwd": cwd,
            "mcpServers": mcpServers.map(mcpServerJSON),
        ]
        if let resumeSessionID { params["sessionId"] = resumeSessionID }
        if !instructions.isEmpty {
            params["systemPrompt"] = ["mode": "append", "content": [["type": "text", "text": instructions]]]
        }
        if !additionalDirectories.isEmpty { params["additionalDirectories"] = additionalDirectories }
        return params
    }

    static func cancelParams(sessionID: String) -> [String: Any] { ["sessionId": sessionID] }

    static func setConfigParams(sessionID: String, configID: String, value: String) -> [String: Any] {
        ["sessionId": sessionID, "configId": configID, "value": value]
    }

    static func promptParams(sessionID: String, text: String, images: [Data]) -> [String: Any] {
        var prompt: [[String: Any]] = [["type": "text", "text": text]]
        for image in images {
            prompt.append(["type": "image", "mimeType": mimeType(of: image),
                           "data": image.base64EncodedString()])
        }
        return ["sessionId": sessionID, "prompt": prompt]
    }

    static func mimeType(of image: Data) -> String {
        image.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
    }

    static func activityLabel(kind: String?, server: String?, tool: String?, title: String) -> String {
        if server != nil { return "Using \(tool ?? title)" }
        switch kind {
        case "execute": return "Running a command"
        case "read", "search": return "Reading files"
        case "edit", "delete", "move": return "Editing files"
        case "fetch": return "Searching the web"
        case "think": return "Thinking"
        default: return title.isEmpty ? "Working" : title
        }
    }

    static func isSessionNotFound(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("no rollout found") || lower.contains("thread not found")
            || lower.contains("session not found") || lower.contains("invalid thread id")
            || lower.contains("unknown thread")
    }

    static func classify(_ message: String) -> CodexBackendError {
        let lower = message.lowercased()
        if lower.contains("usage limit") || lower.contains("rate limit") || lower.contains("quota") {
            return .usageLimit("Codex subscription limit reached — " + message)
        }
        if lower.contains("logged out") || lower.contains("not logged in") || lower.contains("401")
            || lower.contains("unauthorized") || lower.contains("authentication required") {
            return .notLoggedIn
        }
        return .turnFailed(message)
    }
}

struct CodexACPRuntimeFiles: Equatable {
    let node: String
    let adapter: URL
    let launcher: URL
    let codex: String
    let version: String

    static let directoryOverride = "VOICE_FLOW_CODEX_ACP_RUNTIME"

    static func directory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let override = environment[directoryOverride], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return Bundle.main.resourceURL?.appendingPathComponent("Runtime/CodexACP", isDirectory: true)
    }

    static func findNode(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        var candidates = ["/opt/homebrew/bin/node", "/usr/local/bin/node"]
        if let path = environment["PATH"] {
            candidates.append(contentsOf: path.split(separator: ":").map { String($0) + "/node" })
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func locate() throws -> CodexACPRuntimeFiles {
        guard let codex = CodexCLI.findBinary() else { throw CodexBackendError.notInstalled }
        guard CodexCLI.isLoggedIn else { throw CodexBackendError.notLoggedIn }
        guard let node = findNode() else {
            throw CodexBackendError.runtimeUnavailable("Node.js was not found; install it with `brew install node`.")
        }
        guard let directory = directory() else {
            throw CodexBackendError.runtimeUnavailable("the Codex ACP adapter is not bundled")
        }
        return try verify(directory: directory, node: node, codex: codex)
    }

    static func verify(directory: URL, node: String, codex: String) throws -> CodexACPRuntimeFiles {
        let adapter = directory.appendingPathComponent("codex-acp.mjs")
        let launcher = directory.appendingPathComponent("codex-launcher.sh")
        guard let manifestData = FileManager.default.contents(
                atPath: directory.appendingPathComponent("versions.json").path),
              let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
              let version = manifest["version"] as? String,
              let expected = manifest["adapterSHA256"] as? String,
              FileManager.default.isExecutableFile(atPath: launcher.path),
              let adapterData = FileManager.default.contents(atPath: adapter.path) else {
            throw CodexBackendError.runtimeUnavailable("the Codex ACP adapter files are missing")
        }
        guard SHA256.hash(data: adapterData).map({ String(format: "%02x", $0) }).joined() == expected else {
            throw CodexBackendError.runtimeUnavailable("the Codex ACP adapter failed its SHA-256 check")
        }
        return CodexACPRuntimeFiles(node: node, adapter: adapter, launcher: launcher,
                                    codex: codex, version: version)
    }

    func environment(source: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = CodexCLI.sanitizedEnvironment(source: source)
        let nodeDirectory = URL(fileURLWithPath: node).deletingLastPathComponent().path
        environment["PATH"] = ([nodeDirectory] + (environment["PATH"] ?? "/usr/bin:/bin")
            .split(separator: ":").map(String.init)).joined(separator: ":")
        environment["CODEX_PATH"] = launcher.path
        environment["VOICE_FLOW_CODEX_BINARY"] = codex
        environment["NO_BROWSER"] = "1"
        environment["INITIAL_AGENT_MODE"] = CodexACPPermissionProfile.restrictive.modeID
        return environment
    }
}

struct CodexTurn {
    let prompt: String
    let instructions: String
    let images: [Data]
    let resumeThread: String?
    let workingDirectory: URL
    let additionalDirectories: [String]
    let model: String?
    let reasoningEffort: String?
    let permissionProfile: CodexACPPermissionProfile
    let tools: AgentToolGrant?
}

struct CodexTurnEvents {
    let threadStarted: (String) -> Void
    let activity: (String) -> Void
    let text: (String) -> Void
    let permission: (AgentPermissionRequest) async -> AgentPermissionResponse
}

struct CodexTurnOutcome {
    let text: String
    let threadID: String
    let contextUsage: AgentContextUsage?
}

protocol CodexTurnRunning: AnyObject {
    func run(_ turn: CodexTurn, events: CodexTurnEvents) async throws -> CodexTurnOutcome
    func cancel(threadID: String)
    func shutdown()
}

final class CodexACPBackend: CodexTurnRunning {
    private struct LiveSession {
        let capability: String
        let cwd: String
        let roots: [String]
        let instructions: String
        let mcpServer: AgentToolMCPServer?
        let defaultModel: String?
        let defaultEffort: String?
        var lastUsed: Date
    }

    private final class TurnState {
        let events: CodexTurnEvents
        var text = ""
        var messageID: String?
        var toolServers: [String: String] = [:]
        var usage: AgentContextUsage?
        var cancelled = false
        init(events: CodexTurnEvents) { self.events = events }
    }

    static let handshakeTimeout: TimeInterval = 20
    static let cancelGrace: TimeInterval = 3
    static let maxLiveSessions = 8

    private let lock = NSLock()
    private let writeLock = NSLock()
    private var process: Process?
    private var stdin: FileHandle?
    private var stderrTail = Data()
    private var lineBuffer = Data()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<[String: Any]?, Error>] = [:]
    private var starting: Task<Void, Error>?
    private var live: [String: LiveSession] = [:]
    private var turns: [String: TurnState] = [:]
    private var acceptsHTTPMCP = false
    private let locateRuntime: () throws -> CodexACPRuntimeFiles

    init(locateRuntime: @escaping () throws -> CodexACPRuntimeFiles = CodexACPRuntimeFiles.locate) {
        self.locateRuntime = locateRuntime
    }

    func shutdown() {
        let active = lock.withLock { process }
        guard let active, active.isRunning else { return }
        ProcessTree.terminate(active.processIdentifier)
    }

    func cancel(threadID: String) {
        let state: TurnState? = lock.withLock {
            let state = turns[threadID]
            state?.cancelled = true
            return state
        }
        guard let state else { return }
        notify("session/cancel", CodexACPProtocol.cancelParams(sessionID: threadID))
        let active = lock.withLock { process }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + Self.cancelGrace) { [weak self] in
            guard let self else { return }
            let (wedged, others) = self.lock.withLock {
                (self.turns[threadID] === state, self.turns.count - 1)
            }
            guard wedged else { return }
            if others == 0, let active, active.isRunning {
                vflog("codex acp: a cancelled turn did not stop; ending the adapter")
                ProcessTree.terminate(active.processIdentifier)
            } else {
                vflog("codex acp: a turn ignored cancel; leaving the adapter to its other turns")
            }
        }
    }

    func run(_ turn: CodexTurn, events: CodexTurnEvents) async throws -> CodexTurnOutcome {
        let files = try locateRuntime()
        try await startIfNeeded(files)
        if turn.tools != nil, !lock.withLock({ acceptsHTTPMCP }) {
            throw CodexBackendError.runtimeUnavailable(
                "codex-acp \(files.version) does not accept HTTP MCP servers, so Voice Flow's screen tools cannot reach Codex")
        }
        let sessionID = try await openSession(turn)
        let state = TurnState(events: events)
        let claimed = lock.withLock { () -> Bool in
            guard turns[sessionID] == nil else { return false }
            turns[sessionID] = state
            return true
        }
        guard claimed else { throw CodexBackendError.turnFailed("Codex thread \(sessionID) is already running a turn.") }
        defer { lock.withLock { if turns[sessionID] === state { turns.removeValue(forKey: sessionID) } } }
        let stopIfCancelled = {
            if Task.isCancelled || self.lock.withLock({ state.cancelled }) { throw CancellationError() }
        }
        events.threadStarted(sessionID)
        try stopIfCancelled()
        try await configure(sessionID: sessionID, turn: turn)
        try stopIfCancelled()

        let prompt = { () async throws -> [String: Any]? in
            try await withTaskCancellationHandler(operation: {
                try await self.request("session/prompt", CodexACPProtocol.promptParams(
                    sessionID: sessionID, text: turn.prompt, images: turn.images))
            }, onCancel: {
                self.cancel(threadID: sessionID)
            })
        }
        let result: [String: Any]?
        if let tools = turn.tools, let capability = lock.withLock({ live[sessionID]?.capability }) {
            result = try await AgentToolSessionRegistry.shared.withSession(
                tools.session(capability: capability), prompt)
        } else {
            result = try await prompt()
        }
        let (cancelled, text, usage) = lock.withLock { (state.cancelled, state.text, state.usage) }
        if cancelled || CodexACPProtocol.stopReason(in: result) == "cancelled" { throw CancellationError() }
        return CodexTurnOutcome(text: text, threadID: sessionID, contextUsage: usage)
    }

    private func openSession(_ turn: CodexTurn) async throws -> String {
        let cwd = turn.workingDirectory.path
        if let thread = turn.resumeThread, let existing = lock.withLock({ live[thread] }) {
            if existing.cwd == cwd, existing.roots == turn.additionalDirectories,
               existing.instructions == turn.instructions,
               existing.mcpServer == turn.tools?.mcpServer(capability: existing.capability) {
                lock.withLock { live[thread]?.lastUsed = Date() }
                return thread
            }
            lock.withLock { _ = live.removeValue(forKey: thread) }
            _ = try? await request("session/close", ["sessionId": thread])
        }
        let capability = try AgentToolGrant.newCapability()
        let server = turn.tools?.mcpServer(capability: capability)
        let params = CodexACPProtocol.sessionParams(
            resumeSessionID: turn.resumeThread, cwd: cwd, instructions: turn.instructions,
            mcpServers: server.map { [$0] } ?? [], additionalDirectories: turn.additionalDirectories)
        let result: [String: Any]?
        let sessionID: String
        if let thread = turn.resumeThread {
            do {
                result = try await request("session/resume", params)
            } catch CodexBackendError.turnFailed(let message) where CodexACPProtocol.isSessionNotFound(message) {
                throw CodexBackendError.threadNotFound(thread)
            }
            sessionID = thread
        } else {
            result = try await request("session/new", params)
            guard let id = result?["sessionId"] as? String, !id.isEmpty else {
                throw CodexBackendError.turnFailed("Codex ACP returned no session id.")
            }
            sessionID = id
        }
        let session = LiveSession(
            capability: capability, cwd: cwd, roots: turn.additionalDirectories,
            instructions: turn.instructions, mcpServer: server,
            defaultModel: CodexACPProtocol.currentValue(of: "model", in: result),
            defaultEffort: CodexACPProtocol.currentValue(of: "reasoning_effort", in: result),
            lastUsed: Date())
        let evicted: [String] = lock.withLock {
            live[sessionID] = session
            let idle = live.filter { $0.key != sessionID && turns[$0.key] == nil }
                .sorted { $0.value.lastUsed < $1.value.lastUsed }
            let excess = live.count - Self.maxLiveSessions
            guard excess > 0 else { return [] }
            let chosen = idle.prefix(excess).map(\.key)
            chosen.forEach { live.removeValue(forKey: $0) }
            return chosen
        }
        for id in evicted { Task { _ = try? await self.request("session/close", ["sessionId": id]) } }
        return sessionID
    }

    private func configure(sessionID: String, turn: CodexTurn) async throws {
        do {
            _ = try await request("session/set_config_option", CodexACPProtocol.setConfigParams(
                sessionID: sessionID, configID: "mode", value: turn.permissionProfile.modeID))
        } catch {
            lock.withLock { _ = live.removeValue(forKey: sessionID) }
            throw CodexBackendError.turnFailed(
                "Codex could not apply the \(turn.permissionProfile.rawValue) permission profile: \(error.localizedDescription)")
        }
        let defaults = lock.withLock { live[sessionID] }
        let choices = [("model", turn.model ?? defaults?.defaultModel),
                       ("reasoning_effort", turn.reasoningEffort ?? defaults?.defaultEffort)]
        for case let (configID, value?) in choices where !value.isEmpty {
            do {
                _ = try await request("session/set_config_option", CodexACPProtocol.setConfigParams(
                    sessionID: sessionID, configID: configID, value: value))
            } catch {
                vflog("codex acp: \(configID)=\(value) was not applied: \(error.localizedDescription)")
            }
        }
    }

    private func startIfNeeded(_ files: CodexACPRuntimeFiles) async throws {
        let task: Task<Void, Error>? = lock.withLock {
            if let starting { return starting }
            if process?.isRunning == true { return nil }
            let task = Task { try await self.launch(files) }
            starting = task
            return task
        }
        guard let task else { return }
        defer { lock.withLock { if starting == task { starting = nil } } }
        try await task.value
    }

    private func launch(_ files: CodexACPRuntimeFiles) async throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: files.node)
        proc.arguments = [files.adapter.path]
        proc.environment = files.environment()
        proc.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        proc.standardInput = input
        proc.standardOutput = output
        proc.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self else { return }
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                self.processEnded(proc, reason: "the Codex ACP adapter exited")
                return
            }
            self.consume(chunk)
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            self?.lock.withLock {
                guard let self else { return }
                self.stderrTail.append(chunk)
                if self.stderrTail.count > 8_192 { self.stderrTail = self.stderrTail.suffix(8_192) }
            }
        }
        proc.terminationHandler = { [weak self] ended in
            self?.processEnded(ended, reason: "the Codex ACP adapter exited with status \(ended.terminationStatus)")
        }
        do {
            try proc.run()
        } catch {
            throw CodexBackendError.runtimeUnavailable(error.localizedDescription)
        }
        lock.withLock {
            process = proc
            stdin = input.fileHandleForWriting
            lineBuffer = Data()
            stderrTail = Data()
        }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        do {
            let initialized = try await withThrowingTaskGroup(of: [String: Any]?.self) { group in
                group.addTask {
                    try await self.request("initialize", CodexACPProtocol.initializeParams(version: version))
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(Self.handshakeTimeout * 1_000_000_000))
                    let reason = "the Codex ACP adapter did not answer initialize within \(Int(Self.handshakeTimeout)) s"
                    ProcessTree.terminate(proc.processIdentifier)
                    self.processEnded(proc, reason: reason)
                    throw CodexBackendError.runtimeUnavailable(reason)
                }
                let first = try await group.next()!
                group.cancelAll()
                return first
            }
            let http = CodexACPProtocol.acceptsHTTPMCP(initialized)
            lock.withLock { acceptsHTTPMCP = http }
            vflog("codex acp: adapter \(files.version) ready with \(files.codex)\(http ? "" : "; no HTTP MCP support")")
        } catch {
            ProcessTree.terminate(proc.processIdentifier)
            processEnded(proc, reason: "the Codex ACP adapter failed to initialize")
            throw error
        }
    }

    private func processEnded(_ proc: Process, reason: String) {
        let ended = lock.withLock { () -> (waiting: [CheckedContinuation<[String: Any]?, Error>], tail: String)? in
            guard process === proc else { return nil }
            process = nil
            stdin = nil
            acceptsHTTPMCP = false
            live.removeAll()
            let waiting = Array(pending.values)
            pending.removeAll()
            return (waiting, String(data: stderrTail.suffix(1_024), encoding: .utf8) ?? "")
        }
        guard let (waiting, tail) = ended else { return }
        vflog("codex acp: \(reason)")
        let message = tail.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").last
            .map { "\(reason): \($0)" } ?? reason
        for continuation in waiting { continuation.resume(throwing: CodexBackendError.turnFailed(message)) }
    }

    private func request(_ method: String, _ params: [String: Any]) async throws -> [String: Any]? {
        try await withCheckedThrowingContinuation { continuation in
            let id: Int = lock.withLock {
                let value = nextID
                nextID += 1
                pending[value] = continuation
                return value
            }
            guard send(["jsonrpc": "2.0", "id": id, "method": method, "params": params]) else {
                let waiting = lock.withLock { pending.removeValue(forKey: id) }
                waiting?.resume(throwing: CodexBackendError.turnFailed("the Codex ACP adapter is not running"))
                return
            }
        }
    }

    private func notify(_ method: String, _ params: [String: Any]) {
        _ = send(["jsonrpc": "2.0", "method": method, "params": params])
    }

    private func reply(_ id: CodexACPRequestID, result: [String: Any]? = nil, error: String? = nil) {
        var message: [String: Any] = ["jsonrpc": "2.0", "id": id.json]
        if let error {
            message["error"] = ["code": -32601, "message": error]
        } else {
            message["result"] = result ?? [:]
        }
        _ = send(message)
    }

    @discardableResult
    private func send(_ object: [String: Any]) -> Bool {
        guard let handle = lock.withLock({ stdin }),
              var data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        data.append(0x0A)
        return writeLock.withLock {
            do {
                try handle.write(contentsOf: data)
                return true
            } catch {
                return false
            }
        }
    }

    private func consume(_ chunk: Data) {
        var lines: [Data] = []
        lock.withLock {
            lineBuffer.append(chunk)
            while let newline = lineBuffer.firstIndex(of: 0x0A) {
                lines.append(Data(lineBuffer.prefix(upTo: newline)))
                lineBuffer.removeSubrange(...newline)
            }
        }
        for line in lines where !line.isEmpty { handle(line) }
    }

    private func handle(_ line: Data) {
        guard let message = CodexACPProtocol.decode(line) else { return }
        switch message {
        case .response(let id, let error):
            let continuation = lock.withLock { pending.removeValue(forKey: id) }
            if let error {
                continuation?.resume(throwing: CodexACPProtocol.classify(error))
            } else {
                continuation?.resume(returning: CodexACPProtocol.result(of: line))
            }
        case .agentText(let sessionID, let messageID, let text):
            guard let state = lock.withLock({ turns[sessionID] }), !text.isEmpty else { return }
            let piece: String = lock.withLock {
                let separator = !state.text.isEmpty && messageID != nil
                    && state.messageID != nil && messageID != state.messageID ? "\n\n" : ""
                if messageID != nil { state.messageID = messageID }
                state.text += separator + text
                return separator + text
            }
            state.events.text(piece)
        case .toolCall(let sessionID, let toolCallID, let title, let kind, let server, let tool):
            guard let state = lock.withLock({ turns[sessionID] }) else { return }
            if let server { lock.withLock { state.toolServers[toolCallID] = server } }
            state.events.activity(CodexACPProtocol.activityLabel(
                kind: kind, server: server, tool: tool, title: title))
        case .usage(let sessionID, let usage):
            guard let state = lock.withLock({ turns[sessionID] }) else { return }
            lock.withLock { state.usage = usage }
        case .permission(let request):
            answer(request)
        case .clientRequest(let id, let method):
            reply(id, error: "Voice Flow does not offer \(method).")
        case .other:
            break
        }
    }

    private func answer(_ request: CodexACPPermissionRequest) {
        let state = lock.withLock { turns[request.sessionID] }
        let known = state.flatMap { state in
            request.toolCallID.flatMap { id in lock.withLock { state.toolServers[id] } }
        }
        guard let state else {
            reply(request.id, result: CodexACPProtocol.permissionResult(optionID: nil))
            return
        }
        switch CodexACPProtocol.plan(request, knownServer: known) {
        case .select(let optionID):
            reply(request.id, result: CodexACPProtocol.permissionResult(optionID: optionID))
        case .cancel:
            reply(request.id, result: CodexACPProtocol.permissionResult(optionID: nil))
        case .ask:
            Task {
                let response = await state.events.permission(AgentPermissionRequest(
                    id: "\(request.sessionID):\(request.id.json)", title: request.title, detail: request.detail))
                self.reply(request.id, result: CodexACPProtocol.permissionResult(
                    optionID: CodexACPProtocol.optionID(for: response, in: request.options)))
            }
        }
    }
}
