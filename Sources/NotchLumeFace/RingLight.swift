import AppKit
import CoreGraphics
import FaceLoginCore

/// "Ring light": um aro branco largo à volta do ecrã do Mac para iluminar o rosto no escuro,
/// com o brilho no máximo enquanto está aceso (repõe o brilho no fim). Os outros monitores ficam como estão.
final class RingLight {
    private var window: NSWindow?
    private var savedBrightness: [CGDirectDisplayID: Float] = [:]
    var isOn: Bool { window != nil }

    func turnOn(belowLevel level: NSWindow.Level, belowWindow: NSWindow? = nil) {
        guard !isOn, let screen = MacScreen.current else { return }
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
        window = w
        Brightness.raise(saving: &savedBrightness)
    }

    private func closeRing() {
        window?.orderOut(nil)
        window?.close()
        window = nil
    }

    /// Tira o aro mas mantém o brilho no máximo (durante o flash de cores o aro branco diluiria as cores).
    func hideRing() {
        closeRing()
        if savedBrightness.isEmpty { Brightness.raise(saving: &savedBrightness) }
    }

    func turnOff() {
        closeRing()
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

/// Brilho do ecrã do Mac (DisplayServices, sem permissões especiais).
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
        return ids.prefix(Int(n)).filter { CGDisplayIsBuiltin($0) != 0 }
    }

    static func raise(saving saved: inout [CGDirectDisplayID: Float]) {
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
