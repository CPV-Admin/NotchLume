import AVFoundation
import AppKit
import SwiftUI

// MARK: Encomendas

/// O mesmo editor no separador Encomendas e em Definições › Módulos.
struct ParcelKeyEditor: View {
    @EnvironmentObject private var parcels: ParcelTracker
    @State private var draft = ""
    @Binding var guide: Bool
    @State private var confirmRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: "key.fill")
                SecureField(parcels.hasKey ? "Nova chave 17TRACK" : "A tua chave 17TRACK", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                Button(parcels.hasKey ? "Substituir" : "Guardar", action: save)
                    .disabled(ParcelCredentials.normalize(draft) == nil)
                if parcels.hasKey {
                    Button(confirmRemoval ? "Confirmar remoção" : "Remover") {
                        if confirmRemoval {
                            Task {
                                if await parcels.setKey(nil) { draft = "" }
                                confirmRemoval = false
                            }
                        } else { confirmRemoval = true }
                    }
                    if confirmRemoval { Button("Cancelar") { confirmRemoval = false } }
                }
                Button(guide ? "Fechar guia" : "Guia 17TRACK") { guide.toggle() }
            }
            .controlSize(.small)
            .disabled(parcels.updatingKey)
            if let error = parcels.trackingError {
                Text(error).font(.caption).foregroundStyle(.orange)
            } else if parcels.hasKey && !guide {
                Text("Chave 17TRACK guardada no Porta-chaves.").font(.caption).foregroundStyle(.secondary)
            }
            if guide {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        Link("1. Abre o painel da API do 17TRACK ↗", destination: URL(string: "https://admin.17track.net/api/dashboard")!)
                        Text("2. Entra na tua conta de API e copia a Security Key em Settings.")
                        Text("3. Cola a chave no campo acima e escolhe Guardar ou Substituir.")
                        Text("4. Fecha o guia e adiciona o código com + em Encomendas. Aplica-se a quota da tua conta.")
                        Text("Sem chave, guarda os códigos e abre o seguimento no navegador.")
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, maxHeight: 122, alignment: .leading)
                .layoutPriority(1)
            }
        }
        .onDisappear { draft = ""; confirmRemoval = false }
    }

    private func save() {
        guard let value = ParcelCredentials.normalize(draft) else { return }
        confirmRemoval = false
        Task {
            if await parcels.setKey(value) { draft = "" }
        }
    }
}

struct ParcelsView: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var parcels: ParcelTracker
    @State private var code = ""
    @State private var name = ""
    @State private var carrier: Int?
    /// Pesquisa de transportadora aberta: "" para a nova encomenda, ou o código da encomenda a mudar.
    @State private var searching: String?
    @State private var expanded: String?
    @State private var showGuide = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ParcelKeyEditor(guide: $showGuide)
            if !showGuide {
                parcelFields
                parcelList
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .foregroundStyle(.white)
        .onAppear { parcels.refreshIfStale() }
        .overlay {
            if let target = searching {
                CarrierSearch { key in
                    if let key {
                        if target.isEmpty { carrier = key }
                        else if let p = parcels.parcels.first(where: { $0.code == target }) { parcels.setCarrier(p, to: key) }
                    }
                    searching = nil
                }
                .transition(.opacity)
            }
        }
    }

    private var parcelFields: some View {
        HStack(spacing: 6) {
            field("Código de seguimento", text: $code)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .trailing) {
                    // Colar o código diretamente da área de transferência.
                    Button {
                        if let s = NSPasteboard.general.string(forType: .string) {
                            code = s.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.6))
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .help("Colar")
                }
            field("Nome (opcional)", text: $name)
                .frame(width: 130)
            CarrierMenu(selected: carrier, compact: false, onPick: { carrier = $0 },
                        onOther: { searching = "" })
            Button {
                parcels.add(code: code, name: name, carrier: carrier)
                code = ""; name = ""; carrier = nil
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(.black)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(vm.glowColor))
            }
            .buttonStyle(PressableStyle())
            .disabled(code.count < 6)
            .opacity(code.count < 6 ? 0.4 : 1)
        }
    }

    @ViewBuilder
    private var parcelList: some View {
        if parcels.parcels.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "shippingbox").font(.system(size: 22))
                Text("Adiciona o código de seguimento da encomenda.")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                if !parcels.hasKey {
                    Text("Abre o Guia 17TRACK para configurares as atualizações automáticas.")
                        .font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.4))
                }
            }
            .foregroundStyle(Color.white.opacity(0.55))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(parcels.parcels) { p in
                        ParcelRow(parcel: p, expanded: expanded == p.code, onOther: { searching = p.code }) {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                expanded = expanded == p.code ? nil : p.code
                            }
                        }
                    }
                }
            }
        }
    }

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08)))
            .onSubmit {
                parcels.add(code: code, name: name, carrier: carrier)
                code = ""; name = ""; carrier = nil
            }
    }
}

private struct ParcelRow: View {
    let parcel: ParcelTracker.Parcel
    let expanded: Bool
    let onOther: () -> Void
    let toggle: () -> Void
    @EnvironmentObject private var parcels: ParcelTracker
    @State private var hovering = false

    private static let when: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "pt_PT")
        f.dateFormat = "d MMM, HH:mm"
        return f
    }()

    var body: some View {
        let (label, symbol, tint) = ParcelTracker.describe(parcel.status)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(tint.opacity(0.15)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(parcel.name).font(.system(size: 12, weight: .bold, design: .rounded)).lineLimit(1)
                    Text(parcel.lastEvent.isEmpty ? "\(ParcelTracker.carrierLabel(parcel)) · \(parcel.code)" : "\(ParcelTracker.carrierLabel(parcel)) · \(TrackingTranslator.pt(parcel.lastEvent))")
                        .font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.5)).lineLimit(1)
                }
                Spacer()
                if parcels.refreshing && parcel.status != "Delivered" {
                    ProgressView().controlSize(.mini)
                }
                Text(label).font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(tint)
                if hovering || expanded {
                    CarrierMenu(selected: parcel.carrierKey, compact: true, onPick: { parcels.setCarrier(parcel, to: $0) },
                                onOther: onOther)
                    GlyphButton(symbol: "safari", size: 10, help: parcels.openHelp(parcel)) { parcels.open(parcel) }
                    GlyphButton(symbol: "trash", size: 10, help: "Remover") { parcels.remove(parcel) }
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.35))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)

            if expanded { timeline(tint: tint) }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(hovering || expanded ? 0.07 : 0.03)))
        .onHover { hovering = $0 }
    }

    static func etaText(from: Date?, to: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "pt_PT")
        f.dateFormat = "d MMM"
        if let from, !Calendar.current.isDate(from, inSameDayAs: to) {
            return "\(f.string(from: from)) – \(f.string(from: to))"
        }
        return f.string(from: to)
    }

    @ViewBuilder
    private func timeline(tint: Color) -> some View {
        let events = parcel.events ?? []
        if let eta = parcel.etaTo ?? parcel.etaFrom, parcel.status != "Delivered" {
            HStack(spacing: 6) {
                Image(systemName: "calendar").font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
                Text("Entrega prevista: " + Self.etaText(from: parcel.etaFrom, to: eta))
                    .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Color.white.opacity(0.8))
            }
            .padding(.leading, 38)
        }
        if events.isEmpty {
            Text(parcels.hasKey
                 ? (parcels.refreshing ? "A ir buscar o estado…" : "Ainda sem movimentos. A transportadora pode demorar a publicar o primeiro evento.")
                 : "Cola a chave do 17TRACK acima para veres aqui o percurso.")
                .font(.system(size: 10.5)).foregroundStyle(Color.white.opacity(0.5))
                .padding(.leading, 38).padding(.bottom, 4)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(events.prefix(8).enumerated()), id: \.offset) { i, e in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(spacing: 0) {
                            Circle().fill(i == 0 ? tint : Color.white.opacity(0.3)).frame(width: 7, height: 7).padding(.top, 4)
                            if i < min(events.count, 8) - 1 {
                                Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1.5).frame(maxHeight: .infinity)
                            }
                        }
                        .frame(width: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(TrackingTranslator.pt(e.text))
                                .help(e.text)
                                .font(.system(size: 10.5, weight: i == 0 ? .bold : .medium))
                                .foregroundStyle(i == 0 ? .white : Color.white.opacity(0.65))
                                .fixedSize(horizontal: false, vertical: true)
                            Text([e.time.map { Self.when.string(from: $0) }, e.location.isEmpty ? nil : e.location]
                                    .compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 9.5)).foregroundStyle(Color.white.opacity(0.4))
                        }
                        .padding(.bottom, 6)
                    }
                }
            }
            .padding(.bottom, 2)
        }
    }
}

/// Pesquisa na lista completa de transportadoras do 17TRACK.
private struct CarrierSearch: View {
    let onDone: (Int?) -> Void
    @EnvironmentObject private var parcels: ParcelTracker
    @EnvironmentObject private var vm: NotchViewModel
    @State private var query = ""
    @FocusState private var focused: Bool

    private var results: [ParcelTracker.CarrierInfo] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        let starts = parcels.allCarriers.filter { $0.name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
        let contains = parcels.allCarriers.filter { $0.name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil && !starts.contains($0) }
        return Array((starts + contains).prefix(30))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.white.opacity(0.5))
                TextField(parcels.allCarriers.isEmpty ? "A carregar a lista…" : "Pesquisar entre \(parcels.allCarriers.count) transportadoras", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .focused($focused)
                    .onSubmit { if let first = results.first { onDone(first.key) } }
                GlyphButton(symbol: "xmark", size: 10, help: "Fechar") { onDone(nil) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08)))
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 2) {
                    ForEach(results) { c in
                        Button { onDone(c.key) } label: {
                            HStack {
                                Text(c.name).font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                Spacer()
                                Text(c.country).font(.system(size: 10, weight: .medium)).foregroundStyle(Color.white.opacity(0.4))
                            }
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.black.opacity(0.92))
        .foregroundStyle(.white)
        .onAppear { parcels.loadAllCarriers(); focused = true }
    }
}

/// Escolha da transportadora: "Automática" ou uma da lista do 17TRACK.
private struct CarrierMenu: View {
    let selected: Int?
    let compact: Bool
    let onPick: (Int?) -> Void
    var onOther: (() -> Void)?

    var body: some View {
        Menu {
            Button { onPick(nil) } label: {
                if selected == nil { Label("Automática", systemImage: "checkmark") } else { Text("Automática") }
            }
            Divider()
            ForEach(ParcelTracker.carriers, id: \.key) { c in
                Button { onPick(c.key) } label: {
                    if selected == c.key { Label(c.name, systemImage: "checkmark") } else { Text(c.name) }
                }
            }
            if let selected, !ParcelTracker.carriers.contains(where: { $0.key == selected }),
               let name = ParcelTracker.carrierName(selected) {
                Divider()
                Label(name, systemImage: "checkmark")
            }
            if let onOther {
                Divider()
                Button("Outra… (pesquisar)", action: onOther)
            }
        } label: {
            if compact {
                Image(systemName: "truck.box")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "truck.box").font(.system(size: 10, weight: .semibold))
                    Text(ParcelTracker.carrierName(selected) ?? "Automática")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                }
                .foregroundStyle(Color.white.opacity(selected == nil ? 0.55 : 0.9))
                .padding(.horizontal, 9).padding(.vertical, 6)
                .frame(width: 110)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08)))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Transportadora")
    }
}

// MARK: Tempo por app

struct AppUsageColumn: View {
    @EnvironmentObject private var usage: AppUsageTracker
    @EnvironmentObject private var vm: NotchViewModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let top = usage.top(4)
            let maxS = top.first?.seconds ?? 1
            VStack(alignment: .leading, spacing: 7) {
                ForEach(top) { e in
                    HStack(spacing: 8) {
                        if let icon = AppUsageTracker.icon(e.bundleID) {
                            Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(e.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                                Spacer()
                                Text(AppUsageTracker.format(e.seconds))
                                    .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(Color.white.opacity(0.55))
                            }
                            GeometryReader { g in
                                Capsule().fill(Color.white.opacity(0.08))
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(vm.glowColor)
                                            .frame(width: max(4, g.size.width * e.seconds / maxS))
                                    }
                            }
                            .frame(height: 4)
                        }
                    }
                }
                if top.isEmpty {
                    Text("Ainda a contar…").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.4))
                }
            }
            .animation(.spring(response: 0.5, dampingFraction: 0.85), value: top.map(\.bundleID))
        }
    }
}

// MARK: Espelho

/// Espelho com luz: a câmara dentro de um retângulo branco que ilumina a cara.
/// Enquanto está aberto, o brilho do ecrã vai ao máximo; um clique no branco desliga.
struct MirrorLight: View {
    let onClose: () -> Void
    @EnvironmentObject private var brightness: BrightnessController
    @State private var denied = false
    @State private var previous: Float?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white)
                .shadow(color: .white.opacity(0.5), radius: 10)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .onTapGesture(perform: onClose)
            Group {
                if denied {
                    VStack(spacing: 4) {
                        Image(systemName: "video.slash").font(.system(size: 18))
                        Text("Sem acesso à câmara").font(.system(size: 11, weight: .semibold))
                        Text("Privacidade › Câmara").font(.system(size: 9.5)).opacity(0.6)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
                } else {
                    CameraPreview(denied: $denied)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 26)
            .padding(.vertical, 18)
            .allowsHitTesting(false)
        }
        .frame(height: 170)
        .help("Clica no branco para desligar")
        .onAppear {
            previous = brightness.brightness
            brightness.set(1)
            notchLog("espelho: brilho no máximo")
        }
        .onDisappear {
            if let previous { brightness.set(previous) }
            notchLog("espelho: brilho reposto")
        }
    }
}

/// Imagem da câmara, como num espelho. A câmara só está ligada enquanto isto está à vista.
struct CameraPreview: NSViewRepresentable {
    @Binding var denied: Bool

    func makeNSView(context: Context) -> PreviewNSView {
        let v = PreviewNSView()
        v.onDenied = { denied = true }
        v.start()
        return v
    }

    func updateNSView(_ nsView: PreviewNSView, context: Context) {}

    static func dismantleNSView(_ nsView: PreviewNSView, coordinator: ()) { nsView.stop() }
}

final class PreviewNSView: NSView {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "notchlume.mirror")
    var onDenied: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async { ok ? self.configure() : self.onDenied?() }
            }
        default: onDenied?()
        }
    }

    private func configure() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else { onDenied?(); return }
        session.beginConfiguration()
        session.sessionPreset = .medium
        if session.canAddInput(input) { session.addInput(input) }
        session.commitConfiguration()
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = bounds
        preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        // Espelho: invertido na horizontal.
        preview.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
        layer?.addSublayer(preview)
        queue.async { self.session.startRunning() }
        notchLog("espelho: câmara ligada")
    }

    func stop() {
        queue.async {
            if self.session.isRunning {
                self.session.stopRunning()
                notchLog("espelho: câmara desligada")
            }
        }
    }
}
