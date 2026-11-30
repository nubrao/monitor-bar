import AppKit
import SwiftUI

@MainActor
enum Preview {
    static func render(to dir: String) {
        _ = NSApplication.shared
        let model = Model()
        model.tickSystem()
        Thread.sleep(forTimeInterval: 1)
        model.tickSystem()
        model.loadOnce()
        model.selectedID = model.rows.first?.id

        let s = model.system
        let label = StatusLabel.image(cpu: s.cpu, mem: s.memPercent, alert: true)
        writeLabel(label, background: NSColor(white: 0.12, alpha: 1), tint: .white, to: "\(dir)/label-escuro.png")
        writeLabel(label, background: NSColor(white: 0.93, alpha: 1), tint: .black, to: "\(dir)/label-claro.png")

        for (name, appearance) in [("popover-escuro", NSAppearance.Name.darkAqua), ("popover-claro", .aqua)] {
            let host = NSHostingView(rootView: PopoverView(model: model).background(Color(nsColor: .windowBackgroundColor)))
            host.appearance = NSAppearance(named: appearance)
            host.frame = NSRect(x: 0, y: 0, width: 440, height: 640)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.backgroundColor = .windowBackgroundColor
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
            }
        }
    }

    private static func writeLabel(_ img: NSImage, background: NSColor, tint: NSColor, to path: String) {
        let scale: CGFloat = 3
        let size = NSSize(width: img.size.width + 24, height: 26)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size
        let tinted = NSImage(size: img.size, flipped: false) { rect in
            img.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        background.setFill()
        NSRect(origin: .zero, size: size).fill()
        tinted.draw(in: NSRect(x: 12, y: (size.height - img.size.height) / 2, width: img.size.width, height: img.size.height))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
