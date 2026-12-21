import Foundation
import Vision
import CoreVideo
import CoreImage

/// Resumo de um frame: rosto principal, orientação da cabeça e abertura dos olhos.
public struct FaceSummary {
    /// Rostos relevantes: o principal e outros quase tão grandes (perto da câmara).
    public var faceCount: Int
    /// Todos os rostos detetados, incluindo pessoas ao fundo.
    public var totalFaces: Int = 0
    /// Posição horizontal da ponta do nariz relativa ao contorno do rosto (−0,5…0,5).
    /// Numa cabeça real muda com a rotação (paralaxe 3D); numa foto inclinada quase não muda.
    public var noseOffset: Double?
    /// (olhos − nariz) / (olhos − queixo): desce ao olhar para cima, sobe ao olhar para baixo.
    public var noseVertical: Double?
    /// Largura da boca / largura do rosto (aumenta ao sorrir).
    public var mouthWidth: Double?
    /// Altura / largura da abertura interior dos lábios (≈0 fechada, >0,3 aberta).
    public var mouthOpen: Double?
    /// Subida dos cantos da boca em relação ao meio dos lábios / largura da boca (aumenta ao sorrir).
    public var mouthLift: Double?
    /// Sorriso segundo o detetor da Apple (CIDetector). nil se não correu.
    public var smiling: Bool?
    public var observation: VNFaceObservation?
    /// Caixa normalizada (0–1, origem em baixo à esquerda, como no Vision).
    public var boundingBox: CGRect
    public var yaw: Double
    public var pitch: Double
    public var roll: Double
    /// Altura/largura média dos olhos (≈0.3 aberto, <0.15 fechado). nil se não houver marcos faciais.
    public var eyeOpenness: Double?
    /// Ângulo da linha entre as pupilas em coordenadas de imagem (radianos).
    public var eyeLineAngle: Double

    public init(faceCount: Int, observation: VNFaceObservation? = nil, boundingBox: CGRect,
                yaw: Double, pitch: Double = 0, roll: Double = 0, eyeOpenness: Double?, eyeLineAngle: Double = 0) {
        self.faceCount = faceCount; self.observation = observation; self.boundingBox = boundingBox
        self.yaw = yaw; self.pitch = pitch; self.roll = roll
        self.eyeOpenness = eyeOpenness; self.eyeLineAngle = eyeLineAngle
    }
}

public final class FaceAnalyzer {
    public init() {}
    private var smileTick = 0
    private lazy var smileDetector = CIDetector(ofType: CIDetectorTypeFace, context: nil,
                                                options: [CIDetectorAccuracy: CIDetectorAccuracyLow])

    /// Devolve nil quando não há nenhum rosto.
    public func analyze(_ pixelBuffer: CVPixelBuffer) throws -> FaceSummary? {
        let rectRequest = VNDetectFaceRectanglesRequest()
        rectRequest.revision = VNDetectFaceRectanglesRequestRevision3
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        try handler.perform([rectRequest])
        let faces = rectRequest.results ?? []
        // Rosto principal: o maior, favorecendo o que está mais ao centro.
        func score(_ f: VNFaceObservation) -> CGFloat {
            let b = f.boundingBox
            return area(b) * (1 - min(0.6, hypot(b.midX - 0.5, b.midY - 0.5)))
        }
        guard let main = faces.max(by: { score($0) < score($1) }) else { return nil }
        // Pessoas ao fundo (rosto bem mais pequeno) não contam.
        let relevant = faces.filter { area($0.boundingBox) >= area(main.boundingBox) * 0.45 }.count

        let landmarksRequest = VNDetectFaceLandmarksRequest()
        landmarksRequest.revision = VNDetectFaceLandmarksRequestRevision3
        landmarksRequest.inputFaceObservations = [main]
        try handler.perform([landmarksRequest])
        let withLandmarks = landmarksRequest.results?.first

        let imageSize = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        var openness: Double?
        var eyeAngle = 0.0
        if let landmarks = withLandmarks?.landmarks {
            let bbox = withLandmarks?.boundingBox ?? main.boundingBox
            let values = [landmarks.leftEye, landmarks.rightEye].compactMap { eyeRatio($0, bbox: bbox, imageSize: imageSize) }
            if !values.isEmpty { openness = values.reduce(0, +) / Double(values.count) }
            if let l = landmarks.leftPupil?.pointsInImage(imageSize: imageSize).first,
               let r = landmarks.rightPupil?.pointsInImage(imageSize: imageSize).first {
                let (a, b) = l.x <= r.x ? (l, r) : (r, l)
                eyeAngle = atan2(Double(b.y - a.y), Double(b.x - a.x))
            }
        }

        var summary = FaceSummary(faceCount: max(1, relevant),
                           observation: withLandmarks ?? main,
                           boundingBox: main.boundingBox,
                           yaw: main.yaw?.doubleValue ?? 0,
                           pitch: main.pitch?.doubleValue ?? 0,
                           roll: main.roll?.doubleValue ?? 0,
                           eyeOpenness: openness,
                           eyeLineAngle: eyeAngle)
        summary.totalFaces = faces.count
        smileTick += 1
        if smileTick % 2 == 0, let det = smileDetector {
            let feats = det.features(in: CIImage(cvPixelBuffer: pixelBuffer), options: [CIDetectorSmile: true]) as? [CIFaceFeature] ?? []
            if let f = feats.max(by: { $0.bounds.width < $1.bounds.width }) { summary.smiling = f.hasSmile }
        }
        if let lm = withLandmarks?.landmarks,
           let nose = lm.noseCrest?.normalizedPoints, let tip = nose.min(by: { $0.y < $1.y }),
           let contour = lm.faceContour?.normalizedPoints, contour.count > 2 {
            let xs = contour.map(\.x), lo = xs.min()!, hi = xs.max()!
            if hi - lo > 0.2 { summary.noseOffset = Double((tip.x - (lo + hi) / 2) / (hi - lo)) }
            let eyePts = (lm.leftEye?.normalizedPoints ?? []) + (lm.rightEye?.normalizedPoints ?? [])
            let chin = contour.map(\.y).min()!
            if !eyePts.isEmpty {
                let eyeY = eyePts.map(\.y).reduce(0, +) / CGFloat(eyePts.count)
                if eyeY - chin > 0.1 { summary.noseVertical = Double((eyeY - tip.y) / (eyeY - chin)) }
            }
            if let outer = lm.outerLips?.normalizedPoints, outer.count > 2, hi - lo > 0.2 {
                let ox = outer.map(\.x)
                summary.mouthWidth = Double((ox.max()! - ox.min()!) / (hi - lo))
                let l = outer.min(by: { $0.x < $1.x })!, r = outer.max(by: { $0.x < $1.x })!
                let midY = outer.map(\.y).reduce(0, +) / CGFloat(outer.count)
                let w = r.x - l.x
                if w > 0.01 { summary.mouthLift = Double(((l.y + r.y) / 2 - midY) / w) }
            }
            if let inner = lm.innerLips?.normalizedPoints, inner.count > 2 {
                let ix = inner.map(\.x), iy = inner.map(\.y)
                let w = ix.max()! - ix.min()!
                if w > 0.01 { summary.mouthOpen = Double((iy.max()! - iy.min()!) / w) }
            }
        }
        return summary
    }

    private func area(_ r: CGRect) -> CGFloat { r.width * r.height }

    private func eyeRatio(_ region: VNFaceLandmarkRegion2D?, bbox: CGRect, imageSize: CGSize) -> Double? {
        guard let region, region.pointCount >= 4 else { return nil }
        let pts = region.normalizedPoints
        let xs = pts.map { Double($0.x) * Double(bbox.width) * Double(imageSize.width) }
        let ys = pts.map { Double($0.y) * Double(bbox.height) * Double(imageSize.height) }
        guard let minX = xs.min(), let maxX = xs.max(), maxX - minX > 0 else { return nil }
        // Área do contorno do olho (fórmula do laço) normalizada pela largura²:
        // cai muito mais ao fechar do que a altura da caixa, e é menos sensível a cantos mal detetados.
        var area = 0.0
        for i in 0..<xs.count {
            let j = (i + 1) % xs.count
            area += xs[i] * ys[j] - xs[j] * ys[i]
        }
        let width = maxX - minX
        return abs(area) / 2 / (width * width)
    }
}
