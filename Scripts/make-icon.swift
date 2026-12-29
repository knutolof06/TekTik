// TekTık uygulama simgesini çizer ve bir .iconset klasörüne yazar.
// Kullanım: swift Scripts/make-icon.swift <çıktı.iconset>
import AppKit

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

func roundedRect(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// 1024×1024 tasarım uzayında çizer (başlangıç sol alt).
func drawIcon(in ctx: CGContext) {
    let space = CGColorSpaceCreateDeviceRGB()

    // Zemin: yuvarlatılmış kare + derinlik gölgesi
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    let platePath = roundedRect(plate, 186)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.32))
    ctx.addPath(platePath)
    ctx.setFillColor(color(0x3A2BD9))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(platePath)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: space,
                              colors: [color(0x6AA6FF), color(0x4C5BF0), color(0x3B1FC4)] as CFArray,
                              locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 240, y: 924), end: CGPoint(x: 800, y: 100), options: [])
    // Üstte yumuşak ışık
    let glow = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.28), color(0xFFFFFF, 0)] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 330, y: 900), startRadius: 0,
                           endCenter: CGPoint(x: 330, y: 900), endRadius: 560, options: [])
    ctx.restoreGState()

    // Arkadaki (pasif) pencere
    let back = CGRect(x: 196, y: 500, width: 430, height: 290)
    ctx.saveGState()
    ctx.addPath(roundedRect(back, 44))
    ctx.setFillColor(color(0xFFFFFF, 0.26))
    ctx.fillPath()
    ctx.addPath(roundedRect(back.insetBy(dx: 3, dy: 3), 41))
    ctx.setStrokeColor(color(0xFFFFFF, 0.55))
    ctx.setLineWidth(6)
    ctx.strokePath()
    for index in 0..<3 {
        ctx.setFillColor(color(0xFFFFFF, 0.6))
        ctx.fillEllipse(in: CGRect(x: back.minX + 40 + CGFloat(index) * 44, y: back.maxY - 66, width: 26, height: 26))
    }
    ctx.restoreGState()

    // Öndeki (etkinleşen) pencere
    let front = CGRect(x: 318, y: 296, width: 500, height: 372)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 44, color: color(0x10085A, 0.55))
    ctx.addPath(roundedRect(front, 54))
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(roundedRect(front, 54))
    ctx.clip()
    ctx.setFillColor(color(0xE9ECFF))
    ctx.fill(CGRect(x: front.minX, y: front.maxY - 84, width: front.width, height: 84))
    let dots: [UInt32] = [0xFF5F57, 0xFEBC2E, 0x28C840]
    for (index, hex) in dots.enumerated() {
        ctx.setFillColor(color(hex))
        ctx.fillEllipse(in: CGRect(x: front.minX + 42 + CGFloat(index) * 48, y: front.maxY - 58, width: 30, height: 30))
    }
    // İçerik satırları
    ctx.setFillColor(color(0xD7DBF5))
    ctx.addPath(roundedRect(CGRect(x: front.minX + 46, y: front.maxY - 150, width: 300, height: 24), 12))
    ctx.fillPath()
    ctx.addPath(roundedRect(CGRect(x: front.minX + 46, y: front.maxY - 196, width: 210, height: 24), 12))
    ctx.fillPath()
    ctx.restoreGState()

    // Tıklanan düğme
    let button = CGRect(x: front.minX + 46, y: front.minY + 52, width: 250, height: 84)
    ctx.saveGState()
    ctx.addPath(roundedRect(button, 42))
    ctx.clip()
    let buttonGradient = CGGradient(colorsSpace: space, colors: [color(0x5B8CFF), color(0x3D4CE8)] as CFArray,
                                    locations: [0, 1])!
    ctx.drawLinearGradient(buttonGradient, start: CGPoint(x: button.minX, y: button.maxY),
                           end: CGPoint(x: button.minX, y: button.minY), options: [])
    ctx.restoreGState()

    // Tıklama halkaları (imleç ucunun çevresinde)
    let tip = CGPoint(x: button.midX + 34, y: button.midY + 6)
    for (radius, alpha, width) in [(CGFloat(70), CGFloat(0.95), CGFloat(13)), (CGFloat(112), CGFloat(0.5), CGFloat(10))] {
        ctx.setStrokeColor(color(0xFFD54A, alpha))
        ctx.setLineWidth(width)
        ctx.strokeEllipse(in: CGRect(x: tip.x - radius, y: tip.y - radius, width: radius * 2, height: radius * 2))
    }

    // İmleç oku (ucu düğmenin üzerinde)
    let arrow: [CGPoint] = [
        CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 160), CGPoint(x: 38, y: 124), CGPoint(x: 66, y: 190),
        CGPoint(x: 96, y: 177), CGPoint(x: 68, y: 113), CGPoint(x: 118, y: 113),
    ]
    let scale: CGFloat = 1.3
    let path = CGMutablePath()
    for (index, point) in arrow.enumerated() {
        // Tasarım y-aşağı tanımlı; CG y-yukarı olduğundan çevir.
        let mapped = CGPoint(x: tip.x + point.x * scale, y: tip.y - point.y * scale)
        index == 0 ? path.move(to: mapped) : path.addLine(to: mapped)
    }
    path.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: color(0x000000, 0.45))
    ctx.addPath(path)
    ctx.setFillColor(color(0x15162B))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(path)
    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.setLineWidth(15)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.addPath(path)
    ctx.setFillColor(color(0x15162B))
    ctx.fillPath()
}

func render(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = graphics
    let ctx = graphics.cgContext
    ctx.interpolationQuality = .high
    let factor = CGFloat(pixels) / 1024
    ctx.scaleBy(x: factor, y: factor)
    drawIcon(in: ctx)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

guard CommandLine.arguments.count >= 2 else {
    FileHandle.standardError.write(Data("kullanım: make-icon.swift <çıktı.iconset>\n".utf8))
    exit(2)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for (points, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for scale in scales {
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        try render(pixels: points * scale).write(to: output.appendingPathComponent(name))
    }
}
print("iconset yazıldı: \(output.path)")
