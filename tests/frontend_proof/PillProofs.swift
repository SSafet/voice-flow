import Cocoa
import Metal
import QuartzCore

/// What lies behind the pill, so the glass reads against a dark desktop, a
/// bright, colourful one, and black and white pages of text.
enum ProofWallpaper: String {
    case dark, bright, blackPage, whitePage

    func image(size: NSSize, scale: CGFloat) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: scale, y: scale)
        if self == .blackPage || self == .whitePage {
            drawPage(in: context, size: size)
            return context.makeImage()!
        }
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
        case .blackPage, .whitePage: fatalError("pages are drawn by drawPage")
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

    private func drawPage(in context: CGContext, size: NSSize) {
        context.setFillColor(self == .blackPage ? .black : .white)
        context.fill(CGRect(origin: .zero, size: size))
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.current = previous }
        let ink = self == .blackPage ? NSColor(white: 0.92, alpha: 1) : NSColor(white: 0.12, alpha: 1)
        let lines = ["The harbour lights came on one by one and the ferry",
                     "turned slowly towards the quay while gulls followed",
                     "the last fishing boats home under a pale green sky,",
                     "and somebody on the pier waved at nobody at all"]
        let leading: CGFloat = 17
        for (index, line) in lines.enumerated() {
            let text = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 13),
                                                                     .foregroundColor: ink])
            text.draw(at: CGPoint(x: (size.width - text.size().width) / 2, y: 2 + CGFloat(index) * leading))
        }
    }
}

/// Renders the real pill, its real `NSVisualEffectView` layers included, over
/// a page with Core Animation's own renderer. On screen the window server
/// blurs the windows behind the pill; offscreen there are none, so the
/// material's backdrop is told to sample the page layer under it instead.
/// That switch is the only simulated part: the blur, the material's colours,
/// the fade and the tint are the ones the app ships.
func glassComposite(_ view: NSView, wallpaper: ProofWallpaper,
                    scale: CGFloat, canvas: NSSize? = nil, margin: CGFloat = 14) -> CGImage {
    view.layoutSubtreeIfNeeded()
    view.display()
    CATransaction.flush()
    let size = canvas ?? NSSize(width: view.bounds.width + margin * 2, height: view.bounds.height + margin * 2)
    let offset = CGPoint(x: ((size.width - view.bounds.width) / 2).rounded(),
                         y: canvas == nil ? margin : 6)
    let surface = view.layer!
    let home = surface.superlayer, frame = surface.frame
    func settle(_ layer: CALayer) {
        layer.removeAllAnimations()
        if NSStringFromClass(type(of: layer)).contains("Backdrop") {
            layer.setValue(false, forKey: "windowServerAware")
        }
        layer.sublayers?.forEach(settle)
    }
    let root = CALayer(), stage = CALayer(), page = CALayer()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    settle(surface)
    surface.removeFromSuperlayer()
    root.frame = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
    for layer in [stage, page] {
        layer.anchorPoint = .zero
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.position = .zero
    }
    stage.transform = CATransform3DMakeScale(scale, scale, 1)
    page.contents = wallpaper.image(size: size, scale: scale)
    surface.frame.origin = offset
    root.addSublayer(stage)
    stage.addSublayer(page)
    stage.addSublayer(surface)
    CATransaction.commit()
    defer {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.removeFromSuperlayer()
        surface.frame = frame
        home?.addSublayer(surface)
        CATransaction.commit()
    }
    return coreAnimationImage(root)
}

private let proofDevice = MTLCreateSystemDefaultDevice()!
private let proofQueue = proofDevice.makeCommandQueue()!

private func coreAnimationImage(_ root: CALayer) -> CGImage {
    let width = Int(root.bounds.width), height = Int(root.bounds.height), rowBytes = width * 4
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height,
                                                              mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    let texture = proofDevice.makeTexture(descriptor: descriptor)!
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let renderer = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: space,
                                                             kCARendererMetalCommandQueue: proofQueue])
    renderer.layer = root
    renderer.bounds = root.bounds
    CATransaction.flush()
    renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
    renderer.addUpdate(renderer.bounds)
    renderer.render()
    renderer.endFrame()
    renderer.layer = nil
    let fence = proofQueue.makeCommandBuffer()!
    fence.commit()
    fence.waitUntilCompleted()
    var pixels = [UInt8](repeating: 0, count: rowBytes * height)
    texture.getBytes(&pixels, bytesPerRow: rowBytes, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    // The texture's first row is the bottom of the layer tree.
    let rows = stride(from: 0, to: pixels.count, by: rowBytes).reversed().flatMap { pixels[$0..<$0 + rowBytes] }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                   space: space,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                            | CGBitmapInfo.byteOrder32Little.rawValue),
                   provider: CGDataProvider(data: Data(rows) as CFData)!, decode: nil, shouldInterpolate: true,
                   intent: .defaultIntent)!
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
                             wallpaper: ProofWallpaper = .dark, canvas: NSSize? = nil) -> NSView {
    let indicator = FloatingIndicator()
    let view = indicator.qaBuildSurface()
    configure(indicator)
    if finishTransitions { RunLoop.current.run(until: Date().addingTimeInterval(0.4)) }
    for level in frames { indicator.qaAdvanceWave(seconds: 1.0 / 60.0, level: level) }
    return imageView(glassComposite(view, wallpaper: wallpaper, scale: scale, canvas: canvas), scale: scale)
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
            images.append(glassComposite(view, wallpaper: wallpaper, scale: 4, canvas: canvas))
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
                  finishTransitions: Bool = false, wallpaper: ProofWallpaper = .dark, canvas: NSSize? = nil,
                  _ configure: @escaping (FloatingIndicator) -> Void) -> ProofShot {
    ProofShot(name: name, caption: caption,
              view: detachedSurface(configure, frames: frames, scale: scale,
                                    finishTransitions: finishTransitions, wallpaper: wallpaper, canvas: canvas),
              scale: scale)
}

private func speech(_ phase: TTSPlaybackPhase, _ message: String = "") -> TTSStatusSnapshot {
    TTSStatusSnapshot(phase: phase, message: message, currentTime: 2, duration: 9, hasAudio: true)
}

/// The pill over black and white pages of text, on one canvas size, so the
/// glass can be judged by how well the words behind it read.
private func pageShots() -> [ProofShot] {
    [(ProofWallpaper.blackPage, "black"), (.whitePage, "white")].flatMap { page, name in
        [
            shot("pill-page-\(name)-rest", "Over a \(name) page: at rest", scale: 8, wallpaper: page,
                 canvas: pageCanvas) { _ in },
            shot("pill-page-\(name)-unread", "Over a \(name) page: unread", scale: 8, wallpaper: page,
                 canvas: pageCanvas) { $0.setUnread(true) },
            shot("pill-page-\(name)-marking", "Over a \(name) page: draw mode, nothing recording", scale: 8,
                 wallpaper: page, canvas: pageCanvas) { $0.setAnnotating(true) },
            shot("pill-page-\(name)-watcher", "Over a \(name) page: the watcher records", scale: 8,
                 wallpaper: page, canvas: pageCanvas) { $0.setWatcherActive(true) },
            shot("pill-page-\(name)-active", "Over a \(name) page: dictating", scale: 8, frames: settled(0.35),
                 wallpaper: page, canvas: pageCanvas) { $0.setState(.recording) },
            shot("pill-page-\(name)-frames", "Over a \(name) page: dictating with 12 frames", scale: 8,
                 frames: settled(0.35), wallpaper: page, canvas: pageCanvas) {
                $0.setState(.handsFree)
                $0.setRecording(.voiceAndFrames(12))
            },
            shot("pill-page-\(name)-frames-120", "Over a \(name) page: dictating with 120 frames", scale: 8,
                 frames: settled(0.35), wallpaper: page, canvas: pageCanvas) {
                $0.setState(.handsFree)
                $0.setRecording(.voiceAndFrames(120))
            },
            shot("pill-page-\(name)-flash", "Over a \(name) page: a one-line receipt", scale: 8,
                 finishTransitions: true, wallpaper: page, canvas: pageCanvas) {
                $0.flashMessage("project · new message", seconds: 30)
            },
            shot("pill-page-\(name)-flash-error", "Over a \(name) page: an error receipt", scale: 8,
                 finishTransitions: true, wallpaper: page, canvas: pageCanvas) {
                $0.flashMessage("FLORA · error", seconds: 30, isError: true)
            },
        ]
    }
}

private let pageCanvas = NSSize(width: 190, height: 46)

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
    ] + pageShots() + [
        ProofShot(name: "strip-listening", caption: "Listening, 12 frames 1/12 s apart",
                  view: strip(recording, levels: speechLevels), scale: 4, padding: 12),
        ProofShot(name: "strip-thinking", caption: "Thinking, 12 frames 1/12 s apart",
                  view: strip(thinking, levels: { Array(repeating: 0, count: $0) }), scale: 4, padding: 12),
    ]
}
