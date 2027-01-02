import AppKit

/// Um ícone da barra de menus. A referência continua a funcionar depois de o ícone ser escondido.
struct BarIcon: @unchecked Sendable {
    let pid: pid_t
    let bundleID: String
    /// `nil` quando só se sabe que a app tem ícone.
    let element: AXUIElement?
}

/// Uma linha do menu de outra app, para o mostrar debaixo do ícone do menu flutuante.
struct BarMenuLine: @unchecked Sendable {
    let title: String
    let enabled: Bool
    let checked: Bool
    let children: [BarMenuLine]
    let element: AXUIElement
}

/// Leitura da barra de menus por Acessibilidade. Fala com outras apps: fora da thread principal.
enum MenuBarReader {
    private static func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(e, 0.3)
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    private static func children(_ e: AXUIElement) -> [AXUIElement] { attribute(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    private static func role(_ e: AXUIElement) -> String? { attribute(e, kAXRoleAttribute) as? String }

    private static func agentWindows() -> (pid_t, [AXUIElement])? {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier,
              let windows = attribute(AXUIElementCreateApplication(agent), kAXWindowsAttribute) as? [AXUIElement], !windows.isEmpty else { return nil }
        return (agent, windows)
    }

    /// O que o MenuBarAgent está a desenhar, em todos os monitores.
    private static func walk(_ visit: (pid_t, AXUIElement) -> Void) -> Bool {
        guard let (agent, windows) = agentWindows() else { return false }
        func go(_ e: AXUIElement, _ depth: Int) {
            for child in children(e) {
                var pid: pid_t = 0
                guard AXUIElementGetPid(child, &pid) == .success else { continue }
                visit(pid, child)
                if pid == agent, depth < 4 { go(child, depth + 1) }
            }
        }
        for window in windows { go(window, 0) }
        return true
    }

    /// Processos com ícone desenhado neste momento. `nil` se não deu para ler.
    static func drawn() -> Set<pid_t>? {
        var out = Set<pid_t>()
        return walk { pid, _ in out.insert(pid) } ? out : nil
    }

    /// Ícones das apps, estejam à vista ou escondidos. Pergunta primeiro à própria app, que é quem mostra o menu;
    /// o que a barra desenha serve para as que não respondem.
    static func icons(of apps: [pid_t: String]) -> [BarIcon] {
        var found: [BarIcon] = []
        for (pid, id) in apps {
            guard let bar = attribute(AXUIElementCreateApplication(pid), "AXExtrasMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID() else { continue }
            found += children(bar as! AXUIElement).map { BarIcon(pid: pid, bundleID: id, element: $0) }
        }
        let own = Set(found.map(\.pid))
        var seen = Set<pid_t>()
        _ = walk { pid, element in
            guard let id = apps[pid], !own.contains(pid) else { return }
            seen.insert(pid)
            guard role(element) != kAXApplicationRole else { return }
            if !found.contains(where: { $0.element.map { CFEqual($0, element) } ?? false }) { found.append(BarIcon(pid: pid, bundleID: id, element: element)) }
        }
        for pid in seen where !found.contains(where: { $0.pid == pid }) { found.append(BarIcon(pid: pid, bundleID: apps[pid]!, element: nil)) }
        return found
    }

    /// O menu da app, se ela o tiver à vista da Acessibilidade. `nil` para as que abrem uma janela própria.
    static func menu(of icon: AXUIElement) -> [BarMenuLine]? {
        let deadline = Date().addingTimeInterval(0.8)
        var count = 0
        func submenu(_ e: AXUIElement) -> AXUIElement? { children(e).first { role($0) == kAXMenuRole } }
        func lines(_ menu: AXUIElement, _ depth: Int) -> [BarMenuLine]? {
            var out: [BarMenuLine] = []
            for e in children(menu) {
                count += 1
                // Menu enorme ou app lenta: melhor abrir o verdadeiro do que mostrar um a meio.
                guard Date() < deadline, count <= 250 else { return nil }
                let title = attribute(e, kAXTitleAttribute) as? String ?? ""
                let enabled = attribute(e, kAXEnabledAttribute) as? Bool ?? false
                let sub = submenu(e)
                // Uma linha com vista própria não tem título: não se consegue copiar.
                if title.isEmpty, enabled || sub != nil { return nil }
                var below: [BarMenuLine] = []
                if let sub, depth < 4 { guard let l = lines(sub, depth + 1) else { return nil }; below = l }
                out.append(BarMenuLine(title: title, enabled: enabled, checked: attribute(e, kAXMenuItemMarkCharAttribute) != nil, children: below, element: e))
            }
            return out
        }
        guard let root = submenu(icon), let top = lines(root, 0), top.contains(where: { !$0.title.isEmpty }) else { return nil }
        return top
    }

    /// Carrega no ícone. Enquanto o menu está aberto a app não responde: esgotar o tempo quer dizer que abriu.
    static func press(_ e: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(e, 1)
        let r = AXUIElementPerformAction(e, kAXPressAction as CFString)
        return r == .success || r == .cannotComplete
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
