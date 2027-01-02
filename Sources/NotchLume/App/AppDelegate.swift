import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var services: AppServices?
    private var notchController: NotchController?
    private var settingsWindow: SettingsWindowController?
    private var isDuplicate = false
    private static let forwardedURLNotification = Notification.Name("app.notchlume.forwardedURL")

    func applicationDidFinishLaunching(_ notification: Notification) {
        // SIGTERM (pkill, fim de sessão): sai pelo caminho normal, para fechar o canal dos fones.
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler {
            notchLog("a sair (SIGTERM)")
            NSApp.terminate(nil)
        }
        term.resume()
        termSource = term
        // Evita duas instâncias a disputar o notch.
        let me = NSRunningApplication.current
        if let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { $0 != me }
            if !others.isEmpty {
                // Outra cópia já está no notch. Espera um instante por um eventual URL (notchlume://…)
                // para o reencaminhar, e termina.
                isDuplicate = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { NSApp.terminate(nil) }
                return
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Self.forwardedURLNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let string = note.object as? String, let url = URL(string: string) else { return }
            MainActor.assumeIsolated { self?.handle([url]) }
        }

        let services = AppServices()
        self.services = services
        services.start()

        let settingsWindow = SettingsWindowController(services: services)
        self.settingsWindow = settingsWindow

        let controller = NotchController(services: services)
        controller.onOpenSettings = { [weak settingsWindow] in settingsWindow?.show() }
        controller.onQuit = { NSApp.terminate(nil) }
        self.notchController = controller
        RingController.shared.openSettings = { [weak controller] in controller?.viewModel.showSettingsPanel() }
        MenuBarHider.shared.openSettings = { [weak controller] in controller?.viewModel.showSettingsPanel(tab: .appearance) }
        controller.start()
        ExtraDisplays.shared.start(services: services, primary: controller,
                                   onOpenSettings: controller.onOpenSettings, onQuit: controller.onQuit)

        if !UserDefaults.standard.bool(forKey: "notchlume.hasLaunchedBefore") {
            UserDefaults.standard.set(true, forKey: "notchlume.hasLaunchedBefore")
            settingsWindow.show()
        }
    }

    /// Abrir a app outra vez (Finder, Launchpad, Spotlight) mostra as Definições.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow?.show()
        return true
    }

    /// notchlume://abrir[/musica|hoje|prateleira|foco|pomodoro|cronometro|notas|saida],
    /// notchlume://cronometro/alternar|volta|zerar, notchlume://fechar, notchlume://alternar, notchlume://definicoes
    /// Útil para Atalhos ou para um atalho de teclado (ex.: `open notchlume://alternar`).
    func application(_ application: NSApplication, open urls: [URL]) {
        if isDuplicate {
            for url in urls {
                DistributedNotificationCenter.default().postNotificationName(
                    Self.forwardedURLNotification, object: url.absoluteString, userInfo: nil, deliverImmediately: true)
            }
            NSApp.terminate(nil)
            return
        }
        handle(urls)
    }

    private func handle(_ urls: [URL]) {
        guard let controller = notchController else { return }
        for url in urls where url.scheme == "notchlume" {
            let action = url.host ?? ""
            let tabName = url.pathComponents.dropFirst().first ?? ""
            let tab: NotchTab? = ["musica": .nowPlaying, "hoje": .today, "prateleira": .shelf, "foco": .focus,
                                   "cronometro": .focus, "pomodoro": .focus, "notas": .notes, "volume": .mixer, "sistema": .system, "encomendas": .parcels, "fones": .mixer][tabName]
            switch action {
            case "abrir" where tabName == "saida":
                controller.viewModel.expand(tab: .nowPlaying, sticky: true)
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    controller.viewModel.showSourcePicker = false
                    controller.viewModel.showOutputPicker = true
                }
            case "abrir" where tabName == "energia":
                controller.viewModel.expand(tab: controller.viewModel.tab, sticky: true)
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    controller.viewModel.showOutputPicker = false
                    controller.viewModel.showPowerMenu = true
                }
            case "abrir" where tabName == "cronometro" || tabName == "pomodoro":
                services?.settings.focusMode = tabName
                controller.viewModel.expand(tab: .focus, sticky: true)
            case "abrir": controller.viewModel.expand(tab: tab, sticky: true)
            case "ola": services?.toasts.greet()
            case "fones":
                // Teste das asas: notchlume://fones/emparelhar | ligar | ligados | a-ligar
                let status: BudsService.Status = ["emparelhar": .notPaired, "ligar": .paired,
                                                  "a-ligar": .connecting("A ligar…")][tabName] ?? .connected
                services?.buds.simulate(status: status)
            case "ecrainteiro":
                // Teste dos controlos em ecrã inteiro sem mexer nas janelas.
                services?.fullscreen.simulateUntil = Date().addingTimeInterval(8)
                services?.fullscreen.check()
            case "icones" where tabName == "apps": MenuBarHider.shared.openDrawer()
            case "icones": MenuBarHider.shared.toggle()
            case "captura": services?.recorder.screenshotRegion()
            case "gravar":
                if tabName == "zona" { services?.recorder.recordRegion() } else { services?.recorder.recordScreen() }
            case "parar": services?.recorder.stop()
            case "acordado":
                guard let keepAwake = services?.keepAwake else { break }
                switch tabName {
                case "1": keepAwake.activate(.hours(1))
                case "2": keepAwake.activate(.hours(2))
                case "sempre": keepAwake.activate(.forever)
                default: keepAwake.deactivate()
                }
            case "volume":
                // notchlume://volume/<bundle id>/<0-100 | silenciar | repor>
                guard let mixer = services?.appVolume else { break }
                mixer.refresh()
                let parts = Array(url.pathComponents.dropFirst())
                if parts.count >= 2, parts[0] == "geral", let audio = services?.audio {
                    // notchlume://volume/geral/<0-100> — o volume geral (por software se a saída não tiver).
                    if let v = Float(parts[1]) { audio.setVolume(v / 100) }
                    notchLog("volume geral: \(Int(audio.volume * 100))% (software=\(audio.isSoftwareVolume))")
                    break
                }
                guard parts.count >= 2, let app = mixer.apps.first(where: { $0.id == parts[0] }) else {
                    notchLog("volume por app: app \(parts.first ?? "?") não está a tocar som"); break
                }
                switch parts[1] {
                case "silenciar": if !mixer.isMuted(app) { mixer.toggleMute(app) }
                case "repor": mixer.reset(app)
                default: if let v = Float(parts[1]) { mixer.setVolume(v / 100, for: app) }
                }
            case "musica":
                // notchlume://musica/seguinte | anterior
                switch url.pathComponents.dropFirst().first {
                case "seguinte": services?.nowPlaying.next()
                case "anterior": services?.nowPlaying.previous()
                default: break
                }
            case "naoincomodar":
                services?.dnd.toggle()
            case "testar" where tabName == "carregador":
                if let b = services?.battery { services?.hud.show(.battery(level: b.level, charging: true, low: false), duration: 2.5) }
            case "bloquear":
                ScreenLock.lockNow()
            case "cronometro":
                guard let stopwatch = services?.stopwatch else { break }
                switch tabName {
                case "alternar", "": stopwatch.toggle()
                case "volta": stopwatch.lap()
                case "zerar": stopwatch.reset()
                default: break
                }
            case "fechar": controller.viewModel.forceCollapse()
            case "alternar":
                if controller.viewModel.isExpanded { controller.viewModel.forceCollapse() } else { controller.viewModel.expand(tab: tab, sticky: true) }
            case "definicoes": settingsWindow?.show()
            default: break
            }
        }
    }

    private var termSource: DispatchSourceSignal?

    func applicationWillTerminate(_ notification: Notification) {
        services?.stop()
    }
}
