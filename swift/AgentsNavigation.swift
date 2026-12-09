import Foundation

enum AgentsDestination: String, CaseIterable {
    case assistants
    case automations
}

enum AgentsThreadSource: String, Hashable {
    case assistant
    case mcp
}

struct AgentsThreadID: Hashable {
    let source: AgentsThreadSource
    let value: String
}

enum AgentsObjectID: Hashable {
    case assistant(slug: String)
    case automation(jobID: String)
    case thread(AgentsThreadID)
}

struct FloraChatInput: Equatable {
    let id: String
    let title: String
    let updatedAt: Date
    let unread: Bool
    let interrupted: Bool
    let running: Bool
}

enum FloraChatStatus: Equatable {
    case running
    case interrupted
    case updated(Date)
}

struct FloraChatRow: Equatable {
    let id: String
    let title: String
    let unread: Bool
    let status: FloraChatStatus
}

enum FloraChatProjection {
    static let limit = 50

    static func rows(_ chats: [FloraChatInput]) -> [FloraChatRow] {
        chats.sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }
        .prefix(limit)
        .map { chat in
            let status: FloraChatStatus = chat.running ? .running
                : chat.interrupted ? .interrupted : .updated(chat.updatedAt)
            let title = chat.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return FloraChatRow(id: chat.id, title: title.isEmpty ? "New chat" : title,
                                unread: chat.unread, status: status)
        }
    }
}

enum AgentsAutomationState: String, CaseIterable {
    case queued
    case running
    case blocked
    case failed
    case completed
    case cancelled
    case disabled
}

enum AgentsAutomationGroup: Int, CaseIterable {
    case needsAttention
    case activeUpcoming
    case ready
    case disabled

    var label: String {
        switch self {
        case .needsAttention: return "Needs attention"
        case .activeUpcoming: return "Active & upcoming"
        case .ready: return "Ready"
        case .disabled: return "Disabled"
        }
    }
}

struct AgentsAutomationProjectionInput: Equatable {
    let id: String
    let name: String
    let assistantName: String
    let updatedAt: Date
    let state: AgentsAutomationState
    let isEnabled: Bool

    init(id: String, name: String, assistantName: String,
         updatedAt: Date, state: AgentsAutomationState,
         isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.assistantName = assistantName
        self.updatedAt = updatedAt
        self.state = state
        self.isEnabled = isEnabled
    }
}

enum AgentsAutomationProjection {
    static func group(for automation: AgentsAutomationProjectionInput) -> AgentsAutomationGroup {
        if !automation.isEnabled { return .disabled }
        switch automation.state {
        case .blocked, .failed:
            return .needsAttention
        case .running, .queued:
            return .activeUpcoming
        case .completed:
            return .ready
        case .cancelled, .disabled:
            return .disabled
        }
    }

    static func grouped(_ automations: [AgentsAutomationProjectionInput])
        -> [AgentsAutomationGroup: [AgentsAutomationProjectionInput]] {
        var result: [AgentsAutomationGroup: [AgentsAutomationProjectionInput]] = [:]
        for automation in automations {
            result[group(for: automation), default: []].append(automation)
        }
        for group in AgentsAutomationGroup.allCases {
            result[group]?.sort { lhs, rhs in
                let lhsRank = stateRank(lhs.state)
                let rhsRank = stateRank(rhs.state)
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                if lhs.name != rhs.name {
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }
                return lhs.id < rhs.id
            }
        }
        return result
    }

    private static func stateRank(_ state: AgentsAutomationState) -> Int {
        switch state {
        case .blocked: return 0
        case .failed: return 1
        case .running: return 0
        case .queued: return 1
        case .completed: return 0
        case .disabled: return 0
        case .cancelled: return 1
        }
    }
}
