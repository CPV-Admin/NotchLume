import AppKit

/// Bloqueia apps escolhidas: ao ficarem ativas, são escondidas atrás de um escudo
/// até o rosto ser verificado no notch. Voltam a bloquear quando o Mac bloqueia ou dorme.
final class AppLocker {
    static let shared = AppLocker()
    private let settings = Settings.shared
    private let shield = Shield()
    /// PIDs desbloqueados nesta sessão de ecrã.
    private var unlocked = Set<pid_t>()
    private var guarding: NSRunningApplication?
    private var observers: [NSObjectProtocol] = []

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.activated(app)
        })
        observers.append(ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.unlocked.remove(app.processIdentifier)
            if self?.guarding?.processIdentifier == app.processIdentifier { self?.stopGuarding() }
        })
        // Bloquear de novo quando o Mac dorme ou o ecrã bloqueia
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.relockAll() })
        }
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.relockAll() })
    }

    func stop() {
        let ws = NSWorkspace.shared.notificationCenter
        let dnc = DistributedNotificationCenter.default()
        for o in observers { ws.removeObserver(o); dnc.removeObserver(o) }
        observers.removeAll()
        unlocked.removeAll()
        stopGuarding()
    }

    func relockAll() {
        unlocked.removeAll()
    }

    func isLocked(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier else { return false }
        return settings.lockedApps.contains(id) && !unlocked.contains(app.processIdentifier)
    }

    private func activated(_ app: NSRunningApplication) {
        guard app.processIdentifier != getpid() else { return }
        if let g = guarding, g.processIdentifier != app.processIdentifier, !isLocked(app) {
            // Mudou para outra app: o escudo fica, a app bloqueada continua escondida
            g.hide()
        }
        guard isLocked(app) else { return }
        guard guarding?.processIdentifier != app.processIdentifier else { app.hide(); return }
        guard ProfileStore.shared.isEnrolled else { return }

        guarding = app
        app.hide()
        let name = app.localizedName ?? "App"
        shield.show(symbol: "lock.app.dashed", title: "\(name) está bloqueada",
                    subtitle: "Olha para o notch para abrir", icon: app.icon,
                    button: ("Desbloquear com o rosto", { [weak self] in self?.verify(app) }))
        verify(app)
    }

    private func verify(_ app: NSRunningApplication) {
        guard !Authenticator.shared.isRunning else { return }
        Authenticator.shared.request(title: "Abrir \(app.localizedName ?? "app")", icon: app.icon) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.unlocked.insert(app.processIdentifier)
                self.stopGuarding()
                app.unhide()
                app.activate()
            case .cancelled, .failure:
                // Fecha o escudo e deixa a app escondida
                self.stopGuarding()
                app.hide()
            }
        }
    }

    private func stopGuarding() {
        guarding = nil
        shield.hide()
    }
}
