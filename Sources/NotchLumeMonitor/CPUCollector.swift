import Darwin
import Foundation

public struct CPUReading: Sendable, Equatable {
    /// 0…1, todos os núcleos juntos. `nil` na primeira leitura (precisa de um delta).
    public var total: Double?
    /// 0…1 por núcleo lógico, pela ordem do kernel (a ordem NÃO diz se é núcleo de eficiência ou de desempenho).
    public var perCore: [Double]?
    public var logicalCores: Int
    /// Núcleos lógicos por nível de desempenho (`hw.perflevelN.logicalcpu`). Vazio se o sistema não o indica.
    public var levels: [Int]
}

public final class CPUCollector: MetricCollector {
    public let name = "cpu"
    private var previous: [UInt32] = []
    private let states = Int(CPU_STATE_MAX)
    public let levels: [Int]

    public init() {
        levels = Self.readLevels()
    }

    public func reset() { previous = [] }

    public func collect(now: UInt64) -> CPUReading {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else {
            return CPUReading(total: nil, perCore: nil, logicalCores: ProcessInfo.processInfo.activeProcessorCount, levels: levels)
        }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        let current = (0..<Int(infoCount)).map { UInt32(bitPattern: info[$0]) }
        defer { previous = current }
        let usage = Self.usage(previous: previous, current: current, states: states)
        return CPUReading(total: usage?.total, perCore: usage?.perCore, logicalCores: Int(count), levels: levels)
    }

    /// Cálculo puro (testável): ticks por núcleo, `states` por núcleo (user, system, idle, nice).
    /// Os contadores são de 32 bits e podem dar a volta, daí a subtração com `&-`.
    public static func usage(previous: [UInt32], current: [UInt32], states: Int = 4) -> (total: Double, perCore: [Double])? {
        guard states > 0, previous.count == current.count, !current.isEmpty, current.count % states == 0 else { return nil }
        let idleIndex = Int(CPU_STATE_IDLE)
        var busyAll: UInt64 = 0, totalAll: UInt64 = 0
        var perCore: [Double] = []
        for core in 0..<(current.count / states) {
            var busy: UInt64 = 0, total: UInt64 = 0
            for state in 0..<states {
                let d = UInt64(current[core * states + state] &- previous[core * states + state])
                total += d
                if state != idleIndex { busy += d }
            }
            perCore.append(total > 0 ? Double(busy) / Double(total) : 0)
            busyAll += busy
            totalAll += total
        }
        guard totalAll > 0 else { return nil }
        return (Double(busyAll) / Double(totalAll), perCore)
    }

    private static func readLevels() -> [Int] {
        guard let n = sysctlInt("hw.nperflevels"), n > 0, n < 8 else { return [] }
        var out: [Int] = []
        for i in 0..<n {
            guard let c = sysctlInt("hw.perflevel\(i).logicalcpu") else { return [] }
            out.append(c)
        }
        return out
    }
}

/// `sysctlbyname` para inteiros de 32 ou 64 bits; `nil` se a chave não existir.
func sysctlInt(_ name: String) -> Int? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size == 4 || size == 8 else { return nil }
    if size == 4 {
        var v: Int32 = 0
        guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return nil }
        return Int(v)
    }
    var v: Int64 = 0
    guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return nil }
    return Int(v)
}
