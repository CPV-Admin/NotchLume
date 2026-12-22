import AppKit
import AVFoundation
import SwiftUI

/// Pede uma verificação do rosto e mostra-a no notch. Uma de cada vez.
final class Authenticator {
    static let shared = Authenticator()
    private let notch = NotchModel.shared
    private var current: Verification?
    typealias Job = (title: String, icon: NSImage?, completion: (VerifyResult) -> Void)
    private(set) var pending: Job?
    /// Tempo que uma falha fica à espera de «Tentar de novo» antes de se fechar sozinha.
    var retryWindow: TimeInterval = 8

    var isRunning: Bool { current != nil }

    /// `completion` na thread principal.
    func request(title: String, icon: NSImage? = nil, allowRetry: Bool = true,
                 completion: @escaping (VerifyResult) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard ProfileStore.shared.isEnrolled else {
            notch.show(.failure(title: title, message: "Ainda não registaste o rosto.", canRetry: false), autoCollapse: 3)
            notch.cancel = { [weak self] in self?.notch.collapse() }
            completion(.failure("Sem rosto registado"))
            return
        }
        if current != nil {
            log.info("Pedido «\(title, privacy: .public)» recusado: já há uma verificação")
            // Já há uma a decorrer: esta é cancelada (a do sudo, p.ex., tenta a palavra-passe)
            completion(.cancelled)
            return
        }
        pending = (title, icon, completion)
        run(allowRetry: allowRetry)
    }

    private func run(allowRetry: Bool, attempt: Int = 0) {
        guard let job = pending else { return }
        // Permissão da câmara ainda não pedida (ex.: depois de reinstalar): pedir agora e continuar
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            notch.show(.verifying(title: job.title, message: "Permite o acesso à câmara", icon: job.icon))
            AVCaptureDevice.requestAccess(for: .video) { _ in
                DispatchQueue.main.async { self.run(allowRetry: allowRetry, attempt: attempt) }
            }
            return
        }
        // A câmara pode estar a meio de uma amostra de presença (~1,5 s): esperar
        if FaceEngine.shared.busy && attempt < 12 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.run(allowRetry: allowRetry, attempt: attempt + 1) }
            return
        }
        notch.show(.verifying(title: job.title, message: "Olha para a câmara", icon: job.icon))
        notch.cancel = { [weak self] in self?.cancelCurrent() }
        let v = Verification(lightBelow: FaceModule.panelLevel, onProgress: { [weak self] msg in
            guard let self, case .verifying = self.notch.phase else { return }
            self.notch.phase = .verifying(title: job.title, message: msg, icon: job.icon)
        }, completion: { [weak self] result in
            self?.finished(result, allowRetry: allowRetry)
        })
        guard let v else { return finished(.failure("Sem rosto registado"), allowRetry: false) }
        current = v
        if !v.start() { current = nil }
    }

    private func finished(_ result: VerifyResult, allowRetry: Bool) {
        current = nil
        switch result {
        case .success: log.info("Verificação: sucesso")
        case .cancelled: log.info("Verificação: cancelada")
        case .failure(let m): log.info("Verificação: falhou — \(m, privacy: .public)")
        }
        guard let job = pending else { return }
        switch result {
        case .success:
            pending = nil
            notch.show(.success("Olá!"), autoCollapse: 1.1)
            job.completion(.success)
        case .cancelled:
            pending = nil
            notch.collapse()
            job.completion(.cancelled)
        case .failure(let msg):
            if allowRetry {
                waitForRetry(job, message: msg)
            } else {
                pending = nil
                notch.show(.failure(title: job.title, message: msg, canRetry: false), autoCollapse: 3)
                notch.cancel = { [weak self] in self?.notch.collapse() }
                job.completion(.failure(msg))
            }
        }
    }

    /// Falhou: espera por «Tentar de novo» ou ✕. Sem resposta, fecha-se e conta como falha.
    func waitForRetry(_ job: Job, message: String) {
        pending = job
        let giveUp = { [weak self] in
            guard let self, self.pending != nil else { return }
            self.pending = nil
            self.notch.collapse()
            job.completion(.failure(message))
        }
        notch.show(.failure(title: job.title, message: message, canRetry: true),
                   autoCollapse: retryWindow, onTimeout: giveUp)
        notch.retry = { [weak self] in self?.run(allowRetry: true) }
        notch.cancel = giveUp
    }

    func cancelCurrent() {
        if let current {
            current.cancel()
        } else if let job = pending {
            pending = nil
            notch.collapse()
            job.completion(.cancelled)
        }
    }
}

// MARK: - Escudo (ecrã desfocado)

/// Cobre o ecrã com um desfoque (app bloqueada, alguém a espreitar).
final class Shield {
    static let level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue)
    private var windows: [NSWindow] = []
    var isShown: Bool { !windows.isEmpty }

    func show(symbol: String, title: String, subtitle: String, icon: NSImage? = nil, button: (String, () -> Void)? = nil) {
        hide()
        for screen in NSScreen.screens {
            let w = ShieldWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
            w.setFrame(screen.frame, display: false)
            w.level = Self.level
            w.isOpaque = false
            w.backgroundColor = .clear
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ShieldView(symbol: symbol, title: title, subtitle: subtitle,
                                                                icon: icon, button: button))
            w.alphaValue = 0
            w.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.25; w.animator().alphaValue = 1 }
            windows.append(w)
        }
    }

    func hide() {
        let ws = windows
        windows.removeAll()
        for w in ws {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; w.animator().alphaValue = 0 },
                                                completionHandler: { w.orderOut(nil) })
        }
    }
}

/// Janela sem moldura que aceita cliques nos botões.
final class ShieldWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

struct ShieldView: View {
    var symbol: String
    var title: String
    var subtitle: String
    var icon: NSImage?
    var button: (String, () -> Void)?

    var body: some View {
        ZStack {
            VisualEffect().ignoresSafeArea()
            VStack(spacing: 14) {
                if let icon {
                    Image(nsImage: icon).resizable().frame(width: 84, height: 84)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "lock.fill").font(.system(size: 20)).padding(7)
                                .background(Circle().fill(.black.opacity(0.75))).offset(x: 8, y: 8)
                        }
                } else {
                    Image(systemName: symbol).font(.system(size: 60, weight: .light))
                }
                Text(title).font(.system(size: 26, weight: .bold))
                Text(subtitle).font(.system(size: 15)).foregroundStyle(.secondary)
                if let button {
                    Button(button.0, action: button.1).buttonStyle(PillButton(tint: .blue)).padding(.top, 6)
                }
            }
            .foregroundStyle(.white)
        }
        .preferredColorScheme(.dark)
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .fullScreenUI
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}
