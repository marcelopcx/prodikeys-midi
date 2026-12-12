// Dibuja el icono de la app. Uso: swift make-icon.swift <salida.iconset>
import AppKit

let out = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255, CGFloat(hex & 255) / 255, a])!
}

func draw(_ px: Int) -> Data {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10 * CGFloat(px) / 1024), blur: 24 * CGFloat(px) / 1024, color: color(0, 0.35))
    c.addPath(shape); c.setFillColor(color(0x1B2036)); c.fillPath()
    c.restoreGState()

    // Tres teclas blancas (la del centro, pulsada) y dos negras
    let w: CGFloat = 176, gap: CGFloat = 20, x0: CGFloat = 228
    for i in 0..<3 {
        let r = CGRect(x: x0 + CGFloat(i) * (w + gap), y: 262, width: w, height: 500)
        c.addPath(CGPath(roundedRect: r, cornerWidth: 36, cornerHeight: 36, transform: nil))
        c.setFillColor(i == 1 ? color(0xFF9A1F) : color(0xFFFFFF)); c.fillPath()
    }
    for i in 1..<3 {
        let r = CGRect(x: x0 + CGFloat(i) * (w + gap) - gap / 2 - 62, y: 470, width: 124, height: 350)
        c.addPath(CGPath(roundedRect: r, cornerWidth: 30, cornerHeight: 30, transform: nil))
        c.setFillColor(color(0x1B2036)); c.fillPath()
    }
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

for s in [16, 32, 128, 256, 512] {
    try! draw(s).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s).png"))
    try! draw(s * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s)@2x.png"))
}
