import AppKit
import SwiftUI

/// Botão de ícone com realce ao passar o rato e "afundar" ao carregar.
struct GlyphButton: View {
    let symbol: String
    var size: CGFloat = 14
    var weight: Font.Weight = .semibold
    var tint: Color = .white
    var help: String = ""
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: weight))
                .foregroundStyle(tint.opacity(hovering ? 1 : 0.82))
                .frame(width: size * 2.1, height: size * 2.1)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .help(help)
    }
}

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// Botão em cápsula para ações de texto.
struct CapsuleButton: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = .white
    var prominent = false
    /// Ocupa a largura toda que lhe derem, com altura fixa (para colunas de botões iguais).
    var stretch = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .bold)) }
                Text(title).font(.system(size: 12, weight: .semibold, design: .rounded))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, stretch ? 0 : 6)
            .frame(maxWidth: stretch ? .infinity : nil, minHeight: stretch ? 28 : nil)
            .foregroundStyle(prominent ? Color.black : Color.white.opacity(0.9))
            .background(
                Capsule().fill(prominent ? AnyShapeStyle(tint) : AnyShapeStyle(Color.white.opacity(hovering ? 0.16 : 0.09)))
            )
            .overlay(Capsule().strokeBorder(Color.white.opacity(prominent ? 0 : 0.08)))
            .brightness(prominent && hovering ? 0.08 : 0)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
    }
}

/// Barras animadas. Não temos acesso ao áudio em si, por isso o movimento é sintetizado
/// e acompanha o estado de reprodução. A animação corre no Core Animation (servidor de
/// composição), por isso quase não gasta CPU da app, mesmo sempre visível no notch.
struct Visualizer: NSViewRepresentable {
    var playing: Bool
    var tint: Color
    var bars = 5
    var barWidth: CGFloat = 3
    var maxHeight: CGFloat = 20

    func makeNSView(context: Context) -> VisualizerNSView {
        VisualizerNSView()
    }

    func updateNSView(_ view: VisualizerNSView, context: Context) {
        view.configure(bars: bars, barWidth: barWidth, maxHeight: maxHeight, color: NSColor(tint), playing: playing)
        view.setLive(playing && SettingsStore.shared.realVisualizer)
    }

    static func dismantleNSView(_ view: VisualizerNSView, coordinator: ()) {
        view.setLive(false)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: VisualizerNSView, context: Context) -> CGSize? {
        CGSize(width: CGFloat(bars) * barWidth + CGFloat(bars - 1) * barWidth * 0.8, height: maxHeight)
    }
}

final class VisualizerNSView: NSView {
    private var barLayers: [CALayer] = []
    private var config: (bars: Int, width: CGFloat, height: CGFloat) = (0, 0, 0)
    private var isPlaying = false
    private var color: NSColor = .white

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) não suportado") }

    override var isFlipped: Bool { true }

    func configure(bars: Int, barWidth: CGFloat, maxHeight: CGFloat, color: NSColor, playing: Bool) {
        let changedShape = config.bars != bars || config.width != barWidth || config.height != maxHeight
        if changedShape {
            config = (bars, barWidth, maxHeight)
            barLayers.forEach { $0.removeFromSuperlayer() }
            barLayers = (0..<bars).map { _ in
                let l = CALayer()
                l.cornerRadius = barWidth / 2
                layer?.addSublayer(l)
                return l
            }
            needsLayout = true
        }
        if color != self.color || changedShape {
            self.color = color
            for l in barLayers { l.backgroundColor = color.cgColor }
        }
        if playing != isPlaying || changedShape {
            isPlaying = playing
            restartAnimations()
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let gap = config.width * 0.8
        let total = CGFloat(config.bars) * config.width + CGFloat(max(0, config.bars - 1)) * gap
        var x = (bounds.width - total) / 2
        for l in barLayers {
            l.bounds = CGRect(x: 0, y: 0, width: config.width, height: config.height)
            l.position = CGPoint(x: x + config.width / 2, y: bounds.midY)
            x += config.width + gap
        }
        CATransaction.commit()
        restartAnimations()
    }

    // MARK: Ao ritmo real da música

    private var listener: UUID?
    private var lastLevelsAt = Date.distantPast

    func setLive(_ live: Bool) {
        if live, listener == nil {
            listener = AudioSpectrum.shared.addListener { [weak self] levels in
                MainActor.assumeIsolated { self?.apply(levels) }
            }
            SpectrumGate.shared.retain()
        } else if !live, let id = listener {
            AudioSpectrum.shared.removeListener(id)
            listener = nil
            lastLevelsAt = .distantPast
            SpectrumGate.shared.release()
            restartAnimations()
        }
    }

    private var usingLevels: Bool { listener != nil && Date().timeIntervalSince(lastLevelsAt) < 0.5 }

    private func apply(_ levels: [Float]) {
        guard isPlaying, !barLayers.isEmpty else { return }
        let wasLive = usingLevels
        lastLevelsAt = Date()
        if !wasLive { barLayers.forEach { $0.removeAnimation(forKey: "pulse") } }
        let minScale = max(0.12, config.width / max(1, config.height))
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.07)
        for (i, l) in barLayers.enumerated() {
            // Espalha as 5 bandas pelas barras (graves à esquerda).
            let idx = barLayers.count == 1 ? 0 : Int((Float(i) / Float(barLayers.count - 1) * Float(levels.count - 1)).rounded())
            let v = CGFloat(levels[min(idx, levels.count - 1)])
            l.transform = CATransform3DMakeScale(1, max(minScale, 0.15 + 0.85 * v), 1)
        }
        CATransaction.commit()
        // Se o som parar de chegar, volta à animação simulada.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.isPlaying, !self.usingLevels, self.barLayers.first?.animation(forKey: "pulse") == nil else { return }
            self.restartAnimations()
        }
    }

    private func restartAnimations() {
        if usingLevels { return }
        let minScale = max(0.12, config.width / max(1, config.height))
        for (i, l) in barLayers.enumerated() {
            l.removeAnimation(forKey: "pulse")
            if isPlaying {
                let anim = CAKeyframeAnimation(keyPath: "transform.scale.y")
                // Sequência pseudo-aleatória diferente por barra, para não parecer um metrónomo.
                var values: [CGFloat] = []
                var seed = UInt32(truncatingIfNeeded: i &* 2654435761 &+ 12345)
                for _ in 0..<8 {
                    seed = seed &* 1103515245 &+ 12345
                    values.append(0.25 + CGFloat(seed % 1000) / 1000 * 0.75)
                }
                values.append(values[0])
                anim.values = values
                anim.duration = 1.6 + Double(i % 3) * 0.35
                anim.repeatCount = .infinity
                anim.calculationMode = .cubic
                anim.beginTime = CACurrentMediaTime() - Double(i) * 0.17
                l.add(anim, forKey: "pulse")
                l.transform = CATransform3DIdentity
            } else {
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.35)
                l.transform = CATransform3DMakeScale(1, minScale * 1.4, 1)
                CATransaction.commit()
            }
        }
    }
}

/// Barra de progresso que se pode arrastar.
struct Scrubber: View {
    let duration: Double
    let position: Double
    var tint: Color
    let onSeek: (Double) -> Void

    @State private var dragValue: Double?
    @State private var hovering = false

    var body: some View {
        let shown = dragValue ?? position
        let fraction = duration > 0 ? min(1, max(0, shown / duration)) : 0
        let active = hovering || dragValue != nil
        VStack(spacing: 3) {
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.14))
                    Capsule()
                        .fill(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(0, width * fraction))
                        .shadow(color: tint.opacity(active ? 0.7 : 0.35), radius: active ? 6 : 3)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 11, height: 11)
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .offset(x: width * fraction - 5.5)
                        .scaleEffect(active ? 1 : 0.2)
                        .opacity(active ? 1 : 0)
                }
                .frame(height: active ? 6 : 4)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            dragValue = min(1, max(0, value.location.x / max(1, width))) * duration
                        }
                        .onEnded { value in
                            let target = min(1, max(0, value.location.x / max(1, width))) * duration
                            onSeek(target)
                            dragValue = nil
                        }
                )
            }
            .frame(height: 14)
            .onHover { h in withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { hovering = h } }

            HStack {
                Text(Self.format(shown))
                Spacer()
                Text("-" + Self.format(max(0, duration - shown)))
            }
            .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.5))
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: active)
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let s = Int(seconds.rounded(.down))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Capa do álbum com brilho da cor dominante.
struct ArtworkView: View {
    let image: NSImage?
    var size: CGFloat
    var glow: Color
    var playing: Bool
    var cornerRadius: CGFloat = 14

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .id(ObjectIdentifier(image))
            } else {
                LinearGradient(colors: [glow.opacity(0.55), Color(white: 0.12)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.32, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.75))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
        .shadow(color: glow.opacity(playing ? 0.55 : 0.2), radius: playing ? 16 : 8, y: 4)
        .scaleEffect(playing ? 1 : 0.93)
        .animation(.spring(response: 0.45, dampingFraction: 0.7), value: playing)
    }
}


/// Liga a captura de som só enquanto há algum visualizador visível.
@MainActor
final class SpectrumGate {
    static let shared = SpectrumGate()
    private var count = 0
    private var stopWork: DispatchWorkItem?

    func retain() {
        count += 1
        stopWork?.cancel()
        stopWork = nil
        if !AudioSpectrum.shared.isRunning { AudioSpectrum.shared.start() }
    }

    func release() {
        count = max(0, count - 1)
        guard count == 0 else { return }
        // Pequena espera: fechar/abrir o notch não reinicia a captura.
        let work = DispatchWorkItem { if self.count == 0 { AudioSpectrum.shared.stop() } }
        stopWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }
}
