import NotchLumeFace
import AppKit
import Combine
import SwiftUI

/// Gere o painel do notch: posição, gatilhos do rato e foco do teclado.
@MainActor
final class NotchController {
    let services: AppServices
    let viewModel: NotchViewModel
    var onOpenSettings: (() -> Void)?
    var onQuit: (() -> Void)?

    private var panel: NotchPanel!
    private var monitors: [Any] = []
    private var cancellables: Set<AnyCancellable> = []
    private var pointer: UUID?
    private var pendingExpand: DispatchWorkItem?
    private var pendingCollapse: DispatchWorkItem?
    private var dragBaseline = NSPasteboard(name: .drag).changeCount

    /// Margem à volta da forma para o brilho e a sombra não ficarem cortados.
    private let margin = CGSize(width: 70, height: 60)

    /// Onde fica este notch; `nil` se o monitor já não está ligado.
    private let locate: @MainActor () -> NotchGeometry?

    /// Escondido: não aparece nem reage ao rato (monitor externo com uma app em ecrã inteiro).
    var isSuspended = false {
        didSet {
            guard isSuspended != oldValue else { return }
            if isSuspended {
                cancelPending()
                viewModel.forceCollapse()
                panel?.orderOut(nil)
            } else {
                showPanel()
            }
        }
    }

    init(services: AppServices, isPrimary: Bool = true,
         locate: @escaping @MainActor () -> NotchGeometry? = { NotchGeometry.detect() }) {
        self.services = services
        self.locate = locate
        self.viewModel = NotchViewModel(services: services, geometry: locate() ?? .detect(), isPrimary: isPrimary)
    }

    /// Fecha este notch de vez (monitor desligado ou desmarcado).
    func stop() {
        cancelPending()
        if let pointer { PointerWatcher.shared.remove(pointer) }
        pointer = nil
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        cancellables = []
        viewModel.forceCollapse()
        guard let panel else { return }
        panel.orderOut(nil)
        // As vistas abertas ainda têm de se despedir (onDisappear) antes de a janela acabar.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            panel.contentView = nil
            panel.close()
        }
    }

    func start() {
        makePanel()
        layoutPanel()
        installMonitors()

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.relocate() }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in self?.showPanel() }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in self?.relocate() }
            .store(in: &cancellables)

        let settings = services.settings
        settings.$expandedWidth.merge(with: settings.$expandedHeight)
            .debounce(for: .milliseconds(30), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.layoutPanel() }
            .store(in: &cancellables)
        settings.$focusMinutes.merge(with: settings.$breakMinutes)
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.services.focus.syncWithSettings() }
            .store(in: &cancellables)

        viewModel.$state
            .removeDuplicates()
            .sink { [weak self] state in
                DispatchQueue.main.async { self?.stateChanged(state) }
            }
            .store(in: &cancellables)

        // Pulsar ao terminar uma fase do temporizador.
        services.focus.$completionPulse
            .dropFirst()
            .sink { [weak self] _ in self?.pulse() }
            .store(in: &cancellables)
    }

    // MARK: Janela

    private func makePanel() {
        // «Escolher cidade» e afins: abrem as Definições dentro do notch, no separador Módulos.
        viewModel.openSettings = { [weak self] in
            self?.viewModel.showSettingsPanel(tab: .modules)
        }
        panel = NotchPanel(contentRect: NSRect(x: 0, y: 0, width: 800, height: 300))
        let root = NotchRootView(
            onOpenSettings: { [weak self] in
                // Janela de reserva (fora do notch).
                self?.viewModel.forceCollapse()
                self?.onOpenSettings?()
            },
            onQuit: { [weak self] in self?.onQuit?() }
        )
        .environmentObject(viewModel)
        .environmentObject(services.settings)
        .environmentObject(services.nowPlaying)
        .environmentObject(services.audio)
        .environmentObject(services.shelf)
        .environmentObject(services.focus)
        .environmentObject(services.notes)
        .environmentObject(services.battery)
        .environmentObject(services.bluetooth)
        .environmentObject(services.brightness)
        .environmentObject(services.calendar)
        .environmentObject(services.hud)
        .environmentObject(services.stopwatch)
        .environmentObject(services.fullscreen)
        .environmentObject(services.weather)
        .environmentObject(services.downloads)
        .environmentObject(services.keepAwake)
        .environmentObject(services.dnd)
        .environmentObject(services.appVolume)
        .environmentObject(services.resources)
        .environmentObject(services.lyrics)
        .environmentObject(services.recorder)
        .environmentObject(services.beats)
        .environmentObject(services.toasts)
        .environmentObject(services.buds)
        .environmentObject(services.share)
        .environmentObject(services.face)
        .environmentObject(services.usage)
        .environmentObject(services.parcels)
        .environmentObject(services.mediaKeys)

        let hosting = NotchHostingView(rootView: root)
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = .clear
        panel.contentView = hosting
        showPanel()
    }

    private func showPanel() {
        if !isSuspended { panel?.orderFrontRegardless() }
    }

    private func layoutPanel() {
        guard let panel else { return }
        let g = viewModel.geometry
        let largest = viewModel.largestExpandedSize
        let shapeWidth = max(largest.width, viewModel.collapsedSize.width + 200)
        let width = shapeWidth + margin.width * 2
        let height = largest.height + margin.height
        let frame = NSRect(x: (g.screenFrame.midX - width / 2).rounded(), y: g.screenFrame.maxY - height,
                           width: width.rounded(), height: height.rounded())
        panel.setFrame(frame, display: true)
        showPanel()
    }

    /// Volta a medir o ecrã (monitores ligados/desligados, resolução, escolha nas Definições).
    func relocate() {
        guard let g = locate() else { return }
        if g != viewModel.geometry {
            viewModel.forceCollapse()
            viewModel.geometry = g
        }
        layoutPanel()
    }

    private func stateChanged(_ state: NotchState) {
        panel.allowsKeyFocus = state == .expanded
        // As gravações começam no ecrã deste notch.
        if state == .expanded { services.recorder.displayID = viewModel.geometry.displayID }
        if state == .collapsed {
            cancelPending()
            if panel.isKeyWindow {
                // Devolve o teclado à app que estava a ser usada.
                panel.orderOut(nil)
                showPanel()
            }
        }
        updateMousePassthrough()
    }

    // MARK: Rato

    private func installMonitors() {
        // Só os cliques: os movimentos vêm do PointerWatcher.
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .leftMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type
            MainActor.assumeIsolated { self?.handle(type: type, local: false) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handle(type: event.type, local: true)
            return event
        }) {
            monitors.append(local)
        }
        // Movimentos, arrastos de ficheiros entre apps e mudanças de ecrã.
        pointer = PointerWatcher.shared.add { [weak self] _ in self?.handle(type: nil, local: false) }
    }

    /// Retângulo atual da forma em coordenadas de ecrã.
    var shapeRect: CGRect {
        let g = viewModel.geometry
        let size = viewModel.currentSize
        let top = g.screenFrame.maxY - viewModel.currentTopInset
        return CGRect(x: g.screenFrame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
    }

    /// Asa direita da forma recolhida, onde ficam a capa e os controlos da música em ecrã inteiro.
    private var controlsZone: CGRect {
        let g = viewModel.geometry
        let size = viewModel.collapsedSize
        let top = g.screenFrame.maxY - viewModel.currentTopInset
        let minX = g.screenFrame.midX + g.notchWidth / 2
        return CGRect(x: minX, y: top - size.height - 4, width: size.width / 2 - g.notchWidth / 2 + 8,
                      height: g.screenFrame.maxY - (top - size.height - 4))
    }

    private var hotZone: CGRect {
        let g = viewModel.geometry
        let r = shapeRect
        switch viewModel.state {
        case .collapsed, .peeking:
            // Inclui a faixa até ao topo do ecrã (encostar o rato ao topo também conta).
            let minY = r.minY - 4
            return CGRect(x: r.minX - 6, y: minY, width: r.width + 12, height: g.screenFrame.maxY - minY)
        case .expanded:
            let minY = r.minY - 12
            return CGRect(x: r.minX - 12, y: minY, width: r.width + 24, height: g.screenFrame.maxY - minY)
        }
    }

    private var isDraggingFiles: Bool {
        // Com o anel aberto, o ficheiro é para ele.
        guard NSEvent.pressedMouseButtons & 1 != 0, !RingController.shared.isOpen else { return false }
        let pb = NSPasteboard(name: .drag)
        guard pb.changeCount != dragBaseline else { return false }
        return pb.types?.contains(.fileURL) ?? false
    }

    private func handle(type: NSEvent.EventType?, local: Bool) {
        guard !isSuspended else { return }
        let point = PointerWatcher.location
        if type == .leftMouseDown || type == .rightMouseDown {
            dragBaseline = NSPasteboard(name: .drag).changeCount
        }
        let inside = hotZone.contains(point)
        let settings = services.settings
        updateProximity(point, inside: inside)

        // Barra de controlos em ecrã inteiro: o rato ali não abre o notch, só deixa clicar.
        if viewModel.state != .expanded, viewModel.fullscreenControls || viewModel.liveActivity == .buds || viewModel.liveActivity == .share || viewModel.liveActivity == .face,
           controlsZone.contains(point) {
            cancelPending()
            viewModel.unpeek()
            updateMousePassthrough(inside: true)
            return
        }

        // Cena do rosto: o rato por cima não abre o notch (tapava-a); só deixa clicar nos botões.
        if viewModel.state != .expanded, viewModel.liveActivity == .face, services.face.sceneActive {
            cancelPending()
            viewModel.unpeek()
            updateMousePassthrough(inside: inside)
            return
        }

        switch viewModel.state {
        case .collapsed, .peeking:
            if inside {
                if isDraggingFiles && settings.openOnFileDrag && settings.moduleShelf {
                    cancelPending()
                    viewModel.expand(tab: .shelf)
                    break
                }
                viewModel.peek()
                if settings.hoverToOpen && pendingExpand == nil && NSEvent.pressedMouseButtons == 0 {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.pendingExpand = nil
                        if self.hotZone.contains(PointerWatcher.location) { self.viewModel.expand() }
                    }
                    pendingExpand = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + max(0.02, settings.hoverDelay), execute: work)
                }
            } else {
                pendingExpand?.cancel()
                pendingExpand = nil
                viewModel.unpeek()
            }
        case .expanded:
            if inside { viewModel.stickyUntilHover = false }
            if inside || viewModel.holdOpen || viewModel.isDropTargeted {
                pendingCollapse?.cancel()
                pendingCollapse = nil
            } else if viewModel.showSettings {
                // Com as Definições abertas só um clique fora fecha (e não com o seletor de cores aberto).
                cancelPending()
                if !local && (type == .leftMouseDown || type == .rightMouseDown) && !NSColorPanel.shared.isVisible {
                    viewModel.collapse()
                }
            } else if !local && (type == .leftMouseDown || type == .rightMouseDown) {
                // Clique fora: fecha já.
                cancelPending()
                viewModel.collapse()
            } else if pendingCollapse == nil && !isDraggingFiles && NSEvent.pressedMouseButtons == 0 && !viewModel.stickyUntilHover {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingCollapse = nil
                    if !self.hotZone.contains(PointerWatcher.location) && !self.viewModel.stickyUntilHover { self.viewModel.collapse() }
                }
                pendingCollapse = work
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, settings.collapseDelay), execute: work)
            }
        }
        updateMousePassthrough(inside: inside)
    }

    /// Notch que reage ao rato: cresce e brilha à medida que o cursor se aproxima.
    private func updateProximity(_ p: NSPoint, inside: Bool) {
        var value: CGFloat = 0
        if viewModel.state != .expanded && services.settings.notchProximity {
            let r = hotZone
            let dx = max(r.minX - p.x, 0, p.x - r.maxX)
            let dy = max(r.minY - p.y, 0, p.y - r.maxY)
            let d = (dx * dx + dy * dy).squareRoot()
            value = inside ? 1 : max(0, 1 - d / 110)
            value = (value * 20).rounded() / 20
        }
        if value != viewModel.proximity {
            withAnimation(.easeOut(duration: 0.18)) { viewModel.proximity = value }
        }
    }

    private func updateMousePassthrough(inside: Bool? = nil) {
        let isInside = inside ?? hotZone.contains(PointerWatcher.location)
        let shouldIgnore = !(isInside || viewModel.state == .expanded && viewModel.isDropTargeted)
        if panel.ignoresMouseEvents != shouldIgnore {
            panel.ignoresMouseEvents = shouldIgnore
        }
    }

    private func cancelPending() {
        pendingExpand?.cancel()
        pendingExpand = nil
        pendingCollapse?.cancel()
        pendingCollapse = nil
    }

    private func pulse() {
        guard viewModel.state != .expanded else { return }
        viewModel.peek()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, !self.hotZone.contains(PointerWatcher.location) else { return }
            self.viewModel.unpeek()
        }
    }
}
