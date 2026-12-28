import Darwin
import Foundation

/// Contadores de uma interface (32 bits, tal como o `getifaddrs` os dá).
public struct InterfaceCounters: Sendable, Equatable {
    public var rx: UInt32
    public var tx: UInt32
    public init(rx: UInt32, tx: UInt32) { self.rx = rx; self.tx = tx }
}

public struct InterfaceRate: Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var rxBytesPerSecond: Double
    public var txBytesPerSecond: Double
}

public struct NetworkReading: Sendable, Equatable {
    /// Só as interfaces físicas (`en*`) que estão ativas. `lo0`, `utun*` (VPN), `bridge*`, `awdl*`, `llw*`…
    /// ficam de fora para o mesmo tráfego não contar duas vezes.
    public var interfaces: [InterfaceRate]
    /// Bytes por segundo. `nil` na primeira leitura (ainda não há delta) ou se nenhuma interface teve amostra válida.
    public var receiveBytesPerSecond: Double?
    public var sendBytesPerSecond: Double?
}

public final class NetworkCollector: MetricCollector {
    public let name = "rede"
    private var previous: [String: InterfaceCounters] = [:]
    private var previousTime: UInt64?
    /// Acima disto, uma descida do contador é um reinício da interface e não uma volta de 32 bits.
    static let maxPlausibleBytesPerSecond = 2_500_000_000.0   // 20 Gbit/s

    public init() {}

    public func reset() {
        previous = [:]
        previousTime = nil
    }

    public func collect(now: UInt64) -> NetworkReading {
        let current = Self.readCounters()
        defer {
            previous = current
            previousTime = now
        }
        guard let previousTime, now > previousTime else {
            return NetworkReading(interfaces: [], receiveBytesPerSecond: nil, sendBytesPerSecond: nil)
        }
        let dt = Double(now - previousTime) / 1_000_000_000
        let rates = Self.rates(previous: previous, current: current, seconds: dt)
        guard !rates.isEmpty else {
            return NetworkReading(interfaces: [], receiveBytesPerSecond: nil, sendBytesPerSecond: nil)
        }
        return NetworkReading(interfaces: rates,
                              receiveBytesPerSecond: rates.reduce(0) { $0 + $1.rxBytesPerSecond },
                              sendBytesPerSecond: rates.reduce(0) { $0 + $1.txBytesPerSecond })
    }

    /// Diferença entre dois valores de um contador de 32 bits; `nil` se parecer um reinício (amostra inválida).
    public static func delta(previous: UInt32, current: UInt32, seconds: Double) -> UInt64? {
        let d: UInt64 = current >= previous ? UInt64(current - previous) : UInt64(UInt32.max - previous) + UInt64(current) + 1
        guard seconds > 0 else { return nil }
        // Um salto impossível para o tempo decorrido: interface reiniciada, não tráfego.
        if current < previous, Double(d) / seconds > maxPlausibleBytesPerSecond { return nil }
        return d
    }

    /// Débito por interface = delta / tempo. Interfaces novas ou com amostra inválida ficam de fora.
    public static func rates(previous: [String: InterfaceCounters], current: [String: InterfaceCounters], seconds: Double) -> [InterfaceRate] {
        var out: [InterfaceRate] = []
        for (name, now) in current {
            guard let before = previous[name],
                  let rx = delta(previous: before.rx, current: now.rx, seconds: seconds),
                  let tx = delta(previous: before.tx, current: now.tx, seconds: seconds) else { continue }
            out.append(InterfaceRate(name: name, rxBytesPerSecond: Double(rx) / seconds, txBytesPerSecond: Double(tx) / seconds))
        }
        return out.sorted { $0.name < $1.name }
    }

    /// Interfaces físicas ativas, com os contadores atuais.
    static func readCounters() -> [String: InterfaceCounters] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [:] }
        defer { freeifaddrs(head) }
        var out: [String: InterfaceCounters] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  let data = entry.pointee.ifa_data else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard isCounted(name: name, flags: entry.pointee.ifa_flags) else { continue }
            let stats = data.assumingMemoryBound(to: if_data.self).pointee
            out[name] = InterfaceCounters(rx: stats.ifi_ibytes, tx: stats.ifi_obytes)
        }
        return out
    }

    public static func isCounted(name: String, flags: UInt32) -> Bool {
        name.hasPrefix("en") && flags & UInt32(IFF_UP) != 0 && flags & UInt32(IFF_LOOPBACK) == 0
    }
}
