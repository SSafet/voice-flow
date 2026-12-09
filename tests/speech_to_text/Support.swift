import Foundation
import Network

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func waitFor(_ what: String, timeout: Double = 10, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        expect(Date() < deadline, "timed out waiting for \(what)")
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
}

func settle(_ seconds: Double) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

func outcome(_ work: @escaping () async throws -> String) -> Result<String, String> {
    var result: Result<String, String>?
    Task {
        do { result = .success(try await work()) } catch let failure as TranscriptionFailure {
            result = .failure(failure.message)
        } catch { result = .failure("\(error)") }
    }
    waitFor("transcription result") { result != nil }
    return result!
}

extension String: @retroactive Error {}

func speech(seconds: Double) -> Data {
    (0..<Int(seconds * 16_000)).map { Int16(6_000 * sin(Double($0) / 9)) }.withUnsafeBytes { Data($0) }
}

func json(_ text: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
}

final class FakePeer {
    let connection: NWConnection
    var headers: [String: String] = [:]
    var texts: [String] = []
    var audio = Data()
    var closed = false

    init(_ connection: NWConnection) { self.connection = connection }

    func send(_ object: [String: Any]) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        connection.send(content: try! JSONSerialization.data(withJSONObject: object),
                        contentContext: .init(identifier: "text", metadata: [metadata]), completion: .idempotent)
    }

    func drop() { connection.cancel() }
}

final class FakeSocketServer {
    var onText: (FakePeer, String) -> Void = { _, _ in }
    var onAudio: (FakePeer) -> Void = { _ in }
    private(set) var peers: [FakePeer] = []
    private final class Handshakes { var headers: [[String: String]] = [] }
    private let handshakes = Handshakes()
    private let listener: NWListener

    init() {
        let socket = NWProtocolWebSocket.Options()
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)
        let handshakes = handshakes
        socket.setClientRequestHandler(.main) { _, headers in
            handshakes.headers.append(Dictionary(headers.map { ($0.name.lowercased(), $0.value) }) { $1 })
            return .init(status: .accept, subprotocol: nil)
        }
        listener = try! NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: .main)
        waitFor("fake socket server") { (self.listener.port?.rawValue ?? 0) != 0 }
    }

    var base: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }

    func reset() {
        peers.forEach { $0.drop() }
        peers = []
        handshakes.headers = []
        onText = { _, _ in }
        onAudio = { _ in }
    }

    private func accept(_ connection: NWConnection) {
        let peer = FakePeer(connection)
        peers.append(peer)
        connection.stateUpdateHandler = { [weak self, weak peer] state in
            guard let self, let peer else { return }
            switch state {
            case .ready:
                if let index = self.peers.firstIndex(where: { $0 === peer }), index < self.handshakes.headers.count {
                    peer.headers = self.handshakes.headers[index]
                }
            case .cancelled, .failed: peer.closed = true
            default: break
            }
        }
        connection.start(queue: .main)
        receive(peer)
    }

    private func receive(_ peer: FakePeer) {
        peer.connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            guard error == nil else { peer.closed = true; return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata
            switch metadata?.opcode {
            case .text?:
                let text = String(decoding: data ?? Data(), as: UTF8.self)
                peer.texts.append(text)
                self.onText(peer, text)
            case .binary?:
                peer.audio.append(data ?? Data())
                self.onAudio(peer)
            case .close?:
                peer.closed = true
                return
            default: break
            }
            self.receive(peer)
        }
    }
}

final class StubHTTP: URLProtocol {
    struct Call {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    static var calls: [Call] = []
    static var respond: (Call) -> (Int, String) = { _ in (500, "") }
    static var failure: URLError?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let call = Call(method: request.httpMethod ?? "GET", path: request.url!.path,
                        headers: request.allHTTPHeaderFields ?? [:], body: body)
        DispatchQueue.main.sync { Self.calls.append(call) }
        if let failure = Self.failure { return client!.urlProtocol(self, didFailWithError: failure) }
        let (status, reply) = DispatchQueue.main.sync { Self.respond(call) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                                              headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    static func reset(_ respond: @escaping (Call) -> (Int, String)) {
        calls = []
        failure = nil
        self.respond = respond
    }

    static func install() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubHTTP.self]
        TranscriptionNetwork.session = URLSession(configuration: configuration)
    }
}
