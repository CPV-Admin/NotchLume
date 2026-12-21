import AppKit
import ApplicationServices
import CoreGraphics
import FaceLoginCore
import OpenDirectory
import Security

/// Palavra-passe de início de sessão, guardada no Porta-chaves do utilizador (só esta app a lê sem perguntar).
enum LoginKeychain {
    private static let service = "com.facenotch.login"

    /// Só verifica que existe (sem ler o segredo → nunca abre o pedido do porta-chaves).
    /// Corre sem permitir qualquer pedido do porta-chaves (o porta-chaves clássico ignora
    /// kSecUseAuthenticationUIFail; isto faz a chamada falhar com errSecInteractionNotAllowed).
    private static func silently<T>(_ body: () -> T) -> T {
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(true) }
        return body()
    }

    static var hasPassword: Bool { silently { exists() } && read() != nil }

    private static func exists() -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: NSUserName(), kSecReturnAttributes as String: true]
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    /// Lê sem nunca mostrar o pedido do porta-chaves (no ecrã bloqueado ficaria invisível e pendurado).
    static func read() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: NSUserName(), kSecReturnData as String: true,
                                kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
        var out: CFTypeRef?
        let st = silently { SecItemCopyMatching(q as CFDictionary, &out) }
        guard st == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func save(_ password: String) -> Bool {
        delete()
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: NSUserName(), kSecValueData as String: Data(password.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                kSecAttrLabel as String: "FaceNotch – desbloquear o ecrã"]
        // Confirma logo que esta versão a consegue ler sem pedido (é o que acontece no ecrã bloqueado).
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess && read() == password
    }

    /// Item deixado por uma versão anterior da app que esta já não consegue ler sem pedido:
    /// apaga-o para que a palavra-passe seja guardada uma só vez, nas Definições.
    @discardableResult
    static func dropIfStale() -> Bool {
        guard silently({ exists() }), read() == nil else { return false }
        delete()
        log.notice("Palavra-passe guardada por uma versão anterior: apagada, é preciso guardá-la de novo")
        return true
    }

    static func delete() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if silently({ SecItemDelete(q as CFDictionary) }) != errSecSuccess {
            // Item de outra versão: a ferramenta do sistema apaga-o sem pedido.
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
            p.arguments = ["delete-generic-password", "-s", service]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit()
        }
    }

    /// Confirma a palavra-passe com o sistema antes de a guardar.
    static func verify(_ password: String) -> Bool {
        guard let node = try? ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeAuthentication)),
              let rec = try? node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil)
        else { return false }
        return (try? rec.verifyPassword(password)) != nil
    }
}

/// Com o Mac bloqueado: reconhece o rosto (com um piscar natural de olhos) e escreve a palavra-passe no ecrã de bloqueio.
final class LockUnlocker {
    static let shared = LockUnlocker()
    private let engine = FaceEngine.shared
    private var locked = false
    private var timer: Timer?
    private var windowUntil = Date.distantPast   // até quando procura o rosto
    private var attempting = false
    private var nextTry = Date.distantPast
    private var triedThisLock = false            // só uma tentativa por bloqueio (evita bloquear a conta)

    static var accessibilityOK: Bool { AXIsProcessTrusted() }
    static func askAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }
    var ready: Bool {
        Settings.shared.screenUnlock && ProfileStore.shared.isEnrolled && LoginKeychain.hasPassword && Self.accessibilityOK
    }

    private var obs: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    func stop() {
        for o in obs { o.center.removeObserver(o.token) }
        obs.removeAll()
        timer?.invalidate(); timer = nil
        verification?.cancel()
        LockBadge.shared.hide()
        locked = false
    }

    func start() {
        guard obs.isEmpty else { return }
        LoginKeychain.dropIfStale()
        let dnc = DistributedNotificationCenter.default()
        obs.append((dnc, dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.locked = true
            self.triedThisLock = false
            self.windowUntil = Date().addingTimeInterval(25)
            self.timer?.invalidate()
            self.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        }))
        obs.append((dnc, dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.locked = false
            self?.verification?.cancel()
            LockBadge.shared.hide()
            self?.timer?.invalidate(); self?.timer = nil
        }))
        let wc = NSWorkspace.shared.notificationCenter
        obs.append((wc, wc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.windowUntil = Date().addingTimeInterval(25)
        }))
    }

    private func tick() {
        guard locked, ready, !triedThisLock, !attempting, !engine.busy, Date() >= nextTry else { return }
        // Só procura quando alguém mexe (rato/teclado/trackpad) ou logo a seguir a bloquear/acordar
        if AwayGuard.idleSeconds < 3 { windowUntil = max(windowUntil, Date().addingTimeInterval(15)) }
        guard Date() < windowUntil else { return }
        attempting = true
        LockBadge.shared.show(.scanning)
        challenge { [weak self] ok, why in
            guard let self else { return }
            self.attempting = false
            log.info("Ecrã bloqueado: rosto \(ok ? "confirmado" : "não confirmado", privacy: .public) (\(why, privacy: .public))")
            if ok, self.locked {
                LockBadge.shared.show(.success)
                LockBadge.shared.hide(after: 3)
                self.triedThisLock = true
                self.typePassword()
            } else {
                LockBadge.shared.show(.failure, message: why)
                LockBadge.shared.hide(after: 1.5)
            }
            self.nextTry = Date().addingTimeInterval(ok ? 6 : 1.5)
        }
    }

    /// Desafio aleatório (piscar / virar a cabeça), com as instruções no visor por cima do ecrã de bloqueio.
    private var verification: Verification?
    private func challenge(_ done: @escaping (Bool, String) -> Void) {
        let v = Verification(lightBelow: .screenSaver, allowFlash: false, onProgress: { msg in
            LockBadge.shared.show(.scanning, message: msg)
        }, completion: { [weak self] r in
            DispatchQueue.main.async {
                self?.verification = nil
                switch r {
                case .success: done(true, "desafio ok")
                case .failure(let m): done(false, m)
                case .cancelled: done(false, "cancelado")
                }
            }
        })
        guard let v else { return done(false, "sem perfil") }
        verification = v
        _ = v.start()
    }

    /// Escreve a palavra-passe tecla a tecla e carrega em Enter (definir o valor por Acessibilidade não é aceite pelo loginwindow).
    private func typePassword() {
        guard let pw = LoginKeychain.read() else { return }
        findField(tries: 12) { [weak self] field in
            guard let self, self.locked else { return }
            guard let field else {
                log.info("Ecrã bloqueado: campo da palavra-passe não encontrado")
                self.triedThisLock = false          // deixa tentar outra vez
                LockBadge.shared.show(.failure, message: "Não encontrei onde escrever. Mexe no rato e tenta outra vez.")
                LockBadge.shared.hide(after: 2)
                return
            }
            AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, "" as CFString)
            Self.typeKeys(pw)
            log.info("Ecrã bloqueado: campo=\(Self.length(field), privacy: .public) esperado=\(pw.count, privacy: .public)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.locked else { return }
                Self.pressReturn()
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    guard let self else { return }
                    log.info("Ecrã bloqueado: \(self.locked ? "continua bloqueado" : "desbloqueou", privacy: .public)")
                }
            }
        }
    }

    /// O campo só aparece quando o ecrã de bloqueio acorda (com Touch ID pode demorar): acorda e procura várias vezes.
    private func findField(tries: Int, _ done: @escaping (AXUIElement?) -> Void) {
        wake(shift: tries % 3 == 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, self.locked else { return done(nil) }
            if let lw = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.loginwindow").first,
               let f = Self.secureField(pid: lw.processIdentifier) {
                // dá um instante para o campo ficar pronto a receber teclas
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { done(f) }
            } else if tries > 1 {
                // Como no multibanco: "verde" primeiro. Enter sem campo passa do Touch ID para a palavra-passe.
                Self.pressReturn()
                log.info("Ecrã bloqueado: campo ainda não visível — Enter para o mostrar")
                self.findField(tries: tries - 1, done)
            } else { done(nil) }
        }
    }

    private static func length(_ f: AXUIElement) -> Int {
        var v: AnyObject?
        if AXUIElementCopyAttributeValue(f, kAXNumberOfCharactersAttribute as CFString, &v) == .success, let n = v as? Int { return n }
        if AXUIElementCopyAttributeValue(f, kAXValueAttribute as CFString, &v) == .success, let s = v as? String { return s.count }
        return -1
    }

    /// Escreve cada carácter como um evento de teclado com o texto Unicode (não depende do layout).
    private static func typeKeys(_ text: String) {
        let src = CGEventSource(stateID: .hidSystemState)
        for ch in text.utf16 {
            var c = ch
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down) else { continue }
                e.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
                e.post(tap: .cghidEventTap)
            }
            usleep(30_000)
        }
    }

    private func wake(shift: Bool = false) {
        let src = CGEventSource(stateID: .hidSystemState)
        let here = CGEvent(source: nil)?.location ?? .zero
        for dx in [20.0, -20.0] {
            CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: here.x + dx, y: here.y), mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        if shift { for down in [true, false] { CGEvent(keyboardEventSource: src, virtualKey: 56, keyDown: down)?.post(tap: .cghidEventTap) } }
    }

    private static func pressReturn() {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] { CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: down)?.post(tap: .cghidEventTap) }
    }

    private static func secureField(pid: pid_t) -> AXUIElement? {
        func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
            var v: AnyObject?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
        }
        var found: AXUIElement?, n = 0
        func walk(_ e: AXUIElement, _ d: Int) {
            guard d < 10, found == nil, n < 300 else { return }
            n += 1
            if attr(e, kAXSubroleAttribute) as? String == "AXSecureTextField" { found = e; return }
            for c in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(c, d + 1) }
        }
        walk(AXUIElementCreateApplication(pid), 0)
        return found
    }
}
