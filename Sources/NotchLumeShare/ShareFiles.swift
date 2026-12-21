import Foundation

public struct ShareFileInfo: Codable, Equatable, Sendable {
    public var name: String
    public var size: Int64
    public var mime: String
    public init(name: String, size: Int64, mime: String = "application/octet-stream") {
        self.name = name
        self.size = size
        self.mime = mime
    }
}

public enum ShareFiles {
    /// Nunca confiar no nome que vem de fora: só o último componente, sem controlos nem pontos à frente.
    public static func safeName(_ raw: String) -> String {
        let last = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" || $0 == ":" }).last.map(String.init) ?? ""
        var clean = String(String.UnicodeScalarView(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        clean = clean.trimmingCharacters(in: .whitespaces)
        while clean.hasPrefix(".") { clean.removeFirst() }
        if clean.isEmpty { return "ficheiro" }
        // Limite do sistema de ficheiros (255 bytes), mantendo a extensão.
        let ext = (clean as NSString).pathExtension
        var base = (clean as NSString).deletingPathExtension
        while clean.utf8.count > 200, !base.isEmpty {
            base.removeLast()
            clean = ext.isEmpty ? base : base + "." + ext
        }
        return clean
    }

    /// "foto.jpg" → "foto (1).jpg" se já existir.
    public static func freeURL(in folder: URL, name: String) -> URL {
        let fm = FileManager.default
        var url = folder.appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var i = 1
        while fm.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(ext.isEmpty ? "\(base) (\(i))" : "\(base) (\(i)).\(ext)")
            i += 1
        }
        return url
    }

    /// Só a rede local: endereços privados, de ligação local ou o próprio computador.
    public static func isLocalAddress(_ address: String) -> Bool {
        var a = address.lowercased()
        if let percent = a.firstIndex(of: "%") { a = String(a[..<percent]) }
        if a.hasPrefix("::ffff:") { a = String(a.dropFirst(7)) }
        if a == "::1" || a.hasPrefix("fe80:") || a.hasPrefix("fd") || a.hasPrefix("fc") { return true }
        let p = a.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168)
            || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 169 && p[1] == 254)
    }
}
