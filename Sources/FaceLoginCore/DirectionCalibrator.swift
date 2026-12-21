import Foundation

/// Aprende para que lado o "yaw" do Vision vai quando o utilizador vira para a SUA esquerda.
/// Pede esquerda e depois direita; só aceita se os dois lados derem sinais opostos
/// e cada viragem se mantiver durante vários frames (ignora movimentos acidentais).
public final class DirectionCalibrator {
    public var turnYaw = 0.35
    public var centerYaw = 0.12
    public var holdFrames = 6
    public var centerFrames = 5
    public var settleSeconds = 0.4

    private enum Phase { case centerBeforeLeft, left, centerBeforeRight, right, done }
    private var phase: Phase = .centerBeforeLeft
    private var phaseStart: TimeInterval?
    private var streak = 0
    private var streakSign = 0.0
    private var leftSign: Double?
    private var notice: String?

    /// +1 ou -1 quando a calibração termina.
    public private(set) var result: Double?

    public init() {}

    public var instruction: String {
        let base: String
        switch phase {
        case .centerBeforeLeft: base = "Olha em frente para a câmara"
        case .left: base = "Vira a cabeça para a TUA esquerda e mantém"
        case .centerBeforeRight: base = "Volta ao centro"
        case .right: base = "Agora vira para a TUA direita e mantém"
        case .done: base = "Direção calibrada"
        }
        return notice.map { "\($0) \(base)" } ?? base
    }

    public var isDone: Bool { result != nil }

    public func process(yaw: Double?, time t: TimeInterval) {
        guard let yaw, phase != .done else { streak = 0; return }
        switch phase {
        case .centerBeforeLeft, .centerBeforeRight:
            streak = abs(yaw) < centerYaw ? streak + 1 : 0
            if streak >= centerFrames {
                phase = phase == .centerBeforeLeft ? .left : .right
                phaseStart = t
                streak = 0
            }
        case .left, .right:
            guard t - (phaseStart ?? t) >= settleSeconds else { return }
            guard abs(yaw) > turnYaw else { streak = 0; return }
            let s: Double = yaw > 0 ? 1 : -1
            if s == streakSign { streak += 1 } else { streak = 1; streakSign = s }
            guard streak >= holdFrames else { return }
            streak = 0
            if phase == .left {
                leftSign = s
                notice = nil
                phase = .centerBeforeRight
            } else if let left = leftSign, s == -left {
                result = left
                phase = .done
            } else {
                // Os dois lados deram o mesmo sinal: alguma viragem foi para o lado errado.
                leftSign = nil
                notice = "Não percebi o lado. Vamos repetir."
                phase = .centerBeforeLeft
            }
        case .done:
            break
        }
    }
}

public enum HeadDirection {
    /// Texto do lado para onde o utilizador está virado, do ponto de vista dele.
    public static func describe(yaw: Double, yawSignForUserLeft: Double, threshold: Double = 0.2) -> String {
        let userYaw = yaw * (yawSignForUserLeft >= 0 ? 1 : -1)
        if userYaw > threshold { return "tua esquerda" }
        if userYaw < -threshold { return "tua direita" }
        return "centro"
    }
}
