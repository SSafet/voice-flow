import Cocoa

func readerProofShots() -> [ProofShot] {
    let story: [[String]] = [
        ["The night ferry leaves the north pier at nine.",
         "Tickets are sold on board, and the café stays open until the last crossing.",
         "Bring a jacket, because the upper deck catches the wind."],
        ["On the far side, the harbour road climbs past the old lighthouse.",
         "The bakery at the top opens at six and sells out of rye bread by eight.",
         "If you miss it, the market hall has coffee and a few warm rolls."],
        ["The return ferry runs every forty minutes.",
         "The last one leaves at eleven, so check the board before you settle in."],
    ]
    let long: [[String]] = stride(from: 1, through: 30, by: 3).map { start in
        (start..<start + 3).map { "Step \($0) of the checklist moves one more box from the hallway to the van." }
    }

    func reader(_ paragraphs: [[String]], current: Int, title: String = "FLORA",
                playback: WaveDotsMode = .speaking, speed: Double = 1.1, level: Float = 0.6,
                prepare: (ReaderView) -> Void = { _ in }) -> NSView {
        let view = ReaderView(frame: .zero)
        let host = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 600, height: 400),
                            styleMask: [.borderless], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        host.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        host.contentView?.addSubview(view)
        view.apply(ReaderState(reading: 1, title: title, paragraphs: paragraphs, current: current,
                               playback: playback, speed: speed))
        prepare(view)
        for _ in 0..<48 { view.dots.advance(by: 1.0 / 60.0, level: level) }
        view.removeFromSuperview()
        return view
    }

    func settle(_ seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func scrollByHand(_ view: ReaderView, pixels: Int32) {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                            wheel1: pixels, wheel2: 0, wheel3: 0)!
        view.scrollView.scrollWheel(with: NSEvent(cgEvent: event)!)
        view.scrollView.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(-pixels)))
        view.scrollView.reflectScrolledClipView(view.scrollView.contentView)
        settle(0.6)
    }

    return [
        ProofShot(name: "reader-start", caption: "Reading starts: first sentence bright, the rest dim",
                  view: reader(story, current: 0)),
        ProofShot(name: "reader-mid", caption: "Mid-text: the spoken sentence auto-scrolled into view",
                  view: reader(story, current: 4)),
        ProofShot(name: "reader-browsing", caption: "Browsing after a manual scroll: Current returns to the voice",
                  view: reader(long, current: 1) { view in
                      view.apply(ReaderState(reading: 1, title: "FLORA", paragraphs: long, current: 2,
                                             playback: .speaking, speed: 1.1))
                      scrollByHand(view, pixels: -520)
                  }),
        ProofShot(name: "reader-paused", caption: "Paused: Resume, quiet dots, text stays",
                  view: reader(story, current: 3, playback: .paused, level: 0)),
        ProofShot(name: "reader-short", caption: "A short two-sentence read",
                  view: reader([["Selected text is read aloud from here.", "That is all of it."]],
                               current: 1, title: "Read aloud", speed: 1.0)),
        ProofShot(name: "reader-long", caption: "A long 30-sentence read near the end",
                  view: reader(long, current: 27, title: "Read aloud", playback: .thinking, speed: 1.4, level: 0)),
    ]
}
