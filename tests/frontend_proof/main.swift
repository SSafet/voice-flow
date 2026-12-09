import Cocoa

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first
    ?? FileManager.default.temporaryDirectory.appendingPathComponent("voice-flow-frontend-proof").path)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

var shots: [ProofShot] = []
shots += pillProofShots()
shots += readerProofShots()
shots += panelProofShots()

var manifest: [[String: String]] = []
for shot in shots {
    let url = try ProofRenderer.render(shot, into: output)
    manifest.append(["name": shot.name, "file": url.lastPathComponent, "caption": shot.caption])
    print("rendered \(url.path)")
}
let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
try data.write(to: output.appendingPathComponent("manifest.json"))
print("frontend_proof: \(shots.count) shots in \(output.path)")
