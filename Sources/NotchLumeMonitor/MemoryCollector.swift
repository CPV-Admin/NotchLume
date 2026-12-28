import Darwin
import Foundation

public struct SwapUsage: Sendable, Equatable {
    public var total: UInt64
    public var used: UInt64
    public var free: UInt64
    public var encrypted: Bool
}

public enum MemoryPressure: Int, Sendable, Equatable {
    case normal = 1, warning = 2, critical = 4
}

public struct MemoryReading: Sendable, Equatable {
    public var total: UInt64
    /// Como o Monitor de Atividade: memória das apps + fixa (wired) + comprimida.
    public var used: UInt64
    public var app: UInt64
    public var wired: UInt64
    public var compressed: UInt64
    public var active: UInt64
    public var inactive: UInt64
    public var free: UInt64
    /// Ficheiros em cache (a memória que o sistema liberta quando precisa).
    public var cachedFiles: UInt64
    /// `nil` se o sistema não indicar a pressão.
    public var pressure: MemoryPressure?
    /// `nil` se `vm.swapusage` não estiver disponível.
    public var swap: SwapUsage?

    public var usedFraction: Double { total > 0 ? min(1, Double(used) / Double(total)) : 0 }
}

public final class MemoryCollector: MetricCollector {
    public let name = "memoria"
    public init() {}
    public func reset() {}

    public static let totalBytes: UInt64 = {
        var size: UInt64 = 0
        var len = MemoryLayout<UInt64>.size
        if sysctlbyname("hw.memsize", &size, &len, nil, 0) == 0, size > 0 { return size }
        return ProcessInfo.processInfo.physicalMemory
    }()

    public func collect(now: UInt64) -> MemoryReading {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let page = UInt64(vm_kernel_page_size)
        var reading = MemoryReading(total: Self.totalBytes, used: 0, app: 0, wired: 0, compressed: 0, active: 0,
                                    inactive: 0, free: 0, cachedFiles: 0, pressure: Self.readPressure(), swap: Self.readSwap())
        if result == KERN_SUCCESS {
            let app = Self.appPages(internalPages: UInt64(stats.internal_page_count), purgeable: UInt64(stats.purgeable_count))
            reading.app = app * page
            reading.wired = UInt64(stats.wire_count) * page
            reading.compressed = UInt64(stats.compressor_page_count) * page
            reading.active = UInt64(stats.active_count) * page
            reading.inactive = UInt64(stats.inactive_count) * page
            reading.free = UInt64(stats.free_count) * page
            reading.cachedFiles = (UInt64(stats.external_page_count) + UInt64(stats.purgeable_count)) * page
            reading.used = reading.app + reading.wired + reading.compressed
        }
        return reading
    }

    /// Páginas das apps = internas − purgáveis, sem dar a volta se o kernel as ler fora de ordem.
    public static func appPages(internalPages: UInt64, purgeable: UInt64) -> UInt64 {
        internalPages >= purgeable ? internalPages - purgeable : 0
    }

    /// Só `sysctl`: sem `swapusage` o macOS não diz; nada de estimativas.
    static func readSwap() -> SwapUsage? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return SwapUsage(total: usage.xsu_total, used: usage.xsu_used, free: usage.xsu_avail, encrypted: usage.xsu_encrypted != 0)
    }

    static func readPressure() -> MemoryPressure? {
        guard let level = sysctlInt("kern.memorystatus_vm_pressure_level") else { return nil }
        return MemoryPressure(rawValue: level)
    }
}
