import AppKit
import CoreGraphics

/// Presença: bloqueia o Mac quando sais e esconde o ecrã se alguém espreitar.
/// Para poupar bateria (e a luz verde não ficar sempre acesa), a câmara só liga ~1,5 s de cada vez:
/// - "Ao sair": só quando não mexes no teclado/rato há algum tempo;
/// - "Espreitar": de 8 em 8 s, mesmo enquanto trabalhas.
final class AwayGuard {
    static let shared = AwayGuard()
    private let settings = Settings.shared
    private let engine = FaceEngine.shared
    private let shield = Shield()
    private var timer: Timer?
    private var lastSample = Date.distantPast
    private var missingSince: Date?
    private var screenLocked = false
    private var peekShown = false
    private var observers: [NSObjectProtocol] = []

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        let dnc = DistributedNotificationCenter.default()
        observers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.screenLocked = true
            self?.missingSince = nil
            self?.hidePeek()
        })
        observers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.screenLocked = false
            self?.lastSample = Date()
        })
    }

    func stop() {
        timer?.invalidate(); timer = nil
        for o in observers { DistributedNotificationCenter.default().removeObserver(o) }
        observers.removeAll()
        hidePeek()
        missingSince = nil
    }

    /// Segundos desde o último toque no teclado/rato/trackpad.
    static var idleSeconds: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    private func tick() {
        guard !screenLocked, ProfileStore.shared.isEnrolled, !engine.busy, !Authenticator.shared.isRunning else { return }
        let idle = Self.idleSeconds
        let awayWanted = settings.awayLock && idle > 8
        let peekWanted = settings.peekShield
        guard awayWanted || peekWanted || peekShown else {
            missingSince = nil
            return
        }
        let interval: TimeInterval = awayWanted && missingSince != nil ? 3 : 8
        guard Date().timeIntervalSince(lastSample) >= interval else { return }
        lastSample = Date()

        engine.sample { [weak self] s in
            guard let self, let s else { return }
            self.handle(s, idle: idle)
        }
    }

    private func handle(_ s: PresenceSample, idle: Double) {
        // Alguém a espreitar: mais do que um rosto, ou um rosto que não é o teu
        if settings.peekShield {
            let stranger = s.maxFaces >= 2 || (s.anyFace && !s.ownerSeen)
            if stranger && !peekShown {
                peekShown = true
                NotchModel.shared.show(.notice("Alguém está a olhar para o ecrã", symbol: "eyes"), autoCollapse: 3)
                shield.show(symbol: "eye.slash.fill", title: "Ecrã escondido",
                            subtitle: "Está outra pessoa a olhar para o ecrã.",
                            button: ("Mostrar", { [weak self] in self?.hidePeek(snooze: true) }))
            } else if !stranger && peekShown && s.ownerSeen {
                hidePeek()
            }
        }

        // Saíste: nenhum rosto durante o tempo escolhido, sem mexer no Mac
        guard settings.awayLock else { missingSince = nil; return }
        if s.ownerSeen || Self.idleSeconds < 3 {
            missingSince = nil
            return
        }
        if !s.anyFace || !s.ownerSeen {
            if missingSince == nil { missingSince = Date().addingTimeInterval(-idle) }
            let away = Date().timeIntervalSince(missingSince!)
            if away >= settings.awaySeconds {
                log.info("Ausência de \(Int(away)) s: a bloquear o ecrã")
                missingSince = nil
                ScreenLock.lockNow()
            } else if away >= settings.awaySeconds - 8 {
                NotchModel.shared.show(.notice("A bloquear… olha para o ecrã para cancelar", symbol: "lock.fill"), autoCollapse: 2.5)
            }
        }
    }

    private func hidePeek(snooze: Bool = false) {
        guard peekShown else { return }
        peekShown = false
        shield.hide()
        if snooze { lastSample = Date().addingTimeInterval(60) } // não voltar a esconder no minuto seguinte
    }
}

enum ScreenLock {
    /// Bloqueia o ecrã já (igual a Control-Command-Q).
    static func lockNow() {
        typealias Fn = @convention(c) () -> Void
        if let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let sym = dlsym(h, "SACLockScreenImmediate") {
            unsafeBitCast(sym, to: Fn.self)()
            return
        }
        // Alternativa: adormecer o ecrã (bloqueia se "pedir palavra-passe" estiver ativo)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]
        try? p.run()
    }
}
