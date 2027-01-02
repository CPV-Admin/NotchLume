import Foundation
import UniformTypeIdentifiers

/// Um anel para cada tipo de ficheiro, e o inicial (sem ficheiro).
public enum RingKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case image, video, audio, pdf, document, files, starter
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .image: return "Imagens"
        case .video: return "Vídeos"
        case .audio: return "Áudio"
        case .pdf: return "PDF"
        case .document: return "Documentos"
        case .files: return "Outros ficheiros"
        case .starter: return "Sem ficheiro"
        }
    }

    public var symbol: String {
        switch self {
        case .image: return "photo"
        case .video: return "film"
        case .audio: return "waveform"
        case .pdf: return "doc.richtext"
        case .document: return "doc.text"
        case .files: return "doc.on.doc"
        case .starter: return "circle.grid.cross"
        }
    }

    /// Formatos para onde se converte, pela ordem em que aparecem no anel.
    public var formats: [String] {
        switch self {
        case .image: return ["jpg", "png", "heic", "pdf", "tiff", "avif"]
        case .video: return ["mp4", "mov", "gif", "m4a"]
        case .audio: return ["m4a", "wav", "aiff", "flac"]
        case .pdf: return ["jpg", "png", "txt"]
        case .document: return ["pdf", "docx", "rtf", "txt", "html", "odt"]
        case .files, .starter: return []
        }
    }

    private static let documentExtensions: Set<String> = ["docx", "doc", "rtf", "rtfd", "odt", "html", "htm", "txt", "md"]

    public static func of(_ url: URL) -> RingKind {
        let ext = url.pathExtension.lowercased()
        if documentExtensions.contains(ext) { return .document }
        guard let type = UTType(filenameExtension: ext) else { return .files }
        if type.conforms(to: .pdf) { return .pdf }
        // Um SVG é imagem para o macOS, mas o ImageIO não o lê.
        if type.conforms(to: .image) { return type.conforms(to: .svg) ? .files : .image }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .movie) { return .video }
        return .files
    }

    /// O anel de vários ficheiros: o do tipo deles se forem todos iguais.
    public static func of(_ urls: [URL]) -> RingKind {
        let kinds = Set(urls.map { of($0) })
        return kinds.count == 1 ? kinds.first! : (urls.isEmpty ? .starter : .files)
    }
}

/// Uma ação do anel. `type` é texto (e não um enum) para uma versão antiga não perder ações criadas numa mais nova.
public struct RingAction: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var type: String
    public var value: String
    public var title: String
    public var symbol: String

    public init(_ type: String, _ title: String, _ symbol: String, value: String = "", id: String = UUID().uuidString) {
        self.id = id
        self.type = type
        self.value = value
        self.title = title
        self.symbol = symbol
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? type
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? "circle"
    }
}

/// O que está em cada anel e os formatos preferidos. Guardado em JSON nas preferências.
public struct RingLayout: Codable, Equatable, Sendable {
    public var version = 1
    public var rings: [String: [RingAction]]
    public var preferred: [String: String]

    public static let maxActions = 10

    public init(rings: [String: [RingAction]], preferred: [String: String]) {
        self.rings = rings
        self.preferred = preferred
    }

    private struct Lossy: Decodable {
        let action: RingAction?
        init(from decoder: Decoder) throws { action = try? RingAction(from: decoder) }
    }

    /// Uma ação estragada não pode deitar fora a configuração toda.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decode(Int.self, forKey: .version)) ?? 1
        let lossy = (try? c.decode([String: [Lossy]].self, forKey: .rings)) ?? [:]
        rings = lossy.mapValues { $0.compactMap(\.action) }
        preferred = (try? c.decode([String: String].self, forKey: .preferred)) ?? [:]
    }

    public func actions(_ kind: RingKind) -> [RingAction] { rings[kind.rawValue] ?? Self.standard.rings[kind.rawValue] ?? [] }

    public func preferredFormat(_ kind: RingKind) -> String? {
        if let p = preferred[kind.rawValue], kind.formats.contains(p) { return p }
        return kind.formats.first
    }

    /// Para onde converter sem perguntar: o preferido ou, se o ficheiro já o for, o formato seguinte.
    public func target(for url: URL, kind: RingKind) -> String? {
        guard let p = preferredFormat(kind) else { return nil }
        let current = RingFormats.canonical(url.pathExtension)
        return p == current ? kind.formats.first { $0 != current } : p
    }

    public static let standard: RingLayout = {
        func a(_ k: RingKind, _ type: String, value: String = "") -> RingAction {
            let t = RingCatalog.template(type, value: value)
            return RingAction(type, t.title, t.symbol, value: value, id: "\(k.rawValue).\(type).\(value)")
        }
        return RingLayout(rings: [
            "image": [a(.image, "convert"), a(.image, "compress"), a(.image, "resize", value: "1920"), a(.image, "background"),
                      a(.image, "text"), a(.image, "shelf"), a(.image, "share"), a(.image, "appSettings")],
            "video": [a(.video, "convert"), a(.video, "compress"), a(.video, "convert", value: "gif"), a(.video, "mute"),
                      a(.video, "convert", value: "m4a"), a(.video, "shelf"), a(.video, "share"), a(.video, "appSettings")],
            "audio": [a(.audio, "convert"), a(.audio, "compress"), a(.audio, "shelf"), a(.audio, "share"),
                      a(.audio, "airdrop"), a(.audio, "appSettings")],
            "pdf": [a(.pdf, "convert"), a(.pdf, "merge"), a(.pdf, "split"), a(.pdf, "compress"), a(.pdf, "text"),
                    a(.pdf, "shelf"), a(.pdf, "share"), a(.pdf, "appSettings")],
            "document": [a(.document, "convert"), a(.document, "zip"), a(.document, "path"), a(.document, "shelf"),
                         a(.document, "share"), a(.document, "appSettings")],
            "files": [a(.files, "convert"), a(.files, "zip"), a(.files, "path"), a(.files, "duplicate"), a(.files, "shelf"),
                      a(.files, "airdrop"), a(.files, "share"), a(.files, "appSettings")],
            "starter": [a(.starter, "appSettings"), a(.starter, "menuBar"), a(.starter, "screenshot"), a(.starter, "recordScreen"),
                        a(.starter, "awake"), a(.starter, "darkMode"), a(.starter, "color"), a(.starter, "monitor"), a(.starter, "lock")],
        ], preferred: ["image": "jpg", "video": "mp4", "audio": "m4a", "pdf": "jpg", "document": "pdf"])
    }()
}

/// Ações que se podem pôr no anel.
public enum RingCatalog {
    public struct Template: Sendable {
        public let type: String
        public let title: String
        public let symbol: String
        public let kinds: Set<RingKind>
        /// O que a pessoa tem de preencher, se for o caso.
        public let prompt: String?
    }

    private static let any: Set<RingKind> = [.image, .video, .audio, .pdf, .document, .files]
    private static let all = Set(RingKind.allCases)

    public static let templates: [Template] = [
        .init(type: "convert", title: "Converter", symbol: "arrow.triangle.2.circlepath", kinds: any, prompt: nil),
        .init(type: "compress", title: "Comprimir", symbol: "arrow.down.right.and.arrow.up.left", kinds: [.image, .video, .audio, .pdf], prompt: nil),
        .init(type: "resize", title: "Redimensionar", symbol: "aspectratio", kinds: [.image], prompt: "Lado maior, em píxeis"),
        .init(type: "background", title: "Tirar fundo", symbol: "person.crop.rectangle", kinds: [.image], prompt: nil),
        .init(type: "text", title: "Copiar texto", symbol: "text.viewfinder", kinds: [.image, .pdf], prompt: nil),
        .init(type: "mute", title: "Tirar o som", symbol: "speaker.slash", kinds: [.video], prompt: nil),
        .init(type: "merge", title: "Juntar", symbol: "square.stack.3d.down.right", kinds: [.pdf], prompt: nil),
        .init(type: "split", title: "Separar páginas", symbol: "rectangle.split.3x1", kinds: [.pdf], prompt: nil),
        .init(type: "zip", title: "Zip", symbol: "doc.zipper", kinds: any, prompt: nil),
        .init(type: "duplicate", title: "Duplicar", symbol: "plus.square.on.square", kinds: any, prompt: nil),
        .init(type: "path", title: "Copiar caminho", symbol: "link", kinds: any, prompt: nil),
        .init(type: "reveal", title: "Mostrar no Finder", symbol: "folder", kinds: any, prompt: nil),
        .init(type: "shelf", title: "Prateleira", symbol: "tray.full", kinds: any, prompt: nil),
        .init(type: "airdrop", title: "AirDrop", symbol: "dot.radiowaves.left.and.right", kinds: any, prompt: nil),
        .init(type: "share", title: "Telemóvel", symbol: "iphone.gen3", kinds: any, prompt: nil),
        .init(type: "appSettings", title: "Definições", symbol: "gearshape", kinds: all, prompt: nil),
        .init(type: "openApp", title: "Abrir app", symbol: "app", kinds: all, prompt: "App"),
        .init(type: "url", title: "Abrir link", symbol: "safari", kinds: [.starter], prompt: "Link (https://…)"),
        .init(type: "shortcut", title: "Atalho", symbol: "command.square", kinds: all, prompt: "Nome do atalho na app Atalhos"),
        .init(type: "macSettings", title: "Definições do Mac", symbol: "gear", kinds: [.starter], prompt: nil),
        .init(type: "menuBar", title: "Ícones da barra", symbol: "menubar.rectangle", kinds: [.starter], prompt: nil),
        .init(type: "screenshot", title: "Captura", symbol: "camera.viewfinder", kinds: [.starter], prompt: nil),
        .init(type: "recordScreen", title: "Gravar ecrã", symbol: "record.circle", kinds: [.starter], prompt: nil),
        .init(type: "recordRegion", title: "Gravar zona", symbol: "rectangle.dashed.badge.record", kinds: [.starter], prompt: nil),
        .init(type: "awake", title: "Manter acordado", symbol: "cup.and.saucer", kinds: [.starter], prompt: nil),
        .init(type: "darkMode", title: "Claro / escuro", symbol: "circle.lefthalf.filled", kinds: [.starter], prompt: nil),
        .init(type: "dnd", title: "Não incomodar", symbol: "moon", kinds: [.starter], prompt: nil),
        .init(type: "color", title: "Apanhar cor", symbol: "eyedropper", kinds: [.starter], prompt: nil),
        .init(type: "monitor", title: "Monitor", symbol: "gauge.with.dots.needle.67percent", kinds: [.starter], prompt: nil),
        .init(type: "lock", title: "Bloquear", symbol: "lock", kinds: [.starter], prompt: nil),
    ]

    public static func known(_ type: String) -> Bool { templates.contains { $0.type == type } }

    public static func template(_ type: String, value: String = "") -> (title: String, symbol: String) {
        if type == "convert", !value.isEmpty {
            return (value == "m4a" ? "Só o som" : "Para \(value.uppercased())", value == "gif" ? "sparkles.rectangle.stack" : RingFormats.symbol(value))
        }
        guard let t = templates.first(where: { $0.type == type }) else { return (type, "questionmark") }
        return (t.title, t.symbol)
    }
}

public enum RingFormats {
    public static func canonical(_ ext: String) -> String {
        switch ext.lowercased() {
        case "jpeg", "jpe", "jfif": return "jpg"
        case "heif": return "heic"
        case "tif": return "tiff"
        case "aif", "aifc": return "aiff"
        case "htm": return "html"
        case "m4v": return "mp4"
        case let e: return e
        }
    }

    public static func symbol(_ format: String) -> String {
        switch format {
        case "jpg", "png", "heic", "tiff", "avif": return "photo"
        case "gif": return "sparkles.rectangle.stack"
        case "mp4", "mov": return "film"
        case "m4a", "wav", "aiff", "flac": return "waveform"
        case "pdf": return "doc.richtext"
        default: return "doc.text"
        }
    }
}

/// Contas do anel: que fatia está debaixo do rato. A fatia 0 fica no topo e segue-se no sentido dos ponteiros.
public enum RingGeometry {
    public static let inner: CGFloat = 46
    public static let outer: CGFloat = 150

    /// `dx` para a direita e `dy` para cima, a partir do centro. `nil` no centro ou longe demais.
    public static func slice(dx: CGFloat, dy: CGFloat, count: Int, reach: CGFloat = outer + 26) -> Int? {
        guard count > 0 else { return nil }
        let r = (dx * dx + dy * dy).squareRoot()
        guard r >= inner, r <= reach else { return nil }
        let step = 2 * CGFloat.pi / CGFloat(count)
        var angle = atan2(dx, dy) + step / 2
        if angle < 0 { angle += 2 * .pi }
        return Int(angle / step) % count
    }
}
