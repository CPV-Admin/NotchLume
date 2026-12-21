import Foundation

/// Bateria de uma peça (auricular esquerdo, direito, caixa, ou fones de uma peça só).
public struct BatteryLevel: Equatable, Codable, Sendable {
    public var percent: Int
    public var charging: Bool
    public init(percent: Int, charging: Bool) {
        self.percent = percent
        self.charging = charging
    }
}

public struct BatteryInfo: Equatable, Codable, Sendable {
    public var left: BatteryLevel?
    public var right: BatteryLevel?
    public var caseLevel: BatteryLevel?
    /// Fones de uma peça só (over-ear) ou o valor único que o macOS conhece.
    public var single: BatteryLevel?

    public init(left: BatteryLevel? = nil, right: BatteryLevel? = nil,
                caseLevel: BatteryLevel? = nil, single: BatteryLevel? = nil) {
        self.left = left
        self.right = right
        self.caseLevel = caseLevel
        self.single = single
    }

    public var isEmpty: Bool { left == nil && right == nil && caseLevel == nil && single == nil }

    /// Junta duas leituras: o que vier na nova ganha, o resto fica.
    public func merged(with newer: BatteryInfo?) -> BatteryInfo {
        guard let newer else { return self }
        return BatteryInfo(left: newer.left ?? left, right: newer.right ?? right,
                           caseLevel: newer.caseLevel ?? caseLevel, single: newer.single ?? single)
    }

    /// O nível mais baixo dos auriculares (ou o único).
    public var lowest: Int? {
        [left, right, single].compactMap { $0?.percent }.min()
    }
}

public enum BudsKind: String, Codable, Sendable {
    case earbuds, headphones

    public static func guess(name: String?) -> BudsKind {
        let n = (name ?? "").lowercased()
        let overEar = ["tune 7", "tune 6", "live 6", "live 7", "headphone", "wh-", "qc", "nc7", "780", "770",
                       "760", "max", "neckband"]
        return overEar.contains(where: n.contains) ? .headphones : .earbuds
    }

    public var symbol: String { self == .headphones ? "headphones" : "earbuds" }
}

extension Data {
    public var hexBytes: String { map { String(format: "%02x", $0) }.joined(separator: " ") }
}
