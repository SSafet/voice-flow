import AVFoundation
import Foundation

final class PCMStreamNormalizer {
    private static let riffMagic = Array("RIFF".utf8)
    private static let waveMagic = Array("WAVE".utf8)
    private static let maxHeaderBytes = 4_096
    struct Format: Equatable {
        var sampleRate: Double = SpeechOutput.sampleRate
        var channels: Int = 1
        var bigEndian: Bool = false

        var isCanonical: Bool {
            Int(sampleRate.rounded()) == Int(SpeechOutput.sampleRate) && channels == 1 && !bigEndian
        }

        var bytesPerFrame: Int { max(1, channels) * 2 }

        static func parse(contentType: String?) -> Format {
            var format = Format()
            guard let contentType, !contentType.isEmpty else { return format }
            let parts = contentType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            if let mime = parts.first, mime == "audio/l16" {
                format.bigEndian = true
            }
            for param in parts.dropFirst() {
                let kv = param.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard kv.count == 2 else { continue }
                switch kv[0] {
                case "rate":
                    if let rate = Double(kv[1]), (8_000...192_000).contains(rate) { format.sampleRate = rate }
                case "channels":
                    if let ch = Int(kv[1]), (1...2).contains(ch) { format.channels = ch }
                case "endianness":
                    format.bigEndian = kv[1] == "big"
                default:
                    break
                }
            }
            return format
        }
    }

    private(set) var format: Format
    private var headerChecked = false
    private var headerBuffer = Data()
    private var carry = Data()
    private var converter: AVAudioConverter?
    private var sourceAudioFormat: AVAudioFormat?
    private static let targetAudioFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: SpeechOutput.sampleRate, channels: 1, interleaved: true)!

    init(contentType: String?) {
        self.format = Format.parse(contentType: contentType)
    }

    func push(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        let payload: Data
        if !headerChecked {
            headerBuffer.append(data)
            guard let stripped = checkWavHeader() else { return Data() }
            payload = stripped
        } else {
            payload = data
        }
        guard !payload.isEmpty else { return Data() }

        let combined = carry.isEmpty ? payload : (carry + payload)
        let frameBytes = format.bytesPerFrame
        let whole = combined.count - combined.count % frameBytes
        carry = whole < combined.count ? Data(combined.suffix(from: combined.startIndex + whole)) : Data()
        guard whole > 0 else { return Data() }
        var aligned = combined.prefix(whole)
        if format.bigEndian {
            aligned = Self.swapEndian16(aligned)
        }
        if format.isCanonical {
            return Data(aligned)
        }
        return convert(Data(aligned))
    }

    func finish() -> Data {
        guard !headerChecked, !headerBuffer.isEmpty else {
            return flushConverter()
        }
        headerChecked = true
        let leftover = headerBuffer
        headerBuffer = Data()
        let out = push(leftover)
        return out + flushConverter()
    }

    private func checkWavHeader() -> Data? {
        guard headerBuffer.count >= 4 else { return nil }
        let bytes = [UInt8](headerBuffer)
        if Array(bytes[0..<4]) != Self.riffMagic {
            headerChecked = true
            let raw = headerBuffer
            headerBuffer = Data()
            return raw
        }
        guard bytes.count >= 12 else { return nil }
        if Array(bytes[8..<12]) != Self.waveMagic {
            headerChecked = true
            let raw = headerBuffer
            headerBuffer = Data()
            return raw
        }
        var cursor = 12
        var parsedRate = format.sampleRate
        var parsedChannels = format.channels
        while cursor + 8 <= bytes.count {
            let id = String(bytes: bytes[cursor..<(cursor + 4)], encoding: .ascii) ?? ""
            let size = Int(Self.uint32LE(bytes, at: cursor + 4))
            if id == "fmt " {
                guard cursor + 8 + size <= bytes.count else { return nil }
                if size >= 16 {
                    let ch = Int(Self.uint16LE(bytes, at: cursor + 10))
                    let sr = Double(Self.uint32LE(bytes, at: cursor + 12))
                    if (1...2).contains(ch) { parsedChannels = ch }
                    if (8_000...192_000).contains(sr) { parsedRate = sr }
                }
                cursor += 8 + size + (size % 2)
            } else if id == "data" {
                let pcmStart = cursor + 8
                format = Format(sampleRate: parsedRate, channels: parsedChannels, bigEndian: false)
                headerChecked = true
                let pcm = pcmStart < bytes.count ? Data(bytes[pcmStart...]) : Data()
                headerBuffer = Data()
                return pcm
            } else {
                guard size >= 0, cursor + 8 + size <= bytes.count else {
                    if bytes.count > Self.maxHeaderBytes {
                        headerChecked = true
                        let raw = headerBuffer
                        headerBuffer = Data()
                        return raw
                    }
                    return nil
                }
                cursor += 8 + size + (size % 2)
            }
        }
        return nil
    }

    private func ensureConverter() -> (AVAudioConverter, AVAudioFormat)? {
        if let converter, let sourceAudioFormat { return (converter, sourceAudioFormat) }
        guard let srcFmt = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: format.sampleRate,
            channels: AVAudioChannelCount(format.channels),
            interleaved: true),
              let conv = AVAudioConverter(from: srcFmt, to: Self.targetAudioFormat) else { return nil }
        conv.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        self.sourceAudioFormat = srcFmt
        self.converter = conv
        return (conv, srcFmt)
    }

    private func convert(_ pcm: Data) -> Data {
        guard let (conv, srcFmt) = ensureConverter() else { return pcm }
        let inputFrames = AVAudioFrameCount(pcm.count / format.bytesPerFrame)
        guard inputFrames > 0,
              let inBuf = AVAudioPCMBuffer(pcmFormat: srcFmt, frameCapacity: inputFrames) else { return Data() }
        inBuf.frameLength = inputFrames
        pcm.withUnsafeBytes { raw in
            if let dst = inBuf.int16ChannelData?[0], let src = raw.baseAddress {
                memcpy(dst, src, pcm.count)
            }
        }
        let ratio = SpeechOutput.sampleRate / format.sampleRate
        let outCap = max(64, AVAudioFrameCount((Double(inputFrames) * ratio).rounded(.up)) + 64)
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: Self.targetAudioFormat, frameCapacity: outCap) else { return Data() }

        var supplied = false
        var error: NSError?
        let status = conv.convert(to: outBuf, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return inBuf
        }
        guard error == nil, status != .error, outBuf.frameLength > 0,
              let outPtr = outBuf.int16ChannelData?[0] else { return Data() }
        return Data(bytes: outPtr, count: Int(outBuf.frameLength) * SpeechOutput.bytesPerFrame)
    }

    private func flushConverter() -> Data {
        guard let conv = converter else { return Data() }
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: Self.targetAudioFormat, frameCapacity: 1_024) else { return Data() }
        var error: NSError?
        let status = conv.convert(to: outBuf, error: &error) { _, outStatus in
            outStatus.pointee = .endOfStream
            return nil
        }
        guard error == nil, status != .error, outBuf.frameLength > 0,
              let outPtr = outBuf.int16ChannelData?[0] else { return Data() }
        return Data(bytes: outPtr, count: Int(outBuf.frameLength) * SpeechOutput.bytesPerFrame)
    }

    private static func swapEndian16(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        var i = 0
        while i + 1 < bytes.count {
            bytes.swapAt(i, i + 1)
            i += 2
        }
        return Data(bytes)
    }

    private static func uint16LE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func uint32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}

final class OpenRouterSpeech: NSObject, SpeechSource, URLSessionDataDelegate {
    struct Patience {
        var firstByte: TimeInterval = 12
        var betweenEvents: TimeInterval = 8
        var warmFor: TimeInterval = 45
    }

    private final class Active {
        let line: SpeechLine
        let onEvent: (SpeechEvent) -> Void
        var task: URLSessionDataTask?
        var deadline: DispatchWorkItem?
        var status = 0
        var isAudio = false
        var body = Data()
        var normalizer: PCMStreamNormalizer?
        var loggedFormat = false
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
    /// Every line still streaming, oldest first. Lines run side by side, so the
    /// next sentence is already generating while the current one plays.
    private var actives: [Active] = []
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
        guard let key = apiKey(), !key.isEmpty else { return onEvent(.failed(.noKey)) }
        let next = Active(line: line, onEvent: onEvent)
        actives.append(next)
        send(next, key: key)
    }

    func cancel() {
        let cancelled = actives
        actives = []
        for line in cancelled {
            line.deadline?.cancel()
            line.task?.cancel()
        }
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
            "response_format": "pcm",
            "stream_format": "audio",
        ]
        if !line.voice.isEmpty { body["voice"] = line.voice }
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
        awaitEvent(line, within: patience.firstByte)
        task.resume()
    }

    private func active(_ task: URLSessionTask) -> Active? {
        actives.first { $0.task === task }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let current = active(dataTask), let http = response as? HTTPURLResponse {
            current.status = http.statusCode
            let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
            let mediaType = http.value(forHTTPHeaderField: "X-Audio-Media-Type") ?? contentType
            current.isAudio = contentType.lowercased().hasPrefix("audio/")
                || contentType.lowercased().hasPrefix("application/octet-stream")
            if current.status == 200, current.isAudio {
                current.normalizer = PCMStreamNormalizer(contentType: mediaType)
            }
            current.answered = true
            awaitEvent(current, within: patience.betweenEvents)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let current = active(dataTask) else { return }
        awaitEvent(current, within: patience.betweenEvents)
        guard current.status == 200, current.isAudio else { return current.body.append(data) }
        let normalizer = current.normalizer ?? {
            let created = PCMStreamNormalizer(contentType: nil)
            current.normalizer = created
            return created
        }()
        let pcm = normalizer.push(data)
        if !current.loggedFormat, !pcm.isEmpty {
            current.loggedFormat = true
            let fmt = normalizer.format
            if !fmt.isCanonical {
                vflog("tts: resampling \(Int(fmt.sampleRate)) Hz \(fmt.channels)ch\(fmt.bigEndian ? " BE" : "") -> 24000 Hz mono for \(current.line.model)")
            }
        }
        if !pcm.isEmpty { current.onEvent(.audio(pcm)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let current = active(task) else { return }
        if let error {
            let failure = SpeechFailure(transport: error, httpStatus: nil)
            if failure == .connectionLost, !current.answered, !current.retried, let key = apiKey() {
                current.retried = true
                return send(current, key: key)
            }
            return settle(current, .failed(failure))
        }
        guard current.status == 200, current.isAudio else {
            return settle(current, .failed(SpeechFailure(openRouterStatus: current.status, body: current.body)))
        }
        if let tail = current.normalizer?.finish(), !tail.isEmpty {
            current.onEvent(.audio(tail))
        }
        settle(current, .finished)
    }

    private func awaitEvent(_ line: Active, within seconds: TimeInterval) {
        line.deadline?.cancel()
        let work = DispatchWorkItem { [weak self, weak line] in
            guard let self, let line else { return }
            line.task?.cancel()
            self.settle(line, .failed(.noAnswer))
        }
        line.deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func settle(_ line: Active, _ event: SpeechEvent) {
        guard let index = actives.firstIndex(where: { $0 === line }) else { return }
        actives.remove(at: index)
        line.deadline?.cancel()
        if case .failed = event { line.task?.cancel() }
        line.onEvent(event)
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
