import AppKit
import SwiftUI

/// Medidas do notch físico (ou da pílula, em ecrãs sem notch) no ecrã escolhido.
struct NotchGeometry: Equatable {
    var screenFrame: CGRect
    var hasNotch: Bool
    /// Largura/altura do recorte físico, ou da pílula.
    var notchWidth: CGFloat
    var notchHeight: CGFloat
    /// Distância entre o topo do ecrã e a pílula (0 com notch).
    var collapsedTopInset: CGFloat
    var displayID: CGDirectDisplayID
    /// Não há recorte físico: o notch é desenhado (monitores externos).
    var isVirtual = false

    @MainActor static func detect() -> NotchGeometry {
        let screens = NSScreen.screens
        let screen = screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? screens.first
        guard let screen else {
            return NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), hasNotch: false,
                                 notchWidth: 180, notchHeight: 24, collapsedTopInset: 3, displayID: 0)
        }
        return ExtraDisplays.isOn(screen) ? external(for: screen) : make(for: screen)
    }

    /// Notch desenhado num monitor externo: a largura do do Mac, encostado ao topo e da altura da barra de menus.
    static func external(for screen: NSScreen) -> NotchGeometry {
        let mac = NSScreen.screens.first { $0.safeAreaInsets.top > 0 }.map { make(for: $0) }
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        return NotchGeometry(screenFrame: screen.frame, hasNotch: true, notchWidth: mac?.notchWidth ?? 200,
                             notchHeight: (20...60).contains(menuBar) ? menuBar : 30, collapsedTopInset: 0,
                             displayID: screen.displayID, isVirtual: true)
    }

    static func make(for screen: NSScreen) -> NotchGeometry {
        let frame = screen.frame
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        let topInset = screen.safeAreaInsets.top
        if topInset > 0 {
            var width: CGFloat = 200
            if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
                width = frame.width - left.width - right.width
            }
            return NotchGeometry(screenFrame: frame, hasNotch: true, notchWidth: max(120, width),
                                 notchHeight: topInset, collapsedTopInset: 0, displayID: id)
        }
        let menuBar = frame.maxY - screen.visibleFrame.maxY
        let barHeight = menuBar > 4 ? menuBar : 24
        let pillHeight = min(max(barHeight - 6, 20), 26)
        return NotchGeometry(screenFrame: frame, hasNotch: false, notchWidth: 168, notchHeight: pillHeight,
                             collapsedTopInset: max(2, (barHeight - pillHeight) / 2), displayID: id)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

/// Forma do notch: topo colado ao ecrã com "ombros" côncavos e cantos inferiores arredondados.
struct NotchShape: Shape {
    var ear: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(ear, bottomRadius) }
        set { ear = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let e = max(0, min(ear, rect.width / 4, rect.height / 2))
        let b = max(0, min(bottomRadius, (rect.width - 2 * e) / 2, rect.height - e))
        let minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        var p = Path()
        p.move(to: CGPoint(x: minX, y: minY))
        p.addQuadCurve(to: CGPoint(x: minX + e, y: minY + e), control: CGPoint(x: minX + e, y: minY))
        p.addLine(to: CGPoint(x: minX + e, y: maxY - b))
        p.addCurve(to: CGPoint(x: minX + e + b, y: maxY),
                   control1: CGPoint(x: minX + e, y: maxY - b * 0.45),
                   control2: CGPoint(x: minX + e + b * 0.45, y: maxY))
        p.addLine(to: CGPoint(x: maxX - e - b, y: maxY))
        p.addCurve(to: CGPoint(x: maxX - e, y: maxY - b),
                   control1: CGPoint(x: maxX - e - b * 0.45, y: maxY),
                   control2: CGPoint(x: maxX - e, y: maxY - b * 0.45))
        p.addLine(to: CGPoint(x: maxX - e, y: minY + e))
        p.addQuadCurve(to: CGPoint(x: maxX, y: minY), control: CGPoint(x: maxX - e, y: minY))
        p.closeSubpath()
        return p
    }
}
