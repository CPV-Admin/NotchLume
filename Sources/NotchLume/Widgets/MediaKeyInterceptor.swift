import AppKit
import ApplicationServices
import CoreGraphics

/// Apanha as teclas de volume, silêncio e brilho antes do macOS, muda-os nós próprios e mostra
/// o aviso no notch — assim o aviso do sistema não aparece. Precisa da autorização de Acessibilidade.
/// Registo simples em ~/Library/Logs/NotchLume.log (diagnóstico das teclas de média).
func notchLog(_ message: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/NotchLume.log")
    let line = "\(Date().formatted(.iso8601)) \(message)\n"
    if let handle = try? FileHandle(forWritingTo: url) {
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
        try? handle.close()
    } else {
        try? Data(line.utf8).write(to: url)
    }
}

@MainActor
final class MediaKeyInterceptor: ObservableObject {
    @Published private(set) var isTrusted = AXIsProcessTrusted()
    @Published private(set) var isActive = false

    /// Se devemos apanhar as teclas agora (ex.: não quando o notch está aberto).
    var shouldIntercept: (Key) -> Bool = { _ in true }
    /// Faz a ação da tecla (ao carregar, incluindo repetições).
    var perform: ((Key, _ fine: Bool) -> Void)?

    enum Key { case volumeUp, volumeDown, mute, brightnessUp, brightnessDown }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var trustTimer: Timer?

    func setEnabled(_ enabled: Bool, prompt: Bool) {
        if enabled {
            isTrusted = AXIsProcessTrusted()
            if isTrusted {
                install()
            } else {
                if prompt {
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                    _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                }
                waitForTrust()
            }
        } else {
            trustTimer?.invalidate()
            trustTimer = nil
            uninstall()
        }
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func waitForTrust() {
        guard trustTimer == nil else { return }
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isTrusted = AXIsProcessTrusted()
                if self.isTrusted {
                    self.trustTimer?.invalidate()
                    self.trustTimer = nil
                    self.install()
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        trustTimer = t
    }

    private func install() {
        guard tap == nil else { return }
        // 14 = NSSystemDefined (teclas de média); keyDown para as teclas de brilho dos teclados Apple recentes.
        let mask = CGEventMask(1 << 14) | CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: mediaKeyCallback, userInfo: refcon) else {
            isActive = false
            notchLog("teclas: não foi possível criar o event tap (trusted=\(AXIsProcessTrusted()))")
            return
        }
        notchLog("teclas: event tap ativo")
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        isActive = true
    }

    private func uninstall() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        isActive = false
    }

    fileprivate func reenable() {
        notchLog("teclas: tap reativado")
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    /// Devolve true se o evento foi tratado (e deve ser engolido).
    fileprivate func handle(type: CGEventType, event: CGEvent) -> Bool {
        let flags = event.flags
        let fine = flags.contains(.maskAlternate) && flags.contains(.maskShift)
        if type == .keyDown || type == .keyUp {
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let key: Key? = code == 144 ? .brightnessUp : (code == 145 ? .brightnessDown : nil)
            guard let key, shouldIntercept(key) else { return false }
            if type == .keyDown {
                notchLog("teclas: \(key) (keyDown)")
                perform?(key, fine)
            }
            return true
        }
        guard let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return false }
        let data = ns.data1
        let code = (data & 0xFFFF0000) >> 16
        let isDown = ((data & 0xFF00) >> 8) == 0xA
        let key: Key?
        switch code {
        case 0: key = .volumeUp
        case 1: key = .volumeDown
        case 7: key = .mute
        case 2: key = .brightnessUp
        case 3: key = .brightnessDown
        default: key = nil
        }
        guard let key else { return false }
        guard shouldIntercept(key) else {
            if isDown { notchLog("teclas: \(key) deixada ao macOS") }
            return false
        }
        if isDown {
            notchLog("teclas: \(key)")
            perform?(key, fine)
        }
        return true
    }
}

private func mediaKeyCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let interceptor = Unmanaged<MediaKeyInterceptor>.fromOpaque(refcon).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { interceptor.reenable() }
        return Unmanaged.passUnretained(event)
    }
    let handled = MainActor.assumeIsolated { interceptor.handle(type: type, event: event) }
    return handled ? nil : Unmanaged.passUnretained(event)
}
