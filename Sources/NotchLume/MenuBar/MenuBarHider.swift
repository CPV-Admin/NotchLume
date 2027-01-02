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
    }

    @Published var enabled: Bool { didSet { save(enabled, "enabled"); if enabled != oldValue { enabled ? turnOn() : turnOff() } } }
    /// Recolhe também os do macOS (Wi-Fi, bateria, relógio…).
    @Published var hideSystem: Bool { didSet { save(hideSystem, "hideSystem"); if hideSystem != oldValue { reapply() } } }
    /// Volta a recolher sozinho uns segundos depois de mostrar.
    @Published var autoCollapse: Bool { didSet { save(autoCollapse, "auto"); if autoCollapse, !isCollapsed { collapseSoon() } } }
    /// Apps que ficam sempre à vista.
    @Published private(set) var kept: [String] { didSet { save(kept, "kept") } }
    @Published private(set) var isCollapsed = false
    @Published private(set) var problem: String?
    /// Apps com ícone na barra, para escolher quais ficam.
    @Published private(set) var apps: [App] = []

    var onProblem: ((String) -> Void)?
    var openSettings: (() -> Void)?

    private let defaults = UserDefaults.standard
    private var item: NSStatusItem?
    private var assertion: Any?
    private var turn = 0
    private var pending: DispatchWorkItem?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []

    private init() {
        defaults.register(defaults: ["notchlume.menuBar.auto": true])
        enabled = defaults.bool(forKey: "notchlume.menuBar.enabled")
        hideSystem = defaults.bool(forKey: "notchlume.menuBar.hideSystem")
        autoCollapse = defaults.bool(forKey: "notchlume.menuBar.auto")
        kept = defaults.stringArray(forKey: "notchlume.menuBar.kept") ?? []
    }

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: "notchlume.menuBar." + key) }

    static var isSupported: Bool { NLMenuBarIsAvailable() }

    /// Fora da pasta Aplicações o macOS não reconhece a app da lista e escondia a própria seta.
    private static var inApplications: Bool {
        let path = Bundle.main.bundlePath
        return path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/")
    }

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
        guard Self.inApplications else { return fail("Põe o NotchLume na pasta Aplicações para poder recolher os ícones.") }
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
        // Dá tempo à seta para aparecer antes de recolher o resto.
        if defaults.bool(forKey: "notchlume.menuBar.collapsed") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.collapse() }
        }
    }

    private func turnOff() {
        pending?.cancel()
        release()
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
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
        apply()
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
        let allowed = [Bundle.main.bundleIdentifier ?? "app.notchlume"] + kept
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
        let text = isCollapsed ? "Mostrar os ícones da barra" : "Recolher os ícones da barra"
        button.toolTip = text
        button.setAccessibilityLabel(text)
    }

    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true { showMenu() } else { toggle() }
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
        add(isCollapsed ? "Mostrar os ícones" : "Recolher os ícones", #selector(menuToggle))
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

    /// Lê que apps têm ícone na barra (precisa de Acessibilidade, que o NotchLume já usa nas teclas).
    func refreshApps() {
        let running = NSWorkspace.shared.runningApplications.compactMap { a -> (pid_t, App)? in
            guard let id = a.bundleIdentifier, id != Bundle.main.bundleIdentifier, !id.hasPrefix("com.apple.") else { return nil }
            return (a.processIdentifier, App(id: id, name: a.localizedName ?? id))
        }
        let keptNow = kept
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var found = running.filter { MenuBarReader.hasItem($0.0) }.map(\.1)
            for id in keptNow where !found.contains(where: { $0.id == id }) {
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                found.append(App(id: id, name: url.map { FileManager.default.displayName(atPath: $0.path) } ?? id))
            }
            var seen = Set<String>()
            let list = found.filter { seen.insert($0.id).inserted }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            DispatchQueue.main.async { self?.apps = list }
        }
    }
}

/// Leitura da barra de menus por Acessibilidade. Fala com outras apps: fora da thread principal.
private enum MenuBarReader {
    private static func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(e, 0.3)
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    static func hasItem(_ pid: pid_t) -> Bool {
        guard let bar = attribute(AXUIElementCreateApplication(pid), "AXExtrasMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return false }
        return !((attribute(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement]) ?? []).isEmpty
    }

    /// Processos com ícone desenhado na barra neste momento (o MenuBarAgent incluído).
    static func drawn() -> Set<pid_t>? {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier,
              let windows = attribute(AXUIElementCreateApplication(agent), kAXWindowsAttribute) as? [AXUIElement], !windows.isEmpty else { return nil }
        var out = Set<pid_t>()
        func walk(_ e: AXUIElement, _ depth: Int) {
            for child in attribute(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                var pid: pid_t = 0
                guard AXUIElementGetPid(child, &pid) == .success else { continue }
                out.insert(pid)
                if pid == agent, depth < 3 { walk(child, depth + 1) }
            }
        }
        for window in windows { walk(window, 0) }
        return out
    }

    static func barOnScreen() -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains {
            $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow)) && $0[kCGWindowOwnerName as String] as? String == "Window Server"
        }
    }

    static func menuOpen() -> Bool {
        let level = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { $0[kCGWindowLayer as String] as? Int == level }
    }
}
