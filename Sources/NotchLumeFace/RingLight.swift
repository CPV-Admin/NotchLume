import AppKit
import CoreGraphics

/// "Ring light": um aro branco largo à volta do ecrã para iluminar o rosto no escuro,
/// com o brilho do ecrã no máximo enquanto está aceso (repõe o brilho no fim).
final class RingLight {
    private var windows: [NSWindow] = []
    private var savedBrightness: [CGDirectDisplayID: Float] = [:]
    var isOn: Bool { !windows.isEmpty }

    func turnOn(belowLevel level: NSWindow.Level, belowWindow: NSWindow? = nil) {
        guard !isOn else { return }
        for screen in NSScreen.screens {
            let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
            w.setFrame(screen.frame, display: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            w.level = NSWindow.Level(rawValue: level.rawValue - 1)
            w.contentView = RingView(frame: NSRect(origin: .zero, size: screen.frame.size))
            w.alphaValue = 0
            // Ecrã bloqueado (nível do visor): janelas normais ficam escondidas atrás do loginwindow,
            // por isso vai para a space do SkyLight, como o visor.
            let overLock = level.rawValue >= NSWindow.Level.screenSaver.rawValue
            if overLock { w.canBecomeVisibleWithoutLogin = true }
            if let top = belowWindow { w.order(.below, relativeTo: top.windowNumber) } else { w.orderFrontRegardless() }
            if overLock { _ = SkyLight.delegate(w) }
            NSAnimationContext.runAnimationGroup { $0.duration = 0.3; w.animator().alphaValue = 1 }
            windows.append(w)
        }
        Brightness.maxAll(saving: &savedBrightness)
    }

    /// Tira o aro mas mantém o brilho no máximo (durante o flash de cores o aro branco diluiria as cores).
    func hideRing() {
        windows.forEach { $0.orderOut(nil); $0.close() }
        windows.removeAll()
        if savedBrightness.isEmpty { Brightness.maxAll(saving: &savedBrightness) }
    }

    func turnOff() {
        if windows.isEmpty, !savedBrightness.isEmpty {
            Brightness.restore(savedBrightness)
            savedBrightness.removeAll()
            return
        }
        guard isOn else { return }
        windows.forEach { $0.orderOut(nil); $0.close() }
        windows.removeAll()
        Brightness.restore(savedBrightness)
        savedBrightness.removeAll()
    }
}

/// Branco puro nas margens, transparente no meio (cantos interiores arredondados).
final class RingView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let thickness = min(bounds.width, bounds.height) * 0.13
        let inner = bounds.insetBy(dx: thickness, dy: thickness)
        let path = NSBezierPath(rect: bounds)
        path.append(NSBezierPath(roundedRect: inner, xRadius: thickness * 0.6, yRadius: thickness * 0.6))
        path.windingRule = .evenOdd
        NSColor.white.setFill()
        path.fill()
    }
}

/// Brilho do ecrã integrado (DisplayServices, sem permissões especiais).
enum Brightness {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let get: Get? = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: Get.self) }
    private static let set: Set? = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: Set.self) }

    private static var displays: [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var n: UInt32 = 0
        CGGetActiveDisplayList(8, &ids, &n)
        return Array(ids.prefix(Int(n)))
    }

    static func maxAll(saving saved: inout [CGDirectDisplayID: Float]) {
        guard let get, let set else { return }
        for d in displays {
            var v: Float = 0
            if get(d, &v) == 0 {
                saved[d] = v
                _ = set(d, 1.0)
            }
        }
    }

    static func restore(_ saved: [CGDirectDisplayID: Float]) {
        guard let set else { return }
        for (d, v) in saved { _ = set(d, v) }
    }
}
