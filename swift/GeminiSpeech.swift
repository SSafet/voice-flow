import Foundation

final class GeminiSpeech: NSObject, SpeechSource, URLSessionDataDelegate {
    struct Patience {
        var firstByte: TimeInterval = 8
        var betweenEvents: TimeInterval = 8
        var warmFor: TimeInterval = 60
    }

    private final class Active {
        let line: SpeechLine
        let onEvent: (SpeechEvent) -> Void
        var task: URLSessionDataTask?
        var status = 0
        var received = Data()
        var body = Data()
        var carry = Data()
        var answered = false
        var retried = false
        var ended = false

        init(line: SpeechLine, onEvent: @escaping (SpeechEvent) -> Void) {
            self.line = line
            self.onEvent = onEvent
        }
    }

    private let base: URL
    private let apiKey: () -> String?
    private let patience: Patience
    private lazy var session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: .main)
    private var active: Active?
    private var deadline: DispatchWorkItem?
    private var warmedAt: (model: String, key: String, at: Date)?

    init(base: URL = GeminiSpeech.defaultBase,
         apiKey: @escaping () -> String? = { KeychainStore.shared.load(.gemini) },
         patience: Patience = Patience()) {
        self.base = base
        self.apiKey = apiKey
        self.patience = patience
    }

    static var defaultBase: URL {
#if VOICE_FLOW_QA
        if let raw = ProcessInfo.processInfo.environment["VOICE_FLOW_QA_GEMINI_TTS_URL"],
           let fixture = URL(string: raw) {
            return fixture
        }
#endif
        return URL(string: "https://generativelanguage.googleapis.com/v1beta")!
    }

    var hasKey: Bool { apiKey()?.isEmpty == false }

    func warm(model: String) {
        guard let key = apiKey(), !key.isEmpty else { return }
        if let warmed = warmedAt, warmed.model == model, warmed.key == key,
           Date().timeIntervalSince(warmed.at) < patience.warmFor { return }
        warmedAt = (model, key, Date())
        var request = URLRequest(url: base.appendingPathComponent("models/\(model)"))
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        session.dataTask(with: request).resume()
    }

    func speak(_ line: SpeechLine, onEvent: @escaping (SpeechEvent) -> Void) {
        cancel()
        guard let key = apiKey(), !key.isEmpty else { return onEvent(.failed(.noKey)) }
        let next = Active(line: line, onEvent: onEvent)
        active = next
        send(next, key: key)
    }

    func cancel() {
        guard let cancelled = active else { return }
        active = nil
        deadline?.cancel()
        cancelled.task?.cancel()
    }

    func disconnect() {
        cancel()
        warmedAt = nil
        session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
    }

    static func requestBody(for line: SpeechLine) -> [String: Any] {
        var part: [String: Any] = ["text": line.text]
        if !line.delivery.isEmpty { part["speech_metadata"] = ["style": line.delivery] }
        return [
            "contents": [["role": "user", "parts": [part]]],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": ["voiceConfig": ["voice": line.voice]],
            ] as [String: Any],
        ]
    }

    private func send(_ line: Active, key: String) {
        var components = URLComponents(
            url: base.appendingPathComponent("models/\(line.line.model):streamGenerateContent"),
            resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "alt", value: "sse")]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: Self.requestBody(for: line.line))
        let task = session.dataTask(with: request)
        line.task = task
        warmedAt = (line.line.model, key, Date())
        awaitEvent(within: patience.firstByte)
        task.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let current = active, current.task === dataTask {
            current.status = (response as? HTTPURLResponse)?.statusCode ?? 0
            current.answered = true
            awaitEvent(within: patience.betweenEvents)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let current = active, current.task === dataTask else { return }
        current.answered = true
        awaitEvent(within: patience.betweenEvents)
        guard current.status == 200 else { return current.body.append(data) }
        current.received.append(data)
        while let end = current.received.firstIndex(of: UInt8(ascii: "\n")) {
            let line = current.received[current.received.startIndex..<end]
            current.received.removeSubrange(current.received.startIndex...end)
            handle(line: line, of: current)
            guard active === current else { return }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let current = active, current.task === task else { return }
        if let error {
            let failure = SpeechFailure(transport: error, httpStatus: nil)
            if failure == .connectionLost, !current.answered, !current.retried, let key = apiKey() {
                current.retried = true
                return send(current, key: key)
            }
            return settle(.failed(failure))
        }
        guard current.status == 200 else {
            return settle(.failed(SpeechFailure(geminiStatus: current.status, body: current.body)))
        }
        if !current.received.isEmpty {
            handle(line: current.received, of: current)
            current.received.removeAll()
        }
        if active === current { settle(current.ended ? .finished : .failed(.connectionLost)) }
    }

    private func handle(line raw: Data, of current: Active) {
        var text = String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("data:") else { return }
        text = String(text.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        guard let chunk = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            return settle(.failed(.provider("unreadable reply")))
        }
        if let error = chunk["error"] as? [String: Any] {
            return settle(.failed(SpeechFailure(geminiError: error, status: error["code"] as? Int ?? 0)))
        }
        if let blocked = (chunk["promptFeedback"] as? [String: Any])?["blockReason"] as? String {
            return settle(.failed(.provider("refused to read this (\(blocked))")))
        }
        let candidate = (chunk["candidates"] as? [[String: Any]])?.first
        let parts = ((candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
        for part in parts {
            guard let inline = (part["inlineData"] ?? part["inline_data"]) as? [String: Any],
                  let encoded = inline["data"] as? String else { continue }
            guard let audio = Data(base64Encoded: encoded) else {
                return settle(.failed(.provider("unreadable reply")))
            }
            deliver(audio, to: current)
        }
        guard let reason = candidate?["finishReason"] as? String else { return }
        current.ended = true
        if reason != "STOP" { settle(.failed(.provider("stopped early (\(reason))"))) }
    }

    private func deliver(_ audio: Data, to current: Active) {
        var samples = current.carry + audio
        current.carry = samples.count % 2 == 1 ? samples.suffix(1) : Data()
        samples.removeLast(samples.count % 2)
        if !samples.isEmpty { current.onEvent(.audio(samples)) }
    }

    private func awaitEvent(within seconds: TimeInterval) {
        deadline?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.active?.task?.cancel()
            self?.settle(.failed(.noAnswer))
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func settle(_ event: SpeechEvent) {
        guard let current = active else { return }
        active = nil
        deadline?.cancel()
        if case .failed = event { current.task?.cancel() }
        current.onEvent(event)
    }
}

extension SpeechFailure {
    init(geminiStatus status: Int, body: Data) {
        let error = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["error"] as? [String: Any]
        self.init(geminiError: error ?? [:], status: status)
    }

    init(geminiError error: [String: Any], status: Int) {
        let state = error["status"] as? String ?? ""
        let reasons = (error["details"] as? [[String: Any]] ?? []).compactMap { $0["reason"] as? String }
        let message = error["message"] as? String
        switch true {
        case reasons.contains("API_KEY_INVALID") || status == 401 || status == 403 || state == "PERMISSION_DENIED"
            || state == "UNAUTHENTICATED":
            self = .keyRejected
        case status == 402 || reasons.contains("BILLING_DISABLED"):
            self = .noCredits
        case status == 429 || state == "RESOURCE_EXHAUSTED":
            self = .rateLimited
        default:
            self = .provider(message ?? (status > 0 ? "HTTP \(status)" : "unknown"))
        }
    }
}
