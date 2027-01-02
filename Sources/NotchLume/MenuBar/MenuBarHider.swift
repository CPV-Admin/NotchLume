import AppKit
import Combine
import NotchLumeMenuBarShim

/// Recolhe os ícones da barra de menus atrás de uma seta.
///
/// Pede ao macOS 27 para mostrar só as apps de uma lista. Nada fica gravado no sistema: se o NotchLume fechar
/// ou rebentar, o macOS volta a mostrar tudo sozinho.
@MainActor
final class MenuBarHider: ObservableObject {
    static let shared = MenuBarHider()

    struct App: Identifiable, Equatable {
        let id: String
        let name: String
        /// O macOS só deixa à vista apps da pasta Aplicações principal.
        let canStay: Bool
    }

    @Published var enabled: Bool { didSet { save(enabled, "enabled"); if enabled != oldValue { enabled ? turnOn() : turnOff() } } }
    /// Recolhe também os do macOS (Wi-Fi, bateria, relógio…).
    @Published var hideSystem: Bool { didSet { save(hideSystem, "hideSystem"); if hideSystem != oldValue { reapply() } } }
    /// Volta a recolher sozinho uns segundos depois de mostrar.
    @Published var autoCollapse: Bool { didSet { save(autoCollapse, "auto"); if autoCollapse, !isCollapsed { collapseSoon() } } }
    /// Recolhido, a seta abre um menu com as apps em vez de mostrar os ícones na barra.
    @Published var usesDrawer: Bool { didSet { save(usesDrawer, "drawer") } }
    /// Apps que ficam sempre à vista.
    @Published private(set) var kept: [String] { didSet { save(kept, "kept") } }
    @Published private(set) var isCollapsed = false
    @Published private(set) var problem: String?
    /// Apps com ícone na barra, para escolher quais ficam.
    @Published private(set) var apps: [App] = []

    var onProblem: ((String) -> Void)?
    var openSettings: (() -> Void)?

    let drawer = MenuBarDrawer()
    /// Ícones lidos enquanto estavam à vista.
    private var known: [BarIcon] = []
    /// Apps mostradas só um instante, para se poder ler o ícone.
    private var lent: Set<String> = []
    /// Apps que já se viu não terem ícone: não se voltam a procurar.
    private var iconless: Set<String> = []
    private var glancing = false
    private var launches: NSKeyValueObservation?

    private let defaults = UserDefaults.standard
    private var item: NSStatusItem?
    private var assertion: Any?
    private var turn = 0
    private var pending: DispatchWorkItem?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []

    private init() {
        defaults.register(defaults: ["notchlume.menuBar.auto": true, "notchlume.menuBar.drawer": true])
        enabled = defaults.bool(forKey: "notchlume.menuBar.enabled")
        hideSystem = defaults.bool(forKey: "notchlume.menuBar.hideSystem")
        autoCollapse = defaults.bool(forKey: "notchlume.menuBar.auto")
        usesDrawer = defaults.bool(forKey: "notchlume.menuBar.drawer")
        kept = defaults.stringArray(forKey: "notchlume.menuBar.kept") ?? []
    }

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: "notchlume.menuBar." + key) }

    static var isSupported: Bool { NLMenuBarIsAvailable() }

    /// Fora da pasta Aplicações o macOS não reconhece a app da lista e escondia a própria seta.
    private static var inApplications: Bool {
        canStay(Bundle.main.bundleURL)
    }
    private static func canStay(_ url: URL?) -> Bool { url?.path.hasPrefix("/Applications/") ?? false }

    // MARK: Ligar e desligar

    func start() { if enabled { turnOn() } }

    func stop() {
        pending?.cancel()
        release()
    }

    private func turnOn() {
        guard item == nil else { return }
        problem = nil
        guard Self.isSupported else { return fail("Recolher os ícones precisa do macOS 27.") }
        guard Self.inApplications else { return fail("Põe o NotchLume na pasta Aplicações do Mac para poder recolher os ícones.") }
        let name = "NotchLumeIcones"
        // Só da primeira vez: à esquerda dos ícones do macOS. Depois fica onde a pessoa a puser (⌘ + arrastar).
        if defaults.object(forKey: "NSStatusItem Preferred Position \(name)") == nil {
            defaults.set(300.0, forKey: "NSStatusItem Preferred Position \(name)")
        }
        let new = NSStatusBar.system.statusItem(withLength: 24)
        new.autosaveName = name
        new.button?.target = self
        new.button?.action = #selector(clicked)
        new.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item = new
        draw()
        // Recolhido, o macOS ignora os cliques no relógio: um clique ali mostra tudo e o seguinte já funciona.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.clickedElsewhere() }
        }) { monitors.append(m) }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reapply() }
        })
        // O aviso normal de «app aberta» não chega para as apps que só vivem na barra.
        launches = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, change in
            guard change.kind == .insertion, let new = change.newValue else { return }
            DispatchQueue.main.async { new.forEach { self?.launched($0) } }
        }
        // Dá tempo à seta para aparecer antes de recolher o resto.
        if defaults.bool(forKey: "notchlume.menuBar.collapsed") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.collapse() }
        }
    }

    private func turnOff() {
        pending?.cancel()
        drawer.close()
        release()
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        launches?.invalidate()
        launches = nil
        if let item {
            // Remover o ícone apaga a posição guardada: repõe-se a seguir.
            let key = "NSStatusItem Preferred Position NotchLumeIcones"
            let place = defaults.object(forKey: key)
            NSStatusBar.system.removeStatusItem(item)
            defaults.set(place, forKey: key)
        }
        item = nil
    }

    private func fail(_ text: String) {
        problem = text
        notchLog("ícones da barra: \(text)")
        onProblem?(text)
    }

    // MARK: Recolher e mostrar

    func toggle() {
        guard enabled else { enabled = true; DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.collapse() }; return }
        isCollapsed ? expand() : collapse()
    }

    func collapse() {
        guard item != nil else { return }
        pending?.cancel()
        save(true, "collapsed")
        turn += 1
        let mine = turn
        // Antes de esconder, guarda os ícones para o menu flutuante. Se já os tem, esconde logo e atualiza a seguir.
        if known.isEmpty {
            remember { [weak self] in if let self, self.turn == mine { self.apply() } }
        } else {
            apply()
            remember(complete: false)
        }
    }

    func expand() {
        save(false, "collapsed")
        release()
        if autoCollapse { collapseSoon() }
    }

    private func reapply() { if isCollapsed { apply() } }

    private func apply() {
        turn += 1
        let mine = turn
        let system = hideSystem ? [] : (0..<64).map { NSNumber(value: $0) }
        let allowed = [Bundle.main.bundleIdentifier ?? "app.notchlume"] + kept + lent
        NLMenuBarActivate(system, allowed) { [weak self] handle, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard mine == self.turn else { if let handle { NLMenuBarInvalidate(handle) }; return }
                guard let handle else {
                    self.release()
                    self.save(false, "collapsed")
                    notchLog("ícones da barra: recusado (\(error.map { "\(($0 as NSError).domain) \(($0 as NSError).code)" } ?? "?"))")
                    self.fail("Este macOS não deixou recolher os ícones.")
                    return
                }
                // Só larga a anterior depois de ter a nova, para os ícones não piscarem.
                if let old = self.assertion { NLMenuBarInvalidate(old) }
                self.assertion = handle
                self.isCollapsed = true
                self.problem = nil
                self.draw()
                self.checkArrow(turn: mine)
            }
        }
    }

    private func release() {
        turn += 1
        if let assertion { NLMenuBarInvalidate(assertion) }
        assertion = nil
        isCollapsed = false
        draw()
    }

    /// Se a nossa seta também desaparecer, não havia como voltar atrás: mostra tudo.
    private func checkArrow(turn mine: Int) {
        guard AXIsProcessTrusted() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.turn == mine, self.isCollapsed else { return }
            let me = ProcessInfo.processInfo.processIdentifier
            DispatchQueue.global(qos: .utility).async {
                let drawn = MenuBarReader.drawn()
                DispatchQueue.main.async {
                    // `nil`: não deu para ler a barra (ou não há nenhuma à vista); não se conclui nada.
                    guard self.turn == mine, self.isCollapsed, let drawn, MenuBarReader.barOnScreen(), !drawn.contains(me) else { return }
                    self.save(false, "collapsed")
                    self.release()
                    self.fail("O macOS escondeu também a seta do NotchLume, por isso voltei a mostrar tudo.")
                }
            }
        }
    }

    private func collapseSoon(after seconds: Double = 12) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.enabled, !self.isCollapsed else { return }
            // Com o rato na barra ou um menu aberto, espera.
            if self.pointerInBar || MenuBarReader.menuOpen() { self.collapseSoon(after: 3) } else { self.collapse() }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private var screenUnderPointer: NSScreen? { NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } }

    private var pointerInBar: Bool {
        guard let screen = screenUnderPointer else { return false }
        return screen.frame.maxY - NSEvent.mouseLocation.y < 40
    }

    private func clickedElsewhere() {
        guard isCollapsed, !hideSystem, let screen = screenUnderPointer, pointerInBar,
              screen.frame.maxX - NSEvent.mouseLocation.x < 150 else { return }
        release()
        collapseSoon(after: 20)
    }

    // MARK: Seta

    private func draw() {
        guard let button = item?.button else { return }
        let image = NSImage(systemSymbolName: isCollapsed ? "chevron.left" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .bold))
        image?.isTemplate = true
        button.image = image
        let text = isCollapsed ? (usesDrawer ? "Apps da barra de menus" : "Mostrar os ícones da barra") : "Recolher os ícones da barra"
        button.toolTip = text
        button.setAccessibilityLabel(text)
    }

    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true { return showMenu() }
        guard isCollapsed, usesDrawer else { return toggle() }
        if !drawer.justClosed { openDrawer() }
    }

    private func showMenu() {
        guard let button = item?.button else { return }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, on: Bool = false) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.state = on ? .on : .off
            menu.addItem(i)
        }
        add(isCollapsed ? "Mostrar os ícones na barra" : "Recolher os ícones", #selector(menuToggle))
        menu.addItem(.separator())
        add("Recolher também os do macOS", #selector(menuSystem), on: hideSystem)
        add("Voltar a recolher sozinho", #selector(menuAuto), on: autoCollapse)
        menu.addItem(.separator())
        add("Definições…", #selector(menuSettings))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 6), in: button)
    }

    @objc private func menuToggle() { toggle() }
    @objc private func menuSystem() { hideSystem.toggle() }
    @objc private func menuAuto() { autoCollapse.toggle() }
    @objc private func menuSettings() { openSettings?() }

    // MARK: Apps que ficam à vista

    func setKept(_ id: String, _ on: Bool) {
        kept.removeAll { $0 == id }
        if on { kept.append(id) }
        reapply()
    }

    /// Apps para a lista das Definições: as que têm ícone na barra e as que já lá estavam escolhidas.
    func refreshApps() {
        remember { [weak self] in
            guard let self else { return }
            var list = self.known.compactMap { icon in NSRunningApplication(processIdentifier: icon.pid).map { App(id: icon.bundleID, name: $0.localizedName ?? icon.bundleID, canStay: Self.canStay($0.bundleURL)) } }
            for id in self.kept where !list.contains(where: { $0.id == id }) {
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                list.append(App(id: id, name: url.map { FileManager.default.displayName(atPath: $0.path) } ?? id, canStay: Self.canStay(url)))
            }
            var seen = Set<String>()
            self.apps = list.filter { seen.insert($0.id).inserted }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    // MARK: Menu flutuante

    private static func candidates() -> [pid_t: String] {
        var out: [pid_t: String] = [:]
        for a in NSWorkspace.shared.runningApplications {
            if let id = a.bundleIdentifier, id != Bundle.main.bundleIdentifier, !id.hasPrefix("com.apple.") { out[a.processIdentifier] = id }
        }
        return out
    }

    /// Guarda as referências dos ícones que estão à vista: continuam a funcionar depois de escondidos.
    private func remember(complete: Bool? = nil, _ done: @escaping @MainActor () -> Void = {}) {
        guard AXIsProcessTrusted() else { return done() }
        let running = Self.candidates()
        // Com tudo à vista a leitura é completa; recolhido só se juntam os que aparecerem.
        let complete = complete ?? !isCollapsed
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let icons = MenuBarReader.icons(of: running)
            DispatchQueue.main.async {
                guard let self else { return }
                let read = Set(icons.map(\.pid))
                self.known = self.known.filter { running[$0.pid] != nil && !read.contains($0.pid) && (!complete || icons.isEmpty) } + icons
                done()
            }
        }
    }

    /// Uma app aberta com a barra recolhida só diz que tem ícone depois de ele ser desenhado uma vez.
    private func launched(_ app: NSRunningApplication, after waits: [Double] = [3, 8, 20]) {
        guard let wait = waits.first, AXIsProcessTrusted() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.item != nil, self.isCollapsed, !app.isTerminated, app.activationPolicy != .prohibited,
                  let id = app.bundleIdentifier, !id.hasPrefix("com.apple."), id != Bundle.main.bundleIdentifier,
                  !self.iconless.contains(id) else { return }
            let pid = app.processIdentifier
            let next: @MainActor () -> Void = { [weak self] in
                guard let self, !self.known.contains(where: { $0.pid == pid }) else { return }
                if waits.count > 1 { self.launched(app, after: Array(waits.dropFirst())) } else { self.iconless.insert(id) }
            }
            self.remember(complete: false) {
                guard !self.known.contains(where: { $0.pid == pid }) else { return }
                if Self.canStay(app.bundleURL) { self.lend(id, next) }
                // Fora da pasta Aplicações é preciso mostrar a barra toda: só uma vez, e só às apps sem janela no Dock.
                else if waits.count == 2, app.activationPolicy == .accessory { self.glance(next) }
                else { next() }
            }
        }
    }

    /// Mostra só esta app um instante.
    private func lend(_ id: String, _ done: @escaping @MainActor () -> Void) {
        guard isCollapsed, !kept.contains(id) else { return done() }
        lent.insert(id)
        apply()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.remember(complete: false) {
                self?.lent.remove(id)
                self?.reapply()
                done()
            }
        }
    }

    /// Mostra a barra toda um instante e volta a recolher.
    private func glance(_ done: @escaping @MainActor () -> Void) {
        guard isCollapsed, !glancing else { return done() }
        glancing = true
        release()
        let mine = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.remember(complete: false) {
                guard let self else { return }
                self.glancing = false
                if self.turn == mine, self.enabled { self.apply() }
                done()
            }
        }
    }

    /// Abre o menu com as apps. Sem Acessibilidade não há como as ler: mostra os ícones na barra.
    func openDrawer() {
        guard enabled, isCollapsed else { return toggle() }
        guard AXIsProcessTrusted() else {
            expand()
            return fail("Para o menu das apps, autoriza o NotchLume em Privacidade e Segurança › Acessibilidade.")
        }
        if drawer.isOpen { return drawer.close() }
        drawer.onChoose = { [weak self] in self?.choose($0) }
        drawer.onShowAll = { [weak self] in self?.drawer.close(); self?.expand() }
        drawer.onSettings = { [weak self] in self?.drawer.close(); self?.openSettings?() }
        drawer.open(drawerItems(), at: NSEvent.mouseLocation)
        // Entretanto pode ter aberto outra app.
        remember(complete: false) { [weak self] in if let self, self.drawer.isOpen { self.drawer.update(self.drawerItems()) } }
    }

    private func drawerItems() -> [DrawerItem] {
        var counts: [pid_t: Int] = [:]
        let items = known.compactMap { icon -> DrawerItem? in
            guard let app = NSRunningApplication(processIdentifier: icon.pid), !app.isTerminated, app.bundleIdentifier == icon.bundleID else { return nil }
            let n = (counts[icon.pid] ?? 0) + 1
            counts[icon.pid] = n
            return DrawerItem(id: "\(icon.pid).\(n)", name: (app.localizedName ?? icon.bundleID) + (n > 1 ? " \(n)" : ""),
                              image: app.icon ?? NSImage(named: NSImage.applicationIconName) ?? NSImage(), icon: icon)
        }
        return items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func choose(_ item: DrawerItem) {
        guard drawer.state.busy == nil else { return }
        guard let element = item.icon.element else { drawer.close(); return expand() }
        drawer.state.busy = item.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let lines = MenuBarReader.menu(of: element)
            DispatchQueue.main.async {
                guard let self else { return }
                self.drawer.state.busy = nil
                guard self.drawer.isOpen else { return }
                guard let lines else { return self.openOriginal(element) }
                // Fora do bloco da fila principal: enquanto o menu está aberto, o resto do NotchLume tem de continuar a andar.
                RunLoop.main.perform(inModes: [.common]) {
                    MainActor.assumeIsolated {
                        guard self.drawer.isOpen else { return }
                        let line = self.drawer.pick(lines)
                        self.drawer.close()
                        guard let line else { return }
                        DispatchQueue.global(qos: .userInitiated).async {
                            // Se a app refez o menu entretanto, abre o verdadeiro.
                            if !MenuBarReader.press(line.element) { DispatchQueue.main.async { self.openOriginal(element) } }
                        }
                    }
                }
            }
        }
    }

    /// Carrega no ícone, mesmo escondido: a app abre o menu ou a janela dela no sítio do ícone.
    private func openOriginal(_ element: AXUIElement) {
        drawer.close()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if !MenuBarReader.press(element) { DispatchQueue.main.async { self?.expand() } }
        }
    }
}
