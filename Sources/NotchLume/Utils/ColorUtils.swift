import AppKit
import SwiftUI

extension Color {
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(
            .sRGB,
            red: Double((v >> 16) & 0xFF) / 255,
            green: Double((v >> 8) & 0xFF) / 255,
            blue: Double(v & 0xFF) / 255,
            opacity: 1
        )
    }

    var hexString: String {
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? .white
        let r = Int((ns.redComponent * 255).rounded())
        let g = Int((ns.greenComponent * 255).rounded())
        let b = Int((ns.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }
}

enum ArtworkPalette {
    /// Cor dominante "viva" de uma imagem: média ponderada pela saturação e brilho,
    /// para evitar que fundos pretos/brancos dominem o resultado.
    static func dominantColor(of image: NSImage) -> NSColor? {
        let side = 24
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let ok: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard ok else { return nil }

        var r = 0.0, g = 0.0, b = 0.0, total = 0.0
        var fr = 0.0, fg = 0.0, fb = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let pr = Double(pixels[i]) / 255, pg = Double(pixels[i + 1]) / 255, pb = Double(pixels[i + 2]) / 255
            fr += pr; fg += pg; fb += pb
            let maxC = max(pr, pg, pb), minC = min(pr, pg, pb)
            let sat = maxC == 0 ? 0 : (maxC - minC) / maxC
            let weight = pow(sat, 1.5) * (0.25 + maxC)
            r += pr * weight; g += pg * weight; b += pb * weight; total += weight
        }
        let count = Double(side * side)
        var color: NSColor
        if total > 0.8 {
            color = NSColor(srgbRed: r / total, green: g / total, blue: b / total, alpha: 1)
        } else {
            color = NSColor(srgbRed: fr / count, green: fg / count, blue: fb / count, alpha: 1)
        }
        // Garante brilho suficiente para brilhar sobre o preto.
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        color.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        color = NSColor(hue: h, saturation: min(1, s * 1.1), brightness: max(0.65, v), alpha: 1)
        return color
    }
}
