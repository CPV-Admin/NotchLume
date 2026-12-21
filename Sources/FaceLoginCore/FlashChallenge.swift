import Foundation
import CoreGraphics
import CoreVideo

public enum FlashColor: Int, CaseIterable, Equatable {
    case red = 0, green = 1, blue = 2
    public var channel: Int { rawValue }
    public var name: String {
        switch self { case .red: return "vermelho"; case .green: return "verde"; case .blue: return "azul" }
    }
}

public enum FlashRequest: Equatable {
    case white
    case color(FlashColor)
    case done
}

public struct FlashParameters {
    /// 0,4 s por passo = 2,5 mudanças por segundo (abaixo do limite de 3/s para fotossensibilidade).
    public var stepDuration = 0.2
    /// Espera depois de mudar a cor (latência do ecrã + câmara) antes de medir.
    public var settle = 0.08
    /// Aumento mínimo da cromaticidade do canal certo no rosto.
    public var minDelta = 0.015
    public var requiredMatches = 2
    public init() {}
}

/// Desafio ativo de luz: o ecrã alterna branco → cor → branco → cor… e mede-se se o rosto
/// muda de cor no instante em que o ecrã muda.
///
/// A câmara do Mac tem equilíbrio de brancos/exposição automáticos que não se podem bloquear;
/// mas reagem devagar. Comparando cada cor com os brancos imediatamente antes e depois,
/// essa deriva lenta anula-se e fica só a reação imediata do rosto à luz do ecrã.
/// Um rosto real (pele a ~40 cm) muda logo de cor; o ecrã de um telemóvel emite luz própria e quase não muda.
public final class FlashChallenge {
    public let params: FlashParameters
    public let sequence: [FlashColor]
    public private(set) var result: Bool?
    /// Variação medida no canal de cada cor (diagnóstico).
    public private(set) var deltas: [Double] = []

    /// Passos: branco, c1, branco, c2, branco, c3, branco.
    private let timeline: [FlashColor?]
    private var start: TimeInterval?
    private var lastStep = -1
    private var samples: [[SIMD3<Double>]]

    public init(params: FlashParameters = FlashParameters(), sequence: [FlashColor]? = nil) {
        self.params = params
        var rng = SystemRandomNumberGenerator()
        let seq = sequence ?? FlashColor.allCases.shuffled(using: &rng)
        self.sequence = seq
        var tl: [FlashColor?] = [nil]
        for c in seq { tl.append(c); tl.append(nil) }
        timeline = tl
        samples = Array(repeating: [], count: tl.count)
    }

    /// O ecrã está a mostrar uma cor (não branco)?
    public var isShowingColor: Bool {
        result == nil && lastStep >= 0 && lastStep < timeline.count && timeline[lastStep] != nil
    }

    public var totalDuration: Double { params.stepDuration * Double(timeline.count) }

    /// `sample`: cromaticidade média do rosto (nil se não houver rosto neste frame).
    /// Devolve um pedido quando a cor do ecrã deve mudar.
    public func process(sample: SIMD3<Double>?, time t: TimeInterval) -> FlashRequest? {
        guard result == nil else { return nil }
        if start == nil { start = t }
        let elapsed = t - (start ?? t)
        let step = Int(elapsed / params.stepDuration)

        var request: FlashRequest?
        if step != lastStep {
            lastStep = step
            if step < timeline.count {
                request = timeline[step].map { .color($0) } ?? .white
            } else {
                evaluate()
                return .done
            }
        }
        let within = elapsed - Double(step) * params.stepDuration
        if let sample, within >= params.settle, step < timeline.count {
            samples[step].append(sample)
        }
        return request
    }

    private static func mean(_ v: [SIMD3<Double>]) -> SIMD3<Double> {
        v.reduce(SIMD3<Double>(repeating: 0), +) / Double(max(v.count, 1))
    }

    private func evaluate() {
        guard samples.allSatisfy({ !$0.isEmpty }) else {
            result = false
            return
        }
        var matches = 0
        deltas = []
        for (k, color) in sequence.enumerated() {
            let i = 2 * k + 1
            let whites = (Self.mean(samples[i - 1]) + Self.mean(samples[i + 1])) / 2
            let d = Self.mean(samples[i]) - whites
            let c = color.channel
            deltas.append(d[c])
            let others = (0..<3).filter { $0 != c }.map { d[$0] }
            if d[c] > params.minDelta, d[c] >= (others.max() ?? 0) { matches += 1 }
        }
        result = matches >= params.requiredMatches
    }

    /// Cromaticidade (r,g,b normalizados pela soma): ignora o brilho, fica só a cor.
    public static func chroma(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
        let s = rgb.x + rgb.y + rgb.z
        return s > 1e-6 ? rgb / s : SIMD3(repeating: 1.0 / 3)
    }

    /// Amostra a partir de um frame: cor do centro do rosto (testa, olhos, nariz, bochechas).
    public static func sample(_ pb: CVPixelBuffer, faceBox: CGRect) -> SIMD3<Double> {
        let inner = faceBox.insetBy(dx: faceBox.width * 0.2, dy: faceBox.height * 0.2)
        return chroma(FrameBrightness.meanRGB(pb, region: inner))
    }
}

extension FrameBrightness {
    /// Média RGB (0–1) numa região normalizada (coordenadas Vision: origem em baixo à esquerda).
    public static func meanRGB(_ pb: CVPixelBuffer, region: CGRect?, step: Int = 4) -> SIMD3<Double> {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA,
              let base = CVPixelBufferGetBaseAddress(pb) else { return SIMD3(repeating: 0.5) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        var x0 = 0, x1 = w, y0 = 0, y1 = h
        if let r = region?.intersection(CGRect(x: 0, y: 0, width: 1, height: 1)), !r.isNull {
            x0 = Int(r.minX * CGFloat(w)); x1 = Int(r.maxX * CGFloat(w))
            y0 = Int((1 - r.maxY) * CGFloat(h)); y1 = Int((1 - r.minY) * CGFloat(h))
        }
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var sum = SIMD3<Double>(repeating: 0)
        var n = 0.0
        var y = max(y0, 0)
        while y < min(y1, h) {
            let row = ptr + y * rowBytes
            var x = max(x0, 0)
            while x < min(x1, w) {
                let p = row + x * 4
                sum += SIMD3(Double(p[2]), Double(p[1]), Double(p[0]))
                n += 1
                x += step
            }
            y += step
        }
        return n > 0 ? sum / (n * 255) : SIMD3(repeating: 0.5)
    }
}
