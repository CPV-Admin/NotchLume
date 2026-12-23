import AppKit

/// O ecrã do próprio Mac: é onde está a câmara, por isso é o único onde o rosto aparece.
public enum MacScreen {
    /// `nil` com a tampa fechada (ou num Mac sem ecrã próprio).
    public static var current: NSScreen? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        CGGetOnlineDisplayList(UInt32(ids.count), &ids, &n)
        guard let mac = ids.prefix(Int(n)).first(where: { CGDisplayIsBuiltin($0) != 0 }) else { return nil }
        // Espelhado, o do Mac copia outro monitor e é só esse que o macOS lista.
        let source = CGDisplayMirrorsDisplay(mac)
        let id = source == kCGNullDirectDisplay ? mac : source
        return NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }
}
