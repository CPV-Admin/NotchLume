import AppKit
import FaceLoginCore
import SwiftUI

/// Põe uma janela numa "space" do SkyLight com nível absoluto alto, que fica visível por cima do ecrã de bloqueio
/// (técnica do projeto SkyLightWindow). APIs privadas carregadas em tempo de execução: se faltarem, não faz nada.
enum SkyLight {
    private typealias MainConn = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SetLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32

    private static let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static func sym<T>(_ name: String, _: T.Type) -> T? {
        guard let handle, let p = dlsym(handle, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }
    private static var space: Int32?

    static func delegate(_ window: NSWindow) -> Bool {
        guard let conn = sym("SLSMainConnectionID", MainConn.self)?(),
              let create = sym("SLSSpaceCreate", SpaceCreate.self),
              let level = sym("SLSSpaceSetAbsoluteLevel", SetLevel.self),
              let show = sym("SLSShowSpaces", ShowSpaces.self),
              let add = sym("SLSSpaceAddWindowsAndRemoveFromSpaces", AddWindows.self) else {
            log.info("SkyLight: funções em falta"); return false
        }
        if space == nil {
            let s = create(conn, 1, 0)
            _ = level(conn, s, 400)
            _ = show(conn, [s] as CFArray)
            space = s
        }
        let r = add(conn, space!, [window.windowNumber] as CFArray, 7)
        log.info("SkyLight: janela \(window.windowNumber, privacy: .public) na space \(space!, privacy: .public) rc=\(r, privacy: .public)")
        return true
    }
}

/// Visor do rosto no ecrã bloqueado: o mesmo "notch" do teste (asas com ✓ / ✗, círculo da câmara e
/// instruções por baixo), numa janela por cima do ecrã de bloqueio. Só no ecrã do Mac, junto à câmara.
final class LockBadge {
    enum State { case scanning, success, failure }
    static let shared = LockBadge()
    private var window: NSWindow?
    private var content: NSHostingView<LockBadgeView>?
    private var geometry: LockNotchGeometry?
    private let model = LockBadgeModel()

    func show(_ s: State, message: String? = nil) {
        DispatchQueue.main.async { [self] in
            guard let g = LockNotchGeometry.current() else { return }
            model.state = s
            model.message = message
            place(g)
            model.visible = true
            window?.alphaValue = 1
            window?.orderFrontRegardless()
        }
    }

    func hide(after delay: TimeInterval = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
            model.visible = false   // desmonta a pré-visualização: sem isto gastava CPU com o visor escondido
            // Deixa a animação de saída acabar antes de esconder a janela.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, !self.model.visible else { return }
                self.window?.alphaValue = 0
            }
        }
    }

    /// Põe o visor no topo do ecrã do Mac. Vê-se de cada vez: ligar ou desligar um monitor muda-o de sítio.
    private func place(_ g: LockNotchGeometry) {
        guard g != geometry else { return }
        geometry = g
        let view = LockBadgeView(model: model, geometry: g)
        if let window, let content {
            content.rootView = view
            window.setFrame(g.windowFrame, display: true)
            return
        }
        // Sem `screen:`: com ele, a posição contava a partir desse ecrã e o visor ia parar fora de todos.
        let w = NSWindow(contentRect: g.windowFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.setFrame(g.windowFrame, display: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.canBecomeVisibleWithoutLogin = true
        let host = NSHostingView(rootView: view)
        w.contentView = host
        w.orderFrontRegardless()
        _ = SkyLight.delegate(w)
        window = w
        content = host
    }
}

final class LockBadgeModel: ObservableObject {
    @Published var state: LockBadge.State = .scanning
    @Published var message: String?
    @Published var visible = false
}

/// Medidas do notch (ou da "ilha" num Mac sem notch), iguais às do painel do NotchLume.
struct LockNotchGeometry: Equatable {
    var screenFrame: CGRect
    var notchWidth: CGFloat
    var notchHeight: CGFloat
    var hasNotch: Bool

    /// `nil` com a tampa fechada: não há câmara, nem onde mostrar o rosto.
    static func current() -> LockNotchGeometry? {
        guard let screen = MacScreen.current else { return nil }
        let top = screen.safeAreaInsets.top
        if top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            return LockNotchGeometry(screenFrame: screen.frame, notchWidth: screen.frame.width - l.width - r.width, notchHeight: top, hasNotch: true)
        }
        return LockNotchGeometry(screenFrame: screen.frame, notchWidth: 190, notchHeight: 28, hasNotch: false)
    }

    var wing: CGFloat { notchHeight + (hasNotch ? 10 : 6) + 130 }
    var width: CGFloat { notchWidth + 12 + 2 * wing }
    static let dropdown: CGFloat = 96
    var windowSize: CGSize { CGSize(width: width, height: notchHeight + Self.dropdown + 20) }
    var windowFrame: CGRect {
        CGRect(x: screenFrame.midX - windowSize.width / 2, y: screenFrame.maxY - windowSize.height,
               width: windowSize.width, height: windowSize.height)
    }
}

/// Forma do notch: cantos de cima a curvar para fora, cantos de baixo arredondados.
struct LockNotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + topRadius, y: r.minY + topRadius), control: CGPoint(x: r.minX + topRadius, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + topRadius, y: r.maxY - bottomRadius))
        p.addQuadCurve(to: CGPoint(x: r.minX + topRadius + bottomRadius, y: r.maxY), control: CGPoint(x: r.minX + topRadius, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - topRadius - bottomRadius, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - topRadius, y: r.maxY - bottomRadius), control: CGPoint(x: r.maxX - topRadius, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - topRadius, y: r.minY + topRadius))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - topRadius, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct LockBadgeView: View {
    @ObservedObject var model: LockBadgeModel
    let geometry: LockNotchGeometry
    @ObservedObject private var engine = FaceEngine.shared

    var body: some View {
        ZStack(alignment: .top) {
            if model.visible { notch.transition(.opacity) }
        }
        .frame(width: geometry.windowSize.width, height: geometry.windowSize.height, alignment: .top)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: model.visible)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: model.state)
    }

    private var below: CGFloat {
        switch model.state {
        case .scanning: return LockNotchGeometry.dropdown
        case .failure: return 30
        case .success: return 0
        }
    }

    private var notch: some View {
        let accent = FaceModule.accent
        return ZStack(alignment: .top) {
            LockNotchShape(topRadius: 6, bottomRadius: below > 0 ? 18 : 10)
                .fill(Color.black)
                .shadow(color: accent.opacity(0.35), radius: 10)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    HStack(spacing: 6) {
                        icon(accent)
                        Text(title).font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.white)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(width: geometry.wing, alignment: .leading)
                    .padding(.leading, 10)
                    Spacer(minLength: 0)
                    Color.clear.frame(width: geometry.wing)
                }
                .frame(height: geometry.notchHeight)
                .padding(.horizontal, 6)
                dropdown(accent)
            }
        }
        .frame(width: geometry.width, height: geometry.notchHeight + below, alignment: .top)
        .clipped()
    }

    @ViewBuilder private func icon(_ accent: Color) -> some View {
        switch model.state {
        case .success:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(.green)
                .symbolEffect(.bounce, value: model.state)
        case .failure:
            Image(systemName: "xmark.octagon.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(.red)
                .symbolEffect(.bounce, value: model.state)
        case .scanning:
            Image(systemName: "faceid").font(.system(size: 14, weight: .semibold)).foregroundStyle(accent)
                .symbolEffect(.pulse, options: .repeating)
        }
    }

    @ViewBuilder private func dropdown(_ accent: Color) -> some View {
        switch model.state {
        case .scanning:
            HStack(spacing: 14) {
                FaceRing(session: engine.session).frame(width: 64, height: 64)
                Text(message)
                    .font(.system(size: 15, weight: .heavy, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [.white, accent], startPoint: .leading, endPoint: .trailing))
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity).animation(.easeInOut(duration: 0.2), value: message)
                    .frame(maxWidth: 190, alignment: .leading)
            }
            .padding(.bottom, 6)
            .transition(.opacity)
        case .failure:
            Text(message).font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.75)).lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 14).transition(.opacity)
        case .success:
            EmptyView()
        }
    }

    private var title: String {
        switch model.state {
        case .scanning: return "Desbloquear"
        case .success: return "Reconhecido"
        case .failure: return "Não te reconheci"
        }
    }

    private var message: String {
        if let m = model.message, !m.isEmpty { return m }
        switch model.state {
        case .scanning: return "Olha para a câmara e pisca os olhos"
        case .success: return "A entrar…"
        case .failure: return "Mexe no rato para tentar outra vez, ou usa o Touch ID."
        }
    }
}
