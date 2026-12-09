import AVFoundation

struct OpenAITranscriber: Transcriber {
    static let longestPiece = 240 * AudioRecorder.sampleRate

    var baseURL = TranscriptionNetwork.qaURL("VOICE_FLOW_QA_OPENAI_URL") ?? URL(string: "https://api.openai.com/v1")!

    func warm(_ request: TranscriptionRequest) {
        var head = URLRequest(url: baseURL.appendingPathComponent("models"), timeoutInterval: 5)
        head.httpMethod = "HEAD"
        TranscriptionNetwork.session.dataTask(with: head).resume()
    }

    func transcribe(pcm: Data, _ request: TranscriptionRequest) async throws -> String {
        guard pcm.count >= AudioRecorder.sampleRate / 5 else { return "" }
        let pieces = Self.pieces(of: pcm)
        return try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for (index, piece) in pieces.enumerated() {
                group.addTask { (index, try await transcribe(piece: piece, request)) }
            }
            var texts = [String](repeating: "", count: pieces.count)
            for try await (index, text) in group { texts[index] = text }
            return texts.filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    private func transcribe(piece: Data, _ request: TranscriptionRequest) async throws -> String {
        struct Transcript: Decodable { let text: String }
        let flac = try Self.flac(pcm: piece)
        let boundary = UUID().uuidString
        var http = URLRequest(url: baseURL.appendingPathComponent("audio/transcriptions"))
        http.httpMethod = "POST"
        http.timeoutInterval = 15 + TranscriptionNetwork.seconds(piece) / 5
        http.setValue("Bearer \(request.key)", forHTTPHeaderField: "Authorization")
        http.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let body = Self.form(flac: flac, model: request.model.id, keywords: request.vocabulary,
                             languages: request.languages, boundary: boundary)
        let data = try await TranscriptionNetwork.send(http, body: body, for: .openai)
        guard let transcript = try? JSONDecoder().decode(Transcript.self, from: data) else {
            throw request.failure(.busy)
        }
        return transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func pieces(of pcm: Data) -> [Data] {
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            let window = AudioRecorder.sampleRate / 5
            var pieces: [Data] = []
            var start = 0
            while samples.count - start > longestPiece {
                let end = start + longestPiece
                let quietest = stride(from: end - 30 * AudioRecorder.sampleRate, to: end, by: window).min {
                    loudness(samples[$0..<$0 + window]) < loudness(samples[$1..<$1 + window])
                }
                let cut = (quietest ?? end - window) + window / 2
                pieces.append(Data(raw[start * 2..<cut * 2]))
                start = cut
            }
            return pieces + [Data(raw[(start * 2)...])]
        }
    }

    private static func loudness(_ samples: Slice<UnsafeBufferPointer<Int16>>) -> Int {
        samples.reduce(0) { $0 + abs(Int($1)) }
    }

    static func form(flac: Data, model: String, keywords: [String], languages: [String], boundary: String) -> Data {
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", model)
        field("response_format", "json")
        for keyword in keywords {
            let line = keyword.components(separatedBy: CharacterSet(charactersIn: "<>\r\n")).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { field("keywords[]", line) }
        }
        languages.forEach { field("languages[]", $0) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.flac\"\r\nContent-Type: audio/flac\r\n\r\n".utf8))
        body.append(flac)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    static func flac(pcm: Data) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).flac")
        defer { try? FileManager.default.removeItem(at: url) }
        let frames = AVAudioFrameCount(pcm.count / 2)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(AudioRecorder.sampleRate),
                                         channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let samples = buffer.int16ChannelData else { throw TranscriptionFailure(.openai, .rejected("unreadable audio")) }
        buffer.frameLength = frames
        _ = pcm.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples[0], count: Int(frames) * 2))
        try autoreleasepool {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: 1, AVEncoderBitDepthHintKey: 16,
            ], commonFormat: .pcmFormatInt16, interleaved: true)
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }
}
