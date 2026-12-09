import AVFoundation
import Accelerate
import CoreAudio

enum RecordedAudio: Equatable {
    case speech(Data)
    case silent(Data)
    case noInput
}

final class AudioRecorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    static let sampleRate = 16_000

    var onUnavailable: (() -> Void)?
    var onDisconnected: (() -> Void)?

    private enum Phase {
        case recording
        case draining((RecordedAudio) -> Void)
        case finished
    }

    private static let setupQueue = DispatchQueue(
        label: "com.voiceflow.audioSetup", qos: .userInitiated, attributes: .concurrent)
    private let queue = DispatchQueue(label: "com.voiceflow.audioRecorder", qos: .userInitiated)
    private var phase = Phase.recording
    private var session: AVCaptureSession?
    private var pcm = Data()
    private var highPass = HighPassFilter()
    private var file: FileHandle?
    private var onSamples: ((Data) -> Void)?
    private var failureObservers: [NSObjectProtocol] = []
    private let meterLock = NSLock()
    private var meter: Float = 0

    var level: Float {
        meterLock.lock()
        defer { meterLock.unlock() }
        return meter
    }

    static func meterLevel(rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        return min(1, max(0, (20 * log10(rms) + 50) / 40))
    }

    private func setMeter(_ value: Float) {
        meterLock.lock()
        meter = value
        meterLock.unlock()
    }

    func start(microphone: String = UserSettings.shared.micDeviceUID) {
#if VOICE_FLOW_QA
        if let fixture = ProcessInfo.processInfo.environment["VOICE_FLOW_QA_AUDIO_FIXTURE"] {
            queue.sync { pcm = Self.fixturePCM(fixture) }
            return
        }
#endif
        Self.setupQueue.async {
            let session = self.makeSession(preferredMic: microphone)
            self.queue.async {
                guard let session else { return self.reportUnavailable() }
                if case .finished = self.phase {
                    Self.setupQueue.async { session.stopRunning() }
                } else {
                    self.session = session
                    self.watchForDisconnect(session)
                }
            }
        }
        queue.asyncAfter(deadline: .now() + 2) {
            if self.session == nil { self.reportUnavailable() }
        }
    }

    func stop(completion: @escaping (RecordedAudio) -> Void) {
        queue.async {
            let deliver: (RecordedAudio) -> Void = { audio in DispatchQueue.main.async { completion(audio) } }
            guard case .recording = self.phase else { return deliver(.noInput) }
            self.phase = .draining(deliver)
        }
        queue.asyncAfter(deadline: .now() + 0.2) { self.finishDraining() }
    }

    func cancel(completion: @escaping () -> Void = {}) {
        queue.async {
            self.finish()
            completion()
        }
    }

    func tap(_ handler: @escaping (Data) -> Void) {
        queue.async {
            guard case .recording = self.phase else { return }
            handler(self.pcm)
            self.onSamples = handler
        }
    }

    func keepOnDisk(runId: UUID, root: VoiceFlowPaths = .shared) {
        queue.async {
            guard case .recording = self.phase else { return }
            PendingAudioStore.save(pcm: self.pcm, runId: runId, root: root)
            self.file = PendingAudioStore.openForAppending(runId: runId, root: root)
        }
    }

    private func reportUnavailable() {
        guard case .recording = phase else { return }
        vflog("audio: the microphone did not start")
        finish()
        DispatchQueue.main.async { self.onUnavailable?() }
    }

    private func watchForDisconnect(_ session: AVCaptureSession) {
        let device = (session.inputs.first as? AVCaptureDeviceInput)?.device
        failureObservers = [(AVCaptureSession.runtimeErrorNotification, session as AnyObject?),
                            (AVCaptureDevice.wasDisconnectedNotification, device)].map { name, object in
            NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                vflog("audio: the microphone stopped during the recording")
                self?.onDisconnected?()
            }
        }
    }

    private func finishDraining() {
        guard case .draining(let completion) = phase else { return }
        let audio = pcm
        finish()
        if audio.isEmpty {
            vflog("audio: no audio arrived from the microphone")
            return completion(.noInput)
        }
        let trimmed = Self.trimmingTrailingSilence(audio)
        guard trimmed.isEmpty else { return completion(.speech(trimmed)) }
        vflog("audio: \(String(format: "%.1f", Double(audio.count) / Double(Self.sampleRate * 2))) s of silence, peak \(Self.peak(audio))")
        completion(.silent(audio))
    }

    private func finish() {
        phase = .finished
        setMeter(0)
        failureObservers.forEach(NotificationCenter.default.removeObserver)
        failureObservers = []
        if let session { Self.setupQueue.async { session.stopRunning() } }
        session = nil
        try? file?.close()
        file = nil
        onSamples = nil
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if case .finished = phase { return }
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: stream) else { return }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        buffer.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
                sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList) == noErr,
              let samples = buffer.floatChannelData?[0] else { return }
        let count = Int(frames)
        highPass.apply(to: samples, count: count)
        var rms: Float = 0
        vDSP_rmsqv(samples, 1, &rms, vDSP_Length(count))
        setMeter(Self.meterLevel(rms: rms))
        var scale: Float = 32767
        var scaled = [Float](repeating: 0, count: count)
        var converted = [Int16](repeating: 0, count: count)
        vDSP_vsmul(samples, 1, &scale, &scaled, 1, vDSP_Length(count))
        vDSP_vfix16(scaled, 1, &converted, 1, vDSP_Length(count))
        append(converted.withUnsafeBytes { Data($0) })
        finishDraining()
    }

    private func append(_ samples: Data) {
        pcm.append(samples)
        onSamples?(samples)
        do {
            try file?.write(contentsOf: samples)
        } catch {
            vflog("audio: writing the recording to disk failed: \(error)")
            file = nil
        }
    }

    private func makeSession(preferredMic: String) -> AVCaptureSession? {
        if !preferredMic.isEmpty {
            if let device = AVCaptureDevice(uniqueID: preferredMic), let session = makeSession(device: device) {
                return session
            }
            vflog("audio: preferred mic \(preferredMic) unavailable, using the system default")
        }
        guard let device = AVCaptureDevice.default(for: .audio) else {
            vflog("audio: no input device available")
            return nil
        }
        return makeSession(device: device)
    }

    private func makeSession(device: AVCaptureDevice) -> AVCaptureSession? {
        do {
            let input = try AVCaptureDeviceInput(device: device)
            let output = AVCaptureAudioDataOutput()
            output.audioSettings = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: Double(Self.sampleRate),
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: true,
                AVLinearPCMIsBigEndianKey: false,
            ]
            output.setSampleBufferDelegate(self, queue: queue)
            let session = AVCaptureSession()
            guard session.canAddInput(input) else {
                vflog("audio: cannot capture from \(device.localizedName)")
                return nil
            }
            session.addInput(input)
            guard session.canAddOutput(output) else {
                vflog("audio: cannot add a capture output for \(device.localizedName)")
                return nil
            }
            session.addOutput(output)
            session.startRunning()
            return session
        } catch {
            vflog("audio: capture setup error: \(error)")
            return nil
        }
    }

    static func peak(_ pcm: Data) -> Int {
        pcm.withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).reduce(0) { max($0, abs(Int($1))) } }
    }

    static func trimmingTrailingSilence(_ pcm: Data) -> Data {
        let chunk = sampleRate / 20
        let padding = sampleRate / 4
        let threshold = Int32(16)
        return pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            var end = samples.count
            while end > 0 {
                let start = max(0, end - chunk)
                if samples[start..<end].contains(where: { abs(Int32($0)) > threshold }) { break }
                end = start
            }
            return end == 0 ? Data() : Data(raw.prefix(min(samples.count, end + padding) * 2))
        }
    }

#if VOICE_FLOW_QA
    private static func fixturePCM(_ fixture: String) -> Data {
        if fixture.hasPrefix("/"), let wav = try? Data(contentsOf: URL(fileURLWithPath: fixture)) {
            return Data(wav.dropFirst(44))
        }
        return [Int16](repeating: 6_000, count: 3_200).withUnsafeBytes { Data($0) }
    }
#endif

    static let micListChanged = Notification.Name("vfMicListChanged")
    private static var micListListenerInstalled = false

    static func monitorMicList() {
        guard !micListListenerInstalled else { return }
        micListListenerInstalled = true
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { _, _ in
            NotificationCenter.default.post(name: micListChanged, object: nil)
        }
    }

    static func availableMicrophones() -> [(id: String, name: String)] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }

        var mics: [(id: String, name: String)] = []
        for id in ids {
            var streamsAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain)
            var streamsSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streamsAddr, 0, nil, &streamsSize) == noErr,
                  streamsSize > 0,
                  let uid = stringProperty(id, kAudioDevicePropertyDeviceUID) else { continue }
            mics.append((uid, stringProperty(id, kAudioObjectPropertyName) ?? uid))
        }
        return mics
    }

    private static func stringProperty(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value as String
    }
}

private struct HighPassFilter {
    private var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

    mutating func apply(to samples: UnsafeMutablePointer<Float>, count: Int) {
        for index in 0..<count {
            let x = samples[index]
            let y = 0.9837613 * x - 1.9675226 * x1 + 0.9837613 * x2 + 1.9674474 * y1 - 0.9675978 * y2
            x2 = x1; x1 = x
            y2 = y1; y1 = y
            samples[index] = y
        }
    }
}
