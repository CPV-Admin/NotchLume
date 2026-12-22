import Foundation
import os
private let coreLog = Logger(subsystem: "com.facenotch", category: "liveness")
import CoreGraphics

public enum LivenessStep: String, Codable, CaseIterable {
    case blink, turnLeft, turnRight, lookUp, lookDown, smile, openMouth, tilt, nod

    public var instruction: String {
        switch self {
        case .blink: return "Fecha os olhos devagar e abre"
        case .turnLeft: return "Vira a cabeça para a TUA esquerda e volta ao centro"
        case .turnRight: return "Vira a cabeça para a TUA direita e volta ao centro"
        case .lookUp: return "Olha para cima e volta ao centro"
        case .lookDown: return "Olha para baixo e volta ao centro"
        case .smile: return "Sorri 🙂"
        case .openMouth: return "Abre a boca e fecha"
        case .tilt: return "Inclina a cabeça para um ombro e volta"
        case .nod: return "Acena com a cabeça (sim)"
        }
    }
}

public enum LivenessState: Equatable {
    case searching(String)
    case calibrating
    case performing(LivenessStep, index: Int, total: Int)
    case passed
    case failed(String)

    public var message: String {
        switch self {
        case .searching(let m): return m
        case .calibrating: return "Fica quieto a olhar para a câmara…"
        case .performing(let step, let i, let n): return "(\(i + 1)/\(n)) \(step.instruction)"
        case .passed: return "Verificação de presença concluída"
        case .failed(let m): return m
        }
    }
}

public struct LivenessParameters {
    public var turnYaw = 0.35          // ~20°
    public var centerYaw = 0.15        // ~9°
    public var maxPitch = 0.45
    public var blinkClosedRatio = 0.6  // fração da abertura normal
    public var blinkOpenRatio = 0.8
    public var maxBlinkDuration = 2.0
    public var calibrationDuration = 0.3
    public var faceLostGrace = 0.6
    public var maxJump = 0.3           // salto máximo do centro do rosto entre frames
    public var minFaceWidth = 0.12
    public var timeout = 25.0
    public var wrongSideFrames = 5
    /// Tempo máximo para cumprir cada desafio, a contar de quando aparece.
    public var stepTimeout = 2.5
    /// O sorriso tem mais tempo: pode ser preciso ficar sério primeiro.
    public var smileTimeout = 4.0
    /// Quanto tempo o sorriso tem de se manter para contar.
    public var smileHold = 0.25
    /// Variação mínima do nariz relativo ao contorno numa viragem (paralaxe 3D).
    public var minParallax = 0.04
    public init() {}
}

/// Máquina de estados de prova de vida: calibra a abertura dos olhos e pede um desafio aleatório.
/// Uma foto impressa não pisca nem roda em 3D; a ordem aleatória dificulta vídeos gravados.
public final class LivenessSession {
    public let steps: [LivenessStep]
    public let yawSignForUserLeft: Double
    public let params: LivenessParameters
    public private(set) var state: LivenessState = .searching("Olha para a câmara")

    private var startTime: TimeInterval?
    private var lastFaceTime: TimeInterval?
    private var lastCenter: CGPoint?
    private var calibrationStart: TimeInterval?
    private var samples: [Double] = []
    private(set) public var baseline: Double?
    private var stepIndex = 0
    private var blinkClosedAt: TimeInterval?
    private var turnReached = false
    private var wrongSideFrames = 0
    /// Valores recentes de abertura (olhos abertos) para uma referência que se adapta.
    private var recentEye: [Double] = []
    private var stepStart: TimeInterval?
    private var noseSamples: [Double] = []
    private var noseBase: Double?
    private var maxParallax = 0.0
    private var lastEye: Double?
    private var poseBase: [LivenessStep: Double] = [:]   // referências medidas na calibração
    private var poseSamples: [String: [Double]] = [:]
    private var poseReached = false
    private var smileLiftBase: Double?
    private var smileCalibration: [Bool] = []   // leituras do detetor durante a calibração
    private var smiledAtStart = false           // já sorria ao calibrar (ou é uma foto sorridente)
    private var neutralSeen = false             // já vimos a cara séria: só então o detetor conta
    private var neutralStreak = 0
    private var smileSince: TimeInterval?
    private var smileFrames = 0
    private var lastSmile: Bool?
    private var bestAmount = 0.0
    private var midFrames = 0          // frames entre aberto e fechado no piscar atual

    public init(steps: [LivenessStep], yawSignForUserLeft: Double, params: LivenessParameters = LivenessParameters()) {
        self.steps = steps.isEmpty ? [.blink] : steps
        self.yawSignForUserLeft = yawSignForUserLeft >= 0 ? 1 : -1
        self.params = params
    }

    /// Um único desafio aleatório: piscar, virar à esquerda ou virar à direita (login rápido).
    /// Nunca repete o desafio da vez anterior.
    public static func singleRandomStep(excluding: LivenessStep? = nil) -> [LivenessStep] {
        var rng = SystemRandomNumberGenerator()
        let key = "facenotch.lastLivenessStep"
        let last = excluding ?? UserDefaults.standard.string(forKey: key).flatMap(LivenessStep.init(rawValue:))
        let step = LivenessStep.allCases.filter { $0 != last }.randomElement(using: &rng) ?? .blink
        UserDefaults.standard.set(step.rawValue, forKey: key)
        return [step]
    }

    /// Um piscar e uma rotação para um lado aleatório, em ordem aleatória.
    public static func randomSteps() -> [LivenessStep] {
        var rng = SystemRandomNumberGenerator()
        let turn: LivenessStep = Bool.random(using: &rng) ? .turnLeft : .turnRight
        return [LivenessStep.blink, turn].shuffled(using: &rng)
    }

    /// Texto a mostrar: igual ao do estado, mas pede a cara séria a quem já estava a sorrir.
    public var prompt: String {
        if case .performing(.smile, let i, let n) = state, smiledAtStart, !neutralSeen {
            return "(\(i + 1)/\(n)) Fica sério e depois sorri 🙂"
        }
        return state.message
    }

    private var isFinished: Bool {
        if case .passed = state { return true }
        if case .failed = state { return true }
        return false
    }

    /// Processa um frame. Devolve true se for um bom frame frontal para extrair o embedding.
    @discardableResult
    public func process(_ face: FaceSummary?, time t: TimeInterval) -> Bool {
        if case .failed = state { return false }
        if startTime == nil { startTime = t }
        if !isFinished, let s = startTime, t - s > params.timeout {
            state = .failed("Tempo esgotado. Tenta de novo.")
            return false
        }

        guard let face, face.faceCount >= 1 else {
            if baseline != nil, let last = lastFaceTime, t - last > params.faceLostGrace, !isFinished {
                state = .failed("O rosto saiu da imagem. Tenta de novo.")
            } else if baseline == nil {
                state = .searching("Olha para a câmara")
            }
            return false
        }
        if face.faceCount > 1 {
            if baseline != nil, !isFinished { state = .failed("Foi detetado mais de um rosto.") }
            else if baseline == nil { state = .searching("Só uma pessoa em frente à câmara") }
            return false
        }

        let center = CGPoint(x: face.boundingBox.midX, y: face.boundingBox.midY)
        if baseline != nil, let last = lastCenter, hypot(center.x - last.x, center.y - last.y) > params.maxJump, !isFinished {
            state = .failed("Movimento suspeito detetado. Tenta de novo.")
            return false
        }
        lastCenter = center
        lastFaceTime = t

        let frontal = abs(face.yaw) < params.centerYaw && abs(face.pitch) < params.maxPitch
        guard let eye = face.eyeOpenness else { return false }

        // 1) Calibração da abertura normal dos olhos
        guard let base = baseline else {
            if Double(face.boundingBox.width) < params.minFaceWidth {
                state = .searching("Aproxima-te da câmara"); calibrationStart = nil; samples = []
                return false
            }
            if !frontal {
                state = .searching("Olha de frente para a câmara"); calibrationStart = nil; samples = []
                return false
            }
            state = .calibrating
            if calibrationStart == nil { calibrationStart = t }
            samples.append(eye)
            if let n = face.noseOffset { noseSamples.append(n) }
            for (k, v) in [("nv", face.noseVertical), ("mw", face.mouthWidth), ("mo", face.mouthOpen), ("ml", face.mouthLift), ("roll", face.eyeLineAngle)] {
                if let v { poseSamples[k, default: []].append(v) }
            }
            if let sm = face.smiling { smileCalibration.append(sm) }
            if t - (calibrationStart ?? t) >= params.calibrationDuration, samples.count >= 5 {
                let sorted = samples.sorted()
                baseline = sorted[sorted.count / 2]
                if noseSamples.count >= 3 { noseBase = noseSamples.sorted()[noseSamples.count / 2] }
                func med(_ k: String) -> Double? { poseSamples[k].flatMap { $0.count >= 3 ? $0.sorted()[$0.count / 2] : nil } }
                poseBase[.lookUp] = med("nv"); poseBase[.lookDown] = med("nv"); poseBase[.nod] = med("nv")
                let smiles = smileCalibration.filter { $0 }.count
                smiledAtStart = smiles * 2 > smileCalibration.count
                neutralSeen = !smileCalibration.isEmpty && !smiledAtStart
                poseBase[.smile] = med("mw"); smileLiftBase = med("ml"); poseBase[.openMouth] = med("mo"); poseBase[.tilt] = med("roll")
                stepIndex = 0
                stepStart = t
                state = .performing(steps[0], index: 0, total: steps.count)
            }
            return true
        }

        // Referência = percentil 80 da abertura recente (adapta-se se o utilizador semicerrar os olhos)
        recentEye.append(eye)
        if recentEye.count > 45 { recentEye.removeFirst(recentEye.count - 45) }
        let sortedEye = recentEye.sorted()
        let openRef = max(sortedEye[Int(Double(sortedEye.count - 1) * 0.8)], base * 0.7)
        let eyesOpen = eye > openRef * params.blinkOpenRatio
        if isFinished { return frontal && eyesOpen }

        // 2) Desafios (janela curta por desafio)
        let limit = steps[stepIndex] == .smile ? params.smileTimeout : params.stepTimeout
        if let s0 = stepStart, t - s0 > limit {
            coreLog.notice("Desafio \(self.steps[self.stepIndex].rawValue, privacy: .public) falhou por tempo: melhor \(self.bestAmount, format: .fixed(precision: 2)) (1 = limiar), atingido=\(self.poseReached), sorriso=\(String(describing: self.lastSmile), privacy: .public)")
            state = .failed("Demoraste demasiado. Tenta de novo.")
            return false
        }
        var completed = false
        let step = steps[stepIndex]
        defer { lastEye = eye }
        switch step {
        case .blink:
            // Curva natural: um piscar real passa por valores intermédios a fechar ou a abrir;
            // um corte de vídeo salta de aberto para fechado sem nada pelo meio.
            let closedThr = openRef * params.blinkClosedRatio
            if !eyesOpen && eye >= closedThr { midFrames += 1 }
            if let closedAt = blinkClosedAt {
                if eyesOpen {
                    completed = t - closedAt <= params.maxBlinkDuration && midFrames > 0
                    blinkClosedAt = nil
                    midFrames = 0
                } else if t - closedAt > params.maxBlinkDuration * 2 {
                    blinkClosedAt = nil
                }
            } else if eye < closedThr {
                blinkClosedAt = t
            } else if eyesOpen {
                midFrames = 0
            }
        case .smile:
            // Basta sorrir e manter um instante; não é preciso voltar à cara séria.
            // A mudança (sério → sorriso) é que prova que não é uma foto sorridente.
            if abs(face.yaw) > params.centerYaw * 2 {
                smileSince = nil; smileFrames = 0
            } else if let amount = poseAmount(step, face) {
                bestAmount = max(bestAmount, amount)
                if amount >= 1 {
                    if smileSince == nil { smileSince = t; smileFrames = 0 }
                    smileFrames += 1
                    if t - (smileSince ?? t) >= params.smileHold, smileFrames >= 3 { completed = true; smileSince = nil }
                } else if amount < 0.6 {
                    smileSince = nil; smileFrames = 0
                }
            }
        case .lookUp, .lookDown, .openMouth, .tilt, .nod:
            // Gesto: afastar-se claramente da referência e depois voltar.
            if let amount = poseAmount(step, face) {
                bestAmount = max(bestAmount, amount)
                if !poseReached, amount >= 1 { poseReached = true }
                else if poseReached, amount < 0.4 { completed = true; poseReached = false }
            }
        case .turnLeft, .turnRight:
            let userYaw = face.yaw * yawSignForUserLeft          // positivo = esquerda do utilizador
            if let b = noseBase, let n = face.noseOffset { maxParallax = max(maxParallax, abs(n - b)) }
            let wanted: Double = step == .turnLeft ? 1 : -1
            if !turnReached {
                if userYaw * wanted > params.turnYaw {
                    turnReached = true
                    wrongSideFrames = 0
                } else if userYaw * wanted < -params.turnYaw {
                    // Só falha se a viragem errada for clara e mantida (não por um frame com ruído).
                    wrongSideFrames += 1
                    if wrongSideFrames >= params.wrongSideFrames {
                        state = .failed("Viraste para o lado errado. Tenta de novo.")
                        return false
                    }
                } else {
                    wrongSideFrames = 0
                }
            } else if abs(face.yaw) < params.centerYaw {
                if noseBase != nil, maxParallax < params.minParallax {
                    state = .failed("O movimento não parece 3D (foto ou ecrã?).")
                    return false
                }
                completed = true
                turnReached = false
                maxParallax = 0
            }
        }

        if completed {
            stepIndex += 1
            stepStart = t
            state = stepIndex >= steps.count ? .passed
                : .performing(steps[stepIndex], index: stepIndex, total: steps.count)
        }
        return frontal && eyesOpen && !turnReached && !poseReached && smileSince == nil && blinkClosedAt == nil
    }

    private func zip2(_ a: Double?, _ b: Double?) -> (Double, Double)? {
        guard let a, let b else { return nil }
        return (a, b)
    }

    /// Quanto o gesto foi feito: 1 = limiar atingido, 0 = na referência. nil sem marcos faciais.
    private func poseAmount(_ step: LivenessStep, _ face: FaceSummary) -> Double? {
        guard poseBase[step] != nil || step == .smile else { return nil }
        let base = poseBase[step] ?? 0
        switch step {
        case .lookUp:     return face.noseVertical.map { (base - $0) / max(base, 0.05) / 0.15 }
        case .lookDown:   return face.noseVertical.map { ($0 - base) / max(base, 0.05) / 0.15 }
        case .nod:        return face.noseVertical.map { abs($0 - base) / max(base, 0.05) / 0.15 }
        case .smile:
            // Largura da boca (+6 %) OU cantos a subir (+0,06): basta um dos dois.
            let byWidth = poseBase[.smile] == nil ? 0 : face.mouthWidth.map { ($0 - base) / max(base, 0.05) / 0.06 } ?? 0
            let byLift = zip2(face.mouthLift, smileLiftBase).map { ($0 - $1) / 0.06 } ?? 0
            // Detetor de sorriso da Apple; se não correu neste frame, mantém o último valor.
            if let sm = face.smiling {
                lastSmile = sm
                neutralStreak = sm ? 0 : neutralStreak + 1
                // Quem começou a sorrir tem de mexer mesmo a boca, para o ruído do detetor não bastar.
                if neutralStreak >= 2, !smiledAtStart || min(byWidth, byLift) <= -0.4 { neutralSeen = true }
            }
            return max(byWidth, byLift, lastSmile == true && neutralSeen ? 1.2 : 0)
        case .openMouth:  return face.mouthOpen.map { ($0 - base) / 0.25 }
        case .tilt:
            var d = face.eyeLineAngle - base
            while d > .pi { d -= 2 * .pi }; while d < -.pi { d += 2 * .pi }
            return abs(d) / 0.30
        default: return nil
        }
    }
}
