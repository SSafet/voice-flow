import AVFoundation
import Foundation

setenv("VOICE_FLOW_CONFIG_ROOT",
       FileManager.default.temporaryDirectory.appendingPathComponent("vf-speech-\(UUID().uuidString)").path, 1)

func near(_ value: Double, _ target: Double, _ tolerance: Double) -> Bool { abs(value - target) <= tolerance }

do {
    let output = SpeechOutput(manualRendering: false)
    output.begin(take: 1, rate: 1)
    output.append(Data(count: 4_800), take: 1)
    _ = output.render(seconds: 0.1)
    expect(output.engine.isInManualRenderingMode, "a silent build must never open the sound device")
}

do {
    let rig = Rig()
    rig.read(["First sentence.", "Second sentence."])
    waitFor("both sentences") { rig.server.requested.count == 2 && rig.tts.status.duration >= 2 }
    let heard = rig.listenToEnd()
    expect(near(audibleSeconds(heard), 2, 0.2), "both sentences are heard once, got \(audibleSeconds(heard))")
    expect(rig.finishes == 1 && rig.failures.isEmpty && rig.tts.lastOutcome == .finished, "a full reading finishes once")
    expect(rig.chunks == [0, 1], "sentence changes are announced in order, got \(rig.chunks)")
    expect(rig.server.connections.count == 1, "sentences share one connection")
    rig.read(["Again."])
    _ = rig.listenToEnd()
    expect(rig.server.connections.count == 1, "the next reading reuses the open connection")
}

for rate in [0.7, 1, 1.4, 2] {
    for wait in [0, 0.7, 2] {
        let output = SpeechOutput(manualRendering: true)
        output.begin(take: 1, rate: rate)
        var heard = output.render(seconds: wait)
        for (pieces, pause) in [(1, 0.1), (1, 0.1), (3, 0.1), (2, 0.5), (4, 3.0), (6, 0.1), (3, 12.0)] {
            for _ in 0..<pieces { output.append(tone(ms: 400, hertz: 440), take: 1) }
            heard += output.render(seconds: pause)
        }
        let source = audibleSeconds(heard) * rate
        expect(near(source, 8, 0.4), "audio arriving in bursts after \(wait) s at speed \(rate) is heard whole, got \(source) of 8 s")
    }
}

do {
    let output = SpeechOutput(manualRendering: true)
    output.begin(take: 1, rate: 1.4)
    _ = output.render(seconds: 2)
    output.append(tone(ms: 400, hertz: 440), take: 1)
    output.setComplete(true, take: 1)
    let source = audibleSeconds(output.render(seconds: 2)) * 1.4
    expect(near(source, 0.4, 0.1), "a short answer that ends as it arrives is heard, got \(source) of 0.4 s")
}

do {
    let rig = Rig()
    logged = []
    rig.server.replies["A."] = .paced(first: 1.9, deltas: [
        (0, 9600), (0.1, 9600), (0.1, 9600), (0, 9600), (0, 9600), (0.1, 3600),
    ])
    rig.server.replies["B."] = .paced(first: 0.6, deltas: [
        (0, 9600), (0, 9600), (0.1, 9600), (0, 9600), (0.1, 9600), (0, 9600), (0, 9600), (0.1, 9600),
        (0.1, 9600), (0, 9600), (0.1, 9600), (0, 9600), (0, 9600), (0.1, 9600), (0, 9600), (0.2, 9600),
        (0, 9600), (0, 1200),
    ])
    rig.server.replies["C."] = .paced(first: 0.6, deltas: [
        (0, 9600), (0.1, 9600), (0, 9600), (0.1, 9600), (0, 9600), (0, 9600), (0.7, 9600), (0, 9600),
        (0, 9600), (0.1, 9600), (0, 9600), (0.1, 9600), (0, 9600), (0, 9600), (0, 1200),
    ])
    rig.read(["A.", "B.", "C."], speed: 1.4)
    let heard = rig.listenToEnd(realTime: true)
    let source = audibleSeconds(heard) * 1.4
    expect(near(source, 14.65, 0.6), "a recorded live answer is heard whole, got \(source) of 14.65 s")
    expect(rig.finishes == 1 && rig.chunks == [0, 1, 2], "a recorded live answer finishes once, sentence by sentence")
    expect(logged.contains { $0.contains("first sound") }, "the start of sound is logged")
}

do {
    let rig = Rig()
    rig.read(["One."], speed: 2, voice: "nova")
    waitFor("audio") { rig.tts.status.duration >= 1 }
    expect(near(audibleSeconds(rig.listenToEnd()), 0.5, 0.12), "speed 2 halves the listening time")
    expect(rig.server.voices == ["marin"], "a voice the model lacks falls back to the chosen one")
}

do {
    let rig = Rig()
    rig.server.replies["Yes"] = .tone(ms: 60, hertz: 440)
    rig.read(["Yes"])
    expect(audibleSeconds(rig.listenToEnd()) >= 0.04, "a very short text is heard")
    expect(rig.finishes == 1, "a very short text finishes")
}

for (reply, failure) in [
    (FakeRealtimeServer.Reply.failedResponse(code: "server_error"), SpeechFailure.provider("fixture server_error")),
    (.failedResponse(code: "insufficient_quota"), .noCredits),
    (.errorEvent(code: "insufficient_quota"), .noCredits),
    (.errorEvent(code: "invalid_api_key"), .keyRejected),
    (.tone(ms: 0, hertz: 440), .nothingSpoken),
] {
    let rig = Rig()
    logged = []
    rig.tts.warm()
    waitFor("warm connection") { rig.server.connections.count == 1 }
    spin(0.1)
    rig.server.replies["Fails."] = reply
    rig.read(["Fails."])
    waitFor("\(failure)") { !rig.tts.queuedSpeechActive }
    expect(rig.failures == [failure.message], "\(failure) shows one message, got \(rig.failures)")
    expect(rig.server.requested.count == 1, "\(failure) is not asked again")
    expect(rig.tts.status.phase == .error && rig.tts.lastOutcome == .failed(failure), "\(failure) is the final state")
    expect(logged.contains { $0.contains("failed") }, "\(failure) is logged")
    rig.server.replies["Fails."] = nil
    rig.read(["Fails."])
    expect(audibleSeconds(rig.listenToEnd()) > 0.8, "reading works again after \(failure)")
}

for (url, failure) in [("ws://voice-flow.invalid/", SpeechFailure.offline), ("ws://127.0.0.1:1/", .noAnswer)] {
    let rig = Rig(url: URL(string: url)!)
    rig.read(["Offline."])
    waitFor("\(failure)", timeout: 10) { !rig.tts.queuedSpeechActive }
    expect(rig.failures == [failure.message], "no network shows \(failure), got \(rig.failures)")
}

do {
    let rig = Rig(patience: .init(openSocket: 0.2, newSocket: 0.4, betweenEvents: 0.4))
    rig.server.replies["Ignored."] = .ignored
    rig.read(["Ignored."])
    waitFor("no answer") { !rig.tts.queuedSpeechActive }
    expect(rig.failures == [SpeechFailure.noAnswer.message], "a silent server ends the reading, got \(rig.failures)")
    rig.server.replies["Stalls."] = .createdOnly
    rig.read(["Stalls."])
    waitFor("stall") { !rig.tts.queuedSpeechActive }
    expect(rig.failures.count == 2, "a server that stalls after accepting ends the reading")
}

do {
    let rig = Rig()
    rig.server.replies["Dropped."] = .partialThenDrop(ms: 800)
    rig.read(["Dropped.", "Never read."])
    let heard = rig.listenToEnd()
    expect(near(audibleSeconds(heard), 0.8, 0.15), "audio that arrived before the drop is heard, got \(audibleSeconds(heard))")
    expect(rig.failures == [SpeechFailure.connectionLost.message] && rig.finishes == 0, "a drop midway is a visible failure")
}

do {
    let rig = Rig()
    rig.tts.warm()
    waitFor("warm connection") { rig.server.connections.count == 1 }
    spin(0.1)
    rig.server.dropConnections()
    rig.read(["After the drop."])
    expect(audibleSeconds(rig.listenToEnd()) > 0.8 && rig.failures.isEmpty, "a dead warm connection is replaced unnoticed")
}

do {
    let rig = Rig()
    rig.server.replies["Slow."] = .createdOnly
    rig.read(["Slow."])
    waitFor("request") { rig.server.requested.count == 1 }
    spin(0.05)
    expect(rig.tts.transportPlayback == .starting, "nothing heard yet counts as starting")
    rig.tts.stop()
    expect(!rig.tts.queuedSpeechActive && rig.tts.lastOutcome == .stopped, "stop while generating ends the run")
    waitFor("cancel") { rig.server.cancelled == 1 }
    expect(audibleSeconds(rig.listen(0.5)) == 0 && rig.failures.isEmpty, "stop while generating stays silent")
}

do {
    let rig = Rig()
    rig.server.replies["Old."] = .tone(ms: 4_000, hertz: 300)
    rig.server.replies["New."] = .tone(ms: 2_000, hertz: 1_200)
    rig.read(["Old."])
    waitFor("old audio") { rig.tts.status.duration >= 4 }
    expect(near(hertz(rig.listen(0.5)), 300, 60), "the first reading plays")
    rig.tts.stop()
    rig.read(["New."])
    waitFor("new audio") { rig.tts.status.duration >= 2 }
    let start = rig.listen(1)
    expect(rig.tts.queuedSpeechActive && rig.tts.status.phase == .playing, "a new reading stays active while it plays")
    let heard = start + rig.listenToEnd()
    expect(near(hertz(heard), 1_200, 120), "only the new reading is heard, got \(hertz(heard)) Hz")
    expect(near(audibleSeconds(heard), 2, 0.2) && rig.finishes == 1, "the new reading is heard whole")
}

do {
    let rig = Rig()
    rig.server.replies["Long."] = .tone(ms: 3_000, hertz: 440)
    rig.read(["Long."])
    waitFor("audio") { rig.tts.status.duration >= 3 }
    let before = audibleSeconds(rig.listen(1))
    rig.tts.pause()
    expect(audibleSeconds(rig.listen(1)) == 0, "pause silences at once")
    expect(rig.tts.queuedSpeechActive && rig.tts.status.message == "Paused", "a pause is not an end")
    rig.tts.togglePause()
    let after = audibleSeconds(rig.listenToEnd())
    expect(before + after >= 2.9 && before + after <= 3.4, "resume loses nothing, got \(before + after)")
}

do {
    let rig = Rig()
    rig.server.replies["Long."] = .tone(ms: 3_000, hertz: 440)
    rig.read(["Long."])
    waitFor("audio") { rig.tts.status.duration >= 3 }
    let before = audibleSeconds(rig.listen(1))
    rig.output.engine.stop()
    NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: rig.output.engine)
    let after = audibleSeconds(rig.listenToEnd())
    expect(near(before + after, 3, 0.35) && rig.finishes == 1, "a device change continues the reading, got \(before + after)")
}

do {
    let rig = Rig(outputPatience: 0.5)
    rig.read(["Wedged."])
    waitFor("wedged device") { !rig.tts.queuedSpeechActive }
    expect(rig.failures == [SpeechFailure.soundOutput.message], "a stuck sound device is a visible failure")
    rig.read(["Works."])
    expect(audibleSeconds(rig.listenToEnd()) > 0.8, "the next reading gets a fresh sound output")
}

do {
    let rig = Rig()
    rig.server.replies["A."] = .tone(ms: 2_000, hertz: 300)
    rig.server.replies["B."] = .tone(ms: 2_000, hertz: 1_200)
    rig.read(["A.", "B."])
    waitFor("both") { rig.tts.status.duration >= 4 }
    _ = rig.listen(0.5)
    rig.tts.skipQueuedSpeech(to: 1)
    expect(near(hertz(rig.listen(0.5)), 1_200, 150), "skip plays the next sentence")
    expect(rig.tts.queuedChunkIndex == 1, "skip moves the sentence marker")
    rig.tts.skipQueuedSpeech(to: 0)
    expect(near(hertz(rig.listen(0.5)), 300, 60), "back plays the previous sentence")
    rig.tts.setQueuedSpeed(2)
    let rest = audibleSeconds(rig.listenToEnd())
    expect(near(rest, 1.75, 0.3), "a speed change applies to what is playing, got \(rest)")
    expect(rig.server.requested == ["A.", "B."], "skips and speed changes buy no new audio")
}

do {
    let rig = Rig(interruptionGrace: 0.4)
    rig.server.replies["Long."] = .tone(ms: 3_000, hertz: 440)
    rig.read(["Long."])
    waitFor("audio") { rig.tts.status.duration >= 3 }
    let before = audibleSeconds(rig.listen(1))
    rig.tts.interrupt()
    expect(!rig.tts.queuedSpeechActive && audibleSeconds(rig.listen(0.3)) == 0, "a recording silences the reading")
    expect(rig.tts.reinstateInterrupted() == .playing && rig.tts.isPaused, "the read-aloud key gets the reading back, paused")
    rig.tts.togglePause()
    let total = before + audibleSeconds(rig.listenToEnd())
    expect(total >= 2.9 && total <= 3.4, "a reinstated reading continues in place, got \(total)")
    rig.read(["Long."])
    rig.tts.interrupt()
    spin(0.6)
    expect(rig.tts.reinstateInterrupted() == nil && rig.tts.lastOutcome == .stopped, "a real recording ends the reading")
}

do {
    let rig = Rig()
    try! rig.tts.beginLiveSpeech(voice: "marin", speed: 1, instructions: "")
    rig.tts.feedLiveSpeech("First part.")
    var heard = rig.listen(2.5)
    expect(rig.tts.queuedSpeechActive, "a live reply waits for more text")
    rig.tts.feedLiveSpeech("Second part.")
    rig.tts.endLiveSpeech()
    heard += rig.listenToEnd()
    expect(near(audibleSeconds(heard), 2, 0.25) && rig.finishes == 1, "a live reply is heard whole, got \(audibleSeconds(heard))")
    try! rig.tts.beginLiveSpeech(voice: "marin", speed: 1, instructions: "")
    rig.tts.endLiveSpeech()
    expect(rig.tts.lastOutcome == .stopped && rig.failures.isEmpty, "an empty live reply ends quietly")
}

do {
    let rig = Rig()
    let lines = (1...12).map { "Sentence \($0)." }
    lines.forEach { rig.server.replies[$0] = .tone(ms: 10_000, hertz: 440) }
    rig.read(lines)
    waitFor("lookahead") { rig.tts.status.duration >= 30 }
    spin(0.2)
    expect(rig.server.requested.count == 3, "only 30 seconds are bought ahead, got \(rig.server.requested.count)")
    rig.tts.stop()
    expect((try? rig.tts.beginQueuedSpeech(sentences: ["---"], voice: "marin", speed: 1, instructions: "")) == nil,
           "text without words is refused")
}

print("speech playback tests passed")
exit(0)
