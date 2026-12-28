import Darwin
import Foundation

/// PID + hora de arranque: os PIDs são reutilizados, esta chave não.
public struct ProcessKey: Hashable, Sendable {
    public var pid: Int32
    public var startSeconds: UInt64
}

public struct ProcessEntry: Identifiable, Sendable, Equatable {
    public var id: ProcessKey
    public var pid: Int32 { id.pid }
    public var parentPID: Int32
    public var name: String
    /// Caminho do executável (`proc_pidpath`). `nil` se o macOS não o deixa ler (processos de outros utilizadores).
    public var path: String?
    public var user: String?
    /// % de um núcleo (pode passar de 100 com várias threads). `nil` = sem permissão ou 1.ª leitura.
    public var cpuPercent: Double?
    /// Pegada de memória (`ri_phys_footprint`, o que o Monitor de Atividade mostra). `nil` = sem permissão.
    public var memoryBytes: UInt64?
    public var threads: Int?
}

public struct ProcessReading: Sendable, Equatable {
    public var entries: [ProcessEntry]
}

public final class ProcessCollector: MetricCollector {
    public let name = "processos"
    private var previousCPU: [ProcessKey: UInt64] = [:]
    private var previousTime: UInt64?
    private var userNames: [UInt32: String] = [:]

    public init() {}

    public func reset() {
        previousCPU = [:]
        previousTime = nil
    }

    public func collect(now: UInt64) -> ProcessReading {
        let wall: Double? = previousTime.flatMap { now > $0 ? Double(now - $0) : nil }
        var currentCPU: [ProcessKey: UInt64] = [:]
        var entries: [ProcessEntry] = []
        for pid in Self.listPIDs() {
            guard var entry = readProcess(pid: pid) else { continue }
            if let cpuNs = Self.cpuTimeNanoseconds(pid: pid) {
                currentCPU[entry.id] = cpuNs
                if let wall, let before = previousCPU[entry.id], cpuNs >= before {
                    entry.cpuPercent = Double(cpuNs - before) / wall * 100
                }
            }
            if let (footprint, threads) = Self.memoryAndThreads(pid: pid) {
                entry.memoryBytes = footprint
                entry.threads = threads
            }
            entries.append(entry)
        }
        previousCPU = currentCPU
        previousTime = now
        return ProcessReading(entries: entries)
    }

    /// CPU% por delta de tempo de CPU (utilizador+sistema) sobre o tempo real. Puro, para testes.
    public static func cpuPercent(previousNs: UInt64, currentNs: UInt64, wallNs: UInt64) -> Double? {
        guard wallNs > 0, currentNs >= previousNs else { return nil }
        return Double(currentNs - previousNs) / Double(wallNs) * 100
    }

    // MARK: libproc

    static func listPIDs() -> [Int32] {
        let bytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard bytes > 0 else { return [] }
        // Folga: podem aparecer processos entre as duas chamadas.
        var pids = [Int32](repeating: 0, count: Int(bytes) / MemoryLayout<Int32>.size + 64)
        let written = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard written > 0 else { return [] }
        return pids.prefix(Int(written) / MemoryLayout<Int32>.size).filter { $0 > 0 }
    }

    /// Nome, utilizador e pai de qualquer processo. Os de outros utilizadores (root, serviços do sistema)
    /// recusam o `proc_bsdinfo` completo, mas dão a versão curta; a hora de arranque vem do `sysctl`.
    private func readProcess(pid: Int32) -> ProcessEntry? {
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size {
            let key = ProcessKey(pid: pid, startSeconds: bsd.pbi_start_tvsec)
            return ProcessEntry(id: key, parentPID: Int32(bitPattern: bsd.pbi_ppid), name: Self.processName(pid: pid, bsd: bsd),
                                path: Self.executablePath(pid: pid), user: userName(uid: bsd.pbi_uid),
                                cpuPercent: nil, memoryBytes: nil, threads: nil)
        }
        var short = proc_bsdshortinfo()
        let shortSize = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &short, shortSize) == shortSize else { return nil }
        let key = ProcessKey(pid: pid, startSeconds: Self.startSeconds(pid: pid) ?? 0)
        var comm = short.pbsi_comm
        let fallback = withUnsafePointer(to: &comm) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) { String(cString: $0) }
        }
        let name = Self.pathName(pid: pid) ?? (fallback.isEmpty ? "(sem nome)" : fallback)
        return ProcessEntry(id: key, parentPID: Int32(bitPattern: short.pbsi_ppid), name: name,
                            path: Self.executablePath(pid: pid), user: userName(uid: short.pbsi_uid),
                            cpuPercent: nil, memoryBytes: nil, threads: nil)
    }

    private static func startSeconds(pid: Int32) -> UInt64? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return UInt64(info.kp_proc.p_un.__p_starttime.tv_sec)
    }

    static func executablePath(pid: Int32) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        let full = String(cString: path)
        return full.isEmpty ? nil : full
    }

    private static func pathName(pid: Int32) -> String? {
        guard let full = executablePath(pid: pid) else { return nil }
        let last = (full as NSString).lastPathComponent
        return last.isEmpty ? nil : last
    }

    private static func processName(pid: Int32, bsd: proc_bsdinfo) -> String {
        // O nome do executável (pode ser comprido, ex. "Google Chrome Helper (Renderer)"); só dá para o próprio utilizador.
        if let fromPath = pathName(pid: pid) { return fromPath }
        var long = bsd.pbi_name
        let fromName = withUnsafePointer(to: &long) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(2 * MAXCOMLEN)) { String(cString: $0) }
        }
        if !fromName.isEmpty { return fromName }
        var short = bsd.pbi_comm
        let fromComm = withUnsafePointer(to: &short) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) { String(cString: $0) }
        }
        return fromComm.isEmpty ? "(sem nome)" : fromComm
    }

    private func userName(uid: UInt32) -> String? {
        if let cached = userNames[uid] { return cached }
        var pwd = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 1024)
        let name: String
        if getpwuid_r(uid, &pwd, &buffer, buffer.count, &result) == 0, result != nil {
            name = String(cString: pwd.pw_name)
        } else {
            name = String(uid)
        }
        userNames[uid] = name
        return name
    }

    /// Tempo de CPU acumulado (utilizador + sistema) em ns. As unidades de `ri_*_time` são mach absolute time.
    static func cpuTimeNanoseconds(pid: Int32) -> UInt64? {
        guard let usage = rusage(pid: pid) else { return nil }
        return MonotonicClock.nanoseconds(fromMach: usage.ri_user_time &+ usage.ri_system_time)
    }

    private static func memoryAndThreads(pid: Int32) -> (UInt64, Int)? {
        guard let usage = rusage(pid: pid) else { return nil }
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        let threads: Int? = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size ? Int(info.pti_threadnum) : nil
        guard let threads else { return nil }
        return (usage.ri_phys_footprint, threads)
    }

    private static func rusage(pid: Int32) -> rusage_info_v4? {
        var usage = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 ? usage : nil
    }
}
