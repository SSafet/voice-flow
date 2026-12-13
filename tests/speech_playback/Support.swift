import AppKit
import AVFoundation
import Network

func vflog(_ message: String) { logged.append(message) }
var logged: [String] = []

final class UserSettings {
    static let shared = UserSettings()
    var ttsVoice = "marin"
    var ttsSpeed = 1.0
    var ttsInstructions = ""
    var speechProvider = SpeechProvider.openai
    var geminiSpeechModel = OpenRouterSpeechCatalog.defaultModel
    var geminiSpeechVoice = SpeechProvider.gemini.defaultVoice
    var openRouterSpeechVoices: [String: String] = [:]
}

final class KeychainStore {
    static let shared = KeychainStore()
    func loadOpenAIAPIKey() -> String? { nil }
    func load(_ account: APIKeyAccount) -> String? { nil }
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func spin(_ seconds: Double = 0.01) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

func waitFor(_ what: String, timeout: Double = 5, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        expect(Date() < deadline, "timed out waiting for \(what)")
        spin()
    }
}

final class FakeRealtimeServer {
    enum Reply {
        case tone(ms: Int, hertz: Double)
        case paced(first: Double, deltas: [(after: Double, frames: Int)])
        case createdOnly
        case ignored
        case partialThenDrop(ms: Int)
        case errorEvent(code: String)
        case failedResponse(code: String)
    }

    var replies: [String: Reply] = [:]
    private(set) var requested: [String] = []
    private(set) var voices: [String] = []
    private(set) var cancelled = 0
    private(set) var connections: [NWConnection] = []
    private let listener: NWListener
    private var nextResponse = 0

    init() {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        listener = try! NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: .main)
        waitFor("fake server") { self.listener.port != nil && self.listener.port != 0 }
    }

    var url: URL { URL(string: "ws://127.0.0.1:\(listener.port!.rawValue)/v1/realtime")! }

    func dropConnections() {
        connections.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: .main)
        send(["type": "session.created"], on: connection)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil else { return }
            if let data, let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                self.handle(event, on: connection)
            }
            self.receive(on: connection)
        }
    }

    private func handle(_ event: [String: Any], on connection: NWConnection) {
        if event["type"] as? String == "response.cancel" {
            cancelled += 1
            return
        }
        guard let response = event["response"] as? [String: Any],
              let input = response["input"] as? [[String: Any]],
              let content = input.last?["content"] as? [[String: Any]],
              let raw = content.first?["text"] as? String,
              let envelope = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let text = envelope["read_aloud"] as? String else { return }
        requested.append(text)
        let output = (response["audio"] as? [String: Any])?["output"] as? [String: Any]
        voices.append(output?["voice"] as? String ?? "")
        nextResponse += 1
        let id = "resp_\(nextResponse)"
        let created: [String: Any] = ["type": "response.created", "response": [
            "id": id, "metadata": response["metadata"] ?? [:]] as [String: Any]]
        switch replies[text] ?? .tone(ms: 1_000, hertz: 440) {
        case .tone(let ms, let hertz):
            send(created, on: connection)
            sendTone(ms: ms, hertz: hertz, id: id, on: connection)
            send(["type": "response.done", "response": ["id": id, "status": "completed"]], on: connection)
        case .paced(let first, let deltas):
            send(created, on: connection)
            var due = first
            for (after, frames) in deltas {
                due += after
                DispatchQueue.main.asyncAfter(deadline: .now() + due) { [self] in
                    send(["type": "response.output_audio.delta", "response_id": id,
                          "delta": tone(ms: frames / 24, hertz: 440).base64EncodedString()], on: connection)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + due + 0.01) { [self] in
                send(["type": "response.done", "response": ["id": id, "status": "completed"]], on: connection)
            }
        case .createdOnly:
            send(created, on: connection)
        case .ignored:
            break
        case .partialThenDrop(let ms):
            send(created, on: connection)
            sendTone(ms: ms, hertz: 440, id: id, on: connection)
            connection.send(content: nil, contentContext: .finalMessage, completion: .contentProcessed { _ in
                connection.cancel()
            })
        case .errorEvent(let code):
            send(["type": "error", "error": ["code": code, "message": "fixture \(code)"]], on: connection)
        case .failedResponse(let code):
            send(created, on: connection)
            send(["type": "response.done", "response": ["id": id, "status": "failed", "status_details": [
                "error": ["code": code, "message": "fixture \(code)"]]] as [String: Any]], on: connection)
        }
    }

    private func sendTone(ms: Int, hertz: Double, id: String, on connection: NWConnection) {
        let data = tone(ms: ms, hertz: hertz)
        for start in stride(from: 0, to: data.count, by: 19_200) {
            let data = data[start..<min(start + 19_200, data.count)]
            send(["type": "response.output_audio.delta", "response_id": id,
                  "delta": data.base64EncodedString()], on: connection)
        }
    }

    private func send(_ event: [String: Any], on connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        connection.send(content: try! JSONSerialization.data(withJSONObject: event),
                        contentContext: .init(identifier: "event", metadata: [metadata]),
                        completion: .contentProcessed { _ in })
    }
}

final class FakeOpenRouterServer {
    enum Reply {
        case tone(ms: Int, hertz: Double)
        case toneFormat(ms: Int, hertz: Double, sampleRate: Int, channels: Int, contentType: String)
        case wavTone(ms: Int, hertz: Double, sampleRate: Int, channels: Int)
        case paced(first: Double, every: Double, pieces: Int, ms: Int, hertz: Double)
        case status(Int, body: String)
        case notAudio
        case partialThenDrop(ms: Int)
        case silent
    }

    struct Request {
        let method: String
        let path: String
        let authorization: String?
        let body: [String: Any]

        var text: String? { body["input"] as? String }
        var style: String? { body["instructions"] as? String }
        var voice: String? { body["voice"] as? String }
        var model: String? { body["model"] as? String }
    }

    var replies: [String: Reply] = [:]
    private(set) var requests: [Request] = []
    private(set) var connections: [NWConnection] = []
    private(set) var closedByClient = 0
    private let listener: NWListener

    init() {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try! NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: .main)
        waitFor("fake OpenRouter server") { self.listener.port != nil && self.listener.port != 0 }
    }

    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/api/v1")! }
    var spoken: [Request] { requests.filter { $0.method == "POST" } }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: .main)
        read(on: connection, buffer: Data())
    }

    private func read(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer + (data ?? Data())
            while let request = self.parse(&buffer) { self.handle(request, on: connection) }
            if done || error != nil {
                self.closedByClient += 1
                return
            }
            self.read(on: connection, buffer: buffer)
        }
    }

    private func parse(_ buffer: inout Data) -> Request? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        guard buffer.count - (end.upperBound - buffer.startIndex) >= length else { return nil }
        let body = buffer[end.upperBound..<(end.upperBound + length)]
        buffer = Data(buffer[(end.upperBound + length)...])
        let parts = lines[0].split(separator: " ")
        return Request(method: String(parts[0]), path: String(parts[1]), authorization: headers["authorization"],
                       body: (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:])
    }

    private func handle(_ request: Request, on connection: NWConnection) {
        requests.append(request)
        guard request.method == "POST" else {
            return respond(status: 200, body: #"{"data":{"label":"fixture"}}"#, on: connection)
        }
        switch replies[request.text ?? ""] ?? .tone(ms: 1_000, hertz: 440) {
        case .tone(let ms, let hertz):
            startStream(on: connection)
            sendAudio(tone(ms: ms, hertz: hertz), on: connection)
            endStream(on: connection)
        case .toneFormat(let ms, let hertz, let sampleRate, let channels, let contentType):
            startStream(contentType: contentType, on: connection)
            sendAudio(tone(ms: ms, hertz: hertz, sampleRate: sampleRate, channels: channels), on: connection)
            endStream(on: connection)
        case .wavTone(let ms, let hertz, let sampleRate, let channels):
            startStream(contentType: "audio/wav", on: connection)
            sendAudio(wavData(pcm: tone(ms: ms, hertz: hertz, sampleRate: sampleRate, channels: channels),
                              sampleRate: sampleRate, channels: channels), on: connection)
            endStream(on: connection)
        case .paced(let first, let every, let pieces, let ms, let hertz):
            startStream(on: connection)
            for piece in 0..<pieces {
                DispatchQueue.main.asyncAfter(deadline: .now() + first + every * Double(piece)) { [self] in
                    sendAudio(tone(ms: ms, hertz: hertz), on: connection)
                    if piece == pieces - 1 { endStream(on: connection) }
                }
            }
        case .status(let code, let body):
            respond(status: code, body: body, on: connection)
        case .notAudio:
            respond(status: 200, body: "<html>maintenance</html>", type: "text/html", on: connection)
        case .partialThenDrop(let ms):
            startStream(on: connection)
            sendAudio(tone(ms: ms, hertz: 440), on: connection)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { connection.forceCancel() }
        case .silent:
            break
        }
    }

    private func respond(status: Int, body: String, type: String = "application/json", on connection: NWConnection) {
        let head = "HTTP/1.1 \(status) Fixture\r\nContent-Type: \(type)\r\nContent-Length: \(body.utf8.count)\r\n\r\n"
        connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in })
    }

    private func startStream(contentType: String = "audio/pcm", on connection: NWConnection) {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nTransfer-Encoding: chunked\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
    }

    private func sendAudio(_ audio: Data, on connection: NWConnection) {
        for start in stride(from: 0, to: audio.count, by: 9_601) {
            chunk(audio[start..<min(start + 9_601, audio.count)], on: connection)
        }
    }

    private func chunk(_ data: Data, on connection: NWConnection) {
        let framed = Data(String(format: "%x\r\n", data.count).utf8) + data + Data("\r\n".utf8)
        connection.send(content: framed, completion: .contentProcessed { _ in })
    }

    private func endStream(on connection: NWConnection) {
        connection.send(content: Data("0\r\n\r\n".utf8), completion: .contentProcessed { _ in })
    }
}

final class Rig {
    let server = FakeRealtimeServer()
    let openRouter = FakeOpenRouterServer()
    var openRouterKey: String? = "fixture"
    var output: SpeechOutput!
    var tts: TTSController!
    var failures: [String] = []
    var finishes = 0
    var chunks: [Int] = []

    init(url: URL? = nil, patience: SpeechStream.Patience = .init(), routed: Bool = false,
         openRouterURL: URL? = nil, openRouterPatience: OpenRouterSpeech.Patience = .init(),
         outputPatience: TimeInterval = 5, interruptionGrace: TimeInterval = 2) {
        let endpoint = url ?? server.url
        let openAI = SpeechStream(endpoint: { _ in endpoint }, apiKey: { "fixture" }, patience: patience)
        let stream: SpeechSource = routed
            ? SpeechRouter(openAI: openAI,
                           gemini: OpenRouterSpeech(base: openRouterURL ?? openRouter.url,
                                                    apiKey: { [unowned self] in self.openRouterKey },
                                                    patience: openRouterPatience))
            : openAI
        tts = TTSController(
            stream: stream,
            makeOutput: { [weak self] in
                let output = SpeechOutput(manualRendering: true)
                self?.output = output
                return output
            },
            outputPatience: outputPatience, interruptionGrace: interruptionGrace)
        tts.onFailure = { [weak self] in self?.failures.append($0) }
        tts.onQueuedSpeechFinished = { [weak self] _ in self?.finishes += 1 }
        tts.onQueuedChunkChanged = { [weak self] _, chunk, _ in self?.chunks.append(chunk) }
    }

    func read(_ sentences: [String], speed: Double = 1, voice: String = "marin") {
        try! tts.beginQueuedSpeech(sentences: sentences, voice: voice, speed: speed, instructions: "")
    }

    func listen(_ seconds: Double) -> [Float] {
        var heard: [Float] = []
        for _ in 0..<Int((seconds * 10).rounded()) {
            heard += output.render(seconds: 0.1)
            spin(0.004)
        }
        return heard
    }

    func listenToEnd(limit: Double = 30, realTime: Bool = false) -> [Float] {
        var heard: [Float] = []
        while tts.queuedSpeechActive {
            heard += listen(0.1)
            if realTime { spin(0.096) }
            expect(Double(heard.count) / 24_000 < limit, "reading never ended: \(tts.status)")
        }
        return heard
    }
}

func near(_ value: Double, _ target: Double, _ tolerance: Double) -> Bool { abs(value - target) <= tolerance }

func audibleSeconds(_ samples: [Float]) -> Double {
    Double(stride(from: 0, to: samples.count, by: 240).filter { start in
        samples[start..<min(start + 240, samples.count)].contains { abs($0) > 0.02 }
    }.count) / 100
}

func hertz(_ samples: [Float]) -> Double {
    let windows = stride(from: 0, to: samples.count - 1_199, by: 1_200).map { samples[$0..<($0 + 1_200)] }
        .filter { window in stride(from: window.startIndex, to: window.endIndex, by: 120)
            .allSatisfy { start in window[start..<(start + 120)].contains { abs($0) > 0.2 } } }
    let crossings = windows.reduce(0) { $0 + zip($1, $1.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count }
    return Double(crossings) * 20 / Double(max(1, windows.count))
}

func tone(ms: Int, hertz: Double, sampleRate: Int = 24_000, channels: Int = 1) -> Data {
    let frames = ms * sampleRate / 1_000
    var samples: [Int16] = []
    samples.reserveCapacity(frames * channels)
    for index in 0..<frames {
        let sample = Int16(12_000 * sin(2 * .pi * hertz * Double(index) / Double(sampleRate)))
        for _ in 0..<channels { samples.append(sample) }
    }
    return samples.withUnsafeBytes { Data($0) }
}

func wavData(pcm: Data, sampleRate: Int, channels: Int) -> Data {
    var header = Data()
    func appendU32(_ v: UInt32) { var le = v.littleEndian; header.append(Data(bytes: &le, count: 4)) }
    func appendU16(_ v: UInt16) { var le = v.littleEndian; header.append(Data(bytes: &le, count: 2)) }
    let byteRate = UInt32(sampleRate * channels * 2)
    let blockAlign = UInt16(channels * 2)
    header.append(Data("RIFF".utf8))
    appendU32(UInt32(36 + pcm.count))
    header.append(Data("WAVE".utf8))
    header.append(Data("fmt ".utf8))
    appendU32(16)
    appendU16(1)
    appendU16(UInt16(channels))
    appendU32(UInt32(sampleRate))
    appendU32(byteRate)
    appendU16(blockAlign)
    appendU16(16)
    header.append(Data("data".utf8))
    appendU32(UInt32(pcm.count))
    return header + pcm
}
