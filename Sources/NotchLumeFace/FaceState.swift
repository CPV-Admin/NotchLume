import AppKit
import AVFoundation
import SwiftUI

/// O que o notch está a mostrar.
enum NotchPhase: Equatable {
    case idle
    case peek                                   // rato em cima: estado e atalhos
    case verifying(title: String, message: String, icon: NSImage?)
    case enrolling(message: String)             // registo do rosto, com o anel de progresso
    case success(String)
    case failure(title: String, message: String, canRetry: Bool)
    case notice(String, symbol: String)
    case prompt(title: String, message: String, button: String)   // falta fazer alguma coisa nas definições
}

final class NotchModel: ObservableObject {
    static let shared = NotchModel()
    @Published var phase: NotchPhase = .idle
    /// Ação do botão "Tentar de novo".
    var retry: (() -> Void)?
    var cancel: (() -> Void)?

    var expanded: Bool { phase != .idle }

    private var collapseWork: DispatchWorkItem?

    /// `onTimeout` corre em vez do simples fecho quando o tempo acaba (para libertar quem estava à espera).
    func show(_ p: NotchPhase, autoCollapse: TimeInterval? = nil, onTimeout: (() -> Void)? = nil) {
        collapseWork?.cancel()
        withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) { phase = p }
        if let autoCollapse {
            let work = DispatchWorkItem { [weak self] in
                if let onTimeout { onTimeout() } else { self?.collapse() }
            }
            collapseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + autoCollapse, execute: work)
        }
    }

    func collapse() {
        collapseWork?.cancel()
        withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) { phase = .idle }
    }
}

struct Chip: View {
    var symbol: String
    var text: String
    var on: Bool
    var action: (() -> Void)?

    var body: some View {
        let label = HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            Text(text).font(.system(size: 11, weight: .semibold))
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(Capsule().fill(on ? Color.green.opacity(0.28) : Color.white.opacity(0.1)))
        .foregroundStyle(on ? Color.green : Color.white.opacity(0.6))
        if let action {
            Button(action: action) { label }.buttonStyle(.plain)
        } else {
            label
        }
    }
}

struct PillButton: ButtonStyle {
    var tint: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(tint.opacity(configuration.isPressed ? 0.6 : 0.9)))
    }
}

/// Pré-visualização circular da câmara com um anel animado.
struct FaceRing: View {
    var session: AVCaptureSession?
    @State private var spin = false

    var body: some View {
        ZStack {
            if let session {
                CameraPreview(session: session).clipShape(Circle())
            } else {
                Circle().fill(Color.white.opacity(0.08))
                Image(systemName: "faceid").font(.system(size: 26)).foregroundStyle(.white.opacity(0.6))
            }
            Circle()
                .trim(from: 0, to: 0.7)
                .stroke(AngularGradient(colors: [.cyan, .blue, .purple, .cyan], center: .center),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(spin ? 360 : 0))
                .animation(.linear(duration: 1.2).repeatForever(autoreverses: false), value: spin)
                .padding(-4)
        }
        .onAppear { spin = true }
    }
}

struct CameraPreview: NSViewRepresentable {
    var session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = v.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        if let c = layer.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
        v.layer?.addSublayer(layer)
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        if let layer = v.layer?.sublayers?.first as? AVCaptureVideoPreviewLayer, layer.session !== session {
            layer.session = session
        }
    }

    /// Não deixar o layer morrer enquanto a câmara ainda está a parar noutra fila:
    /// stopRunning() mexe na fila de imagens do layer e crashava (CAImageQueueInvalidate).
    static func dismantleNSView(_ v: NSView, coordinator: ()) {
        guard let layer = v.layer?.sublayers?.first as? AVCaptureVideoPreviewLayer else { return }
        layer.removeFromSuperlayer()
        let session = layer.session
        DispatchQueue.global().async {
            // Espera que a sessão pare (máx. 5 s) e só então solta o layer.
            for _ in 0..<50 where session?.isRunning == true { usleep(100_000) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { layer.session = nil; _ = layer }
        }
    }
}
