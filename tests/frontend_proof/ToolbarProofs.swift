import Cocoa

private func toolbarShot(_ name: String, _ caption: String, badge: String?, stoppable: Bool = true) -> ProofShot {
    let toolbar = AnnotationToolbar()
    toolbar.recordShortcutLabel = "⌃⇧2"
    toolbar.prepare()
    toolbar.setRecording(badge: badge, stoppable: stoppable)
    let content = toolbar.contentView!
    content.removeFromSuperview()
    retainedToolbars.append(toolbar)
    return ProofShot(name: name, caption: caption, view: content, scale: 3)
}

private var retainedToolbars: [AnnotationToolbar] = []

func toolbarProofShots() -> [ProofShot] {
    [
        toolbarShot("toolbar-record-idle", "Draw toolbar: Record voice + frames is one click away", badge: nil),
        toolbarShot("toolbar-recording-frames", "Draw toolbar while recording: live frame count, click to stop and send",
                    badge: RecordingStatus.voiceAndFrames(5).badge),
        toolbarShot("toolbar-recording-voice", "Draw toolbar while Dictate is held: the voice is recording",
                    badge: RecordingStatus.voice.badge, stoppable: false),
    ]
}
