import Foundation

struct SonioxTranscriber: Transcriber {
    static let wholeRecordingModel = "stt-async-v6"

    var baseURL: URL?
    var pollInterval: Duration = .milliseconds(100)

    init(baseURL: URL? = TranscriptionNetwork.qaURL("VOICE_FLOW_QA_SONIOX_URL")) {
        self.baseURL = baseURL
    }

    func startLive(_ request: TranscriptionRequest) -> LiveTranscription? {
        var socket = URLComponents(url: apiURL(request), resolvingAgainstBaseURL: false)!
        socket.scheme = socket.scheme == "http" ? "ws" : "wss"
        if baseURL == nil { socket.host = request.sonioxRegion.realtimeHost }
        socket.path = "/transcribe-websocket"
        return SonioxLiveTranscription(url: socket.url!, request: request)
    }

    func transcribe(pcm: Data, _ request: TranscriptionRequest) async throws -> String {
        guard pcm.count >= AudioRecorder.sampleRate / 5 else { return "" }
        let deadline = Date().addingTimeInterval(20 + TranscriptionNetwork.seconds(pcm) / 2)
        var uploaded: [String] = []
        defer { delete(uploaded.reversed(), request) }
        let boundary = UUID().uuidString
        let form = Self.form(wav: TranscriptionNetwork.wav(pcm: pcm), boundary: boundary)
        let file = try await id(send(upload(pcm, boundary: boundary, request), body: form), request)
        uploaded.append("v1/files/\(file)")
        var job: [String: Any] = ["model": Self.wholeRecordingModel, "file_id": file,
                                  "language_hints": request.languages]
        if !request.vocabulary.isEmpty { job["context"] = ["terms": request.vocabulary] }
        var create = call("v1/transcriptions", request, method: "POST")
        create.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let transcription = try await id(send(create, body: try JSONSerialization.data(withJSONObject: job)), request)
        uploaded.append("v1/transcriptions/\(transcription)")
        while true {
            let status = TranscriptionNetwork.json(try await send(call("v1/transcriptions/\(transcription)", request)))
            switch status?["status"] as? String {
            case "completed":
                let transcript = try await send(call("v1/transcriptions/\(transcription)/transcript", request))
                guard let text = TranscriptionNetwork.json(transcript)?["text"] as? String else {
                    throw request.failure(.busy)
                }
                return text
            case "error":
                throw request.failure(.rejected(status?["error_message"] as? String ?? "transcription failed"))
            default:
                guard Date() < deadline else { throw request.failure(.timedOut) }
                try await Task.sleep(for: pollInterval)
            }
        }
    }

    private func apiURL(_ request: TranscriptionRequest) -> URL {
        baseURL ?? URL(string: "https://\(request.sonioxRegion.apiHost)")!
    }

    private func call(_ path: String, _ request: TranscriptionRequest, method: String = "GET") -> URLRequest {
        var call = URLRequest(url: apiURL(request).appendingPathComponent(path), timeoutInterval: 20)
        call.httpMethod = method
        call.setValue("Bearer \(request.key)", forHTTPHeaderField: "Authorization")
        return call
    }

    private func upload(_ pcm: Data, boundary: String, _ request: TranscriptionRequest) -> URLRequest {
        var upload = call("v1/files", request, method: "POST")
        upload.timeoutInterval = 20 + TranscriptionNetwork.seconds(pcm) / 5
        upload.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        return upload
    }

    private func send(_ call: URLRequest, body: Data? = nil) async throws -> Data {
        try await TranscriptionNetwork.send(call, body: body, for: .soniox)
    }

    private func id(_ data: Data, _ request: TranscriptionRequest) throws -> String {
        guard let id = TranscriptionNetwork.json(data)?["id"] as? String else { throw request.failure(.busy) }
        return id
    }

    private func delete(_ paths: [String], _ request: TranscriptionRequest) {
        let calls = paths.map { call($0, request, method: "DELETE") }
        Task {
            for call in calls { _ = try? await TranscriptionNetwork.send(call, for: .soniox) }
        }
    }

    static func form(wav: Data, boundary: String) -> Data {
        Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
            + wav + Data("\r\n--\(boundary)--\r\n".utf8)
    }
}

final class SonioxLiveTranscription: LiveTranscription {
    private enum Phase {
        case streaming
        case finishing(CheckedContinuation<String, Error>)
        case done(Result<String, TranscriptionFailure>)
    }

    private let request: TranscriptionRequest
    private let queue = DispatchQueue(label: "com.voiceflow.sonioxLive")
    private let task: URLSessionWebSocketTask
    private let patience: TimeInterval
    private var phase = Phase.streaming
    private var text = ""

    init(url: URL, request: TranscriptionRequest, patience: TimeInterval = 8,
         session: URLSession = TranscriptionNetwork.socketSession) {
        self.request = request
        self.patience = patience
        var handshake = URLRequest(url: url, timeoutInterval: 10)
        handshake.setValue("Bearer \(request.key)", forHTTPHeaderField: "Authorization")
        task = session.webSocketTask(with: handshake)
        task.resume()
        var config: [String: Any] = [
            "model": request.model.id, "audio_format": "pcm_s16le", "sample_rate": AudioRecorder.sampleRate,
            "num_channels": 1, "language_hints": request.languages,
        ]
        if !request.vocabulary.isEmpty { config["context"] = ["terms": request.vocabulary] }
        send(.string(String(decoding: try! JSONSerialization.data(withJSONObject: config), as: UTF8.self)))
        receive()
    }

    func append(_ pcm: Data) {
        guard !pcm.isEmpty else { return }
        queue.async { [self] in
            if case .streaming = phase { send(.data(pcm)) }
        }
    }

    func finish(_ recording: Data) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                switch phase {
                case .done(let result):
                    continuation.resume(with: result.mapError { $0 as Error })
                case .finishing:
                    continuation.resume(throwing: request.failure(.connectionLost))
                case .streaming:
                    phase = .finishing(continuation)
                    send(.string(#"{"type":"finalize"}"#))
                    queue.asyncAfter(deadline: .now() + patience) { [self] in
                        if case .finishing = phase { fail(.timedOut) }
                    }
                }
            }
        }
    }

    func cancel() {
        queue.async { [self] in
            guard !isDone else { return }
            fail(.connectionLost)
        }
    }

    private var isDone: Bool {
        if case .done = phase { return true }
        return false
    }

    private func send(_ message: URLSessionWebSocketTask.Message) {
        task.send(message) { [weak self] error in
            guard let self, error != nil else { return }
            self.queue.async { self.transportFailed() }
        }
    }

    private func receive() {
        task.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                switch result {
                case .failure: self.transportFailed()
                case .success(let message):
                    self.read(message)
                    if !self.isDone { self.receive() }
                }
            }
        }
    }

    private func read(_ message: URLSessionWebSocketTask.Message) {
        guard !isDone, case .string(let raw) = message, let event = TranscriptionNetwork.json(Data(raw.utf8)) else {
            return
        }
        if let code = event["error_code"] as? Int {
            return fail(Self.failure(code: code, message: event["error_message"] as? String ?? ""))
        }
        var finished = event["finished"] as? Bool ?? false
        for token in event["tokens"] as? [[String: Any]] ?? [] where token["is_final"] as? Bool == true {
            guard let piece = token["text"] as? String else { continue }
            if piece == "<fin>" { finished = true } else { text += piece }
        }
        guard finished, case .finishing = phase else { return }
        settle(.success(text))
        send(.string(""))
        queue.asyncAfter(deadline: .now() + 1) { [task] in task.cancel(with: .normalClosure, reason: nil) }
    }

    private func transportFailed() {
        guard !isDone else { return }
        if let status = (task.response as? HTTPURLResponse)?.statusCode, status != 101 {
            return fail(TranscriptionFailure(.soniox, status: status, body: Data()).kind)
        }
        if let error = task.error as? URLError, error.code != .networkConnectionLost, error.code != .cancelled {
            return fail(TranscriptionFailure(.soniox, error).kind)
        }
        fail(.connectionLost)
    }

    private func fail(_ kind: TranscriptionFailure.Kind) {
        settle(.failure(request.failure(kind)))
        task.cancel(with: .normalClosure, reason: nil)
    }

    private func settle(_ result: Result<String, TranscriptionFailure>) {
        if case .finishing(let continuation) = phase { continuation.resume(with: result.mapError { $0 as Error }) }
        phase = .done(result)
    }

    static func failure(code: Int, message: String) -> TranscriptionFailure.Kind {
        switch code {
        case 401, 403: return .rejectedKey
        case 402: return .outOfCredits
        case 408, 429, 500...: return .busy
        default: return .rejected(message.isEmpty ? "error \(code)" : message)
        }
    }
}
