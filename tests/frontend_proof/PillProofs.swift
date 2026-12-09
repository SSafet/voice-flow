import Cocoa

/// A wallpaper behind the pill, so the frosted glass reads against both a dark
/// desktop and a bright, colourful one.
enum ProofWallpaper: String {
    case dark, bright

    func image(size: NSSize, scale: CGFloat) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: scale, y: scale)
        let base: [NSColor]
        let blobs: [(CGFloat, CGFloat, CGFloat, NSColor)]
        switch self {
        case .dark:
            base = [NSColor(hex: "#0A0F24"), NSColor(hex: "#1B1240"), NSColor(hex: "#08161F")]
            blobs = [(0.15, 0.8, 0.55, NSColor(r: 40, g: 120, b: 150, a: 150)),
                     (0.75, 0.25, 0.6, NSColor(r: 110, g: 50, b: 170, a: 130)),
                     (0.55, 0.9, 0.35, NSColor(r: 150, g: 90, b: 40, a: 90))]
        case .bright:
            base = [NSColor(hex: "#FFD25E"), NSColor(hex: "#FF7AA8"), NSColor(hex: "#7AD8FF")]
            blobs = [(0.12, 0.3, 0.5, NSColor(r: 255, g: 255, b: 255, a: 210)),
                     (0.5, 0.75, 0.45, NSColor(r: 60, g: 200, b: 255, a: 220)),
                     (0.8, 0.2, 0.5, NSColor(r: 170, g: 240, b: 90, a: 200)),
                     (0.35, 0.1, 0.35, NSColor(r: 255, g: 80, b: 170, a: 200))]
        }
        let gradient = CGGradient(colorsSpace: space, colors: base.map(\.cgColor) as CFArray, locations: [0, 0.55, 1])!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        let span = max(size.width, size.height)
        for (x, y, r, color) in blobs {
            let center = CGPoint(x: x * size.width, y: y * size.height)
            let blob = CGGradient(colorsSpace: space,
                                  colors: [color.cgColor, color.withAlphaComponent(0).cgColor] as CFArray,
                                  locations: [0, 1])!
            context.drawRadialGradient(blob, startCenter: center, startRadius: 0, endCenter: center,
                                       endRadius: r * span, options: [])
        }
        return context.makeImage()!
    }
}

/// Renders the pill over a wallpaper. The window server does the real blur
/// behind an `NSVisualEffectView`, which an offscreen render cannot capture,
/// so the proof blurs the wallpaper inside the glass frame and darkens it
/// like the HUD material, then draws the real pill layers on top.
func glassComposite(_ indicator: FloatingIndicator, _ view: NSView, wallpaper: ProofWallpaper,
                    scale: CGFloat, canvas: NSSize? = nil, margin: CGFloat = 14) -> CGImage {
    view.layoutSubtreeIfNeeded()
    view.display()
    CATransaction.flush()
    let size = canvas ?? NSSize(width: view.bounds.width + margin * 2, height: view.bounds.height + margin * 2)
    let offset = CGPoint(x: ((size.width - view.bounds.width) / 2).rounded(),
                         y: canvas == nil ? margin : 6)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                            bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let full = CGRect(origin: .zero, size: size)
    let paper = wallpaper.image(size: size, scale: scale)
    context.scaleBy(x: scale, y: scale)
    context.draw(paper, in: full)
    if let glass = indicator.qaGlassFrame?.offsetBy(dx: offset.x, dy: offset.y) {
        let blurred = CIImage(cgImage: paper).clampedToExtent()
            .applyingGaussianBlur(sigma: Double(7 * scale))
            .cropped(to: CGRect(x: 0, y: 0, width: paper.width, height: paper.height))
        let frosted = CIContext().createCGImage(blurred, from: blurred.extent)!
        context.saveGState()
        context.addPath(CGPath(roundedRect: glass, cornerWidth: glass.height / 2, cornerHeight: glass.height / 2,
                               transform: nil))
        context.clip()
        context.draw(frosted, in: full)
        context.setFillColor(NSColor(white: 0.08, alpha: 0.38).cgColor)
        context.fill(glass)
        context.restoreGState()
    }
    let glassViews = view.subviews.filter { $0 is PillGlassView && !$0.isHidden }
    glassViews.forEach { $0.layer?.isHidden = true }
    context.translateBy(x: offset.x, y: offset.y)
    view.layer!.render(in: context)
    glassViews.forEach { $0.layer?.isHidden = false }
    return context.makeImage()!
}

private func imageView(_ image: CGImage, scale: CGFloat) -> NSView {
    let size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
    let view = NSView(frame: NSRect(origin: .zero, size: size))
    view.wantsLayer = true
    view.layer?.contents = image
    view.layer?.contentsScale = scale
    view.layer?.contentsGravity = .resize
    return view
}

private func detachedSurface(_ configure: (FloatingIndicator) -> Void, frames: [Float] = [],
                             scale: CGFloat, finishTransitions: Bool = false,
                             wallpaper: ProofWallpaper = .dark) -> NSView {
    let indicator = FloatingIndicator()
    let view = indicator.qaBuildSurface()
    configure(indicator)
    if finishTransitions { RunLoop.current.run(until: Date().addingTimeInterval(0.4)) }
    for level in frames { indicator.qaAdvanceWave(seconds: 1.0 / 60.0, level: level) }
    return imageView(glassComposite(indicator, view, wallpaper: wallpaper, scale: scale), scale: scale)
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

func pillAnimationFrames(wallpaper: ProofWallpaper) -> [CGImage] {
    let indicator = FloatingIndicator()
    let view = indicator.qaBuildSurface()
    let canvas = NSSize(width: 140, height: 42)
    var images: [CGImage] = []
    func run(_ seconds: Double, level: (Double) -> Float) {
        let steps = Int(seconds * 30)
        for step in 0..<steps {
            let t = Double(step) / 30
            indicator.qaAdvanceWave(seconds: 1.0 / 30.0, level: level(t))
            images.append(glassComposite(indicator, view, wallpaper: wallpaper, scale: 4, canvas: canvas))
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
                  finishTransitions: Bool = false, wallpaper: ProofWallpaper = .dark,
                  _ configure: @escaping (FloatingIndicator) -> Void) -> ProofShot {
    ProofShot(name: name, caption: caption,
              view: detachedSurface(configure, frames: frames, scale: scale,
                                    finishTransitions: finishTransitions, wallpaper: wallpaper),
              scale: scale)
}

private func speech(_ phase: TTSPlaybackPhase, _ message: String = "") -> TTSStatusSnapshot {
    TTSStatusSnapshot(phase: phase, message: message, currentTime: 2, duration: 9, hasAudio: true)
}

func pillProofShots() -> [ProofShot] {
    let recording: (FloatingIndicator) -> Void = { $0.setState(.recording) }
    let thinking: (FloatingIndicator) -> Void = { $0.setAgentActivity(.thinking) }
    return [
        shot("pill-rest", "At rest: three quiet pearl orbs on frosted dark glass", scale: 8) { _ in },
        shot("pill-rest-unread", "At rest with an unread reply: the middle orb glows golden amber", scale: 8) {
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
        shot("pill-drawing-frames", "Drawing while recording voice and frames", scale: 8, frames: settled(0.5)) {
            $0.setState(.handsFree)
            $0.setAnnotating(true)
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
        shot("pill-flash", "A one-line receipt for a new message", scale: 4, finishTransitions: true) {
            $0.flashMessage("pantrella · new message", seconds: 30)
        },
        shot("pill-flash-error", "A one-line error receipt", scale: 4, finishTransitions: true) {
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
        shot("pill-bright-rest", "Glass over a bright wallpaper: at rest", scale: 8, wallpaper: .bright) { _ in },
        shot("pill-bright-unread", "Glass over a bright wallpaper: unread, golden middle orb", scale: 8,
             wallpaper: .bright) { $0.setUnread(true) },
        shot("pill-bright-listening", "Glass over a bright wallpaper: dictating, mid-wave", scale: 8,
             frames: settled(0.35), wallpaper: .bright, recording),
        shot("pill-bright-recording-frames", "Glass over a bright wallpaper: drawing while recording voice and frames",
             scale: 8, frames: settled(0.5), wallpaper: .bright) {
            $0.setState(.handsFree)
            $0.setAnnotating(true)
            $0.setRecording(.voiceAndFrames(7))
        },
        shot("pill-bright-thinking", "Glass over a bright wallpaper: FLORA thinking", scale: 8,
             frames: settled(0, seconds: 1.3), wallpaper: .bright, thinking),
        shot("pill-bright-flash", "Glass over a bright wallpaper: a one-line receipt", scale: 4, finishTransitions: true,
             wallpaper: .bright) { $0.flashMessage("pantrella · new message", seconds: 30) },
        ProofShot(name: "strip-listening", caption: "Listening, 12 frames 1/12 s apart",
                  view: strip(recording, levels: speechLevels), scale: 4, padding: 12),
        ProofShot(name: "strip-thinking", caption: "Thinking, 12 frames 1/12 s apart",
                  view: strip(thinking, levels: { Array(repeating: 0, count: $0) }), scale: 4, padding: 12),
    ]
}
