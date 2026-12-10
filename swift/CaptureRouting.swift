import Foundation

/// What the user is collecting. Destination is deliberately not encoded here:
/// the same capability can paste, feed the assistant, message one MCP session,
/// or remain only in Dictations.
enum CaptureCapability: String, Codable, Equatable {
    case dictate
    case snapshot
    case continuous
}

/// Input to route resolution. It is not stored beside the resolved route, so
/// policy and route can never drift apart later in the run.
enum CaptureDeliveryPolicy: Equatable {
    case contextual
    case historyOnly
}

/// A conversation counts only while its concrete surface is visible.
enum ConversationFocus: Equatable {
    case none
    case assistant
    case session(String)
}

/// Stable identity for the application that owned focus when capture began.
/// Re-resolving by PID avoids one mutable `Paster` target shared by pending runs.
struct PasteTarget: Equatable {
    let processIdentifier: pid_t
    let name: String
}

enum CaptureRoute {
    case paste(PasteTarget)
    case assistant
    case session(id: String, interaction: PendingInteraction?)
    case historyOnly
}

enum CaptureRunPhase: Equatable {
    case recording
    case awaitingTranscription
    case ready
    case delivering
    case delivered
    case failed
}

enum SnapshotState {
    case notNeeded
    case pending
    case captured(path: String, data: Data)
    case unavailable

    var isTerminal: Bool {
        switch self {
        case .pending: return false
        case .notNeeded, .captured, .unavailable: return true
        }
    }
}

enum CaptureTrigger {
    case hold
    case toggle
}

enum CaptureHoldPolicy {
    static let longestTap: TimeInterval = 0.3
    static let longestChord: TimeInterval = 0.6
    /// Nobody types a shortcut this slowly, so a hold this long before
    /// another key joined it was a person talking.
    static let shortestTalkBeforeOtherKey: TimeInterval = 2.0

    enum OtherKeyOutcome: Equatable {
        case discard
        case keepInInbox
    }

    static func isDictation(heldFor seconds: TimeInterval, pressedWithChord: Bool) -> Bool {
        seconds >= (pressedWithChord ? longestChord : longestTap)
    }

    /// The Dictate keys were held when another key or modifier joined them.
    static func afterOtherKey(heldFor seconds: TimeInterval) -> OtherKeyOutcome {
        seconds >= shortestTalkBeforeOtherKey ? .keepInInbox : .discard
    }
}

enum CaptureDeliveryOrder {
    static func mustWait(_ run: CaptureRun, runs: [UUID: CaptureRun], drawing: Bool) -> Bool {
        guard case .paste = run.route else { return false }
        return drawing || runs.values.contains { other in
            guard case .paste = other.route, other.startedAt < run.startedAt else { return false }
            return [.recording, .awaitingTranscription, .ready].contains(other.phase)
        }
    }
}

enum CaptureStopPolicy {
    /// Hotkey releases may stop only the capability that owns them. Callers
    /// without an expected capability are explicit, internal stop requests.
    static func permits(active: CaptureCapability, requestedBy owner: CaptureCapability?) -> Bool {
        owner == nil || active == owner
    }
}

enum GrownConversationFocus {
    /// A grown Assistant reply is a visible conversation even though it has
    /// no MCP session id. Session push stacks retain their existing id route.
    static func resolve(routesToAssistant: Bool, sessionId: String?) -> ConversationFocus {
        if routesToAssistant { return .assistant }
        if let sessionId { return .session(sessionId) }
        return .none
    }
}

struct CaptureRun {
    let id: UUID
    let capability: CaptureCapability
    /// Frozen at capture start; only a hold ended by a shortcut narrows it
    /// to `.historyOnly` (`CaptureHoldPolicy.afterOtherKey`).
    var route: CaptureRoute
    let startedAt: Date
    /// Display selected when the hotkey began; never recomputed by an async
    /// screenshot or transcription callback.
    let display: DisplayContext?
    /// Continue-append (ticket #36): the dictation-history entry this run's
    /// transcript appends to. Frozen at capture start so later UI changes
    /// cannot reroute the result to a different entry.
    let appendEntryId: String?
    let trigger: CaptureTrigger
    var pressedWithChord = false
    var releasedAt: Date?
    var transcriptionFailed = false
    var drawing: AnnotationDrawing?
    var phase: CaptureRunPhase = .recording
    var transcript: String?
    var snapshot: SnapshotState
    var continuousSummary: CaptureSummary?
    var continuousScreenshots: [Data] = []

    init(id: UUID, capability: CaptureCapability, route: CaptureRoute,
         startedAt: Date, display: DisplayContext? = nil, snapshot: SnapshotState,
         appendEntryId: String? = nil, trigger: CaptureTrigger = .toggle) {
        self.id = id
        self.capability = capability
        self.route = route
        self.startedAt = startedAt
        self.display = display
        self.snapshot = snapshot
        self.appendEntryId = appendEntryId
        self.trigger = trigger
    }

    var isReadyToDeliver: Bool {
        guard transcript != nil else { return false }
        switch capability {
        case .dictate, .snapshot:
            return snapshot.isTerminal
        case .continuous:
            return continuousSummary != nil
        }
    }
}

enum CaptureRouter {
    static func resolve(
        policy: CaptureDeliveryPolicy,
        focus: ConversationFocus,
        pasteTarget: PasteTarget?,
        pendingInteraction: PendingInteraction?
    ) -> CaptureRoute {
        if policy == .historyOnly { return .historyOnly }
        switch focus {
        case .assistant:
            return .assistant
        case .session(let id):
            let interaction = pendingInteraction?.sessionId == id ? pendingInteraction : nil
            return .session(id: id, interaction: interaction)
        case .none:
            return pasteTarget.map(CaptureRoute.paste) ?? .historyOnly
        }
    }
}

enum CaptureCorrelation {
    /// Resolve final backend output to its run. Missing IDs are accepted only
    /// for one-release backend compatibility when ownership is unambiguous.
    static func resolve(requestId: String?, runs: [UUID: CaptureRun]) -> UUID? {
        if let requestId, let id = UUID(uuidString: requestId), runs[id] != nil { return id }
        let pending = runs.values.filter { $0.phase == .awaitingTranscription }
        return pending.count == 1 ? pending[0].id : nil
    }
}

enum RecordingStatus: Equatable {
    case off
    case voice
    case voiceAndFrames(Int)

    static func of(capability: CaptureCapability?, frames: Int) -> RecordingStatus {
        switch capability {
        case nil: return .off
        case .continuous?: return .voiceAndFrames(max(0, frames))
        case .dictate?, .snapshot?: return .voice
        }
    }

    var badge: String? {
        switch self {
        case .off: return nil
        case .voice: return "REC · voice"
        case .voiceAndFrames(let frames): return "REC · \(frames) \(frames == 1 ? "frame" : "frames")"
        }
    }

    var frames: Int? {
        if case .voiceAndFrames(let frames) = self { return frames }
        return nil
    }
}
