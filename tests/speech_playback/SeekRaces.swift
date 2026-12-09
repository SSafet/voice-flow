import Foundation

private func readFetched(_ rig: Rig, _ replies: [(String, Int, Double)]) {
    for (text, ms, hertz) in replies { rig.server.replies[text] = .tone(ms: ms, hertz: hertz) }
    rig.read(replies.map(\.0))
    let total = Double(replies.reduce(0) { $0 + $1.1 }) / 1_000
    waitFor("every sentence fetched") {
        rig.server.requested.count == replies.count && rig.tts.status.duration >= total - 0.01
    }
    spin(0.1)
}

private func noRepeats(_ chunks: [Int]) -> Bool {
    zip(chunks, chunks.dropFirst()).allSatisfy { $0 != $1 }
}

let seekRaceCases: [(name: String, run: () -> Void)] = [
    ("skip as the reading drains", {
        let rig = Rig()
        readFetched(rig, [("A.", 1_000, 300), ("B.", 1_000, 1_200)])
        _ = rig.output.render(seconds: 3.5)
        rig.tts.skipQueuedSpeech(to: 0)
        let heard = rig.listenToEnd()
        expect(near(audibleSeconds(heard), 2, 0.25),
               "a skip that lands as the reading drains plays from the target, got \(audibleSeconds(heard)) s")
        expect(near(hertz(Array(heard.prefix(12_000).drop { abs($0) < 0.2 })), 300, 60),
               "the drained-race skip starts at the sentence asked for")
        expect(rig.failures.isEmpty && rig.finishes == 1, "the drained-race skip ends normally, got \(rig.failures)")
    }),
    ("drain during a recording", {
        let rig = Rig(interruptionGrace: 1)
        readFetched(rig, [("Short.", 1_000, 440)])
        _ = rig.output.render(seconds: 3)
        rig.tts.interrupt()
        spin(0.1)
        expect(rig.tts.reinstateInterrupted() == nil, "a reading that drained during a recording is not brought back")
        expect(!rig.tts.queuedSpeechActive && rig.tts.lastOutcome == .finished,
               "a reading that drained during a recording counts as finished")
        spin(0.3)
        expect(rig.failures.isEmpty, "no stuck reading or sound-output failure after the drain, got \(rig.failures)")
    }),
    ("stale progress after a skip", {
        let rig = Rig()
        readFetched(rig, [("A.", 1_500, 300), ("B.", 1_500, 1_200)])
        _ = rig.listen(1.8)
        expect(rig.tts.queuedChunkIndex == 1, "the playhead reaches the second sentence")
        _ = rig.output.render(seconds: 0.5)
        rig.tts.skipQueuedSpeech(to: 0)
        spin(0.05)
        expect(rig.tts.queuedChunkIndex == 0 && rig.chunks.last == 0,
               "progress from the take before a skip never moves the marker back, got \(rig.chunks)")
        expect(near(hertz(rig.listen(0.6)), 300, 60), "after the skip only the target sentence plays")
        rig.tts.stop()
    }),
    ("skip while paused", {
        let rig = Rig()
        readFetched(rig, [("A.", 1_500, 300), ("B.", 1_500, 1_200)])
        _ = rig.listen(0.5)
        rig.tts.pause()
        expect(audibleSeconds(rig.listen(0.4)) == 0, "paused before the skip")
        rig.tts.skipQueuedSpeech(to: 1)
        expect(!rig.tts.isPaused && rig.tts.status.message != "Paused", "a skip while paused resumes the reading")
        expect(near(hertz(rig.listen(0.6)), 1_200, 150), "a skip while paused is heard from the target")
        expect(rig.tts.status.phase == .playing, "a skip while paused reads as playing, got \(rig.tts.status.message)")
        rig.tts.stop()
    }),
    ("skip past the lookahead during a fetch", {
        let rig = Rig()
        let lines = (0..<8).map { "Line \($0)." }
        lines.enumerated().forEach { rig.server.replies[$1] = .tone(ms: 12_000, hertz: $0 == 5 ? 1_200 : 300) }
        rig.server.replies["Line 2."] = .paced(first: 0.3, deltas: [(0, 96_000), (0.2, 96_000), (0.2, 96_000)])
        rig.read(lines)
        waitFor("the third line is being fetched") { rig.server.requested.count == 3 }
        rig.tts.pause()
        rig.tts.skipQueuedSpeech(to: 5)
        waitFor("the skipped-to line arrives") { rig.server.requested.last == "Line 5." && rig.tts.status.duration >= 2 }
        spin(1)
        let heard = rig.listen(1.5)
        expect(near(hertz(heard), 1_200, 150),
               "a skip past the lookahead while a fetch is in flight plays only the target, got \(hertz(heard)) Hz")
        expect(rig.tts.queuedChunkIndex == 5 && rig.chunks.last == 5, "the marker sits on the skipped-to line")
        expect(!rig.tts.isPaused, "a skip past the lookahead while paused resumes")
        rig.tts.stop()
    }),
    ("two quick skips", {
        let rig = Rig()
        readFetched(rig, [("A.", 1_000, 300), ("B.", 1_000, 700), ("C.", 1_000, 1_200)])
        _ = rig.listen(0.3)
        rig.tts.skipQueuedSpeech(to: 2)
        rig.tts.skipQueuedSpeech(to: 1)
        let heard = rig.listenToEnd()
        expect(near(audibleSeconds(heard), 2, 0.25), "two quick skips play from the last target, got \(audibleSeconds(heard))")
        expect(near(hertz(Array(heard.prefix(18_000).drop { abs($0) < 0.2 })), 700, 100),
               "two quick skips land on the second target")
        expect(rig.chunks.last == 2 && rig.finishes == 1 && rig.failures.isEmpty, "two quick skips finish once")
    }),
    ("skip far then back", {
        let rig = Rig()
        let lines = (0..<8).map { "Far \($0)." }
        lines.enumerated().forEach { rig.server.replies[$1] = .tone(ms: 12_000, hertz: $0 == 1 ? 1_200 : 300) }
        rig.read(lines)
        waitFor("lookahead") { rig.server.requested.count == 3 && rig.tts.status.duration >= 30 }
        rig.tts.skipQueuedSpeech(to: 6)
        rig.tts.skipQueuedSpeech(to: 1)
        waitFor("the line asked for last") { rig.server.requested.last == "Far 1." || rig.tts.status.duration > 0 }
        spin(0.3)
        expect(near(hertz(rig.listen(1)), 1_200, 150), "a skip past the lookahead then back plays the last target")
        expect(rig.tts.queuedChunkIndex == 1, "the marker follows the last skip")
        rig.tts.stop()
    }),
    ("skip to the current sentence", {
        let rig = Rig()
        readFetched(rig, [("A.", 1_500, 300), ("B.", 1_500, 1_200)])
        _ = rig.listen(2.2)
        let before = rig.chunks
        rig.tts.skipQueuedSpeech(to: 1)
        expect(rig.chunks == before, "a skip to the sentence already playing announces no change, got \(rig.chunks)")
        let rest = rig.listenToEnd()
        expect(near(audibleSeconds(rest), 1.5, 0.2), "a skip to the current sentence restarts it, got \(audibleSeconds(rest))")
        expect(noRepeats(rig.chunks) && rig.chunks == [0, 1], "sentence changes are announced once each, got \(rig.chunks)")
    }),
    ("stop or new reading during a skip", {
        let rig = Rig()
        readFetched(rig, [("A.", 1_500, 300), ("B.", 1_500, 1_200)])
        _ = rig.listen(0.4)
        rig.tts.skipQueuedSpeech(to: 1)
        rig.tts.stop()
        expect(audibleSeconds(rig.listen(0.6)) == 0 && rig.tts.lastOutcome == .stopped, "a stop right after a skip is silent")
        spin(0.2)
        expect(rig.failures.isEmpty && rig.finishes == 0 && rig.tts.status.phase == .idle, "a stop right after a skip ends quietly")

        let lines = (0..<6).map { "Gap \($0)." }
        lines.forEach { rig.server.replies[$0] = .tone(ms: 12_000, hertz: 300) }
        rig.server.replies["Fresh."] = .tone(ms: 1_000, hertz: 1_200)
        rig.read(lines)
        waitFor("lookahead") { rig.server.requested.count >= 5 }
        rig.tts.skipQueuedSpeech(to: 5)
        rig.read(["Fresh."])
        spin(0.5)
        let heard = rig.listenToEnd()
        expect(near(hertz(heard), 1_200, 150) && near(audibleSeconds(heard), 1, 0.2),
               "a new reading started during a skip plays alone, got \(hertz(heard)) Hz")
        expect(rig.tts.status.phase == .idle && rig.finishes == 1, "the new reading finishes once")
    }),
    ("skip during a growing reply", {
        let rig = Rig()
        rig.server.replies["Live one is here."] = .tone(ms: 1_000, hertz: 300)
        rig.server.replies["Live two is here."] = .tone(ms: 1_000, hertz: 700)
        rig.server.replies["Live three is here."] = .tone(ms: 1_000, hertz: 1_200)
        try! rig.tts.beginLiveSpeech(voice: "marin", speed: 1, instructions: "")
        rig.tts.feedLiveSpeech("Live one is here.")
        rig.tts.feedLiveSpeech("Live two is here.")
        waitFor("two live lines") { rig.tts.status.duration >= 2 }
        _ = rig.listen(1.4)
        rig.tts.skipQueuedSpeech(to: 0)
        rig.tts.feedLiveSpeech("Live three is here.")
        rig.tts.endLiveSpeech()
        let heard = rig.listenToEnd()
        expect(near(audibleSeconds(heard), 3, 0.3), "a skip during a growing reply hears the rest whole, got \(audibleSeconds(heard))")
        expect(rig.chunks.last == 2 && rig.finishes == 1, "a skip during a growing reply reaches the new sentence")
    }),
    ("callbacks carry the reading", {
        let rig = Rig()
        var stale: [String] = []
        rig.tts.onQueuedChunkChanged = { reading, chunk, _ in
            if reading != rig.tts.reading { stale.append("chunk \(chunk) of \(reading)") }
        }
        var finished: [Int] = []
        rig.tts.onQueuedSpeechFinished = { finished.append($0) }
        readFetched(rig, [("A.", 1_000, 300), ("B.", 1_000, 1_200)])
        let first = rig.tts.reading
        _ = rig.output.render(seconds: 1.2)
        rig.read(["New."])
        let second = rig.tts.reading
        expect(second != nil && second != first, "every reading has its own identity")
        _ = rig.listenToEnd()
        expect(stale.isEmpty, "chunk changes name the reading they belong to, got \(stale)")
        expect(finished == [second!], "only the reading that ran to its end reports finished, got \(finished)")
    }),
    ("requests count what the user asked for", {
        let rig = Rig()
        let start = rig.tts.requests
        readFetched(rig, [("A.", 600, 300), ("B.", 600, 1_200)])
        let reading = rig.tts.requests
        expect(reading > start, "starting a reading is a new request")
        rig.tts.pause()
        rig.tts.togglePause()
        rig.tts.skipQueuedSpeech(to: 1)
        rig.tts.setQueuedSpeed(1.2)
        _ = rig.listenToEnd()
        expect(rig.tts.requests == reading, "pause, skip, speed and a natural end are not new requests")
        rig.read(["C."])
        let next = rig.tts.requests
        rig.tts.stop()
        expect(rig.tts.requests > next, "a stop is a new request")
        rig.read(["D."])
        let last = rig.tts.requests
        rig.tts.interrupt()
        expect(rig.tts.requests > last, "a recording barging in is a new request")
        rig.tts.stop()
    }),
]
