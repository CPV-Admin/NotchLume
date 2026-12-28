import Foundation
import SwiftUI

/// Um ponto de histórico. `value == nil` = ainda sem medição (não se desenha).
public struct HistoryPoint: Identifiable, Sendable {
    public var id: Date { date }
    public var date: Date
    public var value: Double?
}

/// Tudo o que a janela mostra, num único valor: um ciclo = uma só atualização da interface.
public struct MonitorState {
    public var snapshot: MonitorSnapshot?
    /// Quantas amostras já se fizeram desde que se abriu (os débitos só existem a partir da 2.ª).
    public var sampleCount = 0
    public var cpuHistory: [HistoryPoint] = []
    public var memoryHistory: [HistoryPoint] = []
    public var receiveHistory: [HistoryPoint] = []
    public var sendHistory: [HistoryPoint] = []
    /// Raízes da tabela: processos soltos ou, com "agrupar por aplicação", aplicações com os processos dentro.
    public var nodes: [ProcessNode] = []
    public var totalProcesses = 0
    /// Quantos processos (não grupos) passam o filtro de pesquisa.
    public var matchingProcesses = 0
}

/// Dono do ciclo de amostragem partilhado e do histórico (buffers circulares fixos, só em memória).
/// O ciclo só corre enquanto a janela está à vista: `setWindowVisible(false)` pára o timer.
@MainActor
public final class MonitorStore: ObservableObject {
    public static let shared = MonitorStore()
    public static let historyLength = 120
    static let intervalKey = "notchlume.monitor.intervalo"
    static let groupKey = "notchlume.monitor.agruparPorApp"

    @Published public private(set) var state = MonitorState()
    @Published public var query = "" { didSet { if query != oldValue { rebuildRows() } } }
    @Published public var groupByApp: Bool {
        didSet {
            UserDefaults.standard.set(groupByApp, forKey: Self.groupKey)
            rebuildRows()
        }
    }
    @Published public private(set) var sortColumn: ProcessColumn = .cpu
    @Published public private(set) var sortAscending = false
    @Published public var interval: SamplingInterval {
        didSet {
            UserDefaults.standard.set(interval.rawValue, forKey: Self.intervalKey)
            if windowVisible { startSampling() }
        }
    }

    public let chipName: String = MonitorStore.readChipName()
    private let sampler = MonitorSampler()
    private var windowVisible = false
    private var cpuRing = RingBuffer<HistoryPoint>(capacity: MonitorStore.historyLength)
    private var memoryRing = RingBuffer<HistoryPoint>(capacity: MonitorStore.historyLength)
    private var rxRing = RingBuffer<HistoryPoint>(capacity: MonitorStore.historyLength)
    private var txRing = RingBuffer<HistoryPoint>(capacity: MonitorStore.historyLength)
    private var allEntries: [ProcessEntry] = []
    private let grouper = ProcessGrouper()
    public var isSampling: Bool { windowVisible }

    public init() {
        let saved = UserDefaults.standard.double(forKey: Self.intervalKey)
        interval = SamplingInterval(rawValue: saved) ?? .twoSeconds
        // Por omissão os recursos aparecem por aplicação; quem preferir por processo desliga o interruptor.
        groupByApp = UserDefaults.standard.object(forKey: Self.groupKey) as? Bool ?? true
    }

    public func setSort(_ column: ProcessColumn, ascending: Bool) {
        guard column != sortColumn || ascending != sortAscending else { return }
        sortColumn = column
        sortAscending = ascending
        rebuildRows()
    }

    /// Chamado pela janela: `true` quando está visível e não tapada; `false` ao fechar, minimizar ou tapar.
    public func setWindowVisible(_ visible: Bool) {
        guard visible != windowVisible else { return }
        windowVisible = visible
        if visible { startSampling() } else { sampler.stop() }
    }

    private func startSampling() {
        sampler.start(interval: interval) { [weak self] snapshot in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ingest(snapshot) } }
        }
    }

    private func ingest(_ s: MonitorSnapshot) {
        guard windowVisible else { return }       // um snapshot atrasado depois de fechar é descartado
        cpuRing.append(HistoryPoint(date: s.date, value: s.cpu.total))
        memoryRing.append(HistoryPoint(date: s.date, value: s.memory.usedFraction))
        rxRing.append(HistoryPoint(date: s.date, value: s.network.receiveBytesPerSecond))
        txRing.append(HistoryPoint(date: s.date, value: s.network.sendBytesPerSecond))
        allEntries = s.processes.entries
        var next = state
        next.snapshot = s
        next.sampleCount += 1
        next.cpuHistory = cpuRing.elements
        next.memoryHistory = memoryRing.elements
        next.receiveHistory = rxRing.elements
        next.sendHistory = txRing.elements
        next.totalProcesses = allEntries.count
        (next.nodes, next.matchingProcesses) = buildNodes()
        state = next
    }

    private func rebuildRows() {
        guard !allEntries.isEmpty else { return }
        var next = state
        (next.nodes, next.matchingProcesses) = buildNodes()
        state = next
    }

    private func buildNodes() -> ([ProcessNode], Int) {
        let roots = groupByApp ? grouper.group(allEntries) : allEntries.map(ProcessNode.init(entry:))
        return Self.filterAndSort(roots, query: query, column: sortColumn, ascending: sortAscending)
    }

    /// Pesquisa por nome (sem acentos nem maiúsculas) ou PID, e ordenação (também dentro de cada grupo).
    /// Devolve as raízes e quantos processos passaram o filtro.
    nonisolated static func filterAndSort(_ roots: [ProcessNode], query: String, column: ProcessColumn, ascending: Bool) -> ([ProcessNode], Int) {
        let q = query.trimmingCharacters(in: .whitespaces)
        func matches(_ n: ProcessNode) -> Bool {
            n.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil || (n.pid.map { String($0).contains(q) } ?? false)
        }
        var out: [ProcessNode] = []
        if q.isEmpty {
            out = roots
        } else {
            for r in roots {
                if !r.isGroup { if matches(r) { out.append(r) }; continue }
                if matches(r) { out.append(r); continue }      // o nome da app coincide: mostra tudo
                let kept = r.children.filter(matches)
                if !kept.isEmpty { r.children = kept; out.append(r) }
            }
        }
        func order(_ nodes: inout [ProcessNode]) {
            // Desempate estável por PID/nome, para as linhas não saltarem entre ciclos.
            nodes.sort { a, b in
                if column.isOrdered(a, b) != column.isOrdered(b, a) { return column.isOrdered(a, b) == ascending }
                if a.pidKey != b.pidKey { return a.pidKey < b.pidKey }
                return a.nameKey < b.nameKey
            }
        }
        order(&out)
        for n in out where n.isGroup { order(&n.children) }
        let count = out.reduce(0) { $0 + ($1.isGroup ? $1.children.count : 1) }
        return (out, count)
    }

    private static func readChipName() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 0 else { return "Mac" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }
}
