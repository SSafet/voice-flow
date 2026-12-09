import Foundation
import Darwin

struct AgentRuntimeCapabilities: Equatable {
    let images: Bool
    let nativeTools: Bool
    let skills: Bool
    let externalMCP: Bool
    let permissions: Bool
}

struct AgentModelSelection: Codable, Equatable {
    let provider: String
    let model: String
    /// How hard the model should think, when the model exposes the knob.
    /// Provider-specific and deliberately a free string — OpenCode calls this
    /// a model *variant* ("minimal"/"low"/"high"/"max" depending on provider),
    /// codex takes the same idea as `model_reasoning_effort`. Nil means the
    /// provider default, so an unset config behaves exactly as before.
    let reasoningEffort: String?

    init(provider: String, model: String, reasoningEffort: String? = nil) {
        self.provider = provider
        self.model = model
        self.reasoningEffort = AgentReasoningEffort.normalized(reasoningEffort)
    }

    /// Codex picks its model from the user's own codex settings unless the
    /// composer chose one; Voice Flow overrides that and how hard it thinks.
    /// Nil when there is nothing to override, so that path keeps sending no
    /// model config at all.
    static func codex(model: String? = nil, reasoningEffort: String?) -> AgentModelSelection? {
        let chosen = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let effort = AgentReasoningEffort.normalized(reasoningEffort)
        guard !chosen.isEmpty || effort != nil else { return nil }
        return AgentModelSelection(provider: "codex", model: chosen, reasoningEffort: effort)
    }
}

struct AgentTurnRequest {
    let turnID: UUID
    let conversationID: String
    let assistant: AssistantDefinition?
    let priorMessages: [AssistantHistoryMessage]
    let prompt: String
    let screenshots: [Data]
    let workingDirectory: URL
    let extraWritableRoots: [String]
    let trustProfile: AgentTrustProfile
    let model: AgentModelSelection?
    /// Assistant persona, selected skills, and authored guidance. Kept apart
    /// from user input at every transport boundary, including retries.
    var instructions: String = ""
    var sourceContext: String = ""
    var sourceAccessMode: AgentSourceAccessMode = .standard

    func replacingPrompt(_ value: String) -> AgentTurnRequest {
        AgentTurnRequest(
            turnID: turnID, conversationID: conversationID,
            assistant: assistant, priorMessages: priorMessages,
            prompt: value, screenshots: screenshots,
            workingDirectory: workingDirectory,
            extraWritableRoots: extraWritableRoots,
            trustProfile: trustProfile, model: model, instructions: instructions,
            sourceContext: sourceContext, sourceAccessMode: sourceAccessMode)
    }
}

struct AgentPermissionRequest: Equatable {
    let id: String
    let title: String
    let detail: String
}

enum AgentRuntimeEvent {
    case started(externalSessionID: String)
    case activity(String)
    case textDelta(partID: String, delta: String)
    case permission(AgentPermissionRequest)
    case usage(AgentUsage)
    case completed(text: String)
    case failed(AgentRuntimeFailure)
    case interrupted
}

struct AgentRuntimeFailure: LocalizedError, Equatable {
    let code: String
    let message: String
    let retryable: Bool

    var errorDescription: String? { message }
}

enum AgentRuntimeHealth: String, Equatable {
    case starting
    case healthy
    case degraded
    case crashed
    case versionMismatch
    case stopped
}

struct AgentRuntimeStatus: Equatable {
    let health: AgentRuntimeHealth
    let version: String?
    let detail: String?
}

struct AgentTurnResult {
    let externalSessionID: String?
    let runtimeVersion: String?
    let text: String
    let usage: AgentUsage?
}

protocol AgentRuntime: AnyObject {
    var kind: AgentRuntimeKind { get }
    var capabilities: AgentRuntimeCapabilities { get }
    func status() async -> AgentRuntimeStatus
    func run(_ request: AgentTurnRequest,
             binding: RuntimeBinding?,
             emit: @escaping (AgentRuntimeEvent) -> Void) async throws -> AgentTurnResult
    func cancel(turnID: UUID) async
}

enum ProcessTree {
    static func descendants(of parent: pid_t) -> [pid_t] {
        var result: [pid_t] = []
        var queue: [pid_t] = [parent]
        var seen: Set<pid_t> = [parent]
        while let current = queue.first {
            queue.removeFirst()
            var children = [pid_t](repeating: 0, count: 128)
            let bytes = proc_listchildpids(
                current, &children,
                Int32(children.count * MemoryLayout<pid_t>.size))
            guard bytes > 0 else { continue }
            let count = min(Int(bytes) / MemoryLayout<pid_t>.size, children.count)
            for child in children.prefix(count) where child > 0 && !seen.contains(child) {
                seen.insert(child)
                result.append(child)
                queue.append(child)
            }
        }
        return result
    }

    static func terminate(_ pid: pid_t) {
        let descendants = descendants(of: pid)
        descendants.reversed().forEach { kill($0, SIGTERM) }
        kill(pid, SIGTERM)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1) {
            descendants.reversed().forEach { child in
                if kill(child, 0) == 0 { kill(child, SIGKILL) }
            }
            if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
    }
}
