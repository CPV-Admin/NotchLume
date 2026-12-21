import Foundation
import CoreGraphics
import CoreVideo

public enum PresenceStatus: Equatable {
    case inProgress(String)
    case passed
    case failed(String)
}

/// Verificação completa de pessoa real:
/// 1) movimento (piscar + virar), 2) sem mãos/ecrã à volta do rosto, 3) flash de cores refletido no rosto.
public final class PresenceCheck {
    public let liveness: LivenessSession
    private let spoof: SpoofDetector?
    private let flashEnabled: Bool
    private let flashParams: FlashParameters
    public private(set) var flash: FlashChallenge?
    public private(set) var status: PresenceStatus = .inProgress("Olha para a câmara")
    /// Pedidos de cor para o ecrã (chamado na fila da câmara).
    public var onFlash: ((FlashRequest) -> Void)?


    public var handNearFace: Bool { spoof?.lastHandNear ?? false }
    public var frameAroundFace: Bool { spoof?.lastFrameAround ?? false }

    public init(liveness: LivenessSession, config: FaceLoginConfig) {
        self.liveness = liveness
        var sp = SpoofDetector.Parameters()
        sp.checkHands = config.detectHands
        sp.checkFrames = config.detectScreenFrames
        spoof = (sp.checkHands || sp.checkFrames) ? SpoofDetector(params: sp) : nil
        flashEnabled = config.flashChallenge
        var fp = FlashParameters()
        fp.minDelta = config.flashMinDelta
        flashParams = fp
    }

    private func fail(_ message: String) {
        status = .failed(message)
        if flash != nil { onFlash?(.done) }
    }

    /// Devolve true para bons frames frontais (para extrair o embedding).
    @discardableResult
    public func process(_ pb: CVPixelBuffer, face: FaceSummary?, time t: TimeInterval) -> Bool {
        switch status {
        case .failed: return false
        case .passed: return liveness.process(face, time: t)
        case .inProgress: break
        }

        if let reason = spoof?.process(pb, face: face) {
            fail(reason)
            return false
        }

        // Desafio de movimento (liveness também verifica rosto único, continuidade e tempo)
        var good = false
        if liveness.state != .passed {
            good = liveness.process(face, time: t)
            if case .failed(let m) = liveness.state {
                fail(m)
                return false
            }
        } else {
            good = liveness.process(face, time: t)
        }

        // Flash de cores em simultâneo: começa assim que a abertura dos olhos está calibrada
        if flashEnabled, flash == nil, liveness.baseline != nil {
            flash = FlashChallenge(params: flashParams)
        }
        if let flash, flash.result == nil {
            var sample: SIMD3<Double>?
            if let face, face.faceCount == 1 { sample = FlashChallenge.sample(pb, faceBox: face.boundingBox) }
            if let request = flash.process(sample: sample, time: t) { onFlash?(request) }
        }
        if flash?.result == false {
            fail("A luz do ecrã não se refletiu no rosto como numa pessoa real (ecrã de telemóvel ou foto?).")
            return false
        }

        let flashDone = !flashEnabled || flash?.result == true
        if liveness.state == .passed && flashDone {
            status = .passed
        } else if liveness.state == .passed {
            status = .inProgress("Fica quieto a olhar para a câmara…")
        } else {
            status = .inProgress(liveness.state.message)
        }
        // Embeddings só com luz neutra (as cores alteram a aparência do rosto)
        return good && !(flash?.isShowingColor ?? false)
    }
}
