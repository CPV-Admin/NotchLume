import AppKit
import Intents
import IOKit.pwr_mgt

// MARK: - Bloquear o ecrã

enum ScreenLock {
    /// Bloqueia já (como ⌃⌘Q). Usa a função do login.framework; se faltar, desliga o ecrã.
    static func lockNow() {
        typealias LockFn = @convention(c) () -> Void
        if let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let sym = dlsym(h, "SACLockScreenImmediate") {
            unsafeBitCast(sym, to: LockFn.self)()
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]
        try? p.run()
    }
}

// MARK: - Manter acordado

@MainActor
final class KeepAwake: ObservableObject {
    enum Duration: Hashable { case hours(Int), forever }

    @Published private(set) var isActive = false
    @Published private(set) var until: Date?

    private var assertion: IOPMAssertionID = 0
    private var timer: Timer?

    func activate(_ duration: Duration) {
        deactivate()
        let reason = "NotchLume: manter o Mac acordado" as CFString
        // Impede o ecrã (e por isso o Mac) de adormecer por inatividade.
        guard IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                          IOPMAssertionLevel(kIOPMAssertionLevelOn), reason, &assertion) == kIOReturnSuccess
        else { return }
        isActive = true
        if case let .hours(h) = duration {
            let end = Date().addingTimeInterval(TimeInterval(h * 3600))
            until = end
            let t = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.deactivate() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        notchLog("manter acordado: ligado \(until.map { "até \($0)" } ?? "sempre")")
    }

    func deactivate() {
        timer?.invalidate()
        timer = nil
        if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
        isActive = false
        until = nil
    }

    var remainingText: String? {
        guard let until else { return isActive ? "Sempre" : nil }
        let m = max(0, Int(until.timeIntervalSinceNow / 60))
        return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min"
    }
}

// MARK: - Não Incomodar

/// O macOS não deixa as apps ligar o Foco diretamente: usa-se um Atalho ("NotchLume Não Incomodar")
/// que vem com a app e que se adiciona uma vez. O estado lê-se com o INFocusStatusCenter quando autorizado.
@MainActor
final class DoNotDisturb: ObservableObject {
    nonisolated static let shortcutName = "NotchLume Não Incomodar"

    @Published private(set) var isOn: Bool
    @Published private(set) var shortcutInstalled = false
    @Published private(set) var busy = false
    private var timer: Timer?
    private var statusAuthorized = false
    /// O nome tal como a app Atalhos o devolve: os acentos podem vir codificados de outra maneira.
    private var installedName = DoNotDisturb.shortcutName

    init() {
        isOn = UserDefaults.standard.bool(forKey: "notchlume.dndOn")
    }

    func start() {
        checkShortcut()
        INFocusStatusCenter.default.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                guard let self else { return }
                self.statusAuthorized = status == .authorized
                notchLog("não incomodar: estado do foco \(status.rawValue)")
                self.syncFromSystem()
            }
        }
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncFromSystem() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func syncFromSystem() {
        guard statusAuthorized, let focused = INFocusStatusCenter.default.focusStatus.isFocused else { return }
        setOn(focused)
    }

    private func setOn(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        UserDefaults.standard.set(on, forKey: "notchlume.dndOn")
    }

    func checkShortcut() {
        Task.detached {
            let out = Self.run(["list"]) ?? ""
            let found = out.split(separator: "\n").first { $0 == Self.shortcutName }.map(String.init)
            await MainActor.run {
                if let found { self.installedName = found }
                self.shortcutInstalled = found != nil
            }
        }
    }

    /// Abre o Atalho no app Atalhos para o adicionares (só é preciso uma vez).
    func installShortcut() {
        guard let source = Bundle.main.url(forResource: "NaoIncomodar", withExtension: "shortcut") else { return }
        // O atalho não traz nome e fica com o do ficheiro: abre-se uma cópia com o nome que a app procura.
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(Self.shortcutName).shortcut")
        do {
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: source, to: copy)
        } catch {
            notchLog("não incomodar: não consegui preparar o atalho (\(error.localizedDescription))")
            return
        }
        NSWorkspace.shared.open(copy)
        // Volta a verificar durante um minuto.
        for delay in stride(from: 3.0, through: 60, by: 3) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                if self?.shortcutInstalled == false { self?.checkShortcut() }
            }
        }
    }

    func toggle() {
        guard shortcutInstalled else { installShortcut(); return }
        guard !busy else { return }
        busy = true
        let target = !isOn, name = installedName
        Task.detached {
            let ok = Self.run(["run", name]) != nil
            await MainActor.run {
                self.busy = false
                if ok { self.setOn(target) }
                notchLog("não incomodar: alternar \(ok ? "ok" : "falhou")")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.syncFromSystem() }
            }
        }
    }

    nonisolated private static func run(_ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
