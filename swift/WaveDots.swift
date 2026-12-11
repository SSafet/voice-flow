import Cocoa
import QuartzCore

enum WaveDotsMode: Equatable {
    case rest
    case listening
    case drawing
    case marking
    case thinking
    case speaking
    case paused
}

enum PillVisual {
    static func mode(state: AppState, annotating: Bool, agent: AgentActivity,
                     tts: TTSStatusSnapshot?) -> WaveDotsMode {
        switch state {
        case .recording, .handsFree: return annotating ? .drawing : .listening
        case .processing: return .thinking
        case .idle, .loading, .done: break
        }
        if annotating { return .marking }
        if agent != .idle { return .thinking }
        switch tts?.phase {
        case .playing: return .speaking
        case .generating: return .thinking
        case .ready where tts?.message == "Paused": return .paused
        default: return .rest
        }
    }

    static func unreadSessions(_ pushes: [String: [AppDelegate.SessionPush]]) -> [String] {
        pushes.compactMap { sessionId, queue -> (String, Date)? in
            let active = queue.filter { $0.done != true }
            guard active.contains(where: { !$0.seen || ($0.isAsk && $0.answer == nil) }),
                  let newest = active.last else { return nil }
            return (sessionId, newest.at)
        }
        .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        .map(\.0)
    }

    static func unread(pushes: [String: [AppDelegate.SessionPush]], assistantUnseen: Bool,
                       pendingAsk: Bool) -> Bool {
        assistantUnseen || pendingAsk || !unreadSessions(pushes).isEmpty
    }
}

struct WaveDotsStyle: Equatable {
    var size: CGSize
    var spacing: CGFloat
    var dotRadius: CGFloat
    var amplitude: CGFloat
    var lineWidth: CGFloat

    static let pillRest = WaveDotsStyle(size: CGSize(width: 40, height: 14), spacing: 8.5,
                                        dotRadius: 2.3, amplitude: 4.6, lineWidth: 1.25)
    static let pillActive = WaveDotsStyle(size: CGSize(width: 84, height: 30), spacing: 20,
                                          dotRadius: 3.6, amplitude: 10.5, lineWidth: 2.4)

    func blended(to other: WaveDotsStyle, by amount: CGFloat) -> WaveDotsStyle {
        let t = min(1, max(0, amount))
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        return WaveDotsStyle(size: CGSize(width: mix(size.width, other.size.width),
                                          height: mix(size.height, other.size.height)),
                             spacing: mix(spacing, other.spacing), dotRadius: mix(dotRadius, other.dotRadius),
                             amplitude: mix(amplitude, other.amplitude), lineWidth: mix(lineWidth, other.lineWidth))
    }
}

struct WaveDotsModel: Equatable {
    static let dotCount = 3
    static let attack: Float = 0.45
    static let release: Float = 0.09
    static let growRate: Float = 0.2

    private(set) var mode: WaveDotsMode = .rest
    private(set) var envelope: Float = 0
    private(set) var growth: Float = 0
    private(set) var phase: Double = 0
    var unread = false

    var isActive: Bool { ![.rest, .paused, .marking].contains(mode) }
    var animates: Bool { isActive || envelope > 0.001 || growth > 0.001 }

    mutating func setMode(_ next: WaveDotsMode) {
        mode = next
    }

    static func voiceGain(_ level: Float) -> Float {
        sqrt(min(1, max(0, level)))
    }

    func target(level: Float) -> Float {
        let voice = Self.voiceGain(level)
        switch mode {
        case .rest, .paused, .marking: return 0
        case .listening, .drawing: return 0.28 + 0.72 * voice
        case .speaking: return 0.34 + 0.6 * voice
        case .thinking: return 0.5
        }
    }

    var driftSpeed: Double {
        let lively = 0.75 + 0.9 * Double(envelope)
        switch mode {
        case .rest, .paused, .marking: return 0
        case .listening, .drawing: return 2.6 * lively
        case .speaking: return 2.2 * lively
        case .thinking: return 1.3
        }
    }

    mutating func step(dt: Double, level: Float) {
        let frames = Float(max(0, dt) * 60)
        let goal = target(level: level)
        let rate = goal > envelope ? Self.attack : Self.release
        envelope = goal + (envelope - goal) * pow(1 - rate, frames)
        if abs(envelope - goal) < 0.0005 { envelope = goal }
        let grown: Float = isActive ? 1 : 0
        growth = grown + (growth - grown) * pow(1 - Self.growRate, frames)
        if abs(growth - grown) < 0.001 { growth = grown }
        phase = (phase + driftSpeed * max(0, dt)).truncatingRemainder(dividingBy: 2 * .pi * 64)
    }

    static func dotCenters(in bounds: CGRect, spacing: CGFloat, height: CGFloat? = nil) -> [CGPoint] {
        let mid = CGPoint(x: bounds.midX, y: height.map { bounds.minY + $0 / 2 } ?? bounds.midY)
        return (0..<dotCount).map { CGPoint(x: mid.x + CGFloat($0 - 1) * spacing, y: mid.y) }
    }

    func curves(in bounds: CGRect, spacing: CGFloat, amplitude: CGFloat, height: CGFloat? = nil,
                samples: Int = 48) -> (CGPath, CGPath) {
        let centers = Self.dotCenters(in: bounds, spacing: spacing, height: height)
        let a = CGMutablePath(), b = CGMutablePath()
        guard let first = centers.first, let last = centers.last, samples > 1 else { return (a, b) }
        let span = last.x - first.x
        let lift = amplitude * CGFloat(envelope)
        for index in 0...samples {
            let t = CGFloat(index) / CGFloat(samples)
            let u = Double(t) * Double(Self.dotCount - 1)
            let primary = sin(.pi * u)
            let harmonic = sin(2 * .pi * u)
            let weaveA = primary * cos(phase) * 0.85 + harmonic * sin(phase * 0.7) * 0.35
            let weaveB = -primary * cos(phase + 0.9) * 0.85 + harmonic * cos(phase * 0.6) * 0.35
            let x = first.x + t * span
            let pa = CGPoint(x: x, y: first.y + lift * CGFloat(weaveA))
            let pb = CGPoint(x: x, y: first.y + lift * CGFloat(weaveB))
            if index == 0 { a.move(to: pa); b.move(to: pb) } else { a.addLine(to: pa); b.addLine(to: pb) }
        }
        return (a, b)
    }
}

/// Cached sprites for the energy-ball dots: a glowing corona and an orb with a
/// hot cream core. Each colour is drawn once at high resolution and scaled by
/// the layers, so 60 fps costs only frame and opacity changes.
enum EnergyOrb {
    static let core = NSColor(r: 255, g: 248, b: 232)
    static let pearl = NSColor(r: 236, g: 230, b: 220)
    /// A soft dark edge under an orb, so it keeps its outline where the clear
    /// glass lets a white page through. It vanishes on dark ground.
    static let shade: CGImage = {
        let c = rgb(Theme.bg)
        return sprite(pixels: 96, stops: [
            (0.0, c + [0.6]),
            (0.5, c + [0.6]),
            (0.72, c + [0.28]),
            (1.0, c + [0]),
        ])
    }()
    private static var bodies: [String: CGImage] = [:]
    private static var coronas: [String: CGImage] = [:]
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func body(_ color: NSColor) -> CGImage {
        let key = key(color)
        if let cached = bodies[key] { return cached }
        let c = rgb(color), w = rgb(core)
        func mix(_ t: CGFloat) -> [CGFloat] { (0..<3).map { w[$0] + (c[$0] - w[$0]) * t } }
        let image = sprite(pixels: 96, stops: [
            (0.0, w + [1]),
            (0.22, mix(0.35) + [1]),
            (0.58, c + [1]),
            (0.86, c.map { $0 * 0.82 } + [0.96]),
            (1.0, c.map { $0 * 0.7 } + [0]),
        ])
        bodies[key] = image
        return image
    }

    static func corona(_ color: NSColor) -> CGImage {
        let key = key(color)
        if let cached = coronas[key] { return cached }
        let c = rgb(color)
        let image = sprite(pixels: 160, stops: [
            (0.0, c + [0.75]),
            (0.3, c + [0.42]),
            (0.62, c + [0.12]),
            (1.0, c + [0]),
        ])
        coronas[key] = image
        return image
    }

    private static func key(_ color: NSColor) -> String { rgb(color).map { String(Int($0 * 255)) }.joined(separator: ",") }

    private static func rgb(_ color: NSColor) -> [CGFloat] {
        let c = color.usingColorSpace(.sRGB) ?? color
        return [c.redComponent, c.greenComponent, c.blueComponent]
    }

    private static func sprite(pixels: Int, stops: [(CGFloat, [CGFloat])]) -> CGImage {
        let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let gradient = CGGradient(colorSpace: space, colorComponents: stops.flatMap(\.1),
                                  locations: stops.map(\.0), count: stops.count)!
        let mid = CGPoint(x: CGFloat(pixels) / 2, y: CGFloat(pixels) / 2)
        context.drawRadialGradient(gradient, startCenter: mid, startRadius: 0, endCenter: mid,
                                   endRadius: CGFloat(pixels) / 2, options: [])
        return context.makeImage()!
    }
}

final class WaveDotsView: NSView {
    var style = WaveDotsStyle.pillRest { didSet { render() } }
    var activeStyle: WaveDotsStyle? { didSet { render() } }
    var levelProvider: (() -> Float)?
    var onRender: ((WaveDotsStyle) -> Void)?

    var currentStyle: WaveDotsStyle {
        activeStyle.map { style.blended(to: $0, by: CGFloat(model.growth)) } ?? style
    }

    private(set) var model = WaveDotsModel()
    /// Each wave line is four strokes on one path: a dark edge for light pages,
    /// a soft halo, the coloured line, and a thin hot filament.
    private let lineA = WaveStroke(), lineB = WaveStroke()
    private var dots: [CALayer] = []
    private var coronas: [CALayer] = []
    private var shades: [CALayer] = []
    private var timer: Timer?
    private var lastTick: CFTimeInterval = 0
    private var level: Float = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        func sublayer<L: CALayer>(_ made: L, _ name: String) -> L {
            made.name = name
            made.contentsScale = scale
            made.contentsGravity = .resize
            layer?.addSublayer(made)
            return made
        }
        for line in [lineA, lineB] { line.shade = sublayer(line.shade, "wave-shade") }
        shades = (0..<WaveDotsModel.dotCount).map { _ in sublayer(CALayer(), "orb-shade") }
        shades.forEach { $0.contents = EnergyOrb.shade }
        for line in [lineA, lineB] { line.halo = sublayer(line.halo, "wave-halo") }
        coronas = (0..<WaveDotsModel.dotCount).map { _ in sublayer(CALayer(), "orb-corona") }
        for line in [lineA, lineB] { line.body = sublayer(line.body, "wave") }
        for line in [lineA, lineB] { line.core = sublayer(line.core, "wave-core") }
        dots = (0..<WaveDotsModel.dotCount).map { _ in sublayer(CALayer(), "orb") }
        render()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { timer?.invalidate() }

    var mode: WaveDotsMode {
        get { model.mode }
        set {
            guard newValue != model.mode else { return }
            model.setMode(newValue)
            updateTimer()
            render()
        }
    }

    var unread: Bool {
        get { model.unread }
        set { model.unread = newValue; render() }
    }

    func setLevel(_ value: Float) { level = min(1, max(0, value)) }

    func advance(by dt: Double, level: Float) {
        model.step(dt: dt, level: level)
        render()
    }

    override func layout() {
        super.layout()
        render()
    }

    override var isHidden: Bool {
        didSet { updateTimer() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTimer()
    }

    private func updateTimer() {
        let wanted = window != nil && !isHidden && model.animates
        if wanted, timer == nil {
            lastTick = CACurrentMediaTime()
            let tick = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(tick, forMode: .common)
            timer = tick
        } else if !wanted {
            timer?.invalidate()
            timer = nil
        }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(0.1, now - lastTick)
        lastTick = now
        let current = levelProvider?() ?? level
        model.step(dt: dt, level: current)
        render()
        if !model.animates { updateTimer() }
    }

    /// Orb colours and how brightly each glows: quiet pearl at rest, a golden
    /// middle orb for an unread reply, incandescent amber or coral while active.
    private var palette: (dot: NSColor, line: NSColor, accentDot: NSColor, glow: CGFloat, accentGlow: CGFloat,
                          body: Float) {
        switch model.mode {
        case .rest:
            return (EnergyOrb.pearl, Theme.accent, model.unread ? Theme.accent : EnergyOrb.pearl,
                    0.22, model.unread ? 0.85 : 0.22, 0.85)
        case .paused:
            return (Theme.accent, Theme.accent, Theme.accent, 0.3, 0.3, 0.6)
        case .listening:
            return (Theme.accent, Theme.coral, Theme.accent, 0.55, 0.55, 1)
        case .drawing:
            return (Theme.coral, Theme.coral, Theme.coral, 0.55, 0.55, 1)
        case .marking:
            return (Theme.coral, Theme.coral, Theme.coral, 0.4, 0.4, 0.95)
        case .thinking, .speaking:
            return (Theme.accent, Theme.accent, Theme.accent, 0.55, 0.55, 1)
        }
    }

    private func render() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let colors = palette
        let look = currentStyle
        let energy = CGFloat(model.envelope)
        let anchor: CGFloat? = activeStyle == nil ? nil : look.size.height
        let centers = WaveDotsModel.dotCenters(in: bounds, spacing: look.spacing, height: anchor)
        let radius = look.dotRadius * (1 + 0.1 * energy)
        let reach = radius * (2.1 + 0.9 * energy)
        let edge = radius * 1.65
        for index in dots.indices {
            let center = centers[index]
            let color = index == 1 ? colors.accentDot : colors.dot
            let dot = dots[index], corona = coronas[index]
            shades[index].frame = CGRect(x: center.x - edge, y: center.y - edge, width: edge * 2, height: edge * 2)
            dot.frame = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            dot.contents = EnergyOrb.body(color)
            dot.opacity = colors.body
            corona.frame = CGRect(x: center.x - reach, y: center.y - reach, width: reach * 2, height: reach * 2)
            corona.contents = EnergyOrb.corona(color)
            corona.opacity = Float(min(1, (index == 1 ? colors.accentGlow : colors.glow) + 0.45 * energy))
        }
        let (a, b) = model.curves(in: bounds, spacing: look.spacing, amplitude: look.amplitude, height: anchor)
        let visible = min(1, energy * 5)
        lineA.draw(a, width: look.lineWidth, color: colors.line, opacity: visible)
        lineB.draw(b, width: look.lineWidth * 0.85, color: colors.line.withAlphaComponent(0.7), opacity: visible)
        CATransaction.commit()
        onRender?(look)
    }
}

private final class WaveStroke {
    var shade = CAShapeLayer()
    var halo = CAShapeLayer()
    var body = CAShapeLayer()
    var core = CAShapeLayer()

    init() {
        for line in [shade, halo, body, core] {
            line.fillColor = nil
            line.lineCap = .round
            line.lineJoin = .round
        }
    }

    func draw(_ path: CGPath, width: CGFloat, color: NSColor, opacity: CGFloat) {
        shade.path = path
        halo.path = path
        body.path = path
        core.path = path
        shade.lineWidth = width + 1.5
        halo.lineWidth = width * 2.4
        body.lineWidth = width
        core.lineWidth = max(0.6, width * 0.38)
        shade.strokeColor = Theme.bg.withAlphaComponent(0.45).cgColor
        halo.strokeColor = color.withAlphaComponent(color.alphaComponent * 0.2).cgColor
        body.strokeColor = color.cgColor
        core.strokeColor = EnergyOrb.core.withAlphaComponent(0.85 * color.alphaComponent).cgColor
        shade.opacity = Float(opacity)
        halo.opacity = Float(opacity)
        body.opacity = Float(opacity)
        core.opacity = Float(opacity)
    }
}
