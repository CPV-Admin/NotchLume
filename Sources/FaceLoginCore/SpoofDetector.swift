import Foundation
import Vision
import CoreVideo

/// Sinais de ataque com telemóvel/foto: mãos (dedos) junto ao rosto e um retângulo
/// (borda de ecrã ou de foto) à volta do rosto.
public final class SpoofDetector {
    public struct Parameters {
        public var checkEvery = 3          // analisa 1 em cada N frames (é mais pesado)
        public var hitsToFail = 4          // pontuação acumulada para falhar
        public var handMargin: CGFloat = 0.4
        public var minFaceToFrameRatio: CGFloat = 0.3
        public var checkHands = true
        public var checkFrames = true
        public init() {}
    }

    public let params: Parameters
    private var counter = 0
    // Estado partilhado com a fila de trabalho (protegido por `lock`)
    private let lock = NSLock()
    private let work = DispatchQueue(label: "com.facelogin.spoof", qos: .userInitiated)
    private var busy = false
    private var handScore = 0
    private var frameScore = 0
    private var verdict: String?
    private var _lastHandNear = false
    private var _lastFrameAround = false

    public var lastHandNear: Bool { lock.lock(); defer { lock.unlock() }; return _lastHandNear }
    public var lastFrameAround: Bool { lock.lock(); defer { lock.unlock() }; return _lastFrameAround }

    public init(params: Parameters = Parameters()) {
        self.params = params
    }

    /// Não bloqueia: a análise (pesada) corre noutra fila e o resultado aparece nas chamadas seguintes,
    /// para a câmara continuar a ser analisada depressa (importante para apanhar o piscar).
    /// Devolve o motivo da falha quando há indícios repetidos de ataque.
    public func process(_ pb: CVPixelBuffer, face: FaceSummary?) -> String? {
        counter += 1
        lock.lock()
        let current = verdict, isBusy = busy
        lock.unlock()
        if let current { return current }
        guard !isBusy, counter % params.checkEvery == 0, let face, face.faceCount >= 1,
              params.checkHands || params.checkFrames else { return nil }
        lock.lock(); busy = true; lock.unlock()
        let faceBox = face.boundingBox
        work.async { [self] in
            let (hand, frame) = analyze(pb, faceBox: faceBox)
            lock.lock()
            defer { lock.unlock() }
            busy = false
            _lastHandNear = hand
            _lastFrameAround = frame
            handScore = hand ? handScore + 1 : max(0, handScore - 1)
            frameScore = frame ? frameScore + 1 : max(0, frameScore - 1)
            if verdict == nil {
                if handScore >= params.hitsToFail {
                    verdict = "Mão ou dispositivo junto ao rosto. Afasta as mãos da câmara e tenta de novo."
                } else if frameScore >= params.hitsToFail {
                    verdict = "Foi detetado um ecrã ou moldura à volta do rosto."
                }
            }
        }
        return nil
    }

    private func analyze(_ pb: CVPixelBuffer, faceBox: CGRect) -> (hand: Bool, frame: Bool) {
        let handRequest = VNDetectHumanHandPoseRequest()
        handRequest.maximumHandCount = 2
        let rectRequest = VNDetectRectanglesRequest()
        // Tolerante: telemóveis têm cantos arredondados e aparecem em perspetiva
        rectRequest.minimumAspectRatio = 0.2
        rectRequest.maximumAspectRatio = 1.0
        rectRequest.minimumSize = 0.12
        rectRequest.maximumObservations = 8
        rectRequest.minimumConfidence = 0.3
        rectRequest.quadratureTolerance = 40

        var requests: [VNRequest] = []
        if params.checkHands { requests.append(handRequest) }
        if params.checkFrames { requests.append(rectRequest) }
        do {
            try VNImageRequestHandler(cvPixelBuffer: pb, orientation: .up, options: [:]).perform(requests)
        } catch {
            return (false, false)
        }

        let hands: [CGRect] = (handRequest.results ?? []).compactMap { obs in
            guard let points = try? obs.recognizedPoints(.all) else { return nil }
            let good = points.values.filter { $0.confidence > 0.5 }
            guard good.count >= 8 else { return nil }
            let xs = good.map { $0.location.x }, ys = good.map { $0.location.y }
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return nil }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
        let rects = (rectRequest.results ?? []).map(\.boundingBox)
        return (params.checkHands && Self.handNearFace(hands, face: faceBox, margin: params.handMargin),
                params.checkFrames && Self.frameAroundFace(rects, face: faceBox, minRatio: params.minFaceToFrameRatio))
    }

    /// Alguma mão dentro da zona do rosto alargada?
    public static func handNearFace(_ hands: [CGRect], face: CGRect, margin: CGFloat) -> Bool {
        let zone = face.insetBy(dx: -face.width * margin, dy: -face.height * margin)
        return hands.contains { h in
            // Mãos no teclado: no fundo da imagem e abaixo do queixo — não contam
            let typing = h.maxY < 0.25 || h.maxY < face.minY - face.height * 0.1
            return !typing && h.intersects(zone)
        }
    }

    /// Algum retângulo à volta do rosto, pequeno o suficiente para ser um telemóvel/foto
    /// (o rosto ocupa uma parte grande dele) e que não seja a imagem inteira?
    public static func frameAroundFace(_ rects: [CGRect], face: CGRect, minRatio: CGFloat) -> Bool {
        let core = face.insetBy(dx: face.width * 0.1, dy: face.height * 0.1)
        return rects.contains { r in
            r.contains(core) && r.width < 0.95 && r.height < 0.95 &&
                r.width > face.width * 1.1 && face.width / r.width >= minRatio
        }
    }
}
