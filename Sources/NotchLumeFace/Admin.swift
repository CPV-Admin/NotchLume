import AppKit
import AVFoundation
import Combine
import SwiftUI

/// Tudo o que as definições do Rosto precisam, numa só fachada pública: o painel dentro do notch
/// (no alvo NotchLume) usa isto em vez das vistas da janela. A lógica é a mesma da janela grande.
@MainActor
public final class FaceAdmin: ObservableObject {
    public static let shared = FaceAdmin()
    private let enroll = EnrollmentModel()
    private var bag = Set<AnyCancellable>()

    private init() {
        Settings.shared.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        ProfileStore.shared.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        FaceEngine.shared.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        enroll.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        enroll.$phase.combineLatest(enroll.$instruction)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase, text in MainActor.assumeIsolated { self?.updateScene(phase, text) } }
            .store(in: &bag)
    }

    // MARK: Cena do registo no notch

    private var scenePhase: EnrollmentModel.Phase = .idle

    /// Mostra o registo no notch fechado, como as verificações: instruções, ✓ ou o motivo da falha.
    private func updateScene(_ phase: EnrollmentModel.Phase, _ text: String) {
        let notch = NotchModel.shared
        let changed = phase != scenePhase
        scenePhase = phase
        switch phase {
        case .capturing, .calibrating, .liveness:
            switch notch.phase {
            case .enrolling(let shown):
                if shown != text { notch.phase = .enrolling(message: text) }
            case .verifying:
                return                      // outro pedido (sudo, uma app): volta quando esse acabar
            case .failure where !changed:
                return
            default:
                notch.show(.enrolling(message: text))
                notch.cancel = { [weak self] in self?.cancelEnrollment() }
            }
        case .done:
            guard changed else { return }
            notch.show(.success("Rosto guardado"), autoCollapse: 2, onTimeout: { [weak self] in
                NotchModel.shared.collapse()
                self?.dismissEnrollment()
            })
        case .failed(let why):
            guard changed else { return }
            let close = { [weak self] in
                NotchModel.shared.collapse()
                self?.dismissEnrollment()
            }
            notch.show(.failure(title: "Registar rosto", message: why, canRetry: true), autoCollapse: 10, onTimeout: close)
            notch.retry = { [weak self] in self?.beginEnrollment() }
            notch.cancel = close
        case .idle:
            if changed, case .enrolling = notch.phase { notch.collapse() }
        }
    }

    /// Reavalia o que muda fora da app (sudo, Acessibilidade, palavra-passe guardada).
    public func refreshStatus() { objectWillChange.send() }

    // MARK: Rosto

    public struct AppearanceInfo: Identifiable {
        public let id: UUID
        public let name: String
        public let samples: Int
        public let created: Date
    }

    public var isEnrolled: Bool { ProfileStore.shared.isEnrolled }
    public var appearances: [AppearanceInfo] {
        (ProfileStore.shared.profile?.appearances ?? []).map {
            AppearanceInfo(id: $0.id, name: $0.name, samples: $0.templates.count, created: $0.created)
        }
    }
    public var threshold: Double? { ProfileStore.shared.profile.map { Double($0.threshold) } }
    public func removeAppearance(_ id: UUID) { ProfileStore.shared.remove(id) }
    public func testFace() { Authenticator.shared.request(title: "Teste") { _ in } }

    public enum EnrollStage { case idle, running, done, failed }
    public var enrollStage: EnrollStage {
        switch enroll.phase {
        case .idle: return .idle
        case .capturing, .calibrating, .liveness: return .running
        case .done: return .done
        case .failed: return .failed
        }
    }
    /// Texto de sucesso ou de erro do último registo.
    public var enrollMessage: String {
        switch enroll.phase {
        case .done(let m), .failed(let m): return m
        default: return ""
        }
    }
    public var enrollInstruction: String { enroll.instruction }
    public var enrollProgress: Double { enroll.progress }
    public var enrollSectors: [Double] { enroll.sectors }
    public var enrollName: String { get { enroll.name } set { enroll.name = newValue; objectWillChange.send() } }
    public var cameraSession: AVCaptureSession? { enroll.running ? FaceEngine.shared.session : nil }
    public func beginEnrollment() { enroll.begin() }
    public func cancelEnrollment() { if enroll.running { enroll.cancel() } }
    public func dismissEnrollment() { if !enroll.running { enroll.phase = .idle } }

    // MARK: Apps bloqueadas

    public var lockedApps: [String] { Settings.shared.lockedApps }
    public func appName(_ id: String) -> String { AppInfo.name(id) }
    public func appIcon(_ id: String) -> NSImage { AppInfo.icon(id) }
    public func removeLockedApp(_ id: String) { Settings.shared.lockedApps.removeAll { $0 == id } }
    public func addLockedApps() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier,
               !Settings.shared.lockedApps.contains(id) {
                Settings.shared.lockedApps.append(id)
            }
        }
    }

    // MARK: Presença

    public var awayLock: Bool { get { Settings.shared.awayLock } set { Settings.shared.awayLock = newValue } }
    public var awaySeconds: Double { get { Settings.shared.awaySeconds } set { Settings.shared.awaySeconds = newValue } }
    public var peekShield: Bool { get { Settings.shared.peekShield } set { Settings.shared.peekShield = newValue } }

    // MARK: sudo

    public var sudoActive: Bool { SudoBridge.isInstalled }
    /// Ativa ou desativa o sudo com o rosto (o macOS pede a palavra-passe de administrador).
    public func toggleSudo() -> String {
        let installed = SudoBridge.isInstalled
        guard let script = Bundle.main.path(forResource: "facenotch-sudo", ofType: "sh") else { return "Script em falta." }
        var message = ""
        do { message = try AdminRunner.run(script, [installed ? "disable" : "enable"]) } catch { message = error.localizedDescription }
        objectWillChange.send()
        return message
    }

    // MARK: Ecrã bloqueado

    public var screenUnlock: Bool { get { Settings.shared.screenUnlock } set { Settings.shared.screenUnlock = newValue } }
    public var accessibilityOK: Bool { LockUnlocker.accessibilityOK }
    public func askAccessibility() {
        LockUnlocker.askAccessibility()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
    public var hasPassword: Bool { LoginKeychain.hasPassword }
    /// Explica onde fica a palavra-passe ou porque é preciso escrevê-la outra vez.
    public var passwordNote: String {
        guard Vault.isAvailable else { return "Fica no teu Porta-chaves, neste Mac. Muda-a aqui se mudares a do Mac." }
        return LoginKeychain.needsRetyping
            ? "A versão anterior guardou-a de uma forma que se perdia ao atualizar. Escreve-a só mais esta vez."
            : "Fica no teu Porta-chaves, neste Mac, e mantém-se nas atualizações. Muda-a aqui se mudares a do Mac."
    }
    public func refreshPassword() { LoginKeychain.refresh { [weak self] in self?.objectWillChange.send() } }
    /// Verifica e guarda a palavra-passe do Mac no Porta-chaves; devolve a mensagem para mostrar.
    public func savePassword(_ password: String) -> String {
        guard !password.isEmpty else { return "" }
        if !LoginKeychain.verify(password) { return "Palavra-passe errada." }
        let ok = LoginKeychain.save(password)
        if ok && LoginKeychain.hasPassword { Settings.shared.screenUnlock = true }
        objectWillChange.send()
        return ok ? "Guardada." : "Não foi possível guardar."
    }
    /// Sem palavra-passe não há desbloqueio: apagá-la desliga-o, tal como guardá-la o liga.
    public func deletePassword() {
        LoginKeychain.delete()
        Settings.shared.screenUnlock = false
        objectWillChange.send()
    }

    // MARK: Geral

    public var flashCheck: Bool { get { Settings.shared.flashCheck } set { Settings.shared.flashCheck = newValue } }
    /// Apaga o rosto, a palavra-passe guardada e o sudo com o rosto.
    public func removeAllData() {
        deletePassword()
        ProfileStore.shared.reset()
        if let script = Bundle.main.path(forResource: "rosto-remover", ofType: "sh") { _ = try? AdminRunner.run(script, []) }
        objectWillChange.send()
    }
}

/// Câmara em círculo com os traços de progresso à volta (o registo do rosto).
public struct FaceEnrollRing: View {
    @ObservedObject private var admin = FaceAdmin.shared
    private let size: CGFloat
    public init(size: CGFloat = 150) { self.size = size }

    public var body: some View {
        let running = admin.enrollStage == .running
        ZStack {
            Circle().fill(Color.black).frame(width: 170, height: 170)
            if running, let session = admin.cameraSession {
                CameraPreview(session: session).frame(width: 170, height: 170).clipShape(Circle())
            } else {
                Image(systemName: "faceid").font(.system(size: 54)).foregroundStyle(.white.opacity(0.3))
            }
            SectorTicks(sectors: admin.enrollSectors, centreDone: admin.enrollProgress >= 1, active: running)
        }
        .frame(width: 230, height: 230)
        .scaleEffect(size / 230)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
