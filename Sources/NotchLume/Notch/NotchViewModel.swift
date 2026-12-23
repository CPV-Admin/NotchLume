import NotchLumeFace
import AppKit
import Combine
import SwiftUI

enum SettingsPage { case app, face }

enum NotchTab: String, CaseIterable, Identifiable {
    case nowPlaying, today, mixer, system, shelf, focus, notes, parcels
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .nowPlaying: return "music.note"
        case .today: return "sun.max"
        case .mixer: return "slider.vertical.3"
        case .system: return "gauge.with.dots.needle.67percent"
        case .shelf: return "tray.full"
        case .focus: return "timer"
        case .notes: return "note.text"
        case .parcels: return "shippingbox"
        }
    }

    var title: String {
        switch self {
        case .nowPlaying: return "A tocar"
        case .today: return "Hoje"
        case .mixer: return "Volume"
        case .system: return "Sistema"
        case .shelf: return "Prateleira"
        case .focus: return "Foco"
        case .notes: return "Notas"
        case .parcels: return "Encomendas"
        }
    }
}

enum NotchState: Equatable {
    case collapsed, peeking, expanded
}

enum LiveActivity: Equatable {
    case none, recording, face, toast, share, buds, hud, download, battery, music, focus, stopwatch, status
}

@MainActor
final class NotchViewModel: ObservableObject {
    @Published private(set) var state: NotchState = .collapsed
    @Published var geometry: NotchGeometry
    @Published var tab: NotchTab = .nowPlaying
    @Published var showOutputPicker = false
    @Published var showPowerMenu = false
    /// Definições dentro do notch aberto (como na demonstração do site).
    /// Previsão de 7 dias aberta no separador Hoje.
    @Published var showForecast = false
    @Published var showSettings = false
    /// Que página ocupa o painel grande: as Definições da app ou o FaceNotch.
    @Published var settingsPage: SettingsPage = .app
    @Published var faceTab: FaceTab = .face
    @Published var settingsTab: SettingsTab = .general
    @Published var showCaptureMenu = false
    @Published var showMirror = false
    /// 0…1: quão perto está o rato do notch fechado.
    @Published var proximity: CGFloat = 0
    @Published var showSourcePicker = false
    @Published var isDropTargeted = false
    /// Mantém o notch aberto enquanto um menu de contexto ou arrasto está ativo.
    @Published var holdOpen = false
    /// Aberto por URL/atalho: fica aberto até o rato passar por ele e sair (ou clique fora).
    var stickyUntilHover = false
    /// Abre a janela das Definições (posto pelo NotchController).
    var openSettings: (() -> Void)?

    let services: AppServices
    var settings: SettingsStore { services.settings }
    private var cancellables: Set<AnyCancellable> = []

    static let openSpring = Animation.spring(response: 0.42, dampingFraction: 0.74)
    static let closeSpring = Animation.spring(response: 0.36, dampingFraction: 0.9)
    static let peekSpring = Animation.spring(response: 0.28, dampingFraction: 0.62)

    /// O notch do Mac. Os dos monitores externos não mostram a cena do rosto: a câmara está no Mac.
    let isPrimary: Bool
    /// Monitor externo: os ícones do macOS não estão à vista (app em ecrã inteiro ou tapados pela barra preta).
    /// `nil` no ecrã do Mac.
    @Published var menuBarHidden: Bool?

    init(services: AppServices, geometry: NotchGeometry, isPrimary: Bool = true) {
        self.services = services
        self.geometry = geometry
        self.isPrimary = isPrimary
        // Republica quando os serviços que influenciam o tamanho mudam.
        services.settings.objectWillChange
            .merge(with: services.nowPlaying.objectWillChange, services.focus.objectWillChange,
                   services.buds.objectWillChange)
            .sink { [weak self] in
                DispatchQueue.main.async { self?.ensureValidTab() }
            }
            .store(in: &cancellables)
        // O tamanho do notch fechado depende do aviso e do cronómetro: republica quando mudam.
        services.hud.objectWillChange
            .merge(with: services.stopwatch.objectWillChange, services.fullscreen.objectWillChange,
                   services.battery.objectWillChange, services.downloads.objectWillChange,
                   services.keepAwake.objectWillChange, services.dnd.objectWillChange,
                   services.recorder.objectWillChange)
            .merge(with: services.buds.objectWillChange, services.share.objectWillChange, services.face.objectWillChange)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        services.toasts.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        observeFaceScene()
    }

    var isExpanded: Bool { state == .expanded }

    var availableTabs: [NotchTab] {
        var tabs: [NotchTab] = []
        if settings.moduleMusic || settings.moduleAudioOutput { tabs.append(.nowPlaying) }
        if settings.moduleToday { tabs.append(.today) }
        if settings.moduleMixer && services.appVolume.isSupported { tabs.append(.mixer) }
        if settings.moduleSystem { tabs.append(.system) }
        if settings.moduleShelf { tabs.append(.shelf) }
        if settings.moduleFocus { tabs.append(.focus) }
        if settings.moduleNotes { tabs.append(.notes) }
        if settings.moduleParcels { tabs.append(.parcels) }
        return tabs
    }

    private func ensureValidTab() {
        let tabs = availableTabs
        if !tabs.isEmpty && !tabs.contains(tab) { tab = tabs[0] }
    }

    /// Há uma app em ecrã inteiro neste ecrã (ou, num monitor externo, a barra preta está a tapar os ícones).
    var isFullscreen: Bool { menuBarHidden ?? services.fullscreen.isFullscreen }

    var fullscreenMusic: Bool {
        settings.showLiveActivity && settings.moduleMusic && services.nowPlaying.liveSource != nil
    }

    /// Em ecrã inteiro com música: barra de controlos fixa por baixo do notch, sem o abrir.
    var fullscreenControls: Bool {
        settings.fullscreenControls && isFullscreen && fullscreenMusic && liveActivity == .battery
    }

    var liveActivity: LiveActivity {
        // A gravar: ponto vermelho e tempo, acima de tudo.
        if services.recorder.isRecording { return .recording }
        // Rosto: verificação, ✓ / ✗ no notch. Um aviso com botão vê-se em todos os monitores.
        if isPrimary || services.face.isPrompting, settings.moduleFace, services.face.phase != .idle { return .face }
        // Olá ao desbloquear e avisos das encomendas.
        if services.toasts.current != nil { return .toast }
        // Partilha com o telemóvel: pedidos, progresso e resultado.
        if services.share.state != nil { return .share }
        // Fones por perto / ligados: nome de um lado, botão Ligar ou L/C/R do outro.
        if settings.moduleBuds, services.buds.presence != nil { return .buds }
        // Os avisos rápidos (volume, bateria…) têm as suas próprias opções.
        if services.hud.current != nil { return .hud }
        if settings.moduleDownloads, !services.downloads.active.isEmpty || services.downloads.finished != nil { return .download }
        // Em ecrã inteiro não há barra de menus: a bateria fica sempre à vista (pedido explícito, antes da música).
        if settings.fullscreenBattery, isFullscreen, services.battery.hasBattery { return .battery }
        if settings.showLiveActivity {
            if settings.moduleMusic, services.nowPlaying.liveSource != nil { return .music }
            if settings.moduleFocus, services.focus.isRunning { return .focus }
            if settings.moduleFocus, services.stopwatch.isRunning { return .stopwatch }
        }
        // Lua (Não Incomodar) e chávena (manter acordado) quando não há mais nada.
        if services.dnd.isOn || services.keepAwake.isActive { return .status }
        return .none
    }

    // MARK: Medidas

    var collapsedEar: CGFloat { geometry.hasNotch ? 6 : 0 }
    var expandedEar: CGFloat { 14 }

    var wingWidth: CGFloat {
        let base = geometry.notchHeight + (geometry.hasNotch ? 10 : 6)
        switch liveActivity {
        case .hud: return base + 50
        case .recording: return base + 22
        case .toast: return base + 40
        case .stopwatch: return base + 14
        // Com controlos: relógio + bateria de um lado, capa + ⏮⏯⏭ do outro.
        case .battery: return base + (fullscreenControls ? 76 : (fullscreenMusic ? 54 : 30))
        case .download: return base + 34
        case .share: return base + 150
        case .face: return base + 130
        case .buds: return base + 92
        default: return base
        }
    }

    var collapsedSize: CGSize {
        var width = geometry.notchWidth + 2 * collapsedEar
        if liveActivity != .none { width += 2 * wingWidth }
        // Um aviso desce por baixo do notch com o texto.
        let below: CGFloat = liveActivity == .toast ? 34 : (liveActivity == .face ? FaceDropdown.height(for: services.face.phase) : 0)
        return CGSize(width: width, height: geometry.notchHeight + below)
    }

    /// Tamanho do notch com as Definições abertas: mais largo e alto, para caberem os separadores e as linhas.
    var settingsSize: CGSize {
        CGSize(width: max(CGFloat(settings.expandedWidth), 660, geometry.notchWidth + 2 * expandedEar + 200),
               height: headerHeight + 372)
    }

    /// O maior tamanho que o painel pode ter (a janela fica sempre grande o bastante).
    var largestExpandedSize: CGSize {
        let e = expandedSize, s = settingsSize
        return CGSize(width: max(e.width, s.width), height: max(e.height, s.height))
    }

    var expandedSize: CGSize {
        if showSettings { return settingsSize }
        let minWidth = geometry.notchWidth + 2 * expandedEar + 200
        return CGSize(width: max(CGFloat(settings.expandedWidth), minWidth),
                      height: max(CGFloat(settings.expandedHeight), headerHeight + 120)
                        // A música (capa, título e letra empilhados) precisa de mais altura.
                        + (tab == .nowPlaying && services.nowPlaying.snapshot != nil ? 56 : 0))
    }

    var headerHeight: CGFloat { geometry.hasNotch ? max(geometry.notchHeight, 28) : 32 }

    var currentSize: CGSize {
        switch state {
        case .collapsed: return collapsedSize
        case .peeking:
            let c = collapsedSize
            return CGSize(width: c.width + 18, height: c.height + 5)
        case .expanded: return expandedSize
        }
    }

    var currentEar: CGFloat { state == .expanded ? expandedEar : collapsedEar + (state == .peeking ? 2 : 0) }

    var currentBottomRadius: CGFloat {
        switch state {
        case .collapsed: return (liveActivity == .toast || (liveActivity == .face && FaceDropdown.height(for: services.face.phase) > 0)) ? 18 : (geometry.hasNotch ? 10 : geometry.notchHeight / 2)
        case .peeking: return geometry.hasNotch ? 13 : (geometry.notchHeight + 5) / 2
        case .expanded: return 30
        }
    }

    var currentTopInset: CGFloat { state == .expanded ? 0 : geometry.collapsedTopInset }

    /// Arredonda o topo apenas na pílula de ecrãs sem notch.
    var topMaskRadius: CGFloat {
        guard !geometry.hasNotch, state != .expanded else { return 0 }
        return currentSize.height / 2
    }

    // MARK: Transições

    func peek() {
        guard state == .collapsed else { return }
        withAnimation(Self.peekSpring) { state = .peeking }
    }

    func unpeek() {
        guard state == .peeking else { return }
        withAnimation(Self.closeSpring) { state = .collapsed }
    }

    func expand(tab newTab: NotchTab? = nil, sticky: Bool = false) {
        if sticky { stickyUntilHover = true }
        if let newTab, availableTabs.contains(newTab) {
            tab = newTab
            showOutputPicker = false
            showPowerMenu = false
            showSourcePicker = false
            showSettings = false
        }
        ensureValidTab()
        guard state != .expanded else { return }
        if settings.haptics {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        services.hud.dismiss()
        withAnimation(Self.openSpring) { state = .expanded }
        services.shelf.prune()
        services.audio.reload()
        services.brightness.refresh()
        services.battery.refresh(notify: false)
        if tab == .today {
            services.bluetooth.refresh()
            services.calendar.reload()
            services.weather.refresh()
        }
    }

    func collapse() {
        guard state != .collapsed, !holdOpen else { return }
        stickyUntilHover = false
        withAnimation(Self.closeSpring) {
            state = .collapsed
            showOutputPicker = false
            showPowerMenu = false
            showSettings = false
            showForecast = false
            showSourcePicker = false
            showCaptureMenu = false
            showMirror = false
        }
    }

    /// Uma verificação ou um registo do rosto vê-se no notch fechado: sai do painel para a mostrar.
    private func observeFaceScene() {
        services.face.$phase
            .map { phase -> Int in
                switch phase {
                case .verifying, .enrolling: return 1
                case .failure: return 2
                default: return 0
                }
            }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] kind in
                guard let self, kind != 0, self.settings.moduleFace, self.state == .expanded else { return }
                self.forceCollapse()
            }
            .store(in: &cancellables)
    }

    func forceCollapse() {
        holdOpen = false
        collapse()
    }

    func select(_ newTab: NotchTab) {
        if newTab == .today {
            services.bluetooth.refresh()
            services.calendar.reload()
            services.weather.refresh()
        }
        showForecast = false
        withAnimation(Self.panelSpring) {
            tab = newTab
            showOutputPicker = false
            showPowerMenu = false
            showSourcePicker = false
            showSettings = false
        }
    }

    // MARK: Definições no notch

    static let panelSpring = Animation.spring(response: 0.42, dampingFraction: 0.82)

    /// Abre as Definições dentro do notch (abre o notch primeiro, se for preciso).
    func showSettingsPanel(tab newTab: SettingsTab? = nil) {
        if let newTab { settingsTab = newTab }
        settingsPage = .app
        presentSettingsPage()
    }

    /// Abre o FaceNotch dentro do notch (as mesmas abas da janela grande).
    func showFacePanel(tab newTab: FaceTab? = nil) {
        if let newTab { faceTab = newTab }
        settingsPage = .face
        presentSettingsPage()
    }

    private func presentSettingsPage() {
        stickyUntilHover = true
        if state != .expanded { expand() }
        withAnimation(Self.panelSpring) {
            showOutputPicker = false
            showSourcePicker = false
            showCaptureMenu = false
            showMirror = false
            showPowerMenu = false
            showSettings = true
        }
    }

    /// «Voltar»: regressa ao menu de energia, como na demonstração.
    func hideSettingsPanel() {
        withAnimation(Self.panelSpring) {
            showSettings = false
            showPowerMenu = true
        }
    }

    // MARK: Cores


    var glowColor: Color {
        if settings.useArtworkColor, settings.moduleMusic {
            let np = services.nowPlaying
            // Aberto: cor da fonte mostrada. Fechado: cor da fonte que está a tocar.
            let source = isExpanded ? np.snapshot : np.liveSource
            if let source, let c = np.artworkColors[source.id] { return c }
        }
        return settings.accentColor
    }
}
