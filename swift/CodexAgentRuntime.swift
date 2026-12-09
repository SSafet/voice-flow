import Foundation

final class CodexAgentRuntime: AgentRuntime {
    let kind: AgentRuntimeKind = .codex
    let capabilities = AgentRuntimeCapabilities(
        images: true, nativeTools: true, skills: true,
        externalMCP: false, permissions: true)

    private let backend: any CodexTurnRunning
    private let toolServer: AgentToolServer
    private let lock = NSLock()
    private var threads: [UUID: String] = [:]
    private var pendingCancels: Set<UUID> = []

    init(backend: any CodexTurnRunning = CodexACPBackend(), toolServer: AgentToolServer = .shared) {
        self.backend = backend
        self.toolServer = toolServer
    }

    func status() async -> AgentRuntimeStatus {
        do {
            let files = try CodexACPRuntimeFiles.locate()
            let cli = CodexCLI.version(binary: files.codex)
            return AgentRuntimeStatus(
                health: .healthy, version: cli,
                detail: "Runs over ACP (codex-acp \(files.version)) with \(files.codex)\(cli.map { " \($0)" } ?? "").")
        } catch CodexBackendError.notInstalled {
            return AgentRuntimeStatus(health: .stopped, version: nil, detail: "Codex CLI is not installed.")
        } catch CodexBackendError.notLoggedIn {
            return AgentRuntimeStatus(health: .degraded, version: nil, detail: "Codex CLI is not signed in.")
        } catch {
            return AgentRuntimeStatus(health: .degraded, version: nil, detail: error.localizedDescription)
        }
    }

    func run(_ request: AgentTurnRequest,
             binding: RuntimeBinding?,
             emit: @escaping (AgentRuntimeEvent) -> Void) async throws -> AgentTurnResult {
        let canReuseInstructions = binding?.instructionFingerprint
            == AgentInstructionEncoding.fingerprint(request.instructions)
        let resumeThread = canReuseInstructions ? binding?.externalSessionID : nil
        let prompt = binding?.externalSessionID != nil && !canReuseInstructions
            ? Self.withHandoff(request)
            : request.prompt
        defer {
            lock.withLock {
                threads.removeValue(forKey: request.turnID)
                pendingCancels.remove(request.turnID)
            }
        }
        do {
            let tools = try AgentToolGrant.prepare(
                turnID: request.turnID, conversationID: request.conversationID,
                assistant: request.assistant, directory: request.workingDirectory,
                trustProfile: request.trustProfile, server: toolServer)
            let turn = CodexTurn(
                prompt: prompt, instructions: request.instructions, images: request.screenshots,
                resumeThread: resumeThread, workingDirectory: request.workingDirectory,
                additionalDirectories: request.extraWritableRoots,
                model: request.model.flatMap { $0.model.isEmpty ? nil : $0.model },
                reasoningEffort: request.model?.reasoningEffort,
                permissionProfile: CodexACPPermissionProfile.select(
                    trustProfile: request.trustProfile, dial: tools.policy.dial),
                tools: tools)
            let outcome = try await runTurn(turn, request: request, emit: emit)
            let usage = (outcome.contextUsage ?? CodexRolloutUsage.read(threadID: outcome.threadID)).map {
                AgentUsage(inputTokens: nil, outputTokens: nil, costUSD: nil, contextUsage: $0)
            }
            if let usage { emit(.usage(usage)) }
            emit(.completed(text: outcome.text))
            return AgentTurnResult(
                externalSessionID: outcome.threadID, runtimeVersion: nil,
                text: outcome.text, usage: usage)
        } catch is CancellationError {
            emit(.interrupted)
            throw CancellationError()
        } catch {
            let failure = AgentRuntimeFailure(
                code: "codex_turn_failed", message: error.localizedDescription, retryable: true)
            emit(.failed(failure))
            throw failure
        }
    }

    func cancel(turnID: UUID) async {
        let threadID: String? = lock.withLock {
            if let id = threads[turnID] { return id }
            pendingCancels.insert(turnID)
            return nil
        }
        guard let threadID else { return }
        backend.cancel(threadID: threadID)
    }

    func shutdown() {
        backend.shutdown()
    }

    private func runTurn(_ turn: CodexTurn, request: AgentTurnRequest,
                         emit: @escaping (AgentRuntimeEvent) -> Void) async throws -> CodexTurnOutcome {
        let events = CodexTurnEvents(
            threadStarted: { [weak self] id in
                guard let self else { return }
                let cancelNow: Bool = self.lock.withLock {
                    self.threads[request.turnID] = id
                    return self.pendingCancels.remove(request.turnID) != nil
                }
                emit(.started(externalSessionID: id))
                if cancelNow { self.backend.cancel(threadID: id) }
            },
            activity: { emit(.activity($0)) },
            text: { emit(.textDelta(partID: "codex-agent", delta: $0)) },
            permission: { permission in
                emit(.permission(permission))
                return await AgentPermissionBroker.shared.request(AgentPermissionPrompt(
                    id: "codex:\(permission.id)", conversationID: request.conversationID,
                    runID: request.turnID, title: permission.title, detail: permission.detail))
            })
        do {
            return try await backend.run(turn, events: events)
        } catch CodexBackendError.threadNotFound(let id) where turn.resumeThread != nil {
            vflog("codex: thread \(id) is gone — starting fresh with the canonical handoff")
            emit(.activity("Resuming from history"))
            let fresh = CodexTurn(
                prompt: Self.withHandoff(request), instructions: turn.instructions, images: turn.images,
                resumeThread: nil, workingDirectory: turn.workingDirectory,
                additionalDirectories: turn.additionalDirectories, model: turn.model,
                reasoningEffort: turn.reasoningEffort, permissionProfile: turn.permissionProfile,
                tools: turn.tools)
            return try await backend.run(fresh, events: events)
        }
    }

    private static func withHandoff(_ request: AgentTurnRequest) -> String {
        [AgentPromptComposer.canonicalHandoff(request.priorMessages), request.prompt]
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}
