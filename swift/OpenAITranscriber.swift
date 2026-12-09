import AVFoundation

enum TranscriptionFailure: Error, Equatable {
    case missingKey
    case rejectedKey
    case outOfCredits
    case offline
    case timedOut
    case busy
    case needsOpenAI
    case rejected(String)

    var message: String {
        switch self {
        case .missingKey: return "Add your OpenAI key in Settings"
        case .rejectedKey: return "OpenAI rejected the API key"
        case .outOfCredits: return "The OpenAI account is out of credits"
        case .offline: return "No connection to OpenAI"
        case .timedOut: return "OpenAI took too long to answer"
        case .busy: return "OpenAI is not available right now"
        case .needsOpenAI: return "Turn on OpenAI transcription to send this again"
        case .rejected(let reason): return "OpenAI refused the recording: \(reason)"
        }
    }

    fileprivate var isTransient: Bool { self == .busy }

    init(status: Int, body: Data) {
        struct Envelope: Decodable {
            struct Detail: Decodable {
                let code: String?
                let type: String?
                let message: String?
            }
            let error: Detail
        }
        let detail = (try? JSONDecoder().decode(Envelope.self, from: body))?.error
        switch status {
        case _ where OpenAIBilling.isExhausted(code: detail?.code, type: detail?.type):
            self = .outOfCredits
        case 401, 403: self = .rejectedKey
        case 408, 429, 500...: self = .busy
        default: self = .rejected(detail?.message ?? "HTTP \(status)")
        }
    }

    init(_ error: URLError) {
        switch error.code {
        case .timedOut: self = .timedOut
        case .networkConnectionLost: self = .busy
        default: self = .offline
        }
    }
}

struct OpenAITranscriber {
    static let model = "gpt-transcribe"
    static let longestPiece = 240 * AudioRecorder.sampleRate

    var baseURL = Self.defaultBaseURL
    var session = URLSession(configuration: .ephemeral)
    var languages = Self.spokenLanguages(Locale.preferredLanguages)

    private static var defaultBaseURL: URL {
#if VOICE_FLOW_QA
        if let url = ProcessInfo.processInfo.environment["VOICE_FLOW_QA_OPENAI_URL"].flatMap(URL.init(string:)) {
            return url
        }
#endif
        return URL(string: "https://api.openai.com/v1")!
    }

    func openConnection() {
        var request = URLRequest(url: baseURL.appendingPathComponent("models"), timeoutInterval: 5)
        request.httpMethod = "HEAD"
        session.dataTask(with: request).resume()
    }

    func transcribe(pcm: Data, apiKey: String?, keywords: [String]) async throws -> String {
        guard pcm.count >= AudioRecorder.sampleRate / 5 else { return "" }
        guard let apiKey, !apiKey.isEmpty else { throw TranscriptionFailure.missingKey }
        let pieces = Self.pieces(of: pcm)
        return try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for (index, piece) in pieces.enumerated() {
                group.addTask { (index, try await transcribe(piece: piece, apiKey: apiKey, keywords: keywords)) }
            }
            var texts = [String](repeating: "", count: pieces.count)
            for try await (index, text) in group { texts[index] = text }
            return texts.filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    private func transcribe(piece: Data, apiKey: String, keywords: [String]) async throws -> String {
        let flac = try Self.flac(pcm: piece)
        let boundary = UUID().uuidString
        var request = URLRequest(url: baseURL.appendingPathComponent("audio/transcriptions"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15 + Double(piece.count / 2 / AudioRecorder.sampleRate) / 5
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let body = Self.form(flac: flac, keywords: keywords, languages: languages, boundary: boundary)
        do {
            return try await send(request, body: body)
        } catch let failure as TranscriptionFailure where failure.isTransient {
            vflog("transcription: \(failure.message), trying once more")
            try await Task.sleep(for: .milliseconds(400))
            return try await send(request, body: body)
        }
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

    private func send(_ request: URLRequest, body: Data) async throws -> String {
        struct Transcript: Decodable { let text: String }
        do {
            let (data, response) = try await session.upload(for: request, from: body)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw TranscriptionFailure(status: status, body: data) }
            return try JSONDecoder().decode(Transcript.self, from: data).text
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let error as URLError {
            throw TranscriptionFailure(error)
        } catch is DecodingError {
            throw TranscriptionFailure.busy
        }
    }

    static func spokenLanguages(_ preferred: [String]) -> [String] {
        preferred.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    static func form(flac: Data, keywords: [String], languages: [String], boundary: String) -> Data {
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
              let samples = buffer.int16ChannelData else { throw TranscriptionFailure.rejected("unreadable audio") }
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
