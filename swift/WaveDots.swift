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

    static let pillRest = WaveDotsStyle(size: CGSize(width: 52, height: 18), spacing: 11,
                                        dotRadius: 3, amplitude: 6, lineWidth: 1.6)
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

final class WaveDotsView: NSView {
    var style = WaveDotsStyle.pillRest { didSet { render() } }
    var activeStyle: WaveDotsStyle? { didSet { render() } }
    var levelProvider: (() -> Float)?
    var onRender: ((WaveDotsStyle) -> Void)?

    var currentStyle: WaveDotsStyle {
        activeStyle.map { style.blended(to: $0, by: CGFloat(model.growth)) } ?? style
    }

    private(set) var model = WaveDotsModel()
    private let lineA = CAShapeLayer()
    private let lineB = CAShapeLayer()
    private var dots: [CALayer] = []
    private var timer: Timer?
    private var lastTick: CFTimeInterval = 0
    private var level: Float = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        for line in [lineA, lineB] {
            line.fillColor = nil
            line.lineCap = .round
            line.lineJoin = .round
            layer?.addSublayer(line)
        }
        dots = (0..<WaveDotsModel.dotCount).map { _ in
            let dot = CALayer()
            layer?.addSublayer(dot)
            return dot
        }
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

    private var palette: (dot: NSColor, line: NSColor, accentDot: NSColor) {
        switch model.mode {
        case .rest:
            return (Theme.dotRest, Theme.accent, model.unread ? Theme.accent : Theme.dotRest)
        case .paused:
            return (Theme.accent.withAlphaComponent(0.55), Theme.accent, Theme.accent.withAlphaComponent(0.55))
        case .listening:
            return (Theme.accent, Theme.coral, Theme.accent)
        case .drawing, .marking:
            return (Theme.coral, Theme.coral, Theme.coral)
        case .thinking, .speaking:
            return (Theme.accent, Theme.accent, Theme.accent)
        }
    }

    private func render() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let colors = palette
        let look = currentStyle
        let anchor: CGFloat? = activeStyle == nil ? nil : look.size.height
        let centers = WaveDotsModel.dotCenters(in: bounds, spacing: look.spacing, height: anchor)
        let radius = look.dotRadius * (1 + 0.1 * CGFloat(model.envelope))
        for (index, dot) in dots.enumerated() {
            let center = centers[index]
            dot.frame = CGRect(x: center.x - radius, y: center.y - radius,
                               width: radius * 2, height: radius * 2)
            dot.cornerRadius = radius
            dot.backgroundColor = (index == 1 ? colors.accentDot : colors.dot).cgColor
        }
        let (a, b) = model.curves(in: bounds, spacing: look.spacing, amplitude: look.amplitude, height: anchor)
        lineA.path = a
        lineB.path = b
        lineA.lineWidth = look.lineWidth
        lineB.lineWidth = look.lineWidth * 0.85
        lineA.strokeColor = colors.line.cgColor
        lineB.strokeColor = colors.line.withAlphaComponent(0.7).cgColor
        let opacity = Float(min(1, model.envelope * 5))
        lineA.opacity = opacity
        lineB.opacity = opacity
        CATransaction.commit()
        onRender?(look)
    }
}
