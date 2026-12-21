import AppKit

/// "Luz virtual": cobre todos os ecrãs com uma cor clara e forte para iluminar o rosto no escuro.
/// Fica atrás da janela de autenticação (nível imediatamente abaixo do indicado).
public final class ScreenLight {
    private var windows: [NSWindow] = []
    public private(set) var isOn = false

    public init() {}

    public static func color(_ c: ScreenLightColor) -> NSColor {
        switch c {
        case .white: return NSColor(calibratedRed: 1, green: 1, blue: 1, alpha: 1)
        case .warm: return NSColor(calibratedRed: 1.0, green: 0.93, blue: 0.76, alpha: 1)
        }
    }

    public static func color(_ c: FlashColor) -> NSColor {
        switch c {
        case .red: return NSColor(calibratedRed: 1, green: 0.05, blue: 0.05, alpha: 1)
        case .green: return NSColor(calibratedRed: 0.05, green: 1, blue: 0.1, alpha: 1)
        case .blue: return NSColor(calibratedRed: 0.1, green: 0.25, blue: 1, alpha: 1)
        }
    }

    /// Liga a luz. `belowLevel`: nível da janela que deve ficar por cima.
    /// Se `belowWindow` for indicado, as janelas de luz ficam ordenadas imediatamente atrás dela.
    public func turnOn(color: ScreenLightColor, belowLevel: NSWindow.Level, belowWindow: NSWindow? = nil) {
        turnOn(nsColor: Self.color(color), belowLevel: belowLevel, belowWindow: belowWindow)
    }

    /// Muda a cor (ligando a luz se for preciso) — usado no flash de cores.
    public func show(nsColor: NSColor, belowLevel: NSWindow.Level, belowWindow: NSWindow? = nil) {
        if isOn {
            windows.forEach { $0.backgroundColor = nsColor }
        } else {
            turnOn(nsColor: nsColor, belowLevel: belowLevel, belowWindow: belowWindow, animated: false)
        }
    }

    public func turnOn(nsColor: NSColor, belowLevel: NSWindow.Level, belowWindow: NSWindow? = nil, animated: Bool = true) {
        guard !isOn else { return }
        isOn = true
        for screen in NSScreen.screens {
            let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
            w.setFrame(screen.frame, display: false)
            w.backgroundColor = nsColor
            w.isOpaque = true
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.isReleasedWhenClosed = false
            w.canBecomeVisibleWithoutLogin = true
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            w.level = NSWindow.Level(rawValue: belowLevel.rawValue - 1)
            w.alphaValue = animated ? 0 : 1
            if let top = belowWindow {
                w.order(.below, relativeTo: top.windowNumber)
            } else {
                w.orderFrontRegardless()
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                w.animator().alphaValue = 1
            }
            windows.append(w)
        }
    }

    public func turnOff() {
        guard isOn else { return }
        isOn = false
        windows.forEach { $0.orderOut(nil); $0.close() }
        windows.removeAll()
    }
}
