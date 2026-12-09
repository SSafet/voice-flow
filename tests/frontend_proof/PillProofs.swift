import Cocoa

private func detachedSurface(_ configure: (FloatingIndicator) -> Void, frames: [Float] = [],
                             scale: CGFloat, finishTransitions: Bool = false) -> NSView {
    let indicator = FloatingIndicator()
    let view = indicator.qaBuildSurface()
    configure(indicator)
    if finishTransitions { RunLoop.current.run(until: Date().addingTimeInterval(0.4)) }
    for level in frames { indicator.qaAdvanceWave(seconds: 1.0 / 60.0, level: level) }
    return rasterized(view, scale: scale)
}

private func rasterized(_ view: NSView, scale: CGFloat) -> NSView {
    view.layoutSubtreeIfNeeded()
    view.display()
    CATransaction.flush()
    let size = view.bounds.size
    let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: scale, y: scale)
    view.layer!.render(in: context)
    let image = NSView(frame: NSRect(origin: .zero, size: size))
    image.wantsLayer = true
    image.layer?.contents = context.makeImage()
    image.layer?.contentsScale = scale
    image.layer?.contentsGravity = .resize
    return image
}

private func settled(_ level: Float, seconds: Double = 0.8) -> [Float] {
    Array(repeating: level, count: Int(seconds * 60))
}

private func speechLevels(count: Int) -> [Float] {
    (0..<count).map { frame in
        let t = Double(frame) / 60
        return Float(0.45 + 0.35 * sin(t * 9) * sin(t * 2.3 + 0.4))
    }
}

private func strip(_ configure: @escaping (FloatingIndicator) -> Void,
                   levels: (Int) -> [Float]) -> NSView {
    let gap: CGFloat = 10, count = 12
    let frames = (0..<count).map { detachedSurface(configure, frames: levels(30 + $0 * 5), scale: 4) }
    let cell = frames[0].frame.size
    let container = NSView(frame: NSRect(x: 0, y: 0,
                                         width: CGFloat(count) * cell.width + CGFloat(count - 1) * gap,
                                         height: cell.height))
    container.wantsLayer = true
    for (index, frame) in frames.enumerated() {
        frame.frame.origin = NSPoint(x: CGFloat(index) * (cell.width + gap), y: 0)
        container.addSubview(frame)
    }
    return container
}

private func rasterImage(_ view: NSView, scale: CGFloat, canvas: NSSize) -> CGImage {
    view.layoutSubtreeIfNeeded()
    view.display()
    CATransaction.flush()
    let context = CGContext(data: nil, width: Int(canvas.width * scale), height: Int(canvas.height * scale),
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: scale, y: scale)
    context.setFillColor(ProofRenderer.ground.cgColor)
    context.fill(CGRect(origin: .zero, size: canvas))
    context.translateBy(x: ((canvas.width - view.bounds.width) / 2).rounded(), y: 6)
    view.layer!.render(in: context)
    return context.makeImage()!
}

func pillAnimationFrames() -> [CGImage] {
    let indicator = FloatingIndicator()
    let view = indicator.qaBuildSurface()
    let canvas = NSSize(width: 140, height: 42)
    var images: [CGImage] = []
    func run(_ seconds: Double, level: (Double) -> Float) {
        let steps = Int(seconds * 30)
        for step in 0..<steps {
            let t = Double(step) / 30
            indicator.qaAdvanceWave(seconds: 1.0 / 30.0, level: level(t))
            images.append(rasterImage(view, scale: 4, canvas: canvas))
        }
    }
    run(0.6) { _ in 0 }
    indicator.setState(.recording)
    run(3.2) { t in Float(max(0, 0.38 + 0.3 * sin(t * 8.5) * sin(t * 2.1 + 0.3) + 0.12 * sin(t * 23))) }
    indicator.setState(.processing)
    run(1.4) { _ in 0 }
    indicator.setState(.idle)
    run(1.0) { _ in 0 }
    return images
}

private let sampleAsk = FloatingIndicator.GrownSpec(
    title: "pantrella · Checkout 401",
    text: "Should I move the refresh into the API client interceptor, or patch only the checkout call?",
    earlier: ["Reproduced it. Checkout reads the token before the refresh finishes."],
    hint: "Hold ⌃⇧ to answer, ⌃⇧1 adds the screen",
    isAsk: true,
    contentKey: "proof-session")

private func shot(_ name: String, _ caption: String, scale: CGFloat, frames: [Float] = [],
                  finishTransitions: Bool = false,
                  _ configure: @escaping (FloatingIndicator) -> Void) -> ProofShot {
    ProofShot(name: name, caption: caption,
              view: detachedSurface(configure, frames: frames, scale: scale,
                                    finishTransitions: finishTransitions),
              scale: scale)
}

private func speech(_ phase: TTSPlaybackPhase, _ message: String = "") -> TTSStatusSnapshot {
    TTSStatusSnapshot(phase: phase, message: message, currentTime: 2, duration: 9, hasAudio: true)
}

func pillProofShots() -> [ProofShot] {
    let recording: (FloatingIndicator) -> Void = { $0.setState(.recording) }
    let thinking: (FloatingIndicator) -> Void = { $0.setAgentActivity(.thinking) }
    return [
        shot("pill-rest", "At rest: three quiet dots on obsidian", scale: 8) { _ in },
        shot("pill-rest-unread", "At rest with an unread reply: the middle dot turns amber", scale: 8) {
            $0.setUnread(true)
        },
        shot("pill-listening-low", "Dictating, quiet voice", scale: 8, frames: settled(0.15), recording),
        shot("pill-listening-high", "Dictating, loud voice", scale: 8, frames: settled(0.9), recording),
        shot("pill-listening-mid", "Dictating, ordinary voice", scale: 8, frames: settled(0.35), recording),
        shot("pill-drawing", "Drawing on the screen while dictating", scale: 8, frames: settled(0.6)) {
            $0.setState(.recording)
            $0.setAnnotating(true)
        },
        shot("pill-draw-only", "Draw mode with nothing recording: still coral dots", scale: 8, frames: settled(0.6)) {
            $0.setAnnotating(true)
        },
        shot("pill-recording-frames", "Recording voice and frames: the pill counts the frames", scale: 8,
             frames: settled(0.5)) {
            $0.setState(.handsFree)
            $0.setRecording(.voiceAndFrames(7))
        },
        shot("pill-thinking", "FLORA thinking", scale: 8, frames: settled(0, seconds: 1.3), thinking),
        shot("pill-speaking", "Reading aloud", scale: 8, frames: settled(0, seconds: 1.1)) {
            $0.setTTSStatus(speech(.playing))
        },
        shot("pill-paused", "Reading paused", scale: 8) { $0.setTTSStatus(speech(.ready, "Paused")) },
        shot("pill-watcher", "The workflow watcher records: a faint amber hairline", scale: 8) {
            $0.setWatcherActive(true)
        },
        shot("pill-flash", "A one-line receipt for a new message", scale: 4) {
            $0.flashMessage("pantrella · new message", seconds: 30)
        },
        shot("pill-flash-error", "A one-line error receipt", scale: 4) {
            $0.flashMessage("FLORA · error", seconds: 30, isError: true)
        },
        shot("pill-grown-card", "The grown push card with an open question", scale: 2,
             finishTransitions: true) { $0.showGrown(sampleAsk) },
        shot("pill-grown-card-unread", "The grown card while another stack waits", scale: 2,
             finishTransitions: true) {
            $0.setUnread(true)
            $0.showGrown(FloatingIndicator.GrownSpec(
                title: "voice-flow · Android sync",
                text: "Sync now runs over OpenRouter. The phone picked up all 14 changes.",
                contentKey: "proof-sync"))
        },
        ProofShot(name: "strip-listening", caption: "Listening, 12 frames 1/12 s apart",
                  view: strip(recording, levels: speechLevels), scale: 4, padding: 12),
        ProofShot(name: "strip-thinking", caption: "Thinking, 12 frames 1/12 s apart",
                  view: strip(thinking, levels: { Array(repeating: 0, count: $0) }), scale: 4, padding: 12),
    ]
}
