import AppKit
import AVFoundation
import Combine
import SwiftUI

/// Fachada pública do módulo de reconhecimento facial (a antiga FaceNotch).
/// O NotchLume só fala com esta classe; tudo o resto é interno ao módulo.
/// Desligado, não há câmara, nem socket, nem observadores, nem modelos carregados.
@MainActor
public final class FaceModule: ObservableObject {
    public static let shared = FaceModule()

    /// Nível da janela do painel do NotchLume: o flash e o aro de luz ficam por baixo dele.
    public nonisolated(unsafe) static var panelLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)

    /// Cor de destaque do notch (a do NotchLume), usada também no ecrã bloqueado.
    public nonisolated(unsafe) static var accent = Color.cyan

    public enum Phase: Equatable {
        case idle
        case verifying(title: String, message: String, icon: NSImage?)
        case enrolling(message: String)
        case success(String)
        case failure(title: String, message: String, canRetry: Bool)
        case notice(String, symbol: String)
        case prompt(title: String, message: String, button: String)
    }

    @Published public private(set) var phase: Phase = .idle

    /// Há uma cena do rosto a decorrer (ou o seu resultado) que tem de se ver no notch fechado.
    public var sceneActive: Bool {
        switch phase {
        case .verifying, .enrolling, .success, .failure, .prompt: return true
        case .idle, .notice: return false
        }
    }
    /// Falta fazer alguma coisa nas definições: vê-se nos notches de todos os monitores.
    public var isPrompting: Bool {
        if case .prompt = phase { return true }
        return false
    }
    @Published public private(set) var previewSession: AVCaptureSession?
    @Published public private(set) var isEnrolled = false
    public private(set) var isRunning = false

    private var bag = Set<AnyCancellable>()
    private var settingsWindow: NSWindow?

    private init() {
        let model = NotchModel.shared
        model.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] p in self?.phase = Self.map(p) }
            .store(in: &bag)
        FaceEngine.shared.$session
            .receive(on: RunLoop.main)
            .sink { [weak self] s in self?.previewSession = s }
            .store(in: &bag)
        ProfileStore.shared.$profile
            .receive(on: RunLoop.main)
            .sink { [weak self] p in self?.isEnrolled = !(p?.appearances.isEmpty ?? true) }
            .store(in: &bag)
    }

    private static func map(_ p: NotchPhase) -> Phase {
        switch p {
        case .idle, .peek: return .idle
        case .verifying(let t, let m, let i): return .verifying(title: t, message: m, icon: i)
        case .enrolling(let m): return .enrolling(message: m)
        case .success(let s): return .success(s)
        case .failure(let t, let m, let r): return .failure(title: t, message: m, canRetry: r)
        case .notice(let t, let s): return .notice(t, symbol: s)
        case .prompt(let t, let m, let b): return .prompt(title: t, message: m, button: b)
        }
    }

    // MARK: Ligar / desligar

    /// Arranca os serviços (bloqueio de apps, presença, sudo, desbloqueio do ecrã). Idempotente.
    public func start() {
        guard !isRunning else { return }
        isRunning = true
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { _ in }
        }
        AppLocker.shared.start()
        AwayGuard.shared.start()
        SudoBridge.shared.start()
        LockUnlocker.shared.start()
    }

    /// Para tudo e liberta a câmara, o socket e os observadores.
    public func stop() {
        guard isRunning else { return }
        isRunning = false
        Authenticator.shared.cancelCurrent()
        FaceAdmin.shared.cancelEnrollment()
        AppLocker.shared.stop()
        AwayGuard.shared.stop()
        SudoBridge.shared.stop()
        LockUnlocker.shared.stop()
        if FaceEngine.shared.busy { FaceEngine.shared.end() }
        NotchModel.shared.collapse()
        settingsWindow?.close()
    }

    /// Ao abrir a app, mesmo com o módulo desligado: apaga a palavra-passe que uma versão anterior deixou no
    /// Porta-chaves e que esta já não usa.
    public func forgetOldPassword() { LoginKeychain.refresh() }

    // MARK: Ações

    public func retry() { NotchModel.shared.retry?() }
    public func cancel() { NotchModel.shared.cancel?() }
    public func dismiss() { NotchModel.shared.collapse() }
    public func testFace() { guard isRunning else { return }; Authenticator.shared.request(title: "Teste") { _ in } }
    public func lockNow() { ScreenLock.lockNow() }

    /// Janela de definições do rosto (registo, apps bloqueadas, presença, sudo, desbloqueio).
    public func showSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "NotchLume · Rosto"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView())
            w.center()
            settingsWindow = w
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Pré-visualização circular da câmara para o painel do notch.
public struct FacePreviewCircle: View {
    var session: AVCaptureSession?
    public init(session: AVCaptureSession?) { self.session = session }
    public var body: some View { FaceRing(session: session) }
}
