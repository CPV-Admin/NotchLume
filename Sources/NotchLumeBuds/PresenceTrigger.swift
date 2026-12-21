import Foundation

/// Decide quando uns fones "apareceram" (caixa aberta / tirados), como os AirPods no iPhone.
/// - Só conta quem está perto (RSSI ≥ limite), para não reagir aos fones dos outros.
/// - Aparece se não foram vistos há mais de `absence` segundos.
/// - Depois de aparecer, `cooldown` segundos de pausa para os mesmos fones.
/// A chave deve ser estável (endereço clássico, perfil ou nome), nunca o identificador BLE, que muda.
public struct PresenceTrigger: Sendable {
    public enum Decision: Equatable, Sendable { case appear, update, ignore }

    public var rssiThreshold: Int
    public var absence: TimeInterval
    public var cooldown: TimeInterval
    private var lastSeen: [String: Date] = [:]
    private var lastShown: [String: Date] = [:]

    public init(rssiThreshold: Int = -65, absence: TimeInterval = 15, cooldown: TimeInterval = 60) {
        self.rssiThreshold = rssiThreshold
        self.absence = absence
        self.cooldown = cooldown
    }

    public mutating func observe(key: String, rssi: Int, at now: Date) -> Decision {
        guard rssi != 127, rssi >= rssiThreshold else { return .ignore }
        let previous = lastSeen[key]
        lastSeen[key] = now
        if let previous, now.timeIntervalSince(previous) < absence { return .update }
        if let shown = lastShown[key], now.timeIntervalSince(shown) < cooldown { return .update }
        lastShown[key] = now
        return .appear
    }

    /// Esquece entradas velhas (chamado de vez em quando para a memória não crescer).
    public mutating func prune(olderThan age: TimeInterval = 600, now: Date) {
        lastSeen = lastSeen.filter { now.timeIntervalSince($0.value) < age }
        lastShown = lastShown.filter { now.timeIntervalSince($0.value) < age }
    }
}
