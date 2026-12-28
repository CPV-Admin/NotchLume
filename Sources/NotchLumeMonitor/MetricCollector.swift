import Darwin
import Foundation

/// Um coletor mede uma só coisa (CPU, memória, rede…) e não sabe nada dos outros nem da interface.
/// Os coletores com estado (deltas) devolvem `nil` nos campos que dependem de uma amostra anterior
/// na primeira leitura: nunca um zero inventado.
public protocol MetricCollector: AnyObject {
    associatedtype Reading: Sendable
    var name: String { get }
    /// `now`: relógio monotónico em nanossegundos (ver `MonotonicClock`).
    func collect(now: UInt64) -> Reading
    /// Esquece o estado anterior (usado ao retomar depois de uma pausa: o delta já não faria sentido).
    func reset()
}

/// Relógio monotónico em ns. O `mach_absolute_time` não está em ns: em Apple Silicon a razão
/// `mach_timebase_info` não é 1:1, e os tempos de CPU dos processos usam as mesmas unidades.
public enum MonotonicClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// Converte unidades de tempo mach em nanossegundos.
    public static func nanoseconds(fromMach ticks: UInt64) -> UInt64 {
        let tb = timebase
        guard tb.denom != 0 else { return ticks }
        // Multiplicação em 128 bits: ticks × numer não pode estourar em tempos muito longos.
        let product = ticks.multipliedFullWidth(by: UInt64(tb.numer))
        return UInt64(tb.denom).dividingFullWidth((product.high, product.low)).quotient
    }

    public static func now() -> UInt64 { nanoseconds(fromMach: mach_absolute_time()) }
}
