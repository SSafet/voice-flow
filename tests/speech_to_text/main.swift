import Foundation

let configRoot = FileManager.default.temporaryDirectory.appendingPathComponent("vf-stt-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: configRoot, withIntermediateDirectories: true)
setenv(VoiceFlowPaths.configRootEnvironmentKey, configRoot.path, 1)
setenv("VOICE_FLOW_QA_AUDIO_FIXTURE", "1", 1)
defer { try? FileManager.default.removeItem(at: configRoot) }

let server = FakeSocketServer()
for name in ["VOICE_FLOW_QA_SONIOX_URL", "VOICE_FLOW_QA_OPENROUTER_URL"] {
    setenv(name, server.base.absoluteString, 1)
}
setenv("VOICE_FLOW_QA_OPENAI_URL", server.base.appendingPathComponent("v1").absoluteString, 1)
StubHTTP.install()

let settings = UserSettings.shared
let keys = KeychainStore.shared
settings.dictationLanguages = ["en", "bg"]
settings.customVocabulary = ["Pantrella"]
settings.assistantWakeEnabled = true
settings.assistantWakeWord = "Flora"
settings.dictationDropFillers = true
for account in APIKeyAccount.allCases { keys.save("\(account.rawValue)-secret", for: account) }

func use(_ provider: DictationProvider, model: String? = nil, dropFillers: Bool = true) -> TranscriptionRequest {
    settings.dictationProvider = provider
    settings.dictationModels = model.map { [provider.rawValue: $0] } ?? [:]
    settings.dictationDropFillers = dropFillers
    server.reset()
    StubHTTP.reset { _ in (500, "") }
    return try! TranscriptionRequest.current()
}

func requestFailure(_ provider: DictationProvider) -> String? {
    settings.dictationProvider = provider
    do {
        _ = try TranscriptionRequest.current()
        return nil
    } catch {
        return (error as? TranscriptionFailure)?.message
    }
}

do {
    func saved(_ json: String) -> UserSettings {
        try! Data(json.utf8).write(to: configRoot.appendingPathComponent("settings.json"))
        let loaded = UserSettings()
        loaded.load()
        return loaded
    }
    expect(UserSettings().dictationProvider == .openRouter, "a new install dictates through OpenRouter")
    expect(UserSettings().dictationDropFillers, "fillers are dropped unless turned off")
    expect(saved(#"{"dictation_provider":"openai"}"#).dictationProvider == .openai,
           "someone who chose OpenAI keeps OpenAI after the update")
    expect(saved(#"{"dictation_provider":"local"}"#).dictationProvider == .local,
           "someone who chose on-device keeps it after the update")
    expect(saved(#"{"dictation_provider":"gemini"}"#).dictationProvider == .openRouter,
           "a provider that no longer exists falls back to OpenRouter")
    let unknown = saved(#"{"dictation_provider":"openrouter","dictation_models":{"openrouter":"retired-model"}}"#)
    expect(unknown.dictationProvider == .openRouter
           && unknown.dictationModel(for: .openRouter).id == "openai/gpt-transcribe",
           "an unknown saved model falls back to the provider's first model")
    let chosen = saved(#"{"dictation_models":{"openrouter":"google/gemini-3.5-transcribe"},"dictation_drop_fillers":false}"#)
    expect(chosen.dictationModel(for: .openRouter).id == "google/gemini-3.5-transcribe" && !chosen.dictationDropFillers,
           "a saved model and filler choice load back")
    try? FileManager.default.removeItem(at: configRoot.appendingPathComponent("settings.json"))
}

do {
    let soniox = use(.soniox)
    expect(soniox.key == "soniox_api_key-secret" && soniox.model.id == "stt-rt-v6" && soniox.model.streams,
           "Soniox reads its own key and streams")
    expect(soniox.vocabulary == ["Pantrella", "Flora"], "the wake word joins the special words")
    expect(use(.openRouter).key == keys.loadAgentAPIKey(), "OpenRouter uses the Assistant's key")
    expect(use(.openai).key == "openai_api_key-secret", "OpenAI reads its own key account")
    settings.dictationLanguages = []
    expect(use(.soniox).languages == SpokenLanguages.codes(Locale.preferredLanguages),
           "no languages set means the Mac's languages")
    settings.dictationLanguages = ["en", "bg"]

    keys.remove(.soniox)
    server.reset()
    expect(requestFailure(.soniox) == "Add your Soniox key in Settings", "a missing key is named with its service")
    keys.remove(.openRouter)
    expect(requestFailure(.openRouter) == "Add your OpenRouter key in Settings", "a missing OpenRouter key is named")
    settle(0.2)
    expect(server.peers.isEmpty && StubHTTP.calls.isEmpty, "a missing key sends nothing")
    expect(requestFailure(.local) == "Choose a cloud transcription service in Settings to send this again",
           "an on-device dictation cannot be sent again from the Inbox")
    keys.save("soniox_api_key-secret", for: .soniox)
    keys.save("agent_api_key-secret", for: .openRouter)
}

do {
    let tests: [(String, String)] = [
        ("which is, um, actually", "which is actually"),
        ("Um, so we start.", "So we start."),
        ("I went, uh. Then we left.", "I went. Then we left."),
        ("Hmm. What now?", "What now?"),
        ("see, Uh, what exists", "see what exists"),
        ("The umbrella and hummus stay, erm", "The umbrella and hummus stay,"),
        ("Um.", ""),
        ("Аз, ъъ, мисля, че мм работи.", "Аз мисля, че работи."),
        ("Ъъ, добре. Ммм, да.", "Добре. Да."),
        ("Казах ъ така", "Казах така"),
    ]
    for (spoken, written) in tests {
        let cleaned = FillerWords.removed(from: spoken)
        expect(cleaned == written, "fillers: \(spoken) gave \(cleaned), expected \(written)")
    }
}

let tokens: [[String: Any]] = [
    ["text": "Hello", "is_final": true], ["text": ", um,", "is_final": true],
    ["text": " Pantrella", "is_final": true], ["text": ".", "is_final": true],
]

func sonioxAnswers(_ peer: FakePeer, _ text: String) {
    guard json(text)["type"] as? String == "finalize" else { return }
    peer.send(["tokens": [["text": "Hel", "is_final": false]]])
    peer.send(["tokens": tokens])
    peer.send(["tokens": [["text": "<fin>", "is_final": true]]])
}

do {
    let request = use(.soniox)
    server.onAudio = { peer in
        if peer.audio.count == 3_200 { peer.send(["tokens": [["text": "Hello", "is_final": false]]]) }
    }
    server.onText = sonioxAnswers
    let transcription = Transcription(request, live: true)
    expect(transcription.isLive, "Soniox streams while the user speaks")
    let pcm = speech(seconds: 0.3)
    for start in stride(from: 0, to: pcm.count, by: 3_200) { transcription.append(pcm[start..<start + 3_200]) }
    waitFor("audio to reach Soniox") { server.peers.first?.audio.count == pcm.count }
    let released = Date()
    let text = outcome { try await transcription.text(of: pcm) }
    let ready = Date().timeIntervalSince(released)
    expect(text == .success("Hello Pantrella."), "Soniox text is assembled from final tokens without fillers: \(text)")
    expect(ready < 0.5, "the text is ready right after release (\(ready) s)")
    let peer = server.peers[0]
    let config = json(peer.texts[0])
    expect(peer.headers["authorization"] == "Bearer soniox_api_key-secret", "Soniox gets the key as a bearer header \(peer.headers)")
    expect(config["api_key"] == nil, "the key is never sent in the deprecated config field")
    expect(config["model"] as? String == "stt-rt-v6" && config["audio_format"] as? String == "pcm_s16le"
           && config["sample_rate"] as? Int == 16_000 && config["num_channels"] as? Int == 1,
           "Soniox is told the model and the raw audio format")
    expect(config["language_hints"] as? [String] == ["en", "bg"], "Soniox gets the languages")
    expect((config["context"] as? [String: Any])?["terms"] as? [String] == ["Pantrella", "Flora"],
           "Soniox gets the special words")
    waitFor("the stream to be ended") { peer.texts.last == "" }
    expect(server.peers.count == 1, "one connection per dictation")
}

do {
    let request = use(.soniox)
    server.onText = { peer, _ in peer.send(["error_code": 401, "error_message": "Invalid API key."]) }
    let transcription = Transcription(request, live: true)
    transcription.append(speech(seconds: 0.2))
    waitFor("Soniox to refuse") { server.peers.first?.closed == true || server.peers.first?.texts.isEmpty == false }
    let result = outcome { try await transcription.text(of: speech(seconds: 0.2)) }
    expect(result == .failure("Soniox rejected the API key"), "a refused key is named: \(result)")
    settle(0.2)
    expect(server.peers.count == 1 && StubHTTP.calls.isEmpty, "a refused key is not tried again")
}

func sonioxREST(_ text: String, status: String = "completed") -> (StubHTTP.Call) -> (Int, String) {
    { call in
        switch (call.method, call.path) {
        case ("POST", "/v1/files"): return (201, #"{"id":"file-1"}"#)
        case ("POST", "/v1/transcriptions"): return (201, #"{"id":"tr-1","status":"queued"}"#)
        case ("GET", "/v1/transcriptions/tr-1"):
            let polls = StubHTTP.calls.filter { $0.path == "/v1/transcriptions/tr-1" }.count
            return (200, polls < 2 ? #"{"status":"processing"}"# : #"{"status":"\#(status)","error_message":"bad audio"}"#)
        case ("GET", "/v1/transcriptions/tr-1/transcript"): return (200, #"{"text":"\#(text)"}"#)
        case ("DELETE", _): return (204, "")
        default: return (404, "{}")
        }
    }
}

do {
    let request = use(.soniox)
    StubHTTP.reset(sonioxREST("Um, the whole recording."))
    server.onText = { peer, text in if json(text)["type"] as? String == "finalize" { peer.drop() } }
    let transcription = Transcription(request, live: true)
    let pcm = speech(seconds: 0.5)
    transcription.append(pcm)
    let result = outcome { try await transcription.text(of: pcm) }
    expect(result == .success("The whole recording."), "a dropped socket is answered by the whole recording: \(result)")
    expect(server.peers.count == 1, "the live socket is not reopened")
    let upload = StubHTTP.calls.first { $0.path == "/v1/files" }!
    expect(upload.headers["Authorization"] == "Bearer soniox_api_key-secret", "the upload carries the key")
    expect(upload.body.count > pcm.count + 44 && String(decoding: upload.body.prefix(200), as: UTF8.self)
        .contains("filename=\"dictation.wav\""), "the whole recording is uploaded as a WAV file")
    let job = json(String(decoding: StubHTTP.calls.first { $0.method == "POST" && $0.path == "/v1/transcriptions" }!.body,
                          as: UTF8.self))
    expect(job["model"] as? String == "stt-async-v6" && job["file_id"] as? String == "file-1"
           && job["language_hints"] as? [String] == ["en", "bg"], "the job names the async model, file and languages")
    waitFor("the uploaded audio to be deleted") {
        StubHTTP.calls.filter { $0.method == "DELETE" }.map(\.path) == ["/v1/transcriptions/tr-1", "/v1/files/file-1"]
    }
}

do {
    let request = use(.soniox)
    StubHTTP.reset { _ in (503, "{}") }
    server.onText = { peer, text in if json(text)["type"] as? String == "finalize" { peer.drop() } }
    let transcription = Transcription(request, live: true)
    transcription.append(speech(seconds: 0.3))
    let result = outcome { try await transcription.text(of: speech(seconds: 0.3)) }
    expect(result == .failure("Soniox is not available right now"),
           "when the retry fails too, the failure names the service and the recording stays: \(result)")
    expect(StubHTTP.calls.count == 2, "the whole recording is tried once, plus one retry for a busy server")
}

do {
    let request = use(.soniox)
    StubHTTP.reset(sonioxREST("", status: "error"))
    let result = outcome { try await request.transcriber.transcribe(pcm: speech(seconds: 0.3), request) }
    expect(result == .failure("Soniox refused the recording: bad audio"), "a failed job shows Soniox's reason")
    waitFor("the failed job's audio to be deleted") { StubHTTP.calls.filter { $0.method == "DELETE" }.count == 2 }
}

do {
    let request = use(.soniox)
    let transcription = Transcription(request, live: true)
    transcription.append(speech(seconds: 0.2))
    waitFor("audio before the discard") { server.peers.first?.audio.isEmpty == false }
    transcription.cancel()
    waitFor("the discarded stream to close") { server.peers.first?.closed == true }
    expect(!server.peers[0].texts.contains { $0.contains("finalize") }, "a discarded dictation is never finalized")
}

do {
    let request = use(.openRouter)
    StubHTTP.reset { _ in (200, #"{"text":"Um, so we ship it, uh, today.","usage":{}}"#) }
    let result = outcome { try await request.transcriber.transcribe(pcm: speech(seconds: 0.3), request) }
    expect(result.map(request.finished) == .success("So we ship it today."), "OpenRouter text loses its fillers")
    let call = StubHTTP.calls[0]
    let body = json(String(decoding: call.body, as: UTF8.self))
    let audio = body["input_audio"] as! [String: Any]
    expect(call.path == "/audio/transcriptions" && call.headers["Authorization"] == "Bearer agent_api_key-secret",
           "OpenRouter is called with the shared Assistant key")
    expect(body["model"] as? String == "openai/gpt-transcribe" && audio["format"] as? String == "wav"
           && Data(base64Encoded: audio["data"] as! String)?.count == 9_644
           && body["keyterms"] as? [String] == ["Pantrella", "Flora"] && body["response_format"] as? String == "json",
           "OpenRouter gets the default model, the WAV audio and the special words")
    let acceptsSpecialWords = ["openai/gpt-transcribe": true, "openai/gpt-4o-mini-transcribe": false,
                               "google/gemini-3.5-transcribe": true]
    expect(Set(DictationProvider.openRouter.models.map(\.id)) == Set(acceptsSpecialWords.keys),
           "every OpenRouter model states whether OpenRouter accepts special words for it")
    for (model, accepts) in acceptsSpecialWords {
        let chosen = use(.openRouter, model: model)
        StubHTTP.reset { _ in (200, #"{"text":"Да."}"#) }
        let sent = outcome { try await chosen.transcriber.transcribe(pcm: speech(seconds: 0.3), chosen) }
        let body = json(String(decoding: StubHTTP.calls[0].body, as: UTF8.self))
        expect(sent == .success("Да.") && body["model"] as? String == model
               && (body["keyterms"] as? [String] == ["Pantrella", "Flora"]) == accepts,
               "\(model) is asked for, with special words only if OpenRouter accepts them for it")
    }
    for (status, message) in [(402, "The OpenRouter account is out of credits"), (401, "OpenRouter rejected the API key")] {
        let request = use(.openRouter)
        StubHTTP.reset { _ in (status, #"{"error":{"message":"nope"}}"#) }
        let failed = outcome { try await request.transcriber.transcribe(pcm: speech(seconds: 0.3), request) }
        expect(failed == .failure(message) && StubHTTP.calls.count == 1, "OpenRouter \(status) is named at once")
    }
}

do {
    let request = use(.openai)
    let ok = (200, #"{"text":" Здравей, Pantrella. "}"#)
    func openAI(_ replies: [(Int, String)], failure: URLError? = nil, seconds: Double = 1)
        -> (result: Result<String, String>, requests: Int) {
        var queue = replies
        StubHTTP.reset { _ in queue.removeFirst() }
        StubHTTP.failure = failure
        let result = outcome { try await request.transcriber.transcribe(pcm: speech(seconds: seconds), request) }
        return (result, StubHTTP.calls.count)
    }
    expect(openAI([ok]).result == .success("Здравей, Pantrella."), "the OpenAI transcript is returned trimmed")
    let form = String(decoding: StubHTTP.calls[0].body.prefix(2_000), as: UTF8.self)
    expect(form.contains("name=\"model\"\r\n\r\ngpt-transcribe\r\n") && form.contains("name=\"languages[]\"\r\n\r\nbg\r\n")
           && form.contains("name=\"keywords[]\"\r\n\r\nFlora\r\n"), "OpenAI gets the model, languages and words")
    expect(StubHTTP.calls[0].headers["Authorization"] == "Bearer openai_api_key-secret", "OpenAI gets its own key")
    for body in [#"{"error":{"code":"credit_balance_exhausted","type":"billing"}}"#,
                 #"{"error":{"code":null,"type":"insufficient_quota"}}"#] {
        let broke = openAI([(429, body)])
        expect(broke.result == .failure("The OpenAI account is out of credits") && broke.requests == 1,
               "running out of credits fails at once without a retry")
    }
    let recovered = openAI([(429, #"{"error":{"code":"rate_limit_exceeded"}}"#), ok])
    expect(recovered.result == .success("Здравей, Pantrella.") && recovered.requests == 2, "a busy server gets one retry")
    expect(openAI([(503, ""), (503, "")]).result == .failure("OpenAI is not available right now"),
           "a down server fails after one retry")
    expect(openAI([(401, "{}")]).result == .failure("OpenAI rejected the API key"), "a bad key is named")
    let offline = openAI([], failure: URLError(.notConnectedToInternet))
    expect(offline.result == .failure("No connection to OpenAI") && offline.requests == 1, "no network fails at once")
    let twoPieces = openAI([(200, #"{"text":"one"}"#), (200, #"{"text":"one"}"#)],
                           seconds: Double(OpenAITranscriber.longestPiece + 16_000) / 16_000)
    expect(twoPieces.result == .success("one one") && twoPieces.requests == 2,
           "a long recording is transcribed in pieces and joined")
    let nothing = openAI([], seconds: 0)
    expect(nothing.result == .success("") && nothing.requests == 0, "an empty recording is not sent")
}

let segmentWords = ["Alpha.", "Bravo.", "Charlie.", "Delta.", "Echo.", "Foxtrot.", "Golf.", "Hotel."]
let segmentSeconds = [12.0, 11, 13, 12, 14, 11, 12, 10.5]

func spoken(_ seconds: [Double], pause: Double = 0.5) -> (pcm: Data, pauses: [Range<Int>]) {
    var samples: [Int16] = []
    var pauses: [Range<Int>] = []
    for (index, length) in seconds.enumerated() {
        let amplitude = Double(3_000 + 1_000 * index)
        samples += (0..<Int(length * 16_000)).map { Int16(amplitude * sin(Double($0) / 9)) }
        guard index < seconds.count - 1 else { break }
        pauses.append(samples.count..<samples.count + Int(pause * 16_000))
        samples += [Int16](repeating: 0, count: Int(pause * 16_000))
    }
    return (samples.withUnsafeBytes { Data($0) }, pauses)
}

func heardSegments(_ call: StubHTTP.Call) -> [Int] {
    let audio = json(String(decoding: call.body, as: UTF8.self))["input_audio"] as? [String: Any]
    let wav = Data(base64Encoded: audio?["data"] as? String ?? "") ?? Data()
    let samples = wav.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    var heard: [Int] = []
    for start in stride(from: 0, to: samples.count, by: 1_600) {
        let peak = samples[start..<min(samples.count, start + 1_600)].map { abs(Int($0)) }.max() ?? 0
        guard peak > 500 else { continue }
        let segment = (peak + 500) / 1_000 - 3
        if heard.last != segment { heard.append(segment) }
    }
    return heard
}

func wordsReply(_ call: StubHTTP.Call) -> (Int, String) {
    (200, #"{"text":"\#(heardSegments(call).map { segmentWords[$0] }.joined(separator: " "))"}"#)
}

func quickOpenRouter(deadline: TimeInterval) -> TranscriptionRequest {
    let base = use(.openRouter)
    return TranscriptionRequest(provider: .openRouter, transcriber: OpenRouterTranscriber(deadline: { _ in deadline }),
                                model: base.model, key: base.key, languages: base.languages,
                                vocabulary: base.vocabulary, sonioxRegion: base.sonioxRegion, dropFillers: true)
}

func feed(_ transcription: Transcription, _ pcm: Data, from: Int = 0, to: Int? = nil) {
    for start in stride(from: from, to: to ?? pcm.count, by: 3_200) {
        transcription.append(pcm.subdata(in: start..<min(pcm.count, start + 3_200)))
    }
}

let everyWord = segmentWords.joined(separator: " ")

do {
    let (pcm, pauses) = spoken(segmentSeconds)
    let ranges = SpeechPieces.whileSpeaking.ranges(of: pcm)
    expect(ranges.count == segmentSeconds.count, "a 100 s dictation is cut once per pause: \(ranges.count) pieces")
    expect(ranges.first?.lowerBound == 0 && ranges.last?.upperBound == pcm.count / 2
           && zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound },
           "the pieces cover every sample once, in order")
    expect(zip(ranges.dropLast(), pauses).allSatisfy { $1.contains($0.upperBound) }, "every cut lands inside a pause")
    let steady = speech(seconds: 100)
    let forced = SpeechPieces.whileSpeaking.ranges(of: steady)
    expect(forced.allSatisfy { $0.count <= 25 * 16_000 } && forced.last?.upperBound == steady.count / 2,
           "speech without a pause is still cut before 25 s and nothing is lost")
    expect(SpeechPieces.whileSpeaking.ranges(of: speech(seconds: 8)).count == 1, "a short dictation is one piece")
    expect(SpeechPieces.whileSpeaking.ranges(of: Data()).isEmpty, "an empty recording has no pieces")
}

do {
    let request = use(.openRouter)
    StubHTTP.reset(wordsReply)
    let (pcm, _) = spoken(segmentSeconds)
    let transcription = Transcription(request, live: true)
    expect(transcription.isLive, "OpenRouter dictation is sent while the user speaks")
    let thirtySeconds = 30 * 16_000 * 2
    feed(transcription, pcm, to: thirtySeconds)
    waitFor("pieces sent while still speaking") { StubHTTP.calls.count == 2 }
    feed(transcription, pcm, from: thirtySeconds)
    waitFor("every piece before the last pause sent while speaking") { StubHTTP.calls.count == 7 }
    let released = Date()
    let text = outcome { try await transcription.text(of: pcm) }
    let ready = Date().timeIntervalSince(released)
    expect(text == .success(everyWord), "the pieces are joined in speech order, no word lost or repeated: \(text)")
    expect(StubHTTP.calls.count == 8, "only the last piece is sent after release")
    expect(ready < 0.5, "a 100 s dictation is ready right after release (\(ready) s)")
    expect(StubHTTP.calls.allSatisfy { json(String(decoding: $0.body, as: UTF8.self))["keyterms"] as? [String]
        == ["Pantrella", "Flora"] }, "every piece carries the special words")
}

do {
    let request = use(.openRouter)
    StubHTTP.reset(wordsReply)
    StubHTTP.delay = { call in 0.5 - 0.05 * Double(heardSegments(call).first ?? 0) }
    let (pcm, _) = spoken(segmentSeconds)
    let started = Date()
    let text = outcome { try await request.transcriber.transcribe(pcm: pcm, request) }
    let took = Date().timeIntervalSince(started)
    expect(text == .success(everyWord), "a recovered 100 s recording is joined in speech order: \(text)")
    expect(StubHTTP.mostInFlight == OpenRouterTranscriber.piecesInParallel,
           "the pieces of a recovered recording are sent in parallel, at most \(OpenRouterTranscriber.piecesInParallel) at a time: \(StubHTTP.mostInFlight)")
    expect(took < 2, "eight half-second answers take about two rounds, not eight (\(took) s)")
}

do {
    let request = use(.openRouter)
    var failuresLeft = 2
    StubHTTP.reset { call in
        if heardSegments(call) == [0], failuresLeft > 0 {
            failuresLeft -= 1
            return (503, "{}")
        }
        return wordsReply(call)
    }
    let (pcm, _) = spoken(Array(segmentSeconds.prefix(3)))
    let transcription = Transcription(request, live: true)
    feed(transcription, pcm)
    waitFor("the first piece to fail twice while speaking") { failuresLeft == 0 && StubHTTP.calls.count == 3 }
    settle(0.1)
    let text = outcome { try await transcription.text(of: pcm) }
    expect(text == .success("Alpha. Bravo. Charlie."), "a piece that failed while speaking is sent again on release: \(text)")
    expect(StubHTTP.calls.filter { heardSegments($0) == [0] }.count == 3, "only the failed piece is sent again")
}

do {
    let request = quickOpenRouter(deadline: 0.3)
    StubHTTP.reset(wordsReply)
    StubHTTP.delay = { _ in nil }
    StubHTTP.trickle = true
    let pcm = spoken([3]).pcm
    let transcription = Transcription(request, live: true)
    feed(transcription, pcm)
    let id = UUID()
    PendingAudioStore.save(pcm: pcm, runId: id)
    let flights = TranscriptionsInFlight()
    var result: TranscriptionsInFlight.Outcome?
    let started = Date()
    flights.start(id, { try await transcription.text(of: pcm) }) { outcome in
        result = outcome
        if case .failed(let message) = outcome { PendingAudioStore.mark(.failed(message), runId: id) }
    }
    waitFor("the stalled request to give up") { result != nil }
    let took = Date().timeIntervalSince(started)
    expect(result == .failed("OpenRouter took too long to answer"), "a stalled answer ends with a named timeout: \(result!)")
    expect(took < 2 && StubHTTP.calls.count == 2, "the hard deadline fires and the piece is tried once more (\(took) s)")
    waitFor("both stalled requests to be aborted") { StubHTTP.stopped == 2 }
    let kept = PendingAudioStore.recordings().first { $0.id == id }
    expect(kept?.status == .failed("OpenRouter took too long to answer") && PendingAudioStore.pcm(runId: id) == pcm,
           "the whole recording stays in the Inbox to send again")
    expect(flights.count == 0, "a finished transcription leaves the in-flight list")
    PendingAudioStore.remove(runId: id)
}

do {
    let request = use(.openRouter)
    StubHTTP.reset(wordsReply)
    StubHTTP.delay = { _ in nil }
    let pcm = spoken(Array(segmentSeconds.prefix(3))).pcm
    let transcription = Transcription(request, live: true)
    feed(transcription, pcm)
    let id = UUID()
    PendingAudioStore.save(pcm: pcm, runId: id)
    let flights = TranscriptionsInFlight()
    var result: TranscriptionsInFlight.Outcome?
    flights.start(id, { try await transcription.text(of: pcm) }) { outcome in
        result = outcome
        if case .failed(let message) = outcome { PendingAudioStore.mark(.failed(message), runId: id) }
    }
    waitFor("every piece to be in flight") { StubHTTP.calls.count == 3 }
    let stoppedAt = Date()
    expect(flights.stopAll() == 1, "Escape or a click on the pill stops the transcription in flight")
    waitFor("the stopped transcription to settle") { result != nil }
    expect(result == .failed(TranscriptionsInFlight.stoppedMessage) && Date().timeIntervalSince(stoppedAt) < 0.5,
           "stopping ends the wait at once: \(result!)")
    waitFor("every request to be aborted") { StubHTTP.stopped == 3 }
    settle(0.6)
    expect(StubHTTP.calls.count == 3, "a stopped transcription sends nothing more")
    let kept = PendingAudioStore.recordings().first { $0.id == id }
    expect(kept?.status == .failed(TranscriptionsInFlight.stoppedMessage) && PendingAudioStore.pcm(runId: id) == pcm,
           "the stopped recording stays in the Inbox with Send again")
    PendingAudioStore.remove(runId: id)
}

do {
    let first = UUID(), continued = UUID()
    for (id, segments) in [(first, 1), (continued, 3)] {
        PendingAudioStore.save(pcm: spoken(Array(segmentSeconds.prefix(segments))).pcm, runId: id)
        KeptAudioStore.keep(runId: id, days: 30)
    }
    let request = use(.openRouter)
    func sendAgain() -> Result<String, String> {
        outcome {
            try await KeptAudioStore.words(in: [first, continued]) {
                try await Transcription(request, live: false).text(of: $0)
            }
        }
    }
    StubHTTP.reset(wordsReply)
    let text = sendAgain()
    expect(text == .success("Alpha.\n\nAlpha. Bravo. Charlie."), "kept audio is transcribed again, in the order it was spoken: \(text)")
    StubHTTP.reset { _ in (401, #"{"error":{"message":"nope"}}"#) }
    if case .success(let text) = sendAgain() { expect(false, "a refused key must fail, got \(text)") }
    expect(KeptAudioStore.pcm(runId: first) != nil && KeptAudioStore.pcm(runId: continued) != nil,
           "a failed Send again keeps the audio")
    KeptAudioStore.remove([first, continued])
}

do {
    let request = use(.openRouter)
    StubHTTP.reset { call in heardSegments(call) == [1] ? (401, #"{"error":{"message":"nope"}}"#) : wordsReply(call) }
    StubHTTP.delay = { call in heardSegments(call) == [1] ? 0.5 : nil }
    let pcm = spoken(Array(segmentSeconds.prefix(3))).pcm
    let transcription = Transcription(request, live: true)
    feed(transcription, pcm)
    waitFor("two pieces in flight") { StubHTTP.calls.count == 2 }
    let released = Date()
    let result = outcome { try await transcription.text(of: pcm) }
    expect(result == .failure("OpenRouter rejected the API key") && Date().timeIntervalSince(released) < 2,
           "a refused piece ends the dictation at once instead of waiting for a stalled one: \(result)")
    waitFor("the stalled pieces to be aborted") { StubHTTP.stopped == 2 }
}

do {
    let request = use(.openRouter)
    StubHTTP.reset(wordsReply)
    let pcm = spoken([3]).pcm
    let transcription = Transcription(request, live: true)
    feed(transcription, pcm)
    transcription.cancel()
    let result = outcome { try await transcription.text(of: pcm) }
    expect(result != .success("Alpha."), "a stopped dictation is not transcribed: \(result)")
    settle(0.3)
    expect(StubHTTP.calls.isEmpty, "a dictation stopped before release sends nothing")
}

do {
    let flights = TranscriptionsInFlight()
    var outcomes: [TranscriptionsInFlight.Outcome] = []
    flights.start(UUID(), { try await Task.sleep(for: .seconds(30)); return "" }) { outcomes.append($0) }
    expect(flights.stopAll() == 1 && flights.stopAll() == 0,
           "a second Escape after a stop is not swallowed by the transcription already stopping")
    waitFor("the stop to settle") { outcomes == [.failed(TranscriptionsInFlight.stoppedMessage)] }
}

let transcriptionCatalogJSON = """
{"data":[
 {"id":"openai/gpt-transcribe","name":"OpenAI: GPT Transcribe","output_modalities":[{"type":"transcription","supported_parameters":{"response_format":{"type":"enum","values":["json"]},"keyterms":{"type":"array"}}}]},
 {"id":"openai/gpt-4o-mini-transcribe","name":"OpenAI: GPT-4o mini Transcribe","output_modalities":[{"type":"transcription","supported_parameters":{"keyterms":{"type":"array"}}}]},
 {"id":"cohere/transcribe-2-nano","name":"Cohere: Transcribe 2 Nano","output_modalities":[{"type":"transcription","supported_parameters":{"timestamp_granularities":{"type":"array"}}}]}
]}
"""
let transcriptionPricesJSON = """
{"data":[
 {"id":"openai/gpt-transcribe","name":"OpenAI: GPT Transcribe","pricing":{"prompt":"0.000075","completion":"0"},"endpoints":["/api/v1/audio/transcriptions"]},
 {"id":"openai/gpt-4o-mini-transcribe","name":"OpenAI: GPT-4o mini Transcribe","pricing":{"prompt":"0.00000125","completion":"0.000005"},"endpoints":["/api/v1/audio/transcriptions"]},
 {"id":"cohere/transcribe-2-nano","name":"Cohere: Transcribe 2 Nano","pricing":{"prompt":"0.00000833","completion":"0"},"endpoints":["/api/v1/audio/transcriptions"]},
 {"id":"microsoft/mai-transcribe-2","name":"Microsoft AI: MAI-Transcribe 2","pricing":{"prompt":"0.1","completion":"0"},"endpoints":["/api/v1/audio/transcriptions"]},
 {"id":"fish-audio/transcribe-2-pro:free","name":"Fish Audio: Transcribe 2 Pro (free)","pricing":{"prompt":"0","completion":"0"},"endpoints":["/api/v1/audio/transcriptions"]},
 {"id":"openai/gpt-5","name":"OpenAI: GPT-5","pricing":{"prompt":"0.00000125","completion":"0.00001"},"endpoints":["/api/v1/chat/completions"]},
 {"id":"google/gemini-3.8-flash-tts","name":"Google: Gemini 3.8 Flash TTS","pricing":{"prompt":"0.0000005","completion":"0"},"endpoints":["/api/v1/audio/speech"]}
]}
"""

do {
    let entries = OpenRouterTranscriptionCatalog.entries(transcriptionCatalog: Data(transcriptionCatalogJSON.utf8),
                                                         modelList: Data(transcriptionPricesJSON.utf8))
    let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
    expect(Set(byID.keys) == ["openai/gpt-transcribe", "openai/gpt-4o-mini-transcribe", "cohere/transcribe-2-nano",
                              "microsoft/mai-transcribe-2", "fish-audio/transcribe-2-pro:free"],
           "only models served by the transcription endpoint are offered, never chat or speech models: \(byID.keys)")
    expect(byID["openai/gpt-transcribe"]?.keyterms == true && byID["cohere/transcribe-2-nano"]?.keyterms == false
           && byID["microsoft/mai-transcribe-2"]?.keyterms == false,
           "special words go only to models whose catalog entry declares keyterms")
    expect(byID["openai/gpt-4o-mini-transcribe"]?.keyterms == false,
           "GPT-4o mini gets no special words even though the catalog declares them, because OpenRouter refused them")
    expect(byID["openai/gpt-transcribe"]?.dollarsPerMinute == 0.0045
           && abs((byID["cohere/transcribe-2-nano"]?.dollarsPerMinute ?? 0) - 0.0004998) < 1e-9
           && byID["fish-audio/transcribe-2-pro:free"]?.dollarsPerMinute == 0,
           "a per-second audio price becomes a price per minute")
    expect(byID["openai/gpt-4o-mini-transcribe"]?.dollarsPerMinute == 0.003 && byID["microsoft/mai-transcribe-2"]?.dollarsPerMinute == nil,
           "a token price falls back to the known price, and an unknown unit is not shown as a price")
    let models = OpenRouterTranscriptionCatalog.models(entries)
    expect(models.first?.id == "openai/gpt-transcribe" && models.allSatisfy(\.streams),
           "GPT Transcribe stays first and every OpenRouter model is sent while speaking")
    expect(models.map(\.priceLabel).contains("0.05¢ a minute") && models.map(\.priceLabel).contains("price not published")
           && models.map(\.priceLabel).contains("free"),
           "prices read as cents a minute: \(models.map(\.priceLabel))")
}

do {
    let cache = configRoot.appendingPathComponent("catalog-test/openrouter-transcription-models.json")
    func catalog() -> OpenRouterTranscriptionCatalog {
        OpenRouterTranscriptionCatalog(cacheURL: cache, baseURL: server.base)
    }
    StubHTTP.reset { call in
        switch call.path {
        case "/audio/transcriptions/models": return (200, transcriptionCatalogJSON)
        case "/models": return (200, transcriptionPricesJSON)
        default: return (404, "{}")
        }
    }
    let fresh = catalog()
    expect(fresh.models.map(\.id) == OpenRouterTranscriptionCatalog.models([]).map(\.id),
           "with no cache the built-in models are offered")
    _ = outcome { await fresh.refreshIfStale(); return "" }
    expect(fresh.models.count == 5 && StubHTTP.calls.count == 2, "the live catalog replaces the built-in list")
    _ = outcome { await fresh.refreshIfStale(); return "" }
    expect(StubHTTP.calls.count == 2, "a fresh catalog is not fetched again within a day")
    StubHTTP.reset { _ in (200, "") }
    StubHTTP.failure = URLError(.notConnectedToInternet)
    let offline = catalog()
    _ = outcome { await offline.refreshIfStale(now: Date().addingTimeInterval(2 * 24 * 3600)); return "" }
    expect(offline.models.map(\.id) == fresh.models.map(\.id), "offline, the cached catalog stays in use")
    for missing in ["/audio/transcriptions/models", "/models"] {
        StubHTTP.reset { call in
            switch call.path {
            case missing: return (503, "{}")
            case "/audio/transcriptions/models": return (200, transcriptionCatalogJSON)
            default: return (200, transcriptionPricesJSON)
            }
        }
        let partial = catalog()
        _ = outcome { await partial.refreshIfStale(now: Date().addingTimeInterval(2 * 24 * 3600)); return "" }
        expect(partial.models.map(\.id) == fresh.models.map(\.id)
               && partial.models.first?.takesSpecialWords == true,
               "a refresh missing \(missing) keeps the cached catalog, special words included")
    }
    try? FileManager.default.removeItem(at: cache)
    StubHTTP.reset { _ in (200, "") }
    StubHTTP.failure = URLError(.notConnectedToInternet)
    let neverFetched = catalog()
    _ = outcome { await neverFetched.refreshIfStale(); return "" }
    expect(neverFetched.models.map(\.id) == OpenRouterTranscriptionCatalog.models([]).map(\.id),
           "offline with no cache, the built-in models are offered")
}

do {
    let custom = DictationProvider.openRouter.model("mistralai/voxtral-mini-transcribe")
    expect(custom.id == "mistralai/voxtral-mini-transcribe" && !custom.takesSpecialWords && custom.streams,
           "a saved model that is not in the list is kept, without special words")
    expect(DictationProvider.openRouter.choices(including: custom).last == custom
           && DictationProvider.openRouter.choices(including: DictationProvider.openRouter.models[0])
               == DictationProvider.openRouter.models,
           "the Settings picker shows a kept model once, and adds nothing for a listed one")
    try! Data(#"{"dictation_models":{"openrouter":"mistralai/voxtral-mini-transcribe"}}"#.utf8)
        .write(to: configRoot.appendingPathComponent("settings.json"))
    let loaded = UserSettings()
    loaded.load()
    expect(loaded.dictationModel(for: .openRouter).id == "mistralai/voxtral-mini-transcribe",
           "a saved custom OpenRouter model survives a restart")
    try? FileManager.default.removeItem(at: configRoot.appendingPathComponent("settings.json"))
}

do {
    let base = use(.openRouter)
    let refuser = SpeechModel(id: "vendor/refuses-keyterms", label: "Refuser", streams: true, dollarsPerMinute: nil)
    let request = TranscriptionRequest(provider: .openRouter, transcriber: OpenRouterTranscriber(), model: refuser,
                                       key: base.key, languages: base.languages, vocabulary: base.vocabulary,
                                       sonioxRegion: base.sonioxRegion, dropFillers: true)
    StubHTTP.reset { call in
        json(String(decoding: call.body, as: UTF8.self))["keyterms"] == nil
            ? (200, #"{"text":"Pantrella works."}"#)
            : (400, #"{"error":{"message":"Parameter 'keyterms' is not supported by this model"}}"#)
    }
    let first = outcome { try await request.transcriber.transcribe(pcm: speech(seconds: 1), request) }
    expect(first == .success("Pantrella works.") && StubHTTP.calls.count == 2,
           "a model that refuses special words gets the same audio again without them: \(first)")
    let second = outcome { try await request.transcriber.transcribe(pcm: speech(seconds: 1), request) }
    expect(second == .success("Pantrella works.") && StubHTTP.calls.count == 3,
           "after one refusal the model is sent no special words")
}

do {
    let recorder = AudioRecorder()
    recorder.start()
    var tapped = Data()
    recorder.tap { samples in DispatchQueue.main.async { tapped.append(samples) } }
    waitFor("audio captured before the tap") { tapped.count == 6_400 }
    recorder.cancel()
}

print("speech to text tests passed")
