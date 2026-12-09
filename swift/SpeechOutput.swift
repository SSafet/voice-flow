import AVFoundation
import os

private final class SpeechTape {
    private let lock = OSAllocatedUnfairLock()
    private var samples = UnsafeMutablePointer<Int16>.allocate(capacity: 1)
    private var capacity = 1
    private var count = 0
    private var next = 0
    private var silence = 0

    deinit { samples.deallocate() }

    var position: (next: Int64, count: Int64, silence: Int64) {
        lock.withLockUnchecked { (Int64(next), Int64(count), Int64(silence)) }
    }

    func append(_ data: Data) {
        let added = data.count / SpeechOutput.bytesPerFrame
        let total = count + added
        var retired: UnsafeMutablePointer<Int16>?
        if total > capacity {
            let grown = max(total, capacity * 2)
            let larger = UnsafeMutablePointer<Int16>.allocate(capacity: grown)
            larger.update(from: samples, count: count)
            lock.withLockUnchecked {
                retired = samples
                samples = larger
                capacity = grown
            }
        }
        data.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples + count, count: added * SpeechOutput.bytesPerFrame))
        lock.withLockUnchecked {
            count = total
            silence = 0
        }
        retired?.deallocate()
    }

    func seek(to frame: Int64) {
        lock.withLockUnchecked {
            next = min(max(0, Int(frame)), count)
            silence = 0
        }
    }

    func clear() {
        lock.withLockUnchecked {
            count = 0
            next = 0
            silence = 0
        }
    }

    func read(_ frames: Int, into channel: UnsafeMutablePointer<Float>) {
        lock.withLockUnchecked {
            let available = min(frames, count - next)
            for index in 0..<available { channel[index] = Float(samples[next + index]) / 32_768 }
            for index in available..<frames { channel[index] = 0 }
            next += available
            silence = available > 0 ? frames - available : silence + frames
        }
    }
}

final class SpeechOutput {
    enum Event {
        case progress(frame: Int64, sounding: Bool)
        case drained
    }

    static let sampleRate = 24_000.0
    static let bytesPerFrame = 2

    var onEvent: ((Int, Event) -> Void)?
    let engine = AVAudioEngine()

    private let tape: SpeechTape
    private let source: AVAudioSourceNode
    private let pitch = AVAudioUnitTimePitch()
    private let format: AVAudioFormat
    private let queue = DispatchQueue(label: "voiceflow.speech-output", qos: .userInteractive)
    private let manualRendering: Bool
    private let tickInterval = 0.1
    private let stretchLag = 0.2
    private let endMargin = 0.6
    private var connected = false
    private var ticker: DispatchSourceTimer?
    private var configurationObserver: NSObjectProtocol?

    private var take: Int?
    private var paused = false
    private var complete = false
    private var origin: Int64 = 0

    init(manualRendering: Bool = false) {
#if VOICE_FLOW_SILENT_OUTPUT || VOICE_FLOW_QA
        self.manualRendering = true
#else
        self.manualRendering = manualRendering
#endif
        let format = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 1)!
        let tape = SpeechTape()
        self.format = format
        self.tape = tape
        source = AVAudioSourceNode(format: format) { _, _, frames, buffers in
            let list = UnsafeMutableAudioBufferListPointer(buffers)
            if let channel = list[0].mData?.assumingMemoryBound(to: Float.self) { tape.read(Int(frames), into: channel) }
            return noErr
        }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.queue.async { self?.deviceChanged() }
        }
    }

    deinit {
        configurationObserver.map(NotificationCenter.default.removeObserver)
    }

    func begin(take: Int, rate: Double, paused: Bool = false) {
        queue.async { [self] in
            self.take = take
            self.paused = paused
            complete = false
            origin = 0
            if paused { engine.pause() }
            tape.clear()
            pitch.rate = Float(rate)
            pitch.reset()
            startTicker()
            if !paused { startEngine() }
        }
    }

    func append(_ data: Data, take: Int) {
        queue.async { [self] in
            guard self.take == take else { return }
            tape.append(data)
            if !paused { startEngine() }
        }
    }

    func setComplete(_ complete: Bool, take: Int) {
        queue.async { [self] in
            guard self.take == take else { return }
            self.complete = complete
        }
    }

    func setPaused(_ paused: Bool, take: Int) {
        queue.async { [self] in
            guard self.take == take, self.paused != paused else { return }
            self.paused = paused
            if paused {
                engine.mainMixerNode.outputVolume = 0
                engine.pause()
                rewindUnheard()
                pitch.reset()
            } else {
                startEngine()
            }
        }
    }

    func seek(to frame: Int64, take: Int, newTake: Int) {
        queue.async { [self] in
            guard self.take == take else { return }
            self.take = newTake
            paused = false
            origin = frame
            tape.seek(to: frame)
            pitch.reset()
            startEngine()
        }
    }

    func setRate(_ rate: Double) {
        queue.async { [self] in pitch.rate = Float(rate) }
    }

    func end(take: Int) {
        queue.async { [self] in
            guard self.take == take else { return }
            finishTake()
        }
    }

    func render(seconds: Double) -> [Float] {
        queue.sync {
            (0..<max(1, Int((seconds / tickInterval).rounded()))).flatMap { _ in renderTick() }
        }
    }

    @discardableResult
    private func renderTick() -> [Float] {
        defer { tick() }
        let step = AVAudioFrameCount(tickInterval * Self.sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: step)!
        guard engine.isRunning, (try? engine.renderOffline(step, to: buffer)) == .success else {
            return [Float](repeating: 0, count: Int(step))
        }
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    private func sourceFrames(_ listeningSeconds: Double) -> Int64 {
        Int64(listeningSeconds * Self.sampleRate * Double(pitch.rate))
    }

    /// The tape is read ahead of the ear: the time-pitch unit and the output
    /// device each hold some sound. Progress reports the frame being heard, and
    /// never a frame from before the last seek.
    private func heard(_ next: Int64) -> Int64 {
        let held = pitch.auAudioUnit.latency + (manualRendering ? 0 : engine.outputNode.presentationLatency)
        return max(origin, next - sourceFrames(held))
    }

    private func rewindUnheard() {
        let (next, _, silence) = tape.position
        tape.seek(to: next - max(0, sourceFrames(stretchLag) - silence))
    }

    @discardableResult
    private func startEngine() -> Bool {
        engine.mainMixerNode.outputVolume = 1
        if engine.isRunning { return true }
        do {
            if !connected {
                if manualRendering {
                    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
                }
                engine.attach(source)
                engine.attach(pitch)
                engine.connect(source, to: pitch, format: format)
                engine.connect(pitch, to: engine.mainMixerNode, format: format)
                connected = true
            }
            try engine.start()
            return true
        } catch {
            vflog("tts: sound output did not start: \(error.localizedDescription)")
            return false
        }
    }

    private func tick() {
        guard let take else { return }
        let running = !paused && startEngine()
        let (next, count, silence) = tape.position
        if complete, !paused, next == count, silence >= sourceFrames(endMargin + engine.outputNode.presentationLatency) {
            finishTake()
            return emit(take, .drained)
        }
        emit(take, .progress(frame: heard(next), sounding: running && next > 0 && (next < count || complete)))
    }

    private func emit(_ take: Int, _ event: Event) {
        DispatchQueue.main.async { [weak self] in self?.onEvent?(take, event) }
    }

    private func finishTake() {
        engine.mainMixerNode.outputVolume = 0
        take = nil
        tape.clear()
        ticker?.cancel()
        ticker = nil
        engine.stop()
    }

    private func startTicker() {
#if !VOICE_FLOW_QA
        guard !manualRendering else { return }
#endif
        guard ticker == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + tickInterval, repeating: tickInterval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if manualRendering { renderTick() } else { tick() }
        }
        timer.resume()
        ticker = timer
    }

    private func deviceChanged() {
        guard take != nil else { return }
        vflog("tts: sound output changed")
        engine.stop()
        rewindUnheard()
        pitch.reset()
        if connected {
            engine.connect(source, to: pitch, format: format)
            engine.connect(pitch, to: engine.mainMixerNode, format: format)
        }
        if !paused { startEngine() }
    }
}
