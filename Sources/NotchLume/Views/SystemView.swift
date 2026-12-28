import NotchLumeMonitor
import SwiftUI

/// Separador Sistema: CPU, RAM, GPU e NPU em % e os discos (o do Mac e os externos ligados).
struct SystemView: View {
    @EnvironmentObject private var monitor: ResourceMonitor
    @EnvironmentObject private var settings: SettingsStore
    @AppStorage("notchlume.systemShowApps") private var showApps = false

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                header("SISTEMA", symbol: "gauge.with.dots.needle.67percent", trailing: monitor.chipName)
                HStack(spacing: 14) {
                    ResourceGauge(label: "CPU", value: monitor.cpu, detail: nil,
                                  help: "Processador: uso de todos os núcleos")
                    ResourceGauge(label: "RAM", value: monitor.ram,
                                  detail: "\(ResourceMonitor.gigabytes(monitor.ramUsed))/\(ResourceMonitor.gigabytes(monitor.ramTotal)) GB",
                                  help: "Memória usada, como no Monitor de Atividade")
                    ResourceGauge(label: "GPU", value: monitor.gpu, detail: nil,
                                  help: "Placa gráfica: uso do GPU")
                    ResourceGauge(label: "NPU", value: monitor.npu, detail: nil,
                                  help: "Neural Engine: tempo em que esteve a trabalhar")
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1)

            VStack(alignment: .leading, spacing: 8) {
                // Discos ou tempo nas apps: o mesmo espaço, escolhe-se no topo.
                HStack(spacing: 12) {
                    pageButton("DISCOS", symbol: "internaldrive", on: !showApps) { showApps = false }
                    if settings.moduleAppUsage {
                        pageButton("APPS HOJE", symbol: "chart.bar.fill", on: showApps) { showApps = true }
                    }
                    Spacer(minLength: 0)
                    // Abre o Monitor do Sistema (janela própria: processos, gráficos, rede…).
                    Button { MonitorWindowController.shared.show() } label: {
                        // Com pouco espaço (painel estreito) fica só o ícone, em vez de partir o texto em duas linhas.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 5) {
                                Text("MONITOR").font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(1.5)
                                Image(systemName: "arrow.up.forward.app").font(.system(size: 10, weight: .bold))
                            }
                            Image(systemName: "arrow.up.forward.app").font(.system(size: 11, weight: .bold))
                        }
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(Color.white.opacity(0.6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Abrir o Monitor do Sistema: processos, CPU por núcleo, memória, rede…")
                }
                if showApps && settings.moduleAppUsage {
                    AppUsageColumn()
                        .transition(.opacity)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 9) {
                            ForEach(monitor.disks) { DiskRow(disk: $0) }
                        }
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .onAppear { monitor.setVisible(true) }
        .onDisappear { monitor.setVisible(false) }
    }

    private func pageButton(_ title: String, symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.easeInOut(duration: 0.2)) { action() } } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                Text(title).font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(1.5).lineLimit(1).fixedSize()
            }
            .foregroundStyle(Color.white.opacity(on ? 0.85 : 0.3))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func header(_ title: String, symbol: String, trailing: String?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
            Text(title).font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(1.5)
            if let trailing {
                Spacer(minLength: 8)
                Text(trailing).font(.system(size: 10, weight: .medium)).lineLimit(1)
            }
        }
        .foregroundStyle(Color.white.opacity(0.45))
    }
}

/// Cor conforme a carga: verde, amarelo, laranja, vermelho.
private func loadColor(_ v: Double) -> Color {
    switch v {
    case ..<0.5: return Color(red: 0.35, green: 0.85, blue: 0.55)
    case ..<0.75: return Color(red: 1, green: 0.84, blue: 0.25)
    case ..<0.9: return Color(red: 1, green: 0.58, blue: 0.2)
    default: return Color(red: 1, green: 0.3, blue: 0.3)
    }
}

private struct ResourceGauge: View {
    let label: String
    let value: Double
    let detail: String?
    let help: String

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.09), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: max(0.005, min(1, value)))
                    .stroke(loadColor(value), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int((min(1, max(0, value)) * 100).rounded()))%")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
            }
            .frame(width: 54, height: 54)
            .animation(.easeOut(duration: 0.6), value: value)
            VStack(spacing: 1) {
                Text(label).font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(1)
                    .foregroundStyle(Color.white.opacity(0.75))
                Text(detail ?? " ").font(.system(size: 9, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.45))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(minWidth: 58)
        .help(help)
    }
}

private struct DiskRow: View {
    let disk: ResourceMonitor.Disk

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: disk.isInternal ? "internaldrive.fill" : "externaldrive.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.6))
                Text(disk.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Spacer(minLength: 6)
                Text("\(ResourceMonitor.diskSize(disk.available)) livres")
                    .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(loadColor(disk.fraction))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.09))
                    Capsule().fill(loadColor(disk.fraction))
                        .frame(width: max(4, geo.size.width * disk.fraction))
                }
            }
            .frame(height: 6)
            Text("\(ResourceMonitor.diskSize(disk.used)) usados de \(ResourceMonitor.diskSize(disk.total)) · \(Int((disk.fraction * 100).rounded()))%")
                .font(.system(size: 9, weight: .medium)).monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.45))
        }
    }
}
