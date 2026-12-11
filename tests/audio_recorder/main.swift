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

    let zeros = pcm([Int16](repeating: 0, count: 16_000))
    let silentFile = FileManager.default.temporaryDirectory.appendingPathComponent("vf-silent-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: silentFile) }
    try! PendingAudioStore.wavData(pcm: zeros, sampleRate: AudioRecorder.sampleRate).write(to: silentFile)
    setenv("VOICE_FLOW_QA_AUDIO_FIXTURE", silentFile.path, 1)
    let silent = AudioRecorder()
    silent.start()
    setenv("VOICE_FLOW_QA_AUDIO_FIXTURE", "1", 1)
    silent.stop { results["silent"] = $0 }
    wait("a silent recording must report an outcome") { results["silent"] != nil }
    expect(results["silent"] == .silent(zeros), "a silent recording hands back its audio, so it can be kept")
    expect(AudioRecorder.peak(zeros) == 0 && AudioRecorder.peak(pcm([3, -700, 12])) == 700,
           "the peak is the loudest sample")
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
    let interrupted = UUID()
    PendingAudioStore.save(pcm: audio, runId: interrupted, root: root)
    PendingAudioStore.attach(screenshot: Data("png".utf8), runId: interrupted, root: root)
    PendingAudioStore.attach(screenshot: Data("png".utf8), runId: UUID(), root: root)

    let kept = PendingAudioStore.recordings(root: root)
    expect(Set(kept.filter { $0.status == .failed("offline") }.map(\.id)) == Set(failed),
           "a recording that was not delivered must never be deleted automatically")
    let waiting = kept.filter { $0.status == .waiting }
    expect(waiting.map(\.id) == [interrupted] && waiting[0].screenshot != nil && waiting[0].seconds == 1,
           "a recording interrupted by a quit is found again with its screenshot")
    expect(PendingAudioStore.pcm(runId: interrupted, root: root) == audio, "the audio must be intact")
    PendingAudioStore.remove(runId: interrupted, root: root)
    let left = (try? FileManager.default.contentsOfDirectory(atPath: PendingAudioStore.directory(root: root).path)) ?? []
    expect(!left.contains { $0.hasPrefix(interrupted.uuidString) || $0.hasSuffix("png") },
           "a removed recording leaves no files, and a screenshot without a recording is not kept")
}

do {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vf-kept-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let root = VoiceFlowPaths(environment: [VoiceFlowPaths.configRootEnvironmentKey: folder.path])
    let audio = pcm([Int16](repeating: 500, count: 16_000))
    let day: TimeInterval = 86_400
    let now = Date()
    func record(daysAgo: Double) -> UUID {
        let id = UUID()
        PendingAudioStore.save(pcm: audio, runId: id, root: root)
        let wav = PendingAudioStore.directory(root: root).appendingPathComponent("\(id.uuidString).wav")
        try! FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-daysAgo * day)], ofItemAtPath: wav.path)
        return id
    }
    func mode(_ url: URL) -> Int {
        (try! FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! NSNumber).intValue & 0o777
    }
    func keptIDs() -> Set<UUID> { Set(KeptAudioStore.recordings(root: root).map(\.id)) }

    let delivered = record(daysAgo: 0)
    KeptAudioStore.keep(runId: delivered, days: 30, root: root)
    expect(KeptAudioStore.pcm(runId: delivered, root: root) == audio, "the audio survives its delivery")
    let stored = KeptAudioStore.recordings(root: root)
    expect(stored.map(\.seconds) == [1] && stored[0].bytes == 32_044, "kept audio knows its length and its size")
    expect(mode(KeptAudioStore.directory(root: root)) == 0o700 && mode(PendingAudioStore.directory(root: root)) == 0o700
           && mode(KeptAudioStore.directory(root: root).appendingPathComponent("\(delivered.uuidString).wav")) == 0o600,
           "only this user can read the audio")
    expect(PendingAudioStore.interrupted(delivered: [], days: 30, root: root).isEmpty,
           "recovery never sends a delivered recording again")

    let quit = record(daysAgo: 0), savedButNotPutAway = record(daysAgo: 0)
    let recovered = PendingAudioStore.interrupted(delivered: [savedButNotPutAway], days: 30, root: root)
    expect(recovered.map(\.id) == [quit], "a quit after the words were saved does not deliver them twice")
    expect(keptIDs() == [delivered, savedButNotPutAway], "that recording is kept like any delivered one")

    let failed = record(daysAgo: 400)
    PendingAudioStore.mark(.failed("offline"), runId: failed, root: root)
    let almost = record(daysAgo: 29.9), tooOld = record(daysAgo: 30.1)
    for id in [almost, tooOld] { KeptAudioStore.keep(runId: id, days: 30, root: root) }
    expect(KeptAudioStore.expire(days: 30, now: now, root: root) == 1 && keptIDs().contains(almost)
           && !keptIDs().contains(tooOld), "kept audio goes away after 30 days from the recording, not before")
    expect(KeptAudioStore.expire(days: 30, now: now, root: root) == 0, "a second cleanup finds nothing to do")
    KeptAudioStore.remove(KeptAudioStore.recordings(root: root).map(\.id), root: root)
    expect(keptIDs().isEmpty, "Delete all leaves no kept audio")
    expect(PendingAudioStore.recordings(root: root).map(\.id).contains(failed)
           && PendingAudioStore.pcm(runId: failed, root: root) == audio,
           "no cleanup touches a recording that was not delivered")

    let unwanted = record(daysAgo: 0)
    KeptAudioStore.keep(runId: unwanted, days: 0, root: root)
    expect(keptIDs().isEmpty && PendingAudioStore.pcm(runId: unwanted, root: root) == nil,
           "with Don't keep, the audio goes away when the words are delivered")
}

do {
    // The files as version 02869cc wrote them.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vf-upgrade-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let pending = folder.appendingPathComponent("pending-audio")
    try! FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
    let audio = pcm([Int16](repeating: 500, count: 16_000))
    let wav = PendingAudioStore.wavData(pcm: audio, sampleRate: 16_000)
    func old(_ status: String?) -> UUID {
        let id = UUID()
        try! wav.write(to: pending.appendingPathComponent("\(id.uuidString).wav"))
        if let status { try! Data(status.utf8).write(to: pending.appendingPathComponent("\(id.uuidString).json")) }
        return id
    }
    let waiting = old(nil), failed = old(#"{"failed":{"_0":"offline"}}"#), silent = old(#"{"empty":{}}"#)
    let root = VoiceFlowPaths(environment: [VoiceFlowPaths.configRootEnvironmentKey: folder.path])
    expect(PendingAudioStore.interrupted(delivered: [], days: 30, root: root).map(\.id) == [waiting],
           "after an update an interrupted recording is still sent")
    let left = PendingAudioStore.recordings(root: root)
    expect(Set(left.map(\.id)) == [waiting, failed] && left.first { $0.id == failed }?.status == .failed("offline"),
           "after an update a failed recording still waits for Send again")
    expect(KeptAudioStore.recordings(root: root).map(\.id) == [silent]
           && KeptAudioStore.pcm(runId: silent, root: root) == audio,
           "a recording without speech moves to the kept audio")
}

do {
    var long = [Int16](repeating: 900, count: 2 * OpenAITranscriber.longestPiece)
    let pause = OpenAITranscriber.longestPiece - 160_000
    for index in pause..<pause + 8_000 { long[index] = 0 }
    let pieces = OpenAITranscriber.pieces.ranges(of: pcm(long)).map { SpeechPieces.piece($0, of: pcm(long)) }
    expect(pieces.reduce(Data(), +) == pcm(long), "splitting a long recording loses no audio")
    expect((pause..<pause + 8_000).contains(pieces[0].count / 2), "a long recording is split at a pause")
    expect(pieces.allSatisfy { $0.count / 2 <= OpenAITranscriber.longestPiece }, "every piece stays within the limit")

    let form = String(decoding: OpenAITranscriber.form(flac: Data("fLaC".utf8), model: "gpt-transcribe", keywords: ["Atika", "a<b>\r\nc", " "],
                                                       languages: ["en", "bg"], boundary: "B"), as: UTF8.self)
    expect(form.components(separatedBy: "name=\"keywords[]\"").count == 3 && form.contains("\r\n\r\na b   c\r\n"),
           "keywords are sent one per field without characters the API refuses")
    expect(form.contains("filename=\"dictation.flac\"\r\nContent-Type: audio/flac"), "the file type must match the audio")
    expect(SpokenLanguages.codes(["en-US", "bg-BG", "en-GB"]) == ["en", "bg"],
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
    expect(FocusHandback.topmostApp(in: windows, besides: 1) == 42,
           "words dictated over Voice Flow go to the app behind it")
}

print("audio recorder tests passed")
