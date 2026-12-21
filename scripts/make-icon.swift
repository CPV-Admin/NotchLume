// Desenha o ícone do NotchLume (um notch iluminado) e gera um .iconset.
// Uso: swift scripts/make-icon.swift <pasta.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(size: Int) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // Fundo: quadrado arredondado escuro com gradiente.
    let inset = s * 0.09
    let body = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: s * 0.2, cornerHeight: s * 0.2, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.04, color: NSColor.black.withAlphaComponent(0.45).cgColor)
    ctx.addPath(bodyPath)
    ctx.setFillColor(NSColor(white: 0.06, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    let colors = [NSColor(srgbRed: 0.33, green: 0.25, blue: 0.85, alpha: 0.9).cgColor,
                  NSColor(srgbRed: 0.05, green: 0.05, blue: 0.08, alpha: 0).cgColor] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1])!
    ctx.drawRadialGradient(gradient, startCenter: CGPoint(x: s / 2, y: body.maxY - s * 0.2), startRadius: 0,
                           endCenter: CGPoint(x: s / 2, y: body.maxY - s * 0.2), endRadius: s * 0.62, options: [])

    // O notch: forma preta colada ao topo, com brilho.
    let nw = s * 0.42, nh = s * 0.15
    let nx = s / 2 - nw / 2, top = body.maxY
    let ear = s * 0.03, r = s * 0.055
    let notch = CGMutablePath()
    notch.move(to: CGPoint(x: nx - ear, y: top))
    notch.addQuadCurve(to: CGPoint(x: nx, y: top - ear), control: CGPoint(x: nx, y: top))
    notch.addLine(to: CGPoint(x: nx, y: top - nh + r))
    notch.addQuadCurve(to: CGPoint(x: nx + r, y: top - nh), control: CGPoint(x: nx, y: top - nh))
    notch.addLine(to: CGPoint(x: nx + nw - r, y: top - nh))
    notch.addQuadCurve(to: CGPoint(x: nx + nw, y: top - nh + r), control: CGPoint(x: nx + nw, y: top - nh))
    notch.addLine(to: CGPoint(x: nx + nw, y: top - ear))
    notch.addQuadCurve(to: CGPoint(x: nx + nw + ear, y: top), control: CGPoint(x: nx + nw, y: top))
    notch.closeSubpath()
    ctx.setShadow(offset: .zero, blur: s * 0.07, color: NSColor(srgbRed: 0.62, green: 0.55, blue: 1, alpha: 1).cgColor)
    ctx.addPath(notch)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Barras do visualizador por baixo.
    let barW = s * 0.055, gap = s * 0.035
    let heights: [CGFloat] = [0.16, 0.30, 0.22, 0.36, 0.2]
    let totalW = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
    var x = s / 2 - totalW / 2
    let baseY = body.minY + s * 0.2
    for h in heights {
        let rect = CGRect(x: x, y: baseY, width: barW, height: s * h)
        let p = CGPath(roundedRect: rect, cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil)
        ctx.addPath(p)
        ctx.setFillColor(NSColor(srgbRed: 0.62, green: 0.56, blue: 1, alpha: 1).cgColor)
        ctx.fillPath()
        x += barW + gap
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try draw(size: base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try draw(size: base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
print("Ícone gerado em \(out.path)")
