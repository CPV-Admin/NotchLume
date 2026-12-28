import Charts
import SwiftUI

/// Conteúdo da janela do Monitor do Sistema. Estilo do notch: fundo preto, texto branco, fontes arredondadas.
public struct MonitorView: View {
    @ObservedObject var store: MonitorStore

    public init(store: MonitorStore) { self.store = store }

    private var snapshot: MonitorSnapshot? { store.state.snapshot }

    public var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().overlay(Color.white.opacity(0.08))
            HStack(alignment: .top, spacing: 0) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 12) {
                        CPUCard(state: store.state)
                        MemoryCard(state: store.state)
                        NetworkCard(state: store.state)
                        StorageCard(storage: snapshot?.storage)
                    }
                    .padding(14)
                }
                .frame(width: 400)
                Divider().overlay(Color.white.opacity(0.08))
                ProcessPanel(store: store)
            }
        }
        .frame(minWidth: 1020, minHeight: 640)
        .background(Color.black)
        .preferredColorScheme(.dark)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: "gauge.with.dots.needle.67percent").foregroundStyle(Color.white.opacity(0.6))
            Text("Monitor do Sistema").font(.system(size: 14, weight: .bold, design: .rounded))
            Text(store.chipName).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.45)).lineLimit(1)
            Spacer()
            Text("Atualizar a cada").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.55))
            Picker("Intervalo", selection: $store.interval) {
                ForEach(SamplingInterval.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 140)
        }
        .padding(.horizontal, 16)
        .padding(.top, 34)      // espaço da barra de título transparente
        .padding(.bottom, 10)
    }
}

// MARK: - Cartões

private struct Card<Content: View>: View {
    let title: String
    let symbol: String
    var trailing: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                Text(title).font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(1.5)
                Spacer(minLength: 6)
                if let trailing {
                    Text(trailing).font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(.white)
                }
            }
            .foregroundStyle(Color.white.opacity(0.5))
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.05)))
    }
}

private func caption(_ s: String) -> some View {
    Text(s).font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(Color.white.opacity(0.5))
}

/// Gráfico de área com o histórico (0…1). Sem animação: mexer 120 pontos de 1 em 1 s custava CPU à toa.
private struct HistoryChart: View {
    let points: [HistoryPoint]
    let color: Color

    var body: some View {
        let valid = points.compactMap { p in p.value.map { (p.date, $0) } }
        Chart {
            ForEach(valid, id: \.0) { date, v in
                AreaMark(x: .value("Hora", date), y: .value("Uso", v)).foregroundStyle(color.opacity(0.22))
                LineMark(x: .value("Hora", date), y: .value("Uso", v)).foregroundStyle(color)
            }
        }
        .chartYScale(domain: 0...1)
        .chartYAxis {
            AxisMarks(values: [0, 0.5, 1]) { v in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int(d * 100))%").font(.system(size: 8)) } }
            }
        }
        .chartXAxis(.hidden)
        .animation(nil, value: points.count)
        .frame(height: 70)
        .overlay { if valid.isEmpty { caption("A medir…") } }
    }
}

private struct CPUCard: View {
    let state: MonitorState

    var body: some View {
        let cpu = state.snapshot?.cpu
        Card(title: "CPU", symbol: "cpu", trailing: Fmt.percent(cpu?.total)) {
            HistoryChart(points: state.cpuHistory, color: monitorLoadColor(cpu?.total ?? 0))
            if let perCore = cpu?.perCore {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(Array(perCore.enumerated()), id: \.offset) { index, v in
                        VStack(spacing: 3) {
                            ZStack(alignment: .bottom) {
                                Capsule().fill(Color.white.opacity(0.08))
                                Capsule().fill(monitorLoadColor(v)).frame(height: max(3, 40 * v))
                            }
                            .frame(height: 40)
                            Text("\(index)").font(.system(size: 8, weight: .medium)).foregroundStyle(Color.white.opacity(0.4))
                        }
                        .frame(maxWidth: .infinity)
                        .help("Núcleo \(index): \(Fmt.percent(v))")
                    }
                }
            } else {
                caption("Por núcleo: a medir…")
            }
            if let cpu {
                caption("\(cpu.logicalCores) núcleos lógicos" + levelsText(cpu.levels))
            }
        }
    }

    /// Só a contagem por nível que o macOS indica; sem dizer qual é "de eficiência" (a API pública não o garante).
    private func levelsText(_ levels: [Int]) -> String {
        guard levels.count > 1 else { return "" }
        return " · níveis de desempenho: " + levels.enumerated().map { "nível \($0.offset) com \($0.element)" }.joined(separator: ", ")
    }
}

private struct MemoryCard: View {
    let state: MonitorState

    var body: some View {
        let m = state.snapshot?.memory
        Card(title: "MEMÓRIA", symbol: "memorychip",
             trailing: m.map { "\(Fmt.memoryBytes($0.used)) de \(Fmt.memoryBytes($0.total))" } ?? Fmt.dash) {
            HistoryChart(points: state.memoryHistory, color: monitorLoadColor(m?.usedFraction ?? 0))
            if let m {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 2) {
                    GridRow { stat("Apps", m.app); stat("Fixa", m.wired) }
                    GridRow { stat("Comprimida", m.compressed); stat("Ficheiros em cache", m.cachedFiles) }
                    GridRow { stat("Ativa", m.active); stat("Livre", m.free) }
                }
                Divider().overlay(Color.white.opacity(0.08))
                HStack {
                    caption("Pressão da memória")
                    Spacer()
                    pressureLabel(m.pressure)
                }
                HStack {
                    caption("Swap")
                    Spacer()
                    if let swap = m.swap {
                        caption("\(Fmt.memoryBytes(swap.used)) usados de \(Fmt.memoryBytes(swap.total))")
                    } else {
                        caption(Fmt.unavailable)
                    }
                }
            } else {
                caption("A medir…")
            }
        }
    }

    private func stat(_ name: String, _ bytes: UInt64) -> some View {
        HStack(spacing: 4) {
            caption(name)
            Spacer(minLength: 2)
            Text(Fmt.memoryBytes(bytes)).font(.system(size: 10, weight: .semibold)).monospacedDigit()
        }
    }

    private func pressureLabel(_ p: MemoryPressure?) -> some View {
        let (text, color): (String, Color) = switch p {
        case .normal: ("Normal", .green)
        case .warning: ("Aviso", .orange)
        case .critical: ("Crítica", .red)
        case nil: (Fmt.unavailable, Color.white.opacity(0.5))
        }
        return Text(text).font(.system(size: 10, weight: .bold)).foregroundStyle(color)
    }
}

private struct NetworkCard: View {
    let state: MonitorState

    var body: some View {
        let net = state.snapshot?.network
        let measuring = state.sampleCount < 2
        Card(title: "REDE", symbol: "network",
             trailing: nil) {
            HStack(spacing: 14) {
                Label(measuring ? "A medir…" : (net?.receiveBytesPerSecond != nil ? Fmt.rate(net?.receiveBytesPerSecond) : Fmt.unavailable),
                      systemImage: "arrow.down").foregroundStyle(Color.cyan)
                Label(measuring ? "A medir…" : (net?.sendBytesPerSecond != nil ? Fmt.rate(net?.sendBytesPerSecond) : Fmt.unavailable),
                      systemImage: "arrow.up").foregroundStyle(Color.orange)
                Spacer()
            }
            .font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
            RateChart(rx: state.receiveHistory, tx: state.sendHistory)
            caption("Interfaces físicas ativas (en*); VPN e pontes não contam a dobrar")
        }
    }
}

private struct RateChart: View {
    let rx: [HistoryPoint]
    let tx: [HistoryPoint]

    var body: some View {
        let down = rx.compactMap { p in p.value.map { (p.date, $0) } }
        let up = tx.compactMap { p in p.value.map { (p.date, $0) } }
        Chart {
            ForEach(down, id: \.0) { LineMark(x: .value("Hora", $0.0), y: .value("Bytes/s", $0.1), series: .value("Sentido", "Receção")).foregroundStyle(Color.cyan) }
            ForEach(up, id: \.0) { LineMark(x: .value("Hora", $0.0), y: .value("Bytes/s", $0.1), series: .value("Sentido", "Envio")).foregroundStyle(Color.orange) }
        }
        .chartYAxis {
            AxisMarks { v in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.rate(d)).font(.system(size: 8)) } }
            }
        }
        .chartXAxis(.hidden)
        .animation(nil, value: rx.count)
        .frame(height: 70)
    }
}

private struct StorageCard: View {
    let storage: StorageReading?

    var body: some View {
        Card(title: "ARMAZENAMENTO", symbol: "internaldrive") {
            if let volumes = storage?.volumes, !volumes.isEmpty {
                ForEach(volumes) { v in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(v.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                            Spacer()
                            Text("\(Fmt.fileBytes(v.available)) livres").font(.system(size: 10, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(monitorLoadColor(v.fraction))
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.09))
                                Capsule().fill(monitorLoadColor(v.fraction)).frame(width: max(4, geo.size.width * v.fraction))
                            }
                        }
                        .frame(height: 6)
                        caption("\(Fmt.fileBytes(v.used)) usados de \(Fmt.fileBytes(v.total)) · \(Fmt.percent(v.fraction))")
                    }
                }
            } else {
                caption(storage == nil ? "A medir…" : Fmt.unavailable)
            }
        }
    }
}

// MARK: - Processos

private struct ProcessPanel: View {
    @ObservedObject var store: MonitorStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.rectangle").font(.system(size: 10, weight: .bold))
                Text("PROCESSOS").font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(1.5)
                Text("\(store.state.matchingProcesses) de \(store.state.totalProcesses)")
                    .font(.system(size: 10, weight: .medium)).monospacedDigit()
                Spacer()
                Toggle("Agrupar por aplicação", isOn: $store.groupByApp)
                    .toggleStyle(.switch).controlSize(.mini)
                    .font(.system(size: 10, weight: .medium))
                    .help("Junta os processos de cada app (ex.: os helpers do navegador) numa só linha, com a soma só do que foi lido")
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 10))
                    TextField("Pesquisar por nome ou PID", text: $store.query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                    if !store.query.isEmpty {
                        Button { store.query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 10)) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .frame(width: 230)
                .background(Capsule().fill(Color.white.opacity(0.08)))
            }
            .foregroundStyle(Color.white.opacity(0.55))

            ProcessTableView(nodes: store.state.nodes, sortColumn: store.sortColumn, ascending: store.sortAscending) {
                store.setSort($0, ascending: $1)
            }
            Text("“—”: o macOS não deixa ler este valor (processo de outro utilizador) ou ainda não há uma 2.ª amostra. “≥”: soma parcial, algum processo do grupo não é legível. CPU em % de um núcleo.")
                .font(.system(size: 9)).foregroundStyle(Color.white.opacity(0.4))
        }
        .padding(14)
    }
}
