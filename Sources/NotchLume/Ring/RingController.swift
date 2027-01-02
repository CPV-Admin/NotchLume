import AppKit
import NotchLumeMonitor
import NotchLumeRing
import SwiftUI

@MainActor
final class RingState: ObservableObject {
    @Published var kind: RingKind = .starter
    @Published var slices: [RingAction] = []
    @Published var hovered: Int?
    /// A mostrar os formatos de «Converter» em vez do anel principal.
    @Published var showsFormats = false
    @Published var visible = false
    /// Já se sabe que ficheiros são; até lá só se vê o centro.
    @Published var loaded = false
    @Published var fileCount = 0
    @Published var preferred: String?
}

/// Anel de ferramentas à volta do rato.
///
/// Com um ficheiro na mão, a tecla escolhida abre as ações desse tipo de ficheiro; largar numa fatia faz a ação.
/// Sem ficheiro, segurar ⌥⌘ abre o anel inicial. Lê as teclas a espaços: não precisa de autorizações.
@MainActor
final class RingController {
    static let shared = RingController()
    static let side: CGFloat = 400

    let state = RingState()
    private(set) var isOpen = false
    private var services: AppServices?
    var openSettings: (() -> Void)?

    private var panel: RingPanel?
    private var timer: Timer?
    private var fast = false
    private var dragBaseline = NSPasteboard(name: .drag).changeCount
    private var heldSince: TimeInterval?
    /// Já abriu (ou foi cancelado) com esta pressão das teclas.
    private var spent = false
    private var sticky = false
    private var files: [URL] = []
    private var convertSince: TimeInterval?
    private var outside: Any?
    private var releasedAt: TimeInterval?

    private static let hold = 0.45
    private static let both: NSEvent.ModifierFlags = [.option, .command]

    func start(services: AppServices) {
        self.services = services
        settingsChanged()
    }

    func settingsChanged() {
        guard services != nil else { return }
        if RingStore.shared.enabled { schedule(fast: false) } else { timer?.invalidate(); timer = nil; close() }
    }

    private func schedule(fast: Bool) {
        timer?.invalidate()
        self.fast = fast
        let interval = fast ? 1.0 / 60 : 1.0 / 15
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = interval * 0.25
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Gatilhos

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let keys = NSEvent.modifierFlags.intersection([.option, .command, .control, .shift])
        let pressed = NSEvent.pressedMouseButtons & 1 != 0
        if isOpen { return track(now: now, keys: keys, pressed: pressed) }

        if !pressed {
            dragBaseline = NSPasteboard(name: .drag).changeCount
        } else {
            heldSince = nil
            guard keys.contains(RingStore.shared.trigger.flag) else { spent = false; return }
            guard !spent, isDraggingFiles else { return }
            spent = true
            // As ações só se sabem quando o ficheiro entra na janela (ver `dragEntered`).
            open(kind: nil)
            return
        }

        guard RingStore.shared.starter, keys == Self.both else { heldSince = nil; spent = false; return }
        let start = heldSince ?? now
        heldSince = start
        // Outra tecla entretanto: é um atalho de teclado, não o anel.
        if CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < now - start { spent = true }
        if !spent, now - start >= Self.hold {
            spent = true
            open(kind: .starter)
        }
    }

    private var isDraggingFiles: Bool {
        let pb = NSPasteboard(name: .drag)
        return pb.changeCount != dragBaseline && pb.types?.contains(.fileURL) ?? false
    }

    private func track(now: TimeInterval, keys: NSEvent.ModifierFlags, pressed: Bool) {
        if state.kind != .starter || !state.loaded {
            // Largou o ficheiro noutro sítio, ou o arrasto foi cancelado.
            // A entrega do ficheiro chega um pouco depois de o botão subir: espera por ela antes de fechar.
            if pressed { releasedAt = nil } else if let since = releasedAt { if now - since > 0.4 { close() } } else { releasedAt = now }
            return
        }
        hover(at: NSEvent.mouseLocation)
        if !sticky {
            if CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 0.1 { return close() }
            if !keys.contains(.option) || !keys.contains(.command) {
                if let i = state.hovered { choose(i) } else {
                    // Largou as teclas no centro: fica aberto para escolher com um clique.
                    sticky = true
                    panel?.acceptsKeys = true
                    panel?.makeKey()
                }
            }
        }
    }

    // MARK: Abrir e fechar

    func open(kind: RingKind?, at place: NSPoint? = nil) {
        let p = panel ?? RingPanel(controller: self)
        panel = p
        let mouse = place ?? NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        // Junto às margens o anel encosta-se para caber inteiro.
        let reach = RingGeometry.outer + 8, f = screen.frame
        let center = NSPoint(x: min(max(mouse.x, f.minX + reach), f.maxX - reach), y: min(max(mouse.y, f.minY + reach), f.maxY - reach))
        p.setFrame(NSRect(x: center.x - Self.side / 2, y: center.y - Self.side / 2, width: Self.side, height: Self.side), display: false)
        isOpen = true
        sticky = false
        convertSince = nil
        releasedAt = nil
        files = []
        state.hovered = nil
        state.showsFormats = false
        state.loaded = false
        state.kind = .files
        state.slices = []
        state.fileCount = 0
        // O centro aparece logo: uma janela toda transparente não recebia o arrasto.
        state.visible = true
        p.acceptsKeys = false
        p.orderFrontRegardless()
        if let kind { show(kind, files: []) }
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        schedule(fast: true)
    }

    private func show(_ kind: RingKind, files: [URL]) {
        self.files = files
        state.kind = kind
        state.fileCount = files.count
        state.preferred = files.first.flatMap { RingStore.shared.layout.target(for: $0, kind: RingKind.of($0)) }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
            state.slices = slices(kind, files: files)
            state.loaded = true
            state.visible = true
        }
    }

    private func slices(_ kind: RingKind, files: [URL]) -> [RingAction] {
        let canConvert = files.contains { !RingKind.of($0).formats.isEmpty }
        return Array(RingStore.shared.actions(kind).filter {
            RingCatalog.known($0.type) && ($0.type != "convert" || canConvert) && ($0.type != "share" || services?.settings.moduleShare == true)
        }.prefix(RingLayout.maxActions))
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        if let outside { NSEvent.removeMonitor(outside) }
        outside = nil
        withAnimation(.easeOut(duration: 0.14)) { state.visible = false }
        state.hovered = nil
        let p = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in if self?.isOpen == false { p?.orderOut(nil) } }
        if RingStore.shared.enabled { schedule(fast: false) }
    }

    // MARK: Rato

    private func hover(at point: NSPoint) {
        guard let frame = panel?.frame, state.loaded else { return }
        let dx = point.x - frame.midX, dy = point.y - frame.midY
        let now = ProcessInfo.processInfo.systemUptime
        let i = RingGeometry.slice(dx: dx, dy: dy, count: state.slices.count)
        if state.showsFormats, dx * dx + dy * dy < RingGeometry.inner * RingGeometry.inner {
            // Voltar ao centro volta ao anel principal.
            state.showsFormats = false
            state.slices = slices(state.kind, files: files)
            state.hovered = nil
            convertSince = nil
            return
        }
        if i != state.hovered {
            state.hovered = i
            convertSince = nil
            if i != nil { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        }
        guard !state.showsFormats, let i, state.slices[i].type == "convert", state.slices[i].value.isEmpty, state.kind.formats.count > 1 else { return }
        let since = convertSince ?? now
        convertSince = since
        if now - since > 0.55 { showFormats(dx: dx, dy: dy) }
    }

    /// Parado em «Converter»: mostra os outros formatos, com o preferido debaixo do rato para largar não mudar de resultado.
    private func showFormats(dx: CGFloat, dy: CGFloat) {
        var formats = state.kind.formats
        if files.count == 1, let own = files.first.map({ RingFormats.canonical($0.pathExtension) }) { formats.removeAll { $0 == own } }
        guard let preferred = state.preferred, let p = formats.firstIndex(of: preferred),
              let here = RingGeometry.slice(dx: dx, dy: dy, count: formats.count) else { return }
        let n = formats.count
        let turned = (0..<n).map { formats[((($0 - here + p) % n) + n) % n] }
        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
            state.slices = turned.map { RingAction("convert", $0.uppercased(), RingFormats.symbol($0), value: $0, id: "formato." + $0) }
            state.showsFormats = true
            state.hovered = here
        }
    }

    func clicked(at point: NSPoint) {
        hover(at: point)
        if let i = state.hovered { choose(i) } else { close() }
    }

    private func choose(_ i: Int) {
        guard state.slices.indices.contains(i) else { return close() }
        let action = state.slices[i], urls = files
        close()
        if let services { RingRunner.run(action, files: urls, services: services, openSettings: openSettings) }
    }

    // MARK: Arrastar

    private static func urls(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private func operation(_ info: NSDraggingInfo) -> NSDragOperation {
        // Com ⌥ a origem só deixa copiar; nunca se pede para mover.
        for o in [NSDragOperation.copy, .generic, .link] where info.draggingSourceOperationMask.contains(o) { return o }
        return []
    }

    func dragEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        guard isOpen else { return [] }
        if !state.loaded {
            let urls = Self.urls(info)
            guard !urls.isEmpty else { return [] }
            show(RingKind.of(urls), files: urls)
        }
        return dragMoved(info)
    }

    func dragMoved(_ info: NSDraggingInfo) -> NSDragOperation {
        guard isOpen, state.loaded, let frame = panel?.frame else { return [] }
        let p = info.draggingLocation
        hover(at: NSPoint(x: frame.minX + p.x, y: frame.minY + p.y))
        return state.hovered == nil ? [] : operation(info)
    }

    func dragExited() { state.hovered = nil; convertSince = nil }

    func dropped() -> Bool {
        guard isOpen, let i = state.hovered else { close(); return false }
        choose(i)
        return true
    }

    /// Mostra o anel sem rato, para tirar imagens em testes.
    func preview(_ kind: RingKind, files: [URL], hovered: Int?) {
        show(kind, files: files)
        state.hovered = hovered
    }
}

/// Janela do anel: recebe o arrasto e os cliques, sem ativar a app.
final class RingPanel: NSPanel {
    var acceptsKeys = false

    init(controller: RingController) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: RingController.side, height: RingController.side),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Dito à mão, a janela recebe o rato mesmo onde é transparente.
        ignoresMouseEvents = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        contentView = RingTargetView(controller: controller)
    }

    override var canBecomeKey: Bool { acceptsKeys }
    override func cancelOperation(_ sender: Any?) { RingController.shared.close() }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { RingController.shared.close() } }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class RingTargetView: NSView {
    private let controller: RingController

    init(controller: RingController) {
        self.controller = controller
        super.init(frame: NSRect(x: 0, y: 0, width: RingController.side, height: RingController.side))
        let host = NSHostingView(rootView: RingView(state: controller.state, settings: .shared))
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.02).cgColor
        addSubview(host)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { controller.clicked(at: NSEvent.mouseLocation) }
    override func rightMouseUp(with event: NSEvent) { controller.close() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { controller.dragEntered(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        controller.state.loaded ? controller.dragMoved(sender) : controller.dragEntered(sender)
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { controller.dragExited() }
    override func wantsPeriodicDraggingUpdates() -> Bool { true }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { controller.dropped() }
}
