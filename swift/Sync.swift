import Foundation

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//  Mobile sync server (ticket #7)
//  A tiny token-protected HTTP listener on port 8793, reachable over
//  Tailscale (binds all interfaces — every request requires the bearer
//  token in ~/.config/voice-flow/sync-token, auto-generated on first
//  start). One route: POST /sync. The phone pushes its unsynced
//  dictations + assistant chat; the Mac merges dictations into the
//  live DictationsView store (via a main-thread callback), archives
//  the chat to mobile-chat.json, and answers with its recent
//  dictation history plus settings parity (custom_vocabulary,
//  agent_model) so both devices converge.
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

final class SyncServer: NSObject {
    static let port: UInt16 = {
#if VOICE_FLOW_QA
        if let raw = ProcessInfo.processInfo.environment["VOICE_FLOW_QA_SYNC_PORT"],
           let value = UInt16(raw), value > 0 { return value }
        return 18_793
#else
        return 8_793
#endif
    }()

    /// Hops to main and upserts entries into the dictation store
    /// (oldest-first order in, so the newest ends on top). `id` is the
    /// phone's stable entry id: a known id updates the existing entry in
    /// place (ticket #36 Continue-append), an unknown one adds.
    var onDictations: (([(id: String?, text: String, time: String, timestamp: String?, destination: String)]) -> Void)?
    var onServerMessage: ((String) -> Void)?
    /// A phone completed pairing (device name) — surface a receipt.
    var onPaired: ((String) -> Void)?

    /// One-click setup: `/pair` hands out the token (and everything else the
    /// phone needs) WITHOUT auth, but only while this window is open — opened
    /// by the menu bar's "Pair Phone" or the loopback-only control API, both
    /// of which are Mac-side consent. Closes on first successful pairing.
    private var pairWindowUntil: Date?
    private var bonjour: NetService?

    func openPairWindow(seconds: TimeInterval = 120) {
        pairWindowUntil = Date().addingTimeInterval(seconds)
        onServerMessage?("Phone pairing open for \(Int(seconds)) s.")
    }

    private let queue = DispatchQueue(label: "voiceflow.sync-server", qos: .utility)
    private let clientQueue = DispatchQueue(
        label: "voiceflow.sync-server.clients", qos: .utility, attributes: .concurrent)
    private let syncLock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?

    private static let configDir = VoiceFlowPaths.shared.configRoot
    private static let tokenURL = configDir.appendingPathComponent("sync-token")
    private static let mobileChatURL = configDir.appendingPathComponent("mobile-chat.json")

    /// The shared secret the phone must present. Created on first use.
    static func token() -> String {
        if let t = try? String(contentsOf: tokenURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            return t
        }
        let fresh = UUID().uuidString.lowercased()
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        try? fresh.write(to: tokenURL, atomically: true, encoding: .utf8)
        return fresh
    }

    func start() {
        guard listenFD == -1 else { return }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { onServerMessage?("Sync server: socket failed."); return }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(Self.port).bigEndian
#if VOICE_FLOW_QA
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
#else
        addr.sin_addr.s_addr = INADDR_ANY   // Tailscale interface included
#endif

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 16) == 0 else {
            onServerMessage?("Sync server bind/listen failed: \(String(cString: strerror(errno)))")
            Darwin.close(fd)
            return
        }
        listenFD = fd
        _ = Self.token()   // materialize the token file on first start

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptNextClient() }
        source.setCancelHandler { [weak self] in
            guard let self, self.listenFD >= 0 else { return }
            Darwin.close(self.listenFD)
            self.listenFD = -1
        }
        acceptSource = source
        source.resume()
        // Advertise on the local network so the phone finds the Mac with
        // zero typing (NSD on Android). Tailscale reachability comes from
        // the host list handed over during pairing.
#if !VOICE_FLOW_QA
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let service = NetService(domain: "local.", type: "_voiceflow-sync._tcp.",
                                     name: "Voice Flow", port: Int32(Self.port))
            service.publish()
            self.bonjour = service
        }
#endif
        onServerMessage?("Sync server ready on port \(Self.port).")
    }

    func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        bonjour?.stop()
        bonjour = nil
    }

    /// IPv4 addresses the phone should try, best first: Tailscale
    /// (100.64.0.0/10 on utun*) works from anywhere, LAN as fallback.
    static func reachableHosts() -> [String] {
        var tailscale: [String] = []
        var lan: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard ifa.ifa_addr?.pointee.sa_family == UInt8(AF_INET) else { continue }
            var addr = ifa.ifa_addr!.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &addr.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN))
            let ip = String(cString: buf)
            if ip == "127.0.0.1" { continue }
            let firstOctet = UInt8(ip.split(separator: ".").first.map(String.init) ?? "") ?? 0
            let secondOctet = UInt8(ip.split(separator: ".").dropFirst().first.map(String.init) ?? "") ?? 0
            if firstOctet == 100 && (64...127).contains(secondOctet) {
                tailscale.append(ip)
            } else {
                lan.append(ip)
            }
        }
        return tailscale + lan
    }

    private func acceptNextClient() {
        var addr = sockaddr()
        var len = socklen_t(MemoryLayout<sockaddr>.size)
        let clientFD = Darwin.accept(listenFD, &addr, &len)
        guard clientFD >= 0 else { return }
        var noSigPipe: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        clientQueue.async { [weak self] in self?.handleClient(fd: clientFD) }
    }

    private func handleClient(fd: Int32) {
        defer { Darwin.shutdown(fd, SHUT_RDWR); Darwin.close(fd) }
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        guard let (head, body) = readRequest(fd: fd) else {
            write(fd: fd, status: 400, json: ["error": "bad request"]); return
        }
        let lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.first ?? ""
        let parts = requestLine.components(separatedBy: " ")
        guard parts.count >= 2 else { write(fd: fd, status: 400, json: ["error": "bad request"]); return }
        let method = parts[0], path = parts[1]

        var auth = ""
        for line in lines.dropFirst() {
            let lower = line.lowercased()
            if lower.hasPrefix("authorization:") {
                auth = String(line.dropFirst("authorization:".count)).trimmingCharacters(in: .whitespaces)
            }
        }
        if method == "POST", path == "/pair" {
            handlePair(body: body, fd: fd); return
        }
        if method == "POST", path == "/sync-probe" {
            guard let payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let nonce = payload["nonce"] as? String,
                  let proof = SyncIdentity.proof(nonce: nonce, token: Self.token()) else {
                write(fd: fd, status: 400, json: ["error": "invalid challenge"]); return
            }
            write(fd: fd, status: 200, json: ["proof": proof]); return
        }
        guard auth == "Bearer \(Self.token())" else {
            write(fd: fd, status: 401, json: ["error": "bad token"]); return
        }
        guard method == "POST", path == "/sync" else {
            write(fd: fd, status: 404, json: ["error": "unknown route"]); return
        }
        handleSync(body: body, fd: fd)
    }

    private func handlePair(body: Data, fd: Int32) {
        guard let until = pairWindowUntil, until > Date() else {
            write(fd: fd, status: 403, json: [
                "error": "pairing closed",
                "hint": "Open \"Pair Phone\" in the Voice Flow menu bar, then retry.",
            ])
            return
        }
        let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let device = (payload["device"] as? String ?? "phone").trimmingCharacters(in: .whitespacesAndNewlines)
        pairWindowUntil = nil
        write(fd: fd, status: 200, json: [
            "ok": true,
            "token": Self.token(),
            "port": Int(Self.port),
            "hosts": Self.reachableHosts(),
            "mac_name": Host.current().localizedName ?? "Mac",
        ])
        vflog("sync: paired phone \"\(device)\"")
        DispatchQueue.main.async { [weak self] in self?.onPaired?(device) }
    }

    private func handleSync(body: Data, fd: Int32) {
        syncLock.lock()
        defer { syncLock.unlock() }
        guard let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            write(fd: fd, status: 400, json: ["error": "invalid sync payload"]); return
        }

        // ── incoming dictations → the live store, deduped ──
        // Items carrying an id the Mac already knows are updates (phone-side
        // Continue-append, ticket #36): forwarded when the text changed,
        // skipped when identical. Id-less/unknown items keep the old
        // time+text dedupe and land as adds.
        let existing = DictationsView.recentEntries(limit: Int.max)
        var seen = Set(existing.map { $0.time + "\u{1}" + $0.text })
        let textById = Dictionary(existing.compactMap { e in e.id.map { ($0, e.text) } },
                                  uniquingKeysWith: { a, _ in a })
        var fresh: [(id: String?, text: String, time: String, timestamp: String?, destination: String)] = []
        for item in (payload["dictations"] as? [[String: Any]]) ?? [] {
            let text = (item["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let time = item["time"] as? String ?? ""
            guard !text.isEmpty else { continue }
            let id = (item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let timestamp = item["timestamp"] as? String
                ?? Self.joinedTimestamp(date: item["date"] as? String, time: time)
            if let id, let knownText = textById[id] {
                guard knownText != text else { continue }
            } else {
                let key = time + "\u{1}" + text
                guard !seen.contains(key) else { continue }
                seen.insert(key)
            }
            fresh.append((id: id, text: text, time: time, timestamp: timestamp,
                          destination: item["kind"] as? String ?? "kept"))
        }
        if !fresh.isEmpty {
            let toAdd = fresh
            // Complete the upsert before returning history: otherwise the phone
            // can replace its just-uploaded edit with the Mac's stale copy.
            DispatchQueue.main.sync { [weak self] in self?.onDictations?(toAdd) }
        }

        // ── incoming assistant chat → mobile-chat.json archive ──
        let incomingChat = (payload["chat"] as? [[String: Any]]) ?? []
        if !incomingChat.isEmpty { Self.mergeMobileChat(incomingChat) }

        // ── response: Mac history + settings parity ──
        let recent = DictationsView.recentEntries(limit: 200).map {
            ["id": $0.id ?? "",
             "text": $0.text, "time": $0.time,
             "timestamp": $0.timestamp ?? "",
             "destination": ($0.destination ?? .pasted).rawValue] as [String: Any]
        }
        let settings = UserSettings.shared
        // Key handoff: the phone uses the same two keys as the Mac, and
        // typing them on a phone is miserable — a token-bearing sync client
        // gets them served so the phone can adopt any it's missing.
        var keys: [String: String] = [:]
        if let k = KeychainStore.shared.loadOpenAIAPIKey() { keys["openai"] = k }
        if let k = KeychainStore.shared.loadAgentAPIKey() { keys["agent"] = k }
        var response: [String: Any] = [
            "ok": true,
            "dictations": recent,
            "vocabulary": settings.customVocabulary,
            "agent_model": settings.agentModel,
            "cleanup_enabled": settings.llmCleanupEnabled,
            "dictation_provider": settings.dictationProvider.rawValue,
            "dictation_model": settings.dictationModel(for: settings.dictationProvider).id,
            "dictation_drop_fillers": settings.dictationDropFillers,
            "speech_provider": settings.speechProvider.rawValue,
            "tts_speed": settings.ttsSpeed,
            "tts_instructions": settings.ttsInstructions,
            "keys": keys,
        ]
        if settings.geminiSpeechModel.hasPrefix("google/gemini") {
            response["gemini_speech_model"] = settings.geminiSpeechModel
            response["gemini_speech_voice"] = settings.geminiSpeechVoice
        }
        write(fd: fd, status: 200, json: response)
        vflog("sync: +\(fresh.count) dictations, +\(incomingChat.count) chat msgs from phone")
    }

    private static func joinedTimestamp(date: String?, time: String) -> String? {
        guard let date, !date.isEmpty, !time.isEmpty else { return nil }
        return "\(date)T\(time)"
    }

    private static func mergeMobileChat(_ incoming: [[String: Any]]) {
        var byId: [String: [String: Any]] = [:]
        if let data = try? Data(contentsOf: mobileChatURL),
           let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
            for m in list { if let id = m["id"] as? String { byId[id] = m } }
        }
        for m in incoming {
            guard let id = m["id"] as? String else { continue }
            byId[id] = ["id": id,
                        "role": m["role"] as? String ?? "",
                        "text": m["text"] as? String ?? "",
                        "ts": m["ts"] as? Double ?? 0]
        }
        let merged = byId.values.sorted {
            (($0["ts"] as? Double) ?? 0) < (($1["ts"] as? Double) ?? 0)
        }.suffix(400)
        if let data = try? JSONSerialization.data(withJSONObject: Array(merged), options: [.prettyPrinted]) {
            try? data.write(to: mobileChatURL, options: .atomic)
        }
    }

    // ── HTTP plumbing ──

    private func readRequest(fd: Int32) -> (head: String, body: Data)? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        var headerEnd: Range<Data.Index>?
        // Read until the blank line, then honor Content-Length (capped at 8 MB).
        while headerEnd == nil {
            let n = Darwin.read(fd, &chunk, chunk.count)
            guard n > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<n])
            headerEnd = buffer.range(of: Data("\r\n\r\n".utf8))
            if buffer.count > 64_000, headerEnd == nil { return nil }
        }
        guard let headerEnd,
              let head = String(data: buffer[..<headerEnd.lowerBound], encoding: .utf8) else { return nil }
        var contentLength = 0
        for line in head.components(separatedBy: "\r\n") {
            if line.lowercased().hasPrefix("content-length:") {
                contentLength = Int(line.dropFirst("content-length:".count)
                    .trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        guard contentLength <= 8_000_000 else { return nil }
        var body = Data(buffer[headerEnd.upperBound...])
        while body.count < contentLength {
            let n = Darwin.read(fd, &chunk, chunk.count)
            guard n > 0 else { return nil }
            body.append(contentsOf: chunk[0..<n])
        }
        return (head, body)
    }

    private func write(fd: Int32, status: Int, json: [String: Any]) {
        let body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
        let reason = status == 200 ? "OK" : "Error"
        var response = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        response.append(body)
        response.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if n <= 0 { break }
                offset += n
            }
        }
    }
}
