import Cocoa

func pillProofShots() -> [ProofShot] {
    func dots(_ mode: WaveDotsMode, level: Float, unread: Bool = false, seconds: Double = 0.8) -> NSView {
        let pill = NSView(frame: NSRect(x: 0, y: 0, width: 52, height: 18))
        pill.wantsLayer = true
        pill.layer?.backgroundColor = Theme.bg.cgColor
        pill.layer?.cornerRadius = 9
        pill.layer?.borderWidth = 1
        pill.layer?.borderColor = Theme.border.cgColor
        let wave = WaveDotsView(frame: pill.bounds)
        wave.mode = mode
        wave.unread = unread
        for _ in 0..<Int(seconds * 60) { wave.advance(by: 1.0 / 60.0, level: level) }
        pill.addSubview(wave)
        return pill
    }
    return [
        ProofShot(name: "wave-rest", caption: "At rest: three quiet dots", view: dots(.rest, level: 0), scale: 8),
        ProofShot(name: "wave-rest-unread", caption: "At rest with an unread FLORA reply", view: dots(.rest, level: 0, unread: true), scale: 8),
        ProofShot(name: "wave-listening", caption: "Dictating", view: dots(.listening, level: 0.7), scale: 8),
        ProofShot(name: "wave-thinking", caption: "FLORA thinking", view: dots(.thinking, level: 0, seconds: 1.3), scale: 8),
    ]
}
