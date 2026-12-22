import AppKit
import Combine
import SwiftUI

/// Brilho à volta do notch ao ritmo da música.
///
/// É uma camada do Core Animation: cada batida lança uma animação que corre no WindowServer. Em SwiftUI, o notch
/// inteiro voltava a ser calculado em cada fotograma (60 a 120 vezes por segundo, em cada monitor).
struct BeatHalo: NSViewRepresentable {
    let beats: BeatDetector
    let shape: NotchShape
    let color: Color
    let blur: CGFloat
    /// Opacidade no pico de uma batida forte.
    let strength: Double

    func makeNSView(context: Context) -> BeatHaloView { BeatHaloView(beats: beats) }

    func updateNSView(_ view: BeatHaloView, context: Context) {
        view.configure(shape: shape, color: NSColor(color), blur: blur, strength: strength)
    }
}

final class BeatHaloView: NSView {
    /// Só tem sombra: é ela o brilho.
    private let halo = CALayer()
    private var shape = NotchShape(ear: 0, bottomRadius: 0)
    private var strength = 0.0
    private var subscription: AnyCancellable?

    init(beats: BeatDetector) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        halo.opacity = 0
        halo.shadowOpacity = 1
        halo.shadowOffset = .zero
        // Guarda o desfoque já feito: a cada fotograma só muda a opacidade.
        halo.shouldRasterize = true
        layer?.addSublayer(halo)
        subscription = beats.hits.sink { [weak self] force in self?.pulse(force) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) não suportado") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(shape: NotchShape, color: NSColor, blur: CGFloat, strength: Double) {
        self.strength = strength
        let reshaped = shape.ear != self.shape.ear || shape.bottomRadius != self.shape.bottomRadius
        self.shape = shape
        withoutActions {
            halo.shadowColor = color.cgColor
            halo.shadowRadius = blur
        }
        if reshaped { needsLayout = true }
    }

    override func layout() {
        super.layout()
        withoutActions {
            halo.frame = bounds
            halo.shadowPath = shape.path(in: CGRect(origin: .zero, size: bounds.size)).cgPath
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        withoutActions { halo.rasterizationScale = window?.backingScaleFactor ?? 2 }
    }

    /// Sobe em 0,06 s e desvanece-se em 0,4 s.
    private func pulse(_ force: Double) {
        guard strength > 0, window?.isVisible == true else { return }
        let peak = Float(min(1, (0.5 + 0.5 * force) * strength))
        let pulse = CAKeyframeAnimation(keyPath: "opacity")
        pulse.values = [halo.presentation()?.opacity ?? 0, peak, peak, 0]
        pulse.keyTimes = [0, 0.13, 0.15, 1]
        pulse.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .linear),
                                 CAMediaTimingFunction(name: .easeOut)]
        pulse.duration = 0.47
        // Num monitor de 120 Hz, 60 chegam para um desvanecer.
        pulse.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        halo.add(pulse, forKey: "beat")
    }

    private func withoutActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
