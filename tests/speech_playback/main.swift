import AVFoundation
import Foundation

setenv("VOICE_FLOW_CONFIG_ROOT",
       FileManager.default.temporaryDirectory.appendingPathComponent("vf-speech-\(UUID().uuidString)").path, 1)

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
    expect(rig.failures == [failure.message(.openai)], "\(failure) shows one message, got \(rig.failures)")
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
    expect(rig.failures == [failure.message(.openai)], "no network shows \(failure), got \(rig.failures)")
}

do {
    let rig = Rig(patience: .init(openSocket: 0.2, newSocket: 0.4, betweenEvents: 0.4))
    rig.server.replies["Ignored."] = .ignored
    rig.read(["Ignored."])
    waitFor("no answer") { !rig.tts.queuedSpeechActive }
    expect(rig.failures == [SpeechFailure.noAnswer.message(.openai)], "a silent server ends the reading, got \(rig.failures)")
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
    expect(rig.failures == [SpeechFailure.connectionLost.message(.openai)] && rig.finishes == 0, "a drop midway is a visible failure")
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
    expect(rig.failures == [SpeechFailure.soundOutput.message(.openai)], "a stuck sound device is a visible failure")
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

let settings = UserSettings.shared
let flash = "google/gemini-3.8-flash-tts"
let lite = "google/gemini-3.8-flash-lite-tts"

func useGemini(voice: String = SpeechProvider.gemini.defaultVoice, model: String = flash) {
    settings.speechProvider = .gemini
    settings.geminiSpeechModel = model
    settings.geminiSpeechVoice = voice
    settings.openRouterSpeechVoices = [:]
}

do {
    useGemini(voice: "Puck", model: lite)
    let rig = Rig(routed: true)
    logged = []
    try! rig.tts.beginQueuedSpeech(sentences: ["Hello there.", "Как си днес?"], voice: "marin", speed: 1,
                                   instructions: "Calm and warm.")
    let heard = rig.listenToEnd()
    expect(near(audibleSeconds(heard), 2, 0.2), "Gemini reads both sentences, got \(audibleSeconds(heard))")
    expect(rig.finishes == 1 && rig.failures.isEmpty, "a Gemini reading finishes once")
    expect(rig.server.requested.isEmpty, "with Gemini chosen, OpenAI is never asked")
    let spoken = rig.openRouter.spoken
    expect(spoken.map(\.text) == ["Hello there.", "Как си днес?"], "Gemini gets each sentence word for word, got \(spoken.map(\.text))")
    expect(spoken.allSatisfy { $0.voice == "Puck" }, "an OpenAI voice falls back to the chosen Gemini voice")
    expect(spoken.allSatisfy { $0.style == "Calm and warm." }, "the style travels as instructions, apart from the text")
    expect(spoken.allSatisfy { $0.model == lite && $0.path == "/api/v1/audio/speech" },
           "the chosen Gemini model goes to the OpenRouter speech endpoint")
    expect(spoken.allSatisfy { $0.body["response_format"] as? String == "pcm" && $0.body["stream_format"] as? String == "audio" },
           "Gemini streams raw PCM")
    expect(spoken.allSatisfy { $0.authorization == "Bearer fixture" }, "the OpenRouter key goes in the Authorization header")
    expect(logged.contains { $0.contains("first sound") }, "the start of Gemini sound is logged")

    settings.speechProvider = .openai
    rig.read(["Back to OpenAI."])
    _ = rig.listenToEnd()
    expect(rig.server.requested == ["Back to OpenAI."] && rig.server.voices == ["marin"],
           "switching back sends the next reading to OpenAI with its own voice")
    expect(rig.openRouter.spoken.count == 2, "Gemini is not asked after switching away")
}

do {
    useGemini()
    let rig = Rig(routed: true)
    rig.openRouter.replies["Long."] = .paced(first: 0.05, every: 0.15, pieces: 6, ms: 900, hertz: 500)
    rig.read(["Long."])
    waitFor("Gemini audio") { rig.tts.status.duration > 0 }
    settings.speechProvider = .openai
    rig.tts.warm()
    _ = rig.listenToEnd()
    expect(rig.finishes == 1 && rig.failures.isEmpty, "switching provider in Settings mid-reading lets the reading finish")
    expect(rig.server.requested.isEmpty, "the running reading stays on Gemini")
}

do {
    useGemini(voice: "Nobody", model: "no-such-model")
    expect(TTSRequest(text: "", voice: "nova", speed: 9, instructions: "").normalized().voice == "Kore",
           "an unknown voice becomes the Gemini default voice")
    expect(TTSRequest(text: "", voice: "Sulafat", speed: 1, instructions: "").normalized().voice == "Sulafat",
           "a real Gemini voice is kept")
    expect(TTSRequest(text: "", voice: "x", speed: 9, instructions: "").normalized().speed == 4,
           "speed is clamped to the slider range")
    let rig = Rig(routed: true)
    rig.read(["Default model."])
    _ = rig.listenToEnd()
    expect(rig.openRouter.spoken.first?.model == flash, "an unknown Gemini model falls back to the first catalog model")
}

do {
    useGemini()
    let rig = Rig(routed: true)
    rig.openRouterKey = nil
    do {
        try rig.tts.beginQueuedSpeech(sentences: ["No key."], voice: "Kore", speed: 1, instructions: "")
        expect(false, "reading without an OpenRouter key must be refused")
    } catch {
        expect(error.localizedDescription == "OpenRouter API key is not configured.",
               "a missing key names OpenRouter, got \(error.localizedDescription)")
    }
    var events: [SpeechEvent] = []
    OpenRouterSpeech(base: rig.openRouter.url, apiKey: { nil }).speak(
        SpeechLine(text: "No key.", provider: .gemini, model: flash, voice: "Kore", delivery: "")) {
        events.append($0)
    }
    var failure: SpeechFailure?
    if case .failed(let reason)? = events.first { failure = reason }
    expect(failure?.message(.gemini) == "No OpenRouter key: add one in Settings", "a keyless line fails at once, naming OpenRouter")
    spin(0.2)
    expect(rig.openRouter.requests.isEmpty, "nothing is sent without a key")
}

do {
    useGemini()
    let rig = Rig(routed: true)
    rig.tts.warm()
    waitFor("warm OpenRouter connection") { rig.openRouter.requests.count == 1 }
    let warm = rig.openRouter.requests[0]
    expect(warm.method == "GET" && warm.path == "/api/v1/key" && warm.authorization == "Bearer fixture",
           "warming is one free authenticated GET")
    rig.openRouter.replies["Low."] = .paced(first: 0.05, every: 0.15, pieces: 4, ms: 500, hertz: 300)
    rig.openRouter.replies["High."] = .paced(first: 0.05, every: 0.15, pieces: 4, ms: 500, hertz: 1_200)
    rig.read(["Low.", "High."])
    let heard = rig.listenToEnd(realTime: true)
    let first = heard.firstIndex { abs($0) > 0.2 } ?? 0
    let last = heard.lastIndex { abs($0) > 0.2 } ?? heard.count
    let opening = hertz(Array(heard[first..<min(first + 24_000, heard.count)]))
    let closing = hertz(Array(heard[max(0, last - 24_000)..<last]))
    expect(near(audibleSeconds(heard), 4, 0.3), "streamed Gemini audio is heard whole, got \(audibleSeconds(heard))")
    expect(near(opening, 300, 60) && near(closing, 1_200, 150),
           "streamed Gemini audio plays in order, got \(opening) then \(closing) Hz")
    expect(rig.chunks == [0, 1] && rig.finishes == 1, "Gemini sentences are announced in order")
    expect(rig.openRouter.connections.count <= 2,
           "the warm connection is reused; only the sentence generating alongside opens one, got \(rig.openRouter.connections.count)")
}

let overloaded = #"{"error":{"code":529,"message":"Provider is overloaded."}}"#
for (reply, message) in [
    (FakeOpenRouterServer.Reply.status(401, body: #"{"error":{"code":401,"message":"No auth"}}"#),
     "OpenRouter key rejected: check Settings"),
    (.status(402, body: #"{"error":{"code":402,"message":"Insufficient credits"}}"#),
     "OpenRouter credits used up: can't read aloud"),
    (.status(429, body: #"{"error":{"code":429,"message":"Rate limited"}}"#), "OpenRouter limit reached: try again shortly"),
    (.status(529, body: overloaded), "OpenRouter error: Provider is overloaded."),
    (.status(500, body: "oops"), "OpenRouter error: HTTP 500"),
    (.status(400, body: #"{"error":{"code":400,"message":"voice is not supported"}}"#),
     "OpenRouter error: voice is not supported"),
    (.notAudio, "OpenRouter error: unreadable reply"),
    (.tone(ms: 0, hertz: 440), "OpenRouter sent no sound: try again"),
] {
    useGemini()
    let rig = Rig(routed: true)
    logged = []
    rig.openRouter.replies["Fails."] = reply
    rig.read(["Fails."])
    waitFor(message) { !rig.tts.queuedSpeechActive }
    expect(rig.failures == [message], "\(reply) shows \(message), got \(rig.failures)")
    expect(rig.openRouter.spoken.count == 1, "\(reply) is not asked again")
    expect(rig.tts.status.phase == .error && rig.tts.status.message == message, "\(reply) is the final state")
    expect(logged.contains { $0.contains("failed") }, "\(reply) is logged")
    rig.openRouter.replies["Fails."] = nil
    rig.read(["Fails."])
    expect(audibleSeconds(rig.listenToEnd()) > 0.8, "Gemini reads again after \(reply)")
}

do {
    useGemini()
    let rig = Rig(routed: true)
    rig.openRouter.replies["Dropped."] = .partialThenDrop(ms: 800)
    rig.read(["Dropped.", "Never read."])
    let heard = rig.listenToEnd()
    expect(near(audibleSeconds(heard), 0.8, 0.15), "Gemini audio before a drop is heard, got \(audibleSeconds(heard))")
    expect(rig.failures == ["Connection lost: reading stopped"] && rig.finishes == 0,
           "a dropped Gemini stream is a visible failure, got \(rig.failures)")
    expect(rig.openRouter.spoken.first?.text == "Dropped.", "the reading stops at the drop; the next sentence is never heard")
}

do {
    useGemini()
    let rig = Rig(routed: true, openRouterPatience: .init(firstByte: 0.4, betweenEvents: 0.4))
    rig.openRouter.replies["Ignored."] = .silent
    rig.read(["Ignored."])
    waitFor("no answer") { !rig.tts.queuedSpeechActive }
    expect(rig.failures == ["OpenRouter isn't answering: try again"], "a silent server ends the reading, got \(rig.failures)")
}

do {
    useGemini()
    let rig = Rig(routed: true, openRouterURL: URL(string: "http://voice-flow.invalid/api/v1")!)
    rig.read(["Offline."])
    waitFor("offline", timeout: 10) { !rig.tts.queuedSpeechActive }
    expect(rig.failures == ["No internet: can't read aloud"], "no network shows offline for Gemini, got \(rig.failures)")
}

do {
    useGemini()
    let rig = Rig(routed: true)
    rig.openRouter.replies["Long."] = .paced(first: 0.05, every: 0.3, pieces: 10, ms: 500, hertz: 300)
    rig.read(["Long."])
    waitFor("first Gemini audio") { rig.tts.status.duration >= 0.5 }
    let before = audibleSeconds(rig.listen(0.3))
    rig.tts.stop()
    spin(1.5)
    expect(before > 0.2 && rig.tts.lastOutcome == .stopped, "stop ends a Gemini line midway")
    expect(audibleSeconds(rig.listen(1)) == 0 && rig.failures.isEmpty, "no Gemini audio is heard after a stop")
    waitFor("client closes the cancelled stream") { rig.openRouter.closedByClient >= 1 }

    rig.openRouter.replies["Again."] = .paced(first: 0.05, every: 0.3, pieces: 10, ms: 500, hertz: 1_200)
    rig.read(["Again."])
    waitFor("Gemini audio again") { rig.tts.status.duration >= 1 }
    expect(near(hertz(rig.listen(0.8)), 1_200, 150), "only the new Gemini reading is heard after a stop")
    rig.tts.pause()
    expect(audibleSeconds(rig.listen(0.5)) == 0 && rig.tts.isPaused, "pause silences Gemini at once")
    rig.tts.interrupt()
    expect(!rig.tts.queuedSpeechActive && audibleSeconds(rig.listen(0.3)) == 0, "a recording silences Gemini")
}

// Gemini sentences generate side by side: while one plays, the next ones are
// already on their way, so a slow first byte is paid once, not per sentence.
let pitches: [Double] = [300, 600, 900, 1_200]
func sentenceOf(_ hz: Double) -> Int? {
    guard hz > 0 else { return nil }
    return pitches.indices.min { abs(pitches[$0] - hz) < abs(pitches[$1] - hz) }
}

do {
    useGemini()
    let rig = Rig(routed: true)
    logged = []
    let texts = ["First of four.", "Second of four.", "Third of four.", "Fourth of four."]
    for (index, text) in texts.enumerated() {
        rig.openRouter.replies[text] = .paced(first: 1.5, every: 0.05, pieces: 2, ms: 600, hertz: pitches[index])
    }
    rig.read(texts, speed: 1.3)
    var heard: [Float] = []
    var agree = 0
    var judged = 0
    while rig.tts.queuedSpeechActive {
        let window = rig.output.render(seconds: 0.1)
        spin(0.096)
        heard += window
        expect(Double(heard.count) / 24_000 < 20, "a pipelined reading never ended")
        // A window that straddles two sentences says nothing about which one is heard.
        guard let sentence = sentenceOf(hertz(Array(window.prefix(1_200)))),
              sentenceOf(hertz(Array(window.suffix(1_200)))) == sentence,
              let shown = rig.tts.queuedChunkIndex else { continue }
        judged += 1
        if sentence == shown { agree += 1 }
    }
    let audible = stride(from: 0, to: heard.count, by: 240).map { start in
        heard[start..<min(start + 240, heard.count)].contains { abs($0) > 0.02 }
    }
    let first = audible.firstIndex(of: true) ?? 0
    let last = audible.lastIndex(of: true) ?? 0
    var longestGap = 0
    var gap = 0
    for flag in audible[first...last] {
        gap = flag ? 0 : gap + 1
        longestGap = max(longestGap, gap)
    }
    let spoken = rig.openRouter.spoken.map(\.text)
    expect(spoken == texts, "every sentence is asked once, in order, got \(spoken)")
    expect(longestGap * 10 < 250,
           "at 1.3x no sentence waits for its own first byte, longest silence \(longestGap * 10) ms")
    expect(rig.chunks == [0, 1, 2, 3] && rig.finishes == 1 && rig.failures.isEmpty,
           "pipelined sentences are announced in order, got \(rig.chunks)")
    print("highlight agreement at 1.3x: \(agree) of \(judged) windows, longest silence \(longestGap * 10) ms")
    expect(judged >= 25 && Double(agree) / Double(judged) >= 0.9,
           "at 1.3x the announced sentence is the one being heard: \(agree) of \(judged) windows")
    expect(logged.contains { $0.contains("sentence 4/4") && $0.contains("first audio") },
           "each sentence's generation time is logged")
}

do {
    useGemini()
    let rig = Rig(routed: true)
    let texts = ["Plays first.", "Breaks second.", "Never third."]
    rig.openRouter.replies["Plays first."] = .paced(first: 0.3, every: 0.05, pieces: 2, ms: 400, hertz: 300)
    rig.openRouter.replies["Breaks second."] = .status(500, body: "oops")
    rig.openRouter.replies["Never third."] = .tone(ms: 400, hertz: 1_200)
    rig.read(texts)
    let heard = rig.listenToEnd()
    expect(near(audibleSeconds(heard), 0.8, 0.15) && near(hertz(heard), 300, 60),
           "a sentence that fails ahead of time still lets the earlier one play whole, got \(audibleSeconds(heard))")
    expect(rig.failures == ["OpenRouter error: HTTP 500"] && rig.chunks == [0, 1],
           "the failure shows when the voice reaches it, got \(rig.failures) \(rig.chunks)")
}

do {
    useGemini()
    let rig = Rig(routed: true)
    let texts = (1...6).map { "Sentence number \($0)." }
    for text in texts { rig.openRouter.replies[text] = .paced(first: 3, every: 0.1, pieces: 4, ms: 300, hertz: 500) }
    rig.read(texts)
    waitFor("three Gemini sentences generating at once", timeout: 2) { rig.openRouter.spoken.count == 3 }
    spin(0.1)
    expect(rig.openRouter.spoken.count == SpeechProvider.gemini.parallelLines,
           "no more than \(SpeechProvider.gemini.parallelLines) Gemini sentences generate at once")
    rig.tts.stop()
    waitFor("every cancelled stream closes") { rig.openRouter.closedByClient >= 3 }
    spin(1)
    expect(rig.openRouter.spoken.count == 3 && rig.tts.lastOutcome == .stopped,
           "a stop cancels every sentence still generating and asks for nothing more")
}

do {
    useGemini()
    let rig = Rig(routed: true, interruptionGrace: 2)
    let texts = (1...6).map { "Barge in sentence \($0)." }
    for text in texts { rig.openRouter.replies[text] = .paced(first: 0.2, every: 0.05, pieces: 2, ms: 300, hertz: 500) }
    rig.read(texts)
    waitFor("three Gemini sentences generating") { rig.openRouter.spoken.count == 3 }
    rig.tts.interrupt()
    spin(1)
    expect(rig.openRouter.spoken.count == 3, "a reading silenced by a recording buys no new sentences, got \(rig.openRouter.spoken.count)")
    expect(rig.tts.reinstateInterrupted() != nil, "the read-aloud key gets the reading back")
    rig.tts.togglePause()
    _ = rig.listenToEnd()
    expect(rig.openRouter.spoken.compactMap(\.text) == texts, "a reinstated reading asks for the rest in order, got \(rig.openRouter.spoken.compactMap(\.text))")
}

do {
    useGemini()
    let rig = Rig(routed: true, interruptionGrace: 2)
    rig.openRouter.replies["Fails while silenced."] = .status(500, body: "oops")
    rig.read(["Fails while silenced."])
    rig.tts.interrupt()
    waitFor("the silenced sentence fails") { rig.openRouter.spoken.count == 1 }
    spin(0.5)
    _ = rig.tts.reinstateInterrupted()
    spin(0.1)
    expect(rig.tts.status.phase == .error && rig.failures == ["OpenRouter error: HTTP 500"],
           "a reading that failed while silenced shows its error when reinstated, got \(rig.tts.status.phase) \(rig.failures)")
}

do {
    let output = SpeechOutput(manualRendering: true)
    output.begin(take: 1, rate: 1.0)
    expect(output.isPitchBypassed, "1.0x bypasses AVAudioUnitTimePitch")
    output.setRate(0.95)
    expect(!output.isPitchBypassed, "0.95x engages AVAudioUnitTimePitch")
    output.setRate(1.0)
    expect(output.isPitchBypassed, "returning to 1.0x bypasses AVAudioUnitTimePitch again")
}

do {
    useGemini(voice: "george", model: "elevenlabs/eleven-flash-v2.5")
    let rig = Rig(routed: true)
    rig.openRouter.replies["Stereo 44k."] = .toneFormat(
        ms: 1_000, hertz: 440, sampleRate: 44_100, channels: 2,
        contentType: "audio/pcm; rate=44100; channels=2")
    rig.openRouter.replies["Wav 22k."] = .wavTone(ms: 1_000, hertz: 660, sampleRate: 22_050, channels: 1)
    try! rig.tts.beginQueuedSpeech(sentences: ["Stereo 44k."], voice: "Kore", speed: 1, instructions: "Sharp.")
    let stereoHeard = rig.listenToEnd()
    expect(near(audibleSeconds(stereoHeard), 1.0, 0.2),
           "44.1 kHz stereo PCM resamples to the right duration, got \(audibleSeconds(stereoHeard))")
    expect(near(hertz(stereoHeard), 440, 60),
           "44.1 kHz stereo PCM plays at its true pitch, got \(hertz(stereoHeard)) Hz")
    expect(rig.openRouter.spoken.first?.voice == "george",
           "non-Gemini OpenRouter model uses its own voice, got \(rig.openRouter.spoken.first?.voice ?? "nil")")
    expect(rig.openRouter.spoken.first?.style == nil,
           "models without instructions support omit the instructions field")

    try! rig.tts.beginQueuedSpeech(sentences: ["Wav 22k."], voice: "george", speed: 1, instructions: "")
    let wavHeard = rig.listenToEnd()
    expect(near(audibleSeconds(wavHeard), 1.0, 0.2),
           "WAV-wrapped 22.05 kHz stream strips header and resamples cleanly, got \(audibleSeconds(wavHeard))")
    expect(near(hertz(wavHeard), 660, 70),
           "WAV-wrapped 22.05 kHz stream keeps true pitch, got \(hertz(wavHeard)) Hz")
}

do {
    let mono16k = tone(ms: 600, hertz: 500, sampleRate: 16_000, channels: 1)
    let norm16 = PCMStreamNormalizer(contentType: "audio/pcm;rate=16000;channels=1")
    var out16 = Data()
    for start in stride(from: 0, to: mono16k.count, by: 333) {
        out16.append(norm16.push(mono16k[start..<min(start + 333, mono16k.count)]))
    }
    out16.append(norm16.finish())
    let floats16 = out16.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)).map { Float($0) / 32_768 } }
    expect(near(Double(floats16.count) / 24_000, 0.6, 0.05), "16 kHz resamples to 0.6 s at 24 kHz")
    expect(near(hertz(floats16), 500, 60), "16 kHz preserves 500 Hz tone, got \(hertz(floats16)) Hz")

    let le24 = tone(ms: 400, hertz: 440, sampleRate: 24_000, channels: 1)
    var beBytes = [UInt8](le24)
    for i in stride(from: 0, to: beBytes.count - 1, by: 2) { beBytes.swapAt(i, i + 1) }
    let normBE = PCMStreamNormalizer(contentType: "audio/L16;rate=24000;channels=1")
    let outBE = normBE.push(Data(beBytes)) + normBE.finish()
    expect(outBE == le24, "audio/L16 big-endian swaps cleanly to canonical little-endian PCM")

    let noVoiceBody = OpenRouterSpeech.requestBody(
        for: SpeechLine(text: "Hi.", provider: .gemini, model: "fish-audio/s2.1-pro", voice: "", delivery: "Warm"))
    expect(noVoiceBody["voice"] == nil && noVoiceBody["instructions"] as? String == "Warm",
           "prompt-driven model omits empty voice and keeps instructions")
}

do {
    let speechJSON = #"""
    {"data":[
      {"id":"google/gemini-3.8-flash-tts","name":"Google: Gemini 3.8 Flash TTS",
       "output_modalities":[{"type":"speech","supported_parameters":{
         "voice":{"type":"enum","values":["Kore","Leda"]},
         "response_format":{"type":"enum","values":["pcm","wav"]},
         "instructions":{"type":"string"},
         "stream_format":{"type":"enum","values":["audio"]}}}]},
      {"id":"elevenlabs/eleven-flash-v2.5","name":"ElevenLabs: Eleven Flash v2.5",
       "output_modalities":[{"type":"speech","supported_parameters":{
         "voice":{"type":"enum","values":["george","sarah"]},
         "response_format":{"type":"enum","values":["mp3","pcm"]},
         "speed":{"type":"range","min":0.7,"max":1.2},
         "stream_format":{"type":"enum","values":["audio","sse"]}}}]},
      {"id":"heygen/heygen-voice-1-turbo","name":"HeyGen: HeyGen Voice Turbo",
       "output_modalities":[{"type":"speech","supported_parameters":{
         "voice":{"type":"enum","values":["nadine"]},
         "response_format":{"type":"enum","values":["pcm"]},
         "stream_format":{"type":"enum","values":["audio"]}}}]},
      {"id":"mp3only/model","name":"MP3 Only",
       "output_modalities":[{"type":"speech","supported_parameters":{
         "voice":{"type":"enum","values":["v1"]},
         "response_format":{"type":"enum","values":["mp3"]}}}]}
    ]}
    """#
    let modelsJSON = #"""
    {"data":[
      {"id":"google/gemini-3.8-flash-tts","name":"Google: Gemini 3.8 Flash TTS",
       "endpoints":["/api/v1/audio/speech"],"pricing":{"prompt":"0.0000005","completion":"0.000009"}},
      {"id":"elevenlabs/eleven-flash-v2.5","name":"ElevenLabs: Eleven Flash v2.5",
       "endpoints":["/api/v1/audio/speech"],"pricing":{"prompt":"0.00004","completion":"0"}},
      {"id":"heygen/heygen-voice-1-turbo:free","name":"HeyGen: HeyGen Voice Turbo (free)",
       "endpoints":["/api/v1/audio/speech"],"pricing":{"prompt":"0","completion":"0"}}
    ]}
    """#
    let entries = OpenRouterSpeechCatalog.entries(speechCatalog: Data(speechJSON.utf8), modelList: Data(modelsJSON.utf8))
    expect(!entries.contains { $0.id == "mp3only/model" }, "models without PCM support are excluded")
    let geminiEntry = entries.first { $0.id == "google/gemini-3.8-flash-tts" }
    expect(geminiEntry?.supportsInstructions == true && near(geminiEntry?.dollarsPerMinute ?? -1, 0.0135, 0.0005),
           "Gemini keeps instructions support and token-based pricing")
    let elevenEntry = entries.first { $0.id == "elevenlabs/eleven-flash-v2.5" }
    expect(elevenEntry?.supportsInstructions == false && elevenEntry?.supportsSpeed == true
           && elevenEntry?.voices == ["george", "sarah"] && near(elevenEntry?.dollarsPerMinute ?? -1, 0.036, 0.001),
           "ElevenLabs captures voices, speed, no instructions, and char-based pricing")
    let freeEntry = entries.first { $0.id == "heygen/heygen-voice-1-turbo:free" }
    expect(freeEntry?.dollarsPerMinute == 0 && freeEntry?.voices == ["nadine"],
           "free variant inherits voices from its sibling and prices at 0")
    let sorted = OpenRouterSpeechCatalog.models(entries)
    expect(sorted.first?.id == OpenRouterSpeechCatalog.defaultModel, "default speech model stays first")
    expect(sorted.first(where: { $0.id == "elevenlabs/eleven-flash-v2.5" })?.lowLatency == true,
           "Eleven Flash v2.5 is tagged low-latency")
    expect(sorted.first(where: { $0.id == "google/gemini-3.8-flash-tts" })?.lowLatency == false,
           "Gemini 3.8 Flash TTS is not falsely tagged low-latency")
}

settings.speechProvider = .openai

for race in seekRaceCases { race.run() }

print("speech playback tests passed")
exit(0)
