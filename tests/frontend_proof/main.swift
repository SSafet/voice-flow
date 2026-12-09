import Cocoa

guard VoiceFlowPaths.shared.isIsolated else {
    fputs("frontend_proof needs VOICE_FLOW_CONFIG_ROOT set to an isolated directory\n", stderr)
    exit(2)
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first
    ?? FileManager.default.temporaryDirectory.appendingPathComponent("voice-flow-frontend-proof").path)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

var shots: [ProofShot] = []
shots += pillProofShots()
shots += readerProofShots()
shots += panelProofShots()
shots += toolbarProofShots()

var manifest: [[String: String]] = []
for shot in shots {
    let url = try ProofRenderer.render(shot, into: output)
    manifest.append(["name": shot.name, "file": url.lastPathComponent, "caption": shot.caption])
    print("rendered \(url.path)")
}
for wallpaper in [ProofWallpaper.dark, .bright] {
    let name = wallpaper == .dark ? "pill-talking" : "pill-talking-bright"
    let gifURL = output.appendingPathComponent("\(name).gif")
    let frames = pillAnimationFrames(wallpaper: wallpaper)
    let gif = CGImageDestinationCreateWithURL(gifURL as CFURL, "com.compuserve.gif" as CFString, frames.count, nil)!
    CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    for frame in frames {
        CGImageDestinationAddImage(gif, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / 30.0]] as CFDictionary)
    }
    guard CGImageDestinationFinalize(gif) else { fatalError("pill GIF did not encode") }
    manifest.append(["name": name, "file": gifURL.lastPathComponent,
                     "caption": "Glass pill over a \(wallpaper.rawValue) wallpaper: rest, dictating with a natural voice, FLORA thinking, back to rest"])
    print("rendered \(gifURL.path)")
}
let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
try data.write(to: output.appendingPathComponent("manifest.json"))
print("frontend_proof: \(shots.count) shots in \(output.path)")
