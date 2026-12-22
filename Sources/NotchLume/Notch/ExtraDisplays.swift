import AppKit
import Combine

/// O que fica num monitor externo quando a app em ecrã inteiro tira de lá a barra de menus.
enum ExternalFullscreenMode: String, CaseIterable, Identifiable {
    case notch, bar, hidden
    var id: String { rawValue }
    var label: String {
        switch self {
        case .notch: return "Só o notch"
        case .bar: return "Notch e barra (tapa o topo da app)"
        case .hidden: return "Nada"
        }
    }
}

/// Ecrã sem recorte físico, onde se pode desenhar um notch.
struct ExternalDisplay: Identifiable, Equatable {
    /// UUID do monitor: continua o mesmo depois de o desligar e voltar a ligar.
    let id: String
    let displayID: CGDirectDisplayID
    let name: String
    let size: CGSize

    init?(_ screen: NSScreen) {
        displayID = screen.displayID
        name = screen.localizedName
        size = screen.frame.size
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return nil }
        id = CFUUIDCreateString(nil, uuid) as String
    }
}

/// Notch nos monitores externos e a barra preta no topo deles.
///
/// A barra fica onde está a barra de menus: aí o macOS já deixou espaço e as janelas ficam por baixo.
/// Pode tapar os menus e os ícones; nesse caso afasta-se quando o rato lá chega.
@MainActor
final class ExtraDisplays: ObservableObject {
    static let shared = ExtraDisplays()

    /// Monitores ligados que podem ter notch, para as Definições.
    @Published private(set) var connected: [ExternalDisplay] = []
    /// O macOS está configurado para manter a barra de menus em ecrã inteiro (as apps ficam por baixo dela).
    @Published private(set) var menuBarStays = ExtraDisplays.readMenuBarStays()

    private(set) var extras: [String: NotchController] = [:]
    private(set) var bars: [CGDirectDisplayID: MenuBarStrip] = [:]
    /// Monitores com a barra de menus à vista (ambiente de trabalho, ou ecrã inteiro com ela fixa).
    private var menuBarHere: [CGDirectDisplayID: Bool] = [:]
    /// Monitor onde a barra preta se afastou para se verem os menus.
    private(set) var revealed: CGDirectDisplayID?
    private var conceal: DispatchWorkItem?

    private var services: AppServices?
    private var primary: NotchController?
    private var onOpenSettings: (() -> Void)?
    private var onQuit: (() -> Void)?
    private var timer: Timer?
    private var mouseMonitors: [Any] = []
    private var cancellables: Set<AnyCancellable> = []

    // MARK: Escolha

    static func candidates() -> [ExternalDisplay] {
        NSScreen.screens.filter { $0.safeAreaInsets.top == 0 }.compactMap { ExternalDisplay($0) }
    }

    /// Escolha guardada; enquanto não houver, só o maior monitor e só se a app vier assim.
    static func isOn(_ display: ExternalDisplay) -> Bool {
        let settings = SettingsStore.shared
        if let chosen = settings.extraDisplays { return chosen.contains(display.id) }
        guard settings.extraDisplayAuto else { return false }
        return display.id == candidates().max { $0.size.width * $0.size.height < $1.size.width * $1.size.height }?.id
    }

    static func isOn(_ screen: NSScreen) -> Bool {
        screen.safeAreaInsets.top == 0 && ExternalDisplay(screen).map { isOn($0) } ?? false
    }

    static func set(_ display: ExternalDisplay, on: Bool) {
        let settings = SettingsStore.shared
        var ids = settings.extraDisplays ?? candidates().filter { isOn($0) }.map(\.id)
        ids.removeAll { $0 == display.id }
        if on { ids.append(display.id) }
        settings.extraDisplays = ids
    }

    /// Preferência do macOS «Ocultar e mostrar automaticamente a barra de menus»: verdadeiro se não a esconde em ecrã inteiro.
    private static func readMenuBarStays() -> Bool {
        UserDefaults.standard.bool(forKey: "AppleMenuBarVisibleInFullscreen")
    }

    /// Muda essa opção do macOS, tal como as Definições do Sistema: as apps já em ecrã inteiro ajustam-se logo.
    func setMenuBarStays(_ on: Bool) {
        CFPreferencesSetValue("AppleMenuBarVisibleInFullscreen" as CFString, on as CFBoolean,
                              kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        // A escolha que as Definições do Sistema mostram.
        let controlCenter = "com.apple.controlcenter" as CFString
        let choice = Self.menuBarChoice(stays: on, hidesOnDesktop: UserDefaults.standard.bool(forKey: "_HIHideMenuBar"))
        CFPreferencesSetAppValue("AutoHideMenuBarOption" as CFString, choice as CFNumber, controlCenter)
        CFPreferencesAppSynchronize(controlCenter)
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("AppleInterfaceFullScreenMenuBarVisibilityChangedNotification"),
            object: nil, userInfo: nil, deliverImmediately: true)
        notchLog("monitor: barra de menus \(on ? "fixa" : "escondida") em ecrã inteiro")
        menuBarStays = on
        for delay in [0.1, 0.5, 1] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.refresh() }
        }
    }

    /// «Ocultar automaticamente a barra de menus»: 0 sempre, 1 só no ambiente de trabalho, 2 só em ecrã inteiro, 3 nunca.
    static func menuBarChoice(stays: Bool, hidesOnDesktop: Bool) -> Int {
        hidesOnDesktop ? (stays ? 1 : 0) : (stays ? 3 : 2)
    }

    // MARK: Ciclo de vida

    func start(services: AppServices, primary: NotchController, onOpenSettings: (() -> Void)?, onQuit: (() -> Void)?) {
        self.services = services
        self.primary = primary
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        // Os avisos (volume, brilho…) só aparecem com todos os notches fechados.
        services.canShowHUD = { [weak self] in
            guard let self else { return true }
            return !(primary.viewModel.isExpanded || self.extras.values.contains { $0.viewModel.isExpanded })
        }

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification))
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.reconcile() }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in
                // A animação entre Spaces demora um pouco a tirar ou pôr a barra de menus.
                for delay in [0, 0.15, 0.5, 1] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.refresh() }
                }
            }
            .store(in: &cancellables)
        let settings = services.settings
        settings.$extraDisplays.map { _ in () }
            .merge(with: settings.$displayBar.map { _ in () }, settings.$displayBarHidesItems.map { _ in () },
                   settings.$externalFullscreen.map { _ in () })
            .dropFirst(4)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.reconcile() }
            .store(in: &cancellables)
        reconcile()
    }

    /// Cria e fecha notches conforme os monitores ligados e a escolha da pessoa.
    func reconcile() {
        guard let services, let primary else { return }
        // O principal pode estar num monitor escolhido (tampa fechada, Mac sem notch): muda de pílula para notch.
        primary.relocate()
        let list = Self.candidates()
        if list != connected { connected = list }
        let mainID = primary.viewModel.geometry.displayID
        let wanted = list.filter { $0.displayID != mainID && Self.isOn($0) }

        for (id, controller) in extras where !wanted.contains(where: { $0.id == id }) {
            controller.stop()
            extras[id] = nil
        }
        for display in wanted where extras[display.id] == nil {
            let id = display.id
            let controller = NotchController(services: services, isPrimary: false) {
                NSScreen.screens.first { ExternalDisplay($0)?.id == id }.map { NotchGeometry.external(for: $0) }
            }
            controller.onOpenSettings = onOpenSettings
            controller.onQuit = onQuit
            extras[id] = controller
            controller.start()
            notchLog("monitor: notch em \(display.name)")
        }
        refresh()
        drawn.isEmpty ? stopWatching() : startWatching()
    }

    private func startWatching() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved(to: NSEvent.mouseLocation) }
        }) { mouseMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.pointerMoved(to: NSEvent.mouseLocation)
            return event
        }) { mouseMonitors.append(local) }
    }

    private func stopWatching() {
        timer?.invalidate()
        timer = nil
        mouseMonitors.forEach { NSEvent.removeMonitor($0) }
        mouseMonitors = []
        conceal?.cancel()
        conceal = nil
        revealed = nil
    }

    /// Todos os notches desenhados em ecrãs sem recorte (o principal incluído, se for o caso).
    private var drawn: [NotchController] {
        extras.values + [primary].compactMap { $0 }.filter { $0.viewModel.geometry.isVirtual }
    }

    // MARK: Barra preta

    private func refresh() {
        guard let services, let primary else { return }
        let stays = Self.readMenuBarStays()
        if stays != menuBarStays { menuBarStays = stays }
        if !primary.viewModel.geometry.isVirtual {
            if primary.viewModel.menuBarHidden != nil { primary.viewModel.menuBarHidden = nil }
            primary.isSuspended = false
        }

        var wanted: [CGDirectDisplayID: (style: MenuBarStrip.Style, frame: NSRect)] = [:]
        let controllers = drawn
        if !controllers.isEmpty {
            let settings = services.settings
            let hidesItems = settings.displayBar && settings.displayBarHidesItems
            let windows = WindowSnapshot()
            for controller in controllers {
                let vm = controller.viewModel
                let g = vm.geometry
                let band = NSRect(x: g.screenFrame.minX, y: g.screenFrame.maxY - g.notchHeight,
                                  width: g.screenFrame.width, height: g.notchHeight)
                let here = isMenuBarHere(controller, band: band, stays: stays, windows: windows)
                menuBarHere[g.displayID] = here

                // Sem os ícones do macOS à vista, o notch mostra as horas e a bateria.
                let itemsHidden = !here || hidesItems
                if vm.menuBarHidden != itemsHidden { vm.menuBarHidden = itemsHidden }
                controller.isSuspended = !here && settings.externalFullscreen == .hidden
                if settings.displayBar {
                    if here {
                        wanted[g.displayID] = (hidesItems ? .cover : .behind, band)
                    } else if settings.externalFullscreen == .bar {
                        wanted[g.displayID] = (.cover, band)
                    }
                }
            }
            // Com a barra de menus fixa em ecrã inteiro, os ícones apareciam também no ecrã do Mac e nos outros
            // monitores: em ecrã inteiro tapam-se da mesma forma. No ambiente de trabalho ficam como sempre.
            if hidesItems && stays {
                for screen in NSScreen.screens where menuBarHere[screen.displayID] == nil {
                    let display = CGDisplayBounds(screen.displayID)
                    guard let bar = windows.menuBar(on: display), !windows.showsDesktop(on: display) else { continue }
                    wanted[screen.displayID] = (.cover, NSRect(x: screen.frame.minX, y: screen.frame.maxY - bar.height,
                                                               width: screen.frame.width, height: bar.height))
                }
            }
        }

        let current = Set(controllers.map(\.viewModel.geometry.displayID))
        menuBarHere = menuBarHere.filter { current.contains($0.key) }
        for (id, bar) in bars where wanted[id] == nil {
            bar.orderOut(nil)
            bars[id] = nil
        }
        for (id, w) in wanted {
            let bar = bars[id] ?? MenuBarStrip()
            bars[id] = bar
            bar.show(w.style, frame: w.frame, revealed: revealed == id)
        }
    }

    private func isMenuBarHere(_ controller: NotchController, band: NSRect, stays: Bool, windows: WindowSnapshot) -> Bool {
        let id = controller.viewModel.geometry.displayID
        let display = CGDisplayBounds(id)
        guard windows.menuBar(on: display) != nil else { return false }
        if stays || windows.showsDesktop(on: display) { return true }
        // Em ecrã inteiro a barra de menus também desce quando o rato vai ao topo: é passageiro, fica como estava.
        let passing = band.insetBy(dx: 0, dy: -6).contains(NSEvent.mouseLocation)
            || controller.viewModel.isExpanded || windows.menuOpen(on: display)
        return passing ? menuBarHere[id] ?? false : true
    }

    // MARK: Afastar a barra para se verem os menus

    /// O rato na barra preta (fora do notch) mostra os menus e os ícones; ao sair, voltam a esconder-se.
    func pointerMoved(to point: NSPoint) {
        if let id = barUnder(point) {
            conceal?.cancel()
            conceal = nil
            setRevealed(id)
        } else if revealed != nil, conceal == nil {
            concealSoon()
        }
    }

    private func barUnder(_ point: NSPoint) -> CGDirectDisplayID? {
        bars.first { id, bar in
            guard bar.style == .cover, bar.frame.insetBy(dx: 0, dy: -1).contains(point) else { return false }
            let notch = (extras.values + [primary].compactMap { $0 }).first { $0.viewModel.geometry.displayID == id && !$0.isSuspended }
            return !(notch?.shapeRect.insetBy(dx: -6, dy: -4).contains(point) ?? false)
        }?.key
    }

    private func concealSoon() {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.conceal = nil
            guard let id = self.revealed, self.barUnder(NSEvent.mouseLocation) != id else { return }
            // Com um menu aberto a barra continua afastada.
            if WindowSnapshot().menuOpen(on: CGDisplayBounds(id)) { self.concealSoon() } else { self.setRevealed(nil) }
        }
        conceal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func setRevealed(_ id: CGDirectDisplayID?) {
        guard id != revealed else { return }
        revealed = id
        for (display, bar) in bars { bar.setRevealed(display == id) }
    }
}

/// Janelas que estão no ecrã neste momento, em coordenadas do Quartz (origem em cima).
/// Só lê posições e níveis: não precisa de autorização para gravar o ecrã.
private struct WindowSnapshot {
    private let windows: [(level: Int, owner: String, bounds: CGRect)]

    init() {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        windows = list.compactMap { info in
            guard let level = info[kCGWindowLayer as String] as? Int,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict) else { return nil }
            return (level, info[kCGWindowOwnerName as String] as? String ?? "", bounds)
        }
    }

    private static let menuBarLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
    private static let desktopLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
    private static let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))

    /// Barra de menus no topo deste monitor.
    func menuBar(on display: CGRect) -> CGRect? {
        windows.first {
            $0.level == Self.menuBarLevel && $0.owner == "Window Server" && abs($0.bounds.minX - display.minX) < 2
                && abs($0.bounds.minY - display.minY) < 2 && abs($0.bounds.width - display.width) < 2
        }?.bounds
    }

    /// O ambiente de trabalho está à vista: não há uma app em ecrã inteiro neste monitor.
    func showsDesktop(on display: CGRect) -> Bool {
        windows.contains { $0.level == Self.desktopLevel && $0.bounds.insetBy(dx: -2, dy: -2).contains(display) }
    }

    /// Um menu aberto a partir da barra de menus deste monitor.
    func menuOpen(on display: CGRect) -> Bool {
        windows.contains { $0.level == Self.menuLevel && display.intersects($0.bounds) && $0.bounds.minY < display.minY + 80 }
    }
}

/// Barra preta a toda a largura do monitor, à altura da barra de menus. Não recebe cliques.
final class MenuBarStrip: NSWindow {
    enum Style {
        /// Por trás das letras da barra de menus.
        case behind
        /// Por cima: tapa os menus e os ícones (mas fica por baixo do notch).
        case cover
    }

    private(set) var style: Style?

    init() {
        super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        // `transient`: sai da frente no Mission Control, que põe os nomes dos espaços no topo.
        collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .black
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    func show(_ style: Style, frame: NSRect, revealed: Bool) {
        if style != self.style {
            self.style = style
            level = NSWindow.Level(rawValue: style == .cover ? NSWindow.Level.statusBar.rawValue + 1
                                                             : NSWindow.Level.mainMenu.rawValue - 1)
            alphaValue = style == .cover && revealed ? 0 : 1
        }
        if self.frame != frame { setFrame(frame, display: true) }
        if !isVisible { orderFrontRegardless() }
    }

    func setRevealed(_ on: Bool) {
        guard style == .cover else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = on ? 0.12 : 0.22
            animator().alphaValue = on ? 0 : 1
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// Sem isto o AppKit empurra a barra para baixo da barra de menus.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
