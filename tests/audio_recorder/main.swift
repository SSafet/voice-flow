import Cocoa

setenv("VOICE_FLOW_QA_AUDIO_FIXTURE", "1", 1)

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

private func wait(_ message: String, until condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(10)
    while !condition(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    expect(condition(), message)
}

private func pcm(_ samples: [Int16]) -> Data { samples.withUnsafeBytes { Data($0) } }

do {
    let first = AudioRecorder(), second = AudioRecorder(), cancelled = AudioRecorder()
    var results: [String: RecordedAudio] = [:]
    first.start()
    first.stop { results["first"] = $0 }
    second.start()
    cancelled.start()
    cancelled.cancel()
    second.stop { results["second"] = $0 }
    cancelled.stop { results["cancelled"] = $0 }
    wait("every stop must report exactly one outcome") { results.count == 3 }
    let fixture = RecordedAudio.speech(pcm([Int16](repeating: 6_000, count: 3_200)))
    expect(results["first"] == fixture, "a recording must survive a new one that starts while it is finishing")
    expect(results["second"] == fixture, "a recording started right after another must be kept")
    expect(results["cancelled"] == .noInput, "stopping a finished recorder must still report an outcome")
}

do {
    let quietSpeech = [Int16](repeating: 100, count: 16_000)
    expect(AudioRecorder.trimmingTrailingSilence(pcm(quietSpeech)).count == 32_000,
           "quiet speech at -50 dBFS must be kept whole")
    expect(AudioRecorder.trimmingTrailingSilence(pcm([Int16](repeating: 3, count: 16_000))).isEmpty,
           "a silent microphone has nothing to transcribe")
    let tail = quietSpeech + [Int16](repeating: 0, count: 32_000)
    expect(AudioRecorder.trimmingTrailingSilence(pcm(tail)).count == (16_000 + 4_000) * 2,
           "trailing silence is cut to a quarter second")
}

do {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vf-pending-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let root = VoiceFlowPaths(environment: [VoiceFlowPaths.configRootEnvironmentKey: folder.path])
    let audio = pcm([Int16](repeating: 500, count: 16_000))
    let live = AudioRecorder(), liveRun = UUID()
    live.start()
    live.keepOnDisk(runId: liveRun, root: root)
    wait("a dictation must be on disk while it is still being spoken") {
        (PendingAudioStore.pcm(runId: liveRun, root: root)?.count ?? 0) == 6_400
    }
    live.cancel { PendingAudioStore.remove(runId: liveRun, root: root) }
    wait("a tap must leave no recording") { PendingAudioStore.recordings(root: root).isEmpty }
    let failed = (0..<70).map { _ in UUID() }
    for id in failed {
        PendingAudioStore.save(pcm: audio, runId: id, root: root)
        PendingAudioStore.mark(.failed("offline"), runId: id, root: root)
    }
    for _ in 0..<(PendingAudioStore.emptyLimit + 5) {
        let id = UUID()
        PendingAudioStore.save(pcm: audio, runId: id, root: root)
        PendingAudioStore.mark(.empty, runId: id, root: root)
    }
    let interrupted = UUID()
    PendingAudioStore.save(pcm: audio, runId: interrupted, root: root)
    PendingAudioStore.attach(screenshot: Data("png".utf8), runId: interrupted, root: root)
    PendingAudioStore.attach(screenshot: Data("png".utf8), runId: UUID(), root: root)

    let kept = PendingAudioStore.recordings(root: root)
    expect(Set(kept.filter { $0.status == .failed("offline") }.map(\.id)) == Set(failed),
           "a recording that was not delivered must never be deleted automatically")
    expect(kept.filter { $0.status == .empty }.count == PendingAudioStore.emptyLimit,
           "recordings without speech are capped")
    let waiting = kept.filter { $0.status == .waiting }
    expect(waiting.map(\.id) == [interrupted] && waiting[0].screenshot != nil && waiting[0].seconds == 1,
           "a recording interrupted by a quit is found again with its screenshot")
    expect(PendingAudioStore.pcm(runId: interrupted, root: root) == audio, "the audio must be intact")
    PendingAudioStore.remove(runId: interrupted, root: root)
    let left = (try? FileManager.default.contentsOfDirectory(atPath: PendingAudioStore.directory(root: root).path)) ?? []
    expect(!left.contains { $0.hasPrefix(interrupted.uuidString) || $0.hasSuffix("png") },
           "a delivered recording leaves no files, and a screenshot without a recording is not kept")
}

private final class StubServer: URLProtocol {
    static var replies: [(Int, String)] = []
    static var failure: URLError?
    static var requests = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.requests += 1
        if let failure = Self.failure { client?.urlProtocol(self, didFailWithError: failure); return }
        let (status, body) = Self.replies.removeFirst()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                                              headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

do {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubServer.self]
    let transcriber = OpenAITranscriber(baseURL: URL(string: "http://stub.invalid/v1")!,
                                        session: URLSession(configuration: configuration), languages: ["en", "bg"])
    func outcome(_ replies: [(Int, String)], failure: URLError? = nil, key: String? = "key", samples: Int = 16_000)
        -> (result: Result<String, TranscriptionFailure>, requests: Int, seconds: Double) {
        StubServer.replies = replies
        StubServer.failure = failure
        StubServer.requests = 0
        let started = Date()
        var result: Result<String, TranscriptionFailure>?
        Task { @MainActor in
            do {
                result = .success(try await transcriber.transcribe(
                    pcm: pcm([Int16](repeating: 900, count: samples)), apiKey: key, keywords: ["Pantrella"]))
            } catch { result = .failure(error as? TranscriptionFailure ?? .rejected("\(error)")) }
        }
        wait("transcription must finish") { result != nil }
        return (result!, StubServer.requests, Date().timeIntervalSince(started))
    }
    let ok = (200, #"{"text":" Здравей, Pantrella. "}"#)
    expect(outcome([ok]).result == .success("Здравей, Pantrella."), "the transcript is returned trimmed")
    for body in [#"{"error":{"code":"credit_balance_exhausted","type":"billing"}}"#,
                 #"{"error":{"code":null,"type":"insufficient_quota"}}"#] {
        let broke = outcome([(429, body)])
        expect(broke.result == .failure(.outOfCredits) && broke.requests == 1 && broke.seconds < 0.3,
               "running out of credits must fail at once without a retry")
    }
    let recovered = outcome([(429, #"{"error":{"code":"rate_limit_exceeded"}}"#), ok])
    expect(recovered.result == .success("Здравей, Pantrella.") && recovered.requests == 2, "a busy server gets one retry")
    expect(outcome([(503, ""), (503, "")]).result == .failure(.busy), "a down server fails after one retry")
    expect(outcome([(401, "{}")]).result == .failure(.rejectedKey), "a bad key is named")
    let offline = outcome([], failure: URLError(.notConnectedToInternet))
    expect(offline.result == .failure(.offline) && offline.requests == 1, "no network fails at once")
    expect(outcome([], failure: URLError(.timedOut)).requests == 1, "a timeout is not repeated")
    let twoPieces = outcome([(200, #"{"text":"one"}"#), (200, #"{"text":"one"}"#)],
                            samples: OpenAITranscriber.longestPiece + 16_000)
    expect(twoPieces.result == .success("one one") && twoPieces.requests == 2,
           "a long recording is transcribed in pieces and joined")
    let nothing = outcome([], samples: 0)
    expect(nothing.result == .success("") && nothing.requests == 0, "an empty recording is not sent")
    expect(outcome([], key: nil).result == .failure(.missingKey), "a missing key is named")

    var long = [Int16](repeating: 900, count: 2 * OpenAITranscriber.longestPiece)
    let pause = OpenAITranscriber.longestPiece - 160_000
    for index in pause..<pause + 8_000 { long[index] = 0 }
    let pieces = OpenAITranscriber.pieces(of: pcm(long))
    expect(pieces.reduce(Data(), +) == pcm(long), "splitting a long recording loses no audio")
    expect((pause..<pause + 8_000).contains(pieces[0].count / 2), "a long recording is split at a pause")
    expect(pieces.allSatisfy { $0.count / 2 <= OpenAITranscriber.longestPiece }, "every piece stays within the limit")

    let form = String(decoding: OpenAITranscriber.form(flac: Data("fLaC".utf8), keywords: ["Atika", "a<b>\r\nc", " "],
                                                       languages: ["en", "bg"], boundary: "B"), as: UTF8.self)
    expect(form.components(separatedBy: "name=\"keywords[]\"").count == 3 && form.contains("\r\n\r\na b   c\r\n"),
           "keywords are sent one per field without characters the API refuses")
    expect(form.contains("filename=\"dictation.flac\"\r\nContent-Type: audio/flac"), "the file type must match the audio")
    expect(OpenAITranscriber.spokenLanguages(["en-US", "bg-BG", "en-GB"]) == ["en", "bg"],
           "the Mac's languages are sent once each")
}

do {
    let pipe = Pipe()
    var lines: [String] = []
    BackendBridge.readLines(from: pipe) { line in DispatchQueue.main.async { lines.append(line) } }
    let long = String(repeating: "д", count: 100_000)
    DispatchQueue.global().async { pipe.fileHandleForWriting.write(Data("\(long)\nshort\n".utf8)) }
    wait("a long on-device result must arrive whole") { lines == [long, "short"] }
}

do {
    func window(_ pid: pid_t, layer: Int) -> [String: Any] {
        [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer]
    }
    let windows = [window(7, layer: 25), window(1, layer: 0), window(42, layer: 0), window(43, layer: 0)]
    expect(Paster.topmostApp(in: windows, besides: 1) == 42,
           "words dictated over Voice Flow go to the app behind it")
}

print("audio recorder tests passed")
