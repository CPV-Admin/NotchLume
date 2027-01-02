import AppKit
import NotchLumeMonitor
import NotchLumeRing

/// Faz a ação escolhida no anel e avisa no notch.
@MainActor
enum RingRunner {
    private static var picker: NSColorSampler?

    static func run(_ action: RingAction, files: [URL], services: AppServices, openSettings: (() -> Void)?) {
        notchLog("anel: \(action.type)\(action.value.isEmpty || ["openApp", "url", "shortcut"].contains(action.type) ? "" : " " + action.value) (\(files.count) ficheiros)")
        switch action.type {
        case "convert":
            let layout = RingStore.shared.layout
            each(action, files, services) { url in
                let target = action.value.isEmpty ? layout.target(for: url, kind: RingKind.of(url)) : action.value
                guard let target else { throw RingError("Não sei converter \(url.lastPathComponent)") }
                return try await RingConverter.convert(url, to: target)
            }
        case "compress": each(action, files, services) { try await RingConverter.compress($0) }
        case "resize":
            let side = Int(action.value.filter(\.isNumber)) ?? 1920
            each(action, files, services) { try await RingConverter.resize($0, maxSide: side) }
        case "background": each(action, files, services) { try await RingConverter.removeBackground($0) }
        case "mute": each(action, files, services) { try await RingConverter.removeSound($0) }
        case "split": each(action, files, services) { try await RingConverter.split($0) }
        case "duplicate": each(action, files, services) { try await RingConverter.duplicate($0) }
        case "merge": whole(action, services) { try await RingConverter.merge(files) }
        case "zip": whole(action, services) { try await RingConverter.zip(files) }
        case "text":
            busy(action, services)
            Task {
                do {
                    let text = try await Task.detached {
                        var parts: [String] = []
                        for url in files { parts.append(try await RingConverter.text(url)) }
                        return parts.joined(separator: "\n\n")
                    }.value
                    copy(text)
                    done("Texto copiado", "text.viewfinder", services)
                } catch { failed(error, services) }
            }
        case "path":
            copy(files.map(\.path).joined(separator: "\n"))
            done(files.count == 1 ? "Caminho copiado" : "\(files.count) caminhos copiados", "link", services)
        case "reveal": NSWorkspace.shared.activateFileViewerSelecting(files)
        case "shelf":
            services.shelf.add(files)
            done("Na prateleira", "tray.full", services)
        case "airdrop":
            guard let s = NSSharingService(named: .sendViaAirDrop), s.canPerform(withItems: files) else { return failed(RingError("O AirDrop não está disponível"), services) }
            NSApp.activate(ignoringOtherApps: true)
            s.perform(withItems: files)
        case "share": services.share.send(files)
        case "openApp":
            guard !action.value.isEmpty, FileManager.default.fileExists(atPath: action.value) else { return failed(RingError("Escolhe a app nas Definições do anel"), services) }
            let app = URL(fileURLWithPath: action.value), configuration = NSWorkspace.OpenConfiguration()
            if files.isEmpty { NSWorkspace.shared.openApplication(at: app, configuration: configuration) }
            else { NSWorkspace.shared.open(files, withApplicationAt: app, configuration: configuration) }
        case "url":
            let text = action.value.contains(":") ? action.value : "https://" + action.value
            guard !action.value.isEmpty, let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()) || NSWorkspace.shared.urlForApplication(toOpen: url) != nil
            else { return failed(RingError("Escreve o link nas Definições do anel"), services) }
            NSWorkspace.shared.open(url)
        case "shortcut":
            guard !action.value.isEmpty else { return failed(RingError("Escreve o nome do atalho nas Definições do anel"), services) }
            busy(action, services)
            let arguments = ["run", action.value] + files.flatMap { ["-i", $0.path] }
            Task {
                do {
                    try await Task.detached { try RingConverter.run("/usr/bin/shortcuts", arguments) }.value
                    done(action.title, "command.square", services)
                } catch { failed(RingError("O atalho «\(action.value)» não correu"), services) }
            }
        case "macSettings":
            if let url = URL(string: action.value.isEmpty ? "x-apple.systempreferences:" : action.value) { NSWorkspace.shared.open(url) }
        case "appSettings": openSettings?()
        case "menuBar":
            let hider = MenuBarHider.shared
            hider.isCollapsed && hider.usesDrawer ? hider.openDrawer() : hider.toggle()
        case "screenshot": services.recorder.screenshotRegion()
        case "recordScreen": services.recorder.recordScreen()
        case "recordRegion": services.recorder.recordRegion()
        case "awake":
            if services.keepAwake.isActive { services.keepAwake.deactivate() } else { services.keepAwake.activate(.forever) }
            done(services.keepAwake.isActive ? "O Mac fica acordado" : "O Mac já pode adormecer", "cup.and.saucer", services)
        case "darkMode": if !Appearance.toggle() { failed(RingError("Este macOS não deixou mudar o aspeto"), services) }
        case "dnd": services.dnd.toggle()
        case "color":
            let sampler = NSColorSampler()
            picker = sampler
            sampler.show { color in
                MainActor.assumeIsolated {
                    picker = nil
                    guard let c = color?.usingColorSpace(.sRGB) else { return }
                    let hex = String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
                    copy(hex)
                    done("\(hex) copiada", "eyedropper", services)
                }
            }
        case "monitor": MonitorWindowController.shared.show()
        case "lock": ScreenLock.lockNow()
        default: failed(RingError("Esta ação precisa de uma versão mais nova"), services)
        }
    }

    // MARK: Trabalho com ficheiros

    /// Um ficheiro de cada vez, para não encher a memória com vídeos; um erro não pára os outros.
    private static func each(_ action: RingAction, _ files: [URL], _ services: AppServices, _ work: @escaping @Sendable (URL) async throws -> URL) {
        busy(action, services)
        Task {
            let (results, errors) = await Task.detached { () -> ([URL], [Error]) in
                var results: [URL] = [], errors: [Error] = []
                for url in files {
                    do { results.append(try await work(url)) } catch { errors.append(error) }
                }
                return (results, errors)
            }.value
            finish(results, errors, services)
        }
    }

    private static func whole(_ action: RingAction, _ services: AppServices, _ work: @escaping @Sendable () async throws -> URL) {
        busy(action, services)
        Task {
            do { finish([try await Task.detached { try await work() }.value], [], services) } catch { finish([], [error], services) }
        }
    }

    private static func finish(_ results: [URL], _ errors: [Error], _ services: AppServices) {
        errors.forEach { notchLog("anel: falhou (\(($0 as NSError).domain) \(($0 as NSError).code))") }
        if results.isEmpty, let e = errors.first { return failed(e, services) }
        if RingStore.shared.toShelf { services.shelf.add(results) }
        var text = results.count == 1 ? results[0].lastPathComponent : "\(results.count) ficheiros prontos"
        if !errors.isEmpty { text += " (\(errors.count) falharam)" }
        done(text, "checkmark.circle.fill", services)
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Avisos

    private static func busy(_ action: RingAction, _ services: AppServices) {
        services.toasts.show(.init(symbol: action.symbol, text: "\(action.title)…", detail: "", tint: services.settings.accentColor), seconds: 600)
    }
    private static func done(_ text: String, _ symbol: String, _ services: AppServices) {
        services.toasts.show(.init(symbol: symbol, text: text, detail: "", tint: .green), seconds: 4)
    }
    private static func failed(_ error: Error, _ services: AppServices) {
        services.toasts.show(.init(symbol: "exclamationmark.triangle.fill", text: error.localizedDescription, detail: "", tint: .orange), seconds: 6)
    }
}

/// Troca entre o aspeto claro e o escuro, sem pedir a Automação.
private enum Appearance {
    static func toggle() -> Bool {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let get = dlsym(lib, "SLSGetAppearanceThemeLegacy"), let set = dlsym(lib, "SLSSetAppearanceThemeLegacy") else { return false }
        let isDark = unsafeBitCast(get, to: (@convention(c) () -> Bool).self)()
        unsafeBitCast(set, to: (@convention(c) (Bool) -> Void).self)(!isDark)
        return true
    }
}
