import Foundation

struct SpeechPieces {
    static let block = AudioRecorder.sampleRate / 10
    static let pauseBlocks = 3
    static let whileSpeaking = SpeechPieces(shortest: 10 * AudioRecorder.sampleRate,
                                            longest: 25 * AudioRecorder.sampleRate)

    let shortest: Int
    let longest: Int

    static func quietLevel(meanLoudness: Int) -> Int { max(16, meanLoudness / 4) }

    static func meanLoudness(_ samples: UnsafeBufferPointer<Int16>) -> Int {
        samples.isEmpty ? 0 : Int(samples.reduce(Int64(0)) { $0 + Int64(abs(Int32($1))) } / Int64(samples.count))
    }

    func cut(_ samples: UnsafeBufferPointer<Int16>, from start: Int, quiet: Int) -> Int? {
        let count = samples.count
        guard count - start >= shortest else { return nil }
        let end = min(count, start + longest)
        let first = start + shortest
        let block = Self.block
        let blocks = max(0, (end - first) / block)
        let loudness = (0..<blocks).map { index -> Int in
            let from = first + index * block
            return Int(samples[from..<from + block].reduce(Int64(0)) { $0 + Int64(abs(Int32($1))) } / Int64(block))
        }
        let windows = max(0, blocks - Self.pauseBlocks + 1)
        func centre(_ window: Int) -> Int { first + window * block + Self.pauseBlocks * block / 2 }
        if let pause = (0..<windows).first(where: { window in
            loudness[window..<window + Self.pauseBlocks].allSatisfy { $0 <= quiet }
        }) {
            return centre(pause)
        }
        guard count >= start + longest else { return nil }
        let quietest = (0..<windows).min { a, b in
            loudness[a..<a + Self.pauseBlocks].reduce(0, +) < loudness[b..<b + Self.pauseBlocks].reduce(0, +)
        }
        return quietest.map(centre) ?? end
    }

    func ranges(of pcm: Data) -> [Range<Int>] {
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            let quiet = Self.quietLevel(meanLoudness: Self.meanLoudness(samples))
            var ranges: [Range<Int>] = []
            var start = 0
            while let next = cut(samples, from: start, quiet: quiet) {
                ranges.append(start..<next)
                start = next
            }
            if samples.count > start { ranges.append(start..<samples.count) }
            return ranges
        }
    }

    static func piece(_ range: Range<Int>, of pcm: Data) -> Data {
        let end = min(pcm.count, range.upperBound * 2)
        return pcm.subdata(in: min(end, range.lowerBound * 2)..<end)
    }

    static func transcribe(_ pcm: Data, pieces: SpeechPieces, inParallel limit: Int,
                           _ send: @escaping @Sendable (Data) async throws -> String) async throws -> String {
        let ranges = pieces.ranges(of: pcm)
        return try await withThrowingTaskGroup(of: (Int, String).self) { group in
            var texts = [String](repeating: "", count: ranges.count)
            for (index, range) in ranges.enumerated() {
                if index >= limit, let (done, text) = try await group.next() { texts[done] = text }
                let piece = piece(range, of: pcm)
                group.addTask { (index, try await send(piece)) }
            }
            for try await (index, text) in group { texts[index] = text }
            return joined(texts)
        }
    }

    static func joined(_ texts: [String]) -> String {
        texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

final class PieceByPieceTranscription: LiveTranscription {
    private struct Piece {
        let range: Range<Int>
        let task: Task<String, Error>
        var failure: TranscriptionFailure?
    }

    private let queue = DispatchQueue(label: "com.voiceflow.pieceByPiece")
    private let pieces: SpeechPieces
    private let send: @Sendable (Data) async throws -> String
    private var pcm = Data()
    private var loudnessTotal: Int64 = 0
    private var cutAt = 0
    private var checkedAt = 0
    private var sent: [Piece] = []
    private var accepting = true
    private var cancelled = false

    var resendsFailedAudio: Bool { true }

    init(pieces: SpeechPieces = .whileSpeaking, send: @escaping @Sendable (Data) async throws -> String) {
        self.pieces = pieces
        self.send = send
    }

    func append(_ samples: Data) {
        guard !samples.isEmpty else { return }
        queue.async { [self] in
            guard accepting else { return }
            pcm.append(samples)
            loudnessTotal += samples.withUnsafeBytes { raw in
                raw.bindMemory(to: Int16.self).reduce(Int64(0)) { $0 + Int64(abs(Int32($1))) }
            }
            let count = pcm.count / 2
            guard count - checkedAt >= SpeechPieces.block * 5 else { return }
            checkedAt = count
            let quiet = SpeechPieces.quietLevel(meanLoudness: Int(loudnessTotal / Int64(max(1, count))))
            while let next = pcm.withUnsafeBytes({ raw in
                pieces.cut(raw.bindMemory(to: Int16.self), from: cutAt, quiet: quiet)
            }) {
                dispatch(cutAt..<next, of: pcm)
                cutAt = next
            }
        }
    }

    func finish(_ recording: Data) async throws -> String {
        let started: [Piece] = try queue.sync {
            accepting = false
            if cancelled || Task.isCancelled { throw CancellationError() }
            if let refused = sent.compactMap(\.failure).first(where: { !$0.allowsRetry }) {
                sent.forEach { $0.task.cancel() }
                throw refused
            }
            let total = recording.count / 2
            if total > cutAt { dispatch(cutAt..<total, of: recording) }
            return sent
        }
        return try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for (index, piece) in started.enumerated() {
                let audio = SpeechPieces.piece(piece.range, of: recording)
                group.addTask { [send] in
                    guard let failure = piece.failure else {
                        return (index, try await withTaskCancellationHandler { try await piece.task.value }
                                onCancel: { piece.task.cancel() })
                    }
                    guard failure.allowsRetry else { throw failure }
                    return (index, try await send(audio))
                }
            }
            var texts = [String](repeating: "", count: started.count)
            for try await (index, text) in group { texts[index] = text }
            return SpeechPieces.joined(texts)
        }
    }

    func cancel() {
        queue.async { [self] in
            accepting = false
            cancelled = true
            sent.forEach { $0.task.cancel() }
        }
    }

    private func dispatch(_ range: Range<Int>, of audio: Data) {
        let piece = SpeechPieces.piece(range, of: audio)
        let index = sent.count
        let task = Task { [send, queue] () async throws -> String in
            do {
                return try await send(piece)
            } catch let failure as TranscriptionFailure {
                queue.async { [weak self] in self?.sent[index].failure = failure }
                throw failure
            }
        }
        sent.append(Piece(range: range, task: task, failure: nil))
    }
}
