import Foundation

final class OpenRouterSpeech: NSObject, SpeechSource, URLSessionDataDelegate {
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
        var isAudio = false
        var body = Data()
        var carry = Data()
        var answered = false
        var retried = false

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
    private var warmedAt: (key: String, at: Date)?

    init(base: URL = OpenRouterSpeech.defaultBase,
         apiKey: @escaping () -> String? = { KeychainStore.shared.load(.openRouter) },
         patience: Patience = Patience()) {
        self.base = base
        self.apiKey = apiKey
        self.patience = patience
    }

    static var defaultBase: URL {
#if VOICE_FLOW_QA
        if let raw = ProcessInfo.processInfo.environment["VOICE_FLOW_QA_OPENROUTER_SPEECH_URL"],
           let fixture = URL(string: raw) {
            return fixture
        }
#endif
        return URL(string: "https://openrouter.ai/api/v1")!
    }

    var hasKey: Bool { apiKey()?.isEmpty == false }

    func warm(model: String) {
        guard let key = apiKey(), !key.isEmpty else { return }
        if let warmed = warmedAt, warmed.key == key, Date().timeIntervalSince(warmed.at) < patience.warmFor { return }
        warmedAt = (key, Date())
        var request = URLRequest(url: base.appendingPathComponent("key"))
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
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
        var body: [String: Any] = [
            "model": line.model,
            "input": line.text,
            "voice": line.voice,
            "response_format": "pcm",
            "stream_format": "audio",
        ]
        if !line.delivery.isEmpty { body["instructions"] = line.delivery }
        return body
    }

    private func send(_ line: Active, key: String) {
        var request = URLRequest(url: base.appendingPathComponent("audio/speech"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: Self.requestBody(for: line.line))
        let task = session.dataTask(with: request)
        line.task = task
        warmedAt = (key, Date())
        awaitEvent(within: patience.firstByte)
        task.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let current = active, current.task === dataTask, let http = response as? HTTPURLResponse {
            current.status = http.statusCode
            current.isAudio = (http.value(forHTTPHeaderField: "Content-Type") ?? "").hasPrefix("audio/")
            current.answered = true
            awaitEvent(within: patience.betweenEvents)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let current = active, current.task === dataTask else { return }
        awaitEvent(within: patience.betweenEvents)
        guard current.status == 200, current.isAudio else { return current.body.append(data) }
        let samples = current.carry + data
        let whole = samples.count - samples.count % 2
        current.carry = samples.suffix(from: samples.startIndex + whole)
        if whole > 0 { current.onEvent(.audio(samples.prefix(whole))) }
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
        guard current.status == 200, current.isAudio else {
            return settle(.failed(SpeechFailure(openRouterStatus: current.status, body: current.body)))
        }
        settle(.finished)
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
    init(openRouterStatus status: Int, body: Data) {
        let error = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["error"] as? [String: Any]
        let message = error?["message"] as? String
        switch status {
        case 401, 403: self = .keyRejected
        case 402: self = .noCredits
        case 429: self = .rateLimited
        case 200: self = .provider(message ?? "unreadable reply")
        default: self = .provider(message ?? "HTTP \(status)")
        }
    }
}
