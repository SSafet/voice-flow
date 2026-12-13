import Foundation

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Session player — pure pieces (ticket VF-48)
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// Read-aloud of a push stack plays a queue of SENTENCES, so skips are
// exact (skip = another queue index) and the karaoke highlight is always
// in sync. These types are pure so the boundary rules are testable.

/// Splits speakable text into the sentences the player queues — the same
/// boundary rules the live reply speaker uses: cut after . ! ? or at a
/// newline once a chunk is long enough to not sound choppy, force-cut
/// overlong runs at a space.
enum SpeechSentencer {
    static let minLength = 25
    static let maxLength = 360

    static func sentences(of text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var previous: Character = " "
        for character in text {
            if character == "\n" {
                if current.count >= minLength { flush(&current, into: &result) }
                else if !current.isEmpty { current.append(" ") }
                previous = " "
                continue
            }
            current.append(character)
            if current.count >= minLength,
               ".!?".contains(previous),
               character == " " {
                // The boundary sits after sentence-ending punctuation, at
                // the following space — "v1.2" or "3.14" never split.
                current.removeLast()
                flush(&current, into: &result)
            } else if current.count >= maxLength, character == " " {
                current.removeLast()
                flush(&current, into: &result)
            }
            previous = character
        }
        flush(&current, into: &result)
        return result
    }

    static func paragraphs(of text: String) -> [[String]] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .split { $0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { sentences(of: $0.joined(separator: "\n")) }
            .filter { !$0.isEmpty }
    }

    static func splitLongLead(_ paragraphs: [[String]], maxLeadLength: Int = 110, minClauseLength: Int = 35) -> [[String]] {
        guard var firstParagraph = paragraphs.first, let lead = firstParagraph.first,
              lead.count > maxLeadLength,
              let split = leadClauseSplit(in: lead, minLength: minClauseLength, maxLength: maxLeadLength) else {
            return paragraphs
        }
        let head = String(lead[..<split]).trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = String(lead[split...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty, tail.count >= minClauseLength else { return paragraphs }
        firstParagraph.replaceSubrange(0...0, with: [head, tail])
        var updated = paragraphs
        updated[0] = firstParagraph
        return updated
    }

    private static func leadClauseSplit(in text: String, minLength: Int, maxLength: Int) -> String.Index? {
        var bestStrong: String.Index?
        var bestComma: String.Index?
        var count = 0
        var index = text.startIndex
        while index < text.endIndex, count <= maxLength {
            let ch = text[index]
            let next = text.index(after: index)
            count += 1
            if count >= minLength, next < text.endIndex, text[next] == " " {
                if ";:—–".contains(ch) {
                    bestStrong = next
                } else if ch == "," {
                    bestComma = next
                }
            }
            index = next
        }
        return bestStrong ?? bestComma
    }

    private static func flush(_ chunk: inout String, into result: inout [String]) {
        let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
        chunk = ""
        guard !trimmed.isEmpty else { return }
        result.append(trimmed)
    }
}

/// Which pushes a session read-aloud plays (ticket VF-53). Fresh = active
/// (not retired to done history) and neither spoken nor answered — matching
/// what the pill actually shows. Fully caught up, an explicit press replays
/// only the NEWEST push, never the whole retained archive from the top.
enum PushSpeechSelection {
    struct Item {
        let spoken: Bool
        let answered: Bool
        let done: Bool
    }

    static func selection(for items: [Item]) -> (indices: [Int], replay: Bool) {
        let active = items.indices.filter { !items[$0].done }
        let fresh = active.filter { !items[$0].spoken && !items[$0].answered }
        if !fresh.isEmpty { return (fresh, false) }
        if let newestActive = active.last { return ([newestActive], true) }
        if let newest = items.indices.last { return ([newest], true) }
        return ([], true)
    }
}

/// Maps the player's flat sentence queue back onto the stack's messages:
/// chunk index → (message ordinal, sentence within it) — the "2/3" label
/// and the per-push consumption cursor both read from here.
struct PlaybackQueueMap {
    /// Sentence count per queued message, in play order.
    let counts: [Int]

    var totalChunks: Int { counts.reduce(0, +) }
    var itemCount: Int { counts.count }

    func position(ofChunk chunk: Int) -> (item: Int, sentence: Int) {
        var remaining = chunk
        for (item, count) in counts.enumerated() {
            if remaining < count { return (item, remaining) }
            remaining -= count
        }
        return (max(0, counts.count - 1), max(0, (counts.last ?? 1) - 1))
    }

    func firstChunk(ofItem item: Int) -> Int {
        counts.prefix(max(0, item)).reduce(0, +)
    }

    /// Messages fully BEFORE this chunk — everything the listener has heard
    /// (or deliberately skipped past).
    func completedItems(beforeChunk chunk: Int) -> Int {
        position(ofChunk: chunk).item
    }
}

/// One player, many inputs (VF-48 unification): whatever is being read —
/// a session's push stack, the assistant's reply, selected text, pasted
/// text — feeds the SAME band/waveform/karaoke/transport. The context
/// only says where the sentences came from, so consumption and karaoke
/// land on the right surface; playback itself is source-blind.
final class PlayerContext {
    enum Source {
        /// A session push stack — the one source with consumption
        /// bookkeeping (spoken cursor, resume points, done history).
        case sessionStack(id: String, indices: [Int])
        /// The in-app assistant's reply; sentences grow while it streams.
        case assistantReply(title: String)
        /// Everything else: selected text, the Speech drawer, the HTTP API.
        case text(title: String)
    }

    let source: Source
    let reading: Int
    /// Sentences per item, in play order. Fixed for session stacks;
    /// refreshed from the live TTS queue for still-growing replies.
    var sentences: [[String]]

    var map: PlaybackQueueMap { PlaybackQueueMap(counts: sentences.map { $0.count }) }

    /// Appends sentences the live TTS queue has beyond the known ones to the
    /// last item, so a growing reply keeps its earlier paragraphs.
    func absorb(live: [String]) {
        let known = map.totalChunks
        guard live.count > known else { return }
        let tail = Array(live[known...])
        if sentences.isEmpty { sentences = [tail] } else { sentences[sentences.count - 1] += tail }
    }

    var sessionId: String? {
        if case .sessionStack(let id, _) = source { return id }
        return nil
    }
    var sessionIndices: [Int]? {
        if case .sessionStack(_, let indices) = source { return indices }
        return nil
    }

    init(source: Source, reading: Int, sentences: [[String]]) {
        self.source = source
        self.reading = reading
        self.sentences = sentences
    }
}

enum TransportPlayback {
    case idle, starting, playing, paused
}

struct TransportGesture {
    enum Action: Equatable {
        case read, pause, resume, stop
        case skip(Int)
    }

    private enum Opening {
        case control, spent
    }

    private var opening: Opening?
    private var presses = 0
    private var resumesOnRelease = false
    private var held = false

    mutating func pressed(_ playback: TransportPlayback) -> Action? {
        held = false
        resumesOnRelease = false
        if opening != nil {
            presses += 1
            return opening == .control && playback == .playing ? .pause : nil
        }
        presses = 1
        switch playback {
        case .idle:
            return nil
        case .starting:
            opening = .spent
            return .stop
        case .playing:
            opening = .control
            return .pause
        case .paused:
            opening = .control
            resumesOnRelease = true
            return nil
        }
    }

    mutating func released() -> Action? {
        guard !held else { return nil }
        if opening == nil {
            opening = .spent
            return .read
        }
        return resumesOnRelease ? .resume : nil
    }

    mutating func heldDown(_ playback: TransportPlayback) -> Action? {
        guard playback != .idle else { return nil }
        self = TransportGesture()
        held = true
        return .stop
    }

    mutating func settled() -> Action? {
        defer { self = TransportGesture() }
        guard opening == .control, presses > 1 else { return nil }
        return .skip(presses == 2 ? 1 : -1)
    }
}

/// Generation runs well ahead of playback (each sentence streams in faster
/// than it plays), so anything the user SEES must follow the playhead, not
/// the fetcher (VF-48 QA: "text and audio are out of sync"). Boundaries are
/// (chunk, first frame of that chunk in the accumulated PCM stream).
enum QueuedPlayback {
    static func chunk(atFrame playhead: Int64,
                      boundaries: [(chunk: Int, frame: Int64)]) -> Int? {
        guard let first = boundaries.first else { return nil }
        var current = first.chunk
        for boundary in boundaries where boundary.frame <= playhead {
            current = boundary.chunk
        }
        return current
    }
}
