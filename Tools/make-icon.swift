import AppKit

let size: CGFloat = 1024
let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let gctx = NSGraphicsContext(bitmapImageRep: rep) else { exit(1) }
let ctx = gctx.cgContext
let space = CGColorSpace(name: CGColorSpace.sRGB)!

// Quadrado arredondado no grid de ícones do macOS: 824 px com margem de 100 px.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
ctx.addPath(tilePath)
ctx.setFillColor(color(0x0B1020))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()
let background = CGGradient(colorsSpace: space,
                            colors: [color(0x2A3A66), color(0x121A33), color(0x080C18)] as CFArray,
                            locations: [0, 0.55, 1])!
ctx.drawLinearGradient(background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
let glow = CGGradient(colorsSpace: space,
                      colors: [color(0x2DD4BF, 0.28), color(0x2DD4BF, 0)] as CFArray,
                      locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 512), startRadius: 0,
                       endCenter: CGPoint(x: 512, y: 512), endRadius: 420, options: [])
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath)
ctx.setStrokeColor(color(0xFFFFFF, 0.10))
ctx.setLineWidth(4)
ctx.strokePath()
ctx.restoreGState()

let chip = CGRect(x: 302, y: 302, width: 420, height: 420)
let chipPath = CGPath(roundedRect: chip, cornerWidth: 64, cornerHeight: 64, transform: nil)
let ink = color(0xD9E1F7)

ctx.saveGState()
ctx.setLineCap(.round)
ctx.setLineWidth(26)
ctx.setStrokeColor(ink)
let pinLength: CGFloat = 62
for o: CGFloat in [-123, -41, 41, 123] {
    ctx.move(to: CGPoint(x: 512 + o, y: chip.maxY + 14)); ctx.addLine(to: CGPoint(x: 512 + o, y: chip.maxY + pinLength))
    ctx.move(to: CGPoint(x: 512 + o, y: chip.minY - 14)); ctx.addLine(to: CGPoint(x: 512 + o, y: chip.minY - pinLength))
    ctx.move(to: CGPoint(x: chip.minX - 14, y: 512 + o)); ctx.addLine(to: CGPoint(x: chip.minX - pinLength, y: 512 + o))
    ctx.move(to: CGPoint(x: chip.maxX + 14, y: 512 + o)); ctx.addLine(to: CGPoint(x: chip.maxX + pinLength, y: 512 + o))
}
ctx.strokePath()

ctx.addPath(chipPath)
ctx.setFillColor(color(0xFFFFFF, 0.06))
ctx.fillPath()
ctx.addPath(chipPath)
ctx.setLineWidth(26)
ctx.strokePath()
ctx.restoreGState()

let pulse = CGMutablePath()
pulse.addLines(between: [
    CGPoint(x: 350, y: 500), CGPoint(x: 430, y: 500), CGPoint(x: 462, y: 560),
    CGPoint(x: 505, y: 396), CGPoint(x: 552, y: 628), CGPoint(x: 590, y: 470),
    CGPoint(x: 614, y: 500), CGPoint(x: 674, y: 500),
])

ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 36, color: color(0x2DD4BF, 0.9))
ctx.addPath(pulse)
ctx.setLineWidth(30)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.setStrokeColor(color(0x2DD4BF))
ctx.strokePath()
ctx.restoreGState()

let pulseGradient = CGGradient(colorsSpace: space,
                               colors: [color(0x34D399), color(0x22D3EE)] as CFArray,
                               locations: [0, 1])!
ctx.saveGState()
ctx.addPath(pulse)
ctx.setLineWidth(30)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.replacePathWithStrokedPath()
ctx.clip()
ctx.drawLinearGradient(pulseGradient, start: CGPoint(x: 350, y: 512), end: CGPoint(x: 674, y: 512), options: [])
ctx.restoreGState()

gctx.flushGraphics()
guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: output))
print("gerado \(output)")
