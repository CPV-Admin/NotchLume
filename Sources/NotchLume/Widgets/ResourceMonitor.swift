import AppKit
import Darwin
import IOKit

/// Monitor de recursos: CPU, RAM, GPU, NPU (Neural Engine) e discos.
/// Só mede enquanto o separador Sistema está à vista.
@MainActor
final class ResourceMonitor: ObservableObject {
    struct Disk: Identifiable, Equatable {
        let id: String          // caminho do volume
        let name: String
        let total: Int64
        let available: Int64
        let isInternal: Bool
        var used: Int64 { max(0, total - available) }
        var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    }

    @Published private(set) var cpu: Double = 0
    @Published private(set) var gpu: Double = 0
    @Published private(set) var npu: Double = 0
    @Published private(set) var ramUsed: UInt64 = 0
    let ramTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    @Published private(set) var disks: [Disk] = []
    let chipName: String = ResourceMonitor.readChipName()

    var ram: Double { ramTotal > 0 ? Double(ramUsed) / Double(ramTotal) : 0 }

    private var timer: Timer?
    private var visibleCount = 0
    private var previousTicks: [UInt32] = []
    private var ticks = 0
    private let npuSampler = NPUSampler()

    // MARK: Ciclo de vida

    func setVisible(_ visible: Bool) {
        visibleCount = max(0, visibleCount + (visible ? 1 : -1))
        if visibleCount > 0, timer == nil {
            npuSampler.start()
            previousTicks = []
            update(full: true)
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.update(full: false) }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if visibleCount == 0, let t = timer {
            t.invalidate()
            timer = nil
            npuSampler.stop()
        }
    }

    private func update(full: Bool) {
        ticks += 1
        cpu = readCPU() ?? cpu
        ramUsed = Self.readRAMUsed() ?? ramUsed
        gpu = Self.readGPU() ?? gpu
        npu = npuSampler.takeFraction()
        // Os discos mudam devagar: a cada 5 s (e logo ao abrir).
        if full || ticks % 5 == 0 {
            let list = Self.readDisks()
            if list != disks { disks = list }
        }
    }

    // MARK: CPU

    private func readCPU() -> Double? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        let current = (0..<Int(infoCount)).map { UInt32(bitPattern: info[$0]) }
        defer { previousTicks = current }
        guard previousTicks.count == current.count else { return nil }
        var busy: UInt64 = 0, total: UInt64 = 0
        let states = Int(CPU_STATE_MAX)
        for core in 0..<Int(count) {
            for state in 0..<states {
                let d = UInt64(current[core * states + state] &- previousTicks[core * states + state])
                total += d
                if state != Int(CPU_STATE_IDLE) { busy += d }
            }
        }
        return total > 0 ? Double(busy) / Double(total) : 0
    }

    // MARK: RAM (como o Monitor de Atividade: memória das apps + residente + comprimida)

    private static func readRAMUsed() -> UInt64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = UInt64(vm_kernel_page_size)
        let app = UInt64(stats.internal_page_count) &- UInt64(stats.purgeable_count)
        return (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
    }

    // MARK: GPU

    private static func readGPU() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                  let value = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            best = max(best ?? 0, value / 100)
        }
        return best.map { min(1, max(0, $0)) }
    }

    // MARK: Discos

    private static func readDisks() -> [Disk] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeLocalizedNameKey, .volumeTotalCapacityKey,
                                      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
                                      .volumeIsInternalKey, .volumeIsRootFileSystemKey, .volumeIsLocalKey,
                                      .volumeIsBrowsableKey, .volumeIsReadOnlyKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var list: [Disk] = []
        for url in urls {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), let total = v.volumeTotalCapacity, total > 0 else { continue }
            let isRoot = v.volumeIsRootFileSystem ?? (url.path == "/")
            let isInternal = v.volumeIsInternal ?? false
            // O disco do Mac (o de arranque) e discos externos ligados; ignora imagens de disco só de leitura.
            if !isRoot {
                guard !isInternal, v.volumeIsLocal ?? false, v.volumeIsBrowsable ?? true, !(v.volumeIsReadOnly ?? false) else { continue }
            }
            let available = v.volumeAvailableCapacityForImportantUsage ?? Int64(v.volumeAvailableCapacity ?? 0)
            let name = v.volumeLocalizedName ?? v.volumeName ?? url.lastPathComponent
            list.append(Disk(id: url.path, name: name, total: Int64(total), available: available, isInternal: isRoot))
        }
        return list.sorted { ($0.isInternal ? 0 : 1, $0.name.lowercased()) < ($1.isInternal ? 0 : 1, $1.name.lowercased()) }
    }

    private static func readChipName() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 0 else { return "Mac" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }

    // MARK: Formatação

    static func gigabytes(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824
        // Números redondos (o total, ex.: 24) sem casas; o resto com uma casa decimal.
        if abs(gb - gb.rounded()) < 0.05 && bytes == ProcessInfo.processInfo.physicalMemory { return String(format: "%.0f", gb) }
        return String(format: "%.1f", gb).replacingOccurrences(of: ".", with: ",")
    }

    static func diskSize(_ bytes: Int64) -> String {
        // Como o Finder (1 GB = 1000³), com duas casas decimais.
        let gb = Double(bytes) / 1_000_000_000
        func num(_ v: Double, _ decimals: Int) -> String {
            String(format: "%.\(decimals)f", v).replacingOccurrences(of: ".", with: ",")
        }
        if gb >= 1000 { return num(gb / 1000, 2) + " TB" }
        if gb >= 1 { return num(gb, 2) + " GB" }
        return num(gb * 1000, 0) + " MB"
    }
}

/// O NPU não dá uma percentagem pronta: vemos 10 vezes por segundo se o Neural Engine está ligado
/// (o macOS só o liga quando há trabalho) e a percentagem é o tempo em que esteve a trabalhar.
final class NPUSampler: @unchecked Sendable {
    private let queue = DispatchQueue(label: "notchlume.npu", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var service: io_service_t = 0
    private let lock = NSLock()
    private var on = 0
    private var samples = 0

    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            if service == 0 { service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("H11ANEIn")) }
            guard service != 0 else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(20))
            t.setEventHandler { [weak self] in self?.sample() }
            t.resume()
            timer = t
        }
    }

    func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            lock.lock(); on = 0; samples = 0; lock.unlock()
        }
    }

    private func sample() {
        let pm = IORegistryEntryCreateCFProperty(service, "IOPowerManagement" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any]
        let powered = ((pm?["CurrentPowerState"] as? NSNumber)?.intValue ?? 0) > 0
        lock.lock()
        samples += 1
        if powered { on += 1 }
        lock.unlock()
    }

    /// Fração do tempo ligado desde a última leitura (e recomeça a contar).
    func takeFraction() -> Double {
        lock.lock()
        defer { on = 0; samples = 0; lock.unlock() }
        return samples > 0 ? Double(on) / Double(samples) : 0
    }
}
