import Cocoa

struct ProofShot {
    let name: String
    let caption: String
    let view: NSView
    var scale: CGFloat = 2
    var padding: CGFloat = 24
}

enum ProofRenderer {
    static let ground = NSColor(hex: "#1B1D22")

    static func render(_ shot: ProofShot, into directory: URL) throws -> URL {
        let view = shot.view
        view.wantsLayer = true
        let host = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: view.bounds.width, height: view.bounds.height),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.contentView = view
        defer { host.contentView = nil }
        CATransaction.flush()
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        view.display()
        let size = NSSize(width: view.bounds.width + shot.padding * 2,
                          height: view.bounds.height + shot.padding * 2)
        let pixelsWide = Int(size.width * shot.scale), pixelsHigh = Int(size.height * shot.scale)
        guard let context = CGContext(data: nil, width: pixelsWide, height: pixelsHigh, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let layer = view.layer else {
            throw NSError(domain: "proof", code: 1, userInfo: [NSLocalizedDescriptionKey: "no layer for \(shot.name)"])
        }
        context.scaleBy(x: shot.scale, y: shot.scale)
        context.setFillColor(ground.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
        context.translateBy(x: shot.padding, y: shot.padding)
        if view.isFlipped || layer.isGeometryFlipped {
            context.translateBy(x: 0, y: view.bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        layer.render(in: context)
        guard let image = context.makeImage() else {
            throw NSError(domain: "proof", code: 2, userInfo: [NSLocalizedDescriptionKey: "no image for \(shot.name)"])
        }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "proof", code: 3, userInfo: [NSLocalizedDescriptionKey: "no png for \(shot.name)"])
        }
        let url = directory.appendingPathComponent("\(shot.name).png")
        try data.write(to: url)
        return url
    }
}
