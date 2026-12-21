import Foundation

/// Uns fones conhecidos, reconhecidos pelo model ID do Fast Pair e/ou pelo nome.
public struct BudsProfile: Codable, Identifiable, Equatable, Sendable {
    public var id: String { modelID ?? nameMatch ?? displayName }
    public var displayName: String
    public var kind: BudsKind
    /// 6 hex, ex. "F29566".
    public var modelID: String?
    /// Parte do nome Bluetooth (sem maiúsculas), ex. "CMF Buds Pro 2".
    public var nameMatch: String?
    /// Ficheiro PNG dentro da pasta de imagens (fundo transparente fica melhor).
    public var image: String?

    public init(displayName: String, kind: BudsKind, modelID: String? = nil, nameMatch: String? = nil, image: String? = nil) {
        self.displayName = displayName
        self.kind = kind
        self.modelID = modelID
        self.nameMatch = nameMatch
        self.image = image
    }
}

/// Perfis em ~/Library/Application Support/NotchLume/Fones/devices.json (+ imagens na mesma pasta).
/// Só é usado na thread principal.
public final class BudsCatalog {
    public let folder: URL
    private var fileURL: URL { folder.appendingPathComponent("devices.json") }
    public private(set) var profiles: [BudsProfile] = []
    /// Endereço clássico → nome real (para os anúncios que vêm sem nome).
    private var addressNames: [String: String] = [:]

    public init(folder: URL? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.folder = folder ?? base.appendingPathComponent("NotchLume/Fones", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
        load()
    }

    public static let defaults: [BudsProfile] = [
        BudsProfile(displayName: "CMF Buds Pro 2", kind: .earbuds, modelID: "F29566", nameMatch: "CMF Buds Pro 2"),
        BudsProfile(displayName: "JBL Tune 780NC", kind: .headphones, nameMatch: "JBL Tune 780"),
    ]

    private func load() {
        if let data = try? Data(contentsOf: fileURL),
           let list = try? JSONDecoder().decode([BudsProfile].self, from: data) {
            profiles = list
            return
        }
        profiles = Self.defaults
        importBudsPop()
        save()
    }

    /// Traz os perfis e imagens do protótipo BudsPop, se existir.
    private func importBudsPop() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BudsPop", isDirectory: true)
        struct Old: Codable { var displayName: String; var kind: String; var modelID: String?; var nameMatch: String?; var image: String? }
        guard let data = try? Data(contentsOf: base.appendingPathComponent("devices.json")),
              let old = try? JSONDecoder().decode([Old].self, from: data) else { return }
        for o in old {
            if let image = o.image {
                let src = base.appendingPathComponent("images").appendingPathComponent(image)
                try? FileManager.default.copyItem(at: src, to: folder.appendingPathComponent(image))
            }
            let p = BudsProfile(displayName: o.displayName, kind: BudsKind(rawValue: o.kind) ?? .earbuds,
                                modelID: o.modelID, nameMatch: o.nameMatch, image: o.image)
            if let i = profiles.firstIndex(where: { $0.id == p.id || $0.displayName == p.displayName }) {
                if profiles[i].image == nil { profiles[i].image = p.image }
                if profiles[i].modelID == nil { profiles[i].modelID = p.modelID }
            } else {
                profiles.append(p)
            }
        }
    }

    public func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(profiles) { try? data.write(to: fileURL, options: .atomic) }
    }

    public func profile(modelID: String?, name: String?) -> BudsProfile? {
        if let modelID, let p = profiles.first(where: { $0.modelID?.uppercased() == modelID.uppercased() }) { return p }
        guard let lower = name?.lowercased() else { return nil }
        return profiles.first { p in
            guard let m = p.nameMatch?.lowercased(), !m.isEmpty else { return false }
            return lower.contains(m)
        }
    }

    /// Guarda o model ID visto em modo de emparelhamento, para dar nome aos anúncios seguintes.
    public func learn(modelID: String, name: String?) {
        if profiles.contains(where: { $0.modelID?.uppercased() == modelID.uppercased() }) { return }
        if let name, let i = profiles.firstIndex(where: { p in
            guard let m = p.nameMatch?.lowercased() else { return false }
            return name.lowercased().contains(m)
        }), profiles[i].modelID == nil {
            profiles[i].modelID = modelID
        } else if let name {
            profiles.append(BudsProfile(displayName: name, kind: .guess(name: name), modelID: modelID, nameMatch: name))
        } else {
            return
        }
        save()
    }

    public func remember(address: String, name: String) { addressNames[address] = name }
    public func name(forAddress address: String) -> String? { addressNames[address] }

    /// Garante um perfil para estes fones (cria um pelo nome) e devolve o id.
    @discardableResult
    public func ensureProfile(name: String, modelID: String?) -> BudsProfile {
        if let p = profile(modelID: modelID, name: name) { return p }
        let p = BudsProfile(displayName: name, kind: .guess(name: name), modelID: modelID, nameMatch: name)
        profiles.append(p)
        save()
        return p
    }

    /// Copia o PNG para a pasta e associa-o ao perfil.
    public func setImage(_ source: URL?, for profileID: String) {
        guard let i = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        if let old = profiles[i].image { try? FileManager.default.removeItem(at: folder.appendingPathComponent(old)) }
        if let source {
            let safe = profileID.filter { $0.isLetter || $0.isNumber }
            let file = "\(safe.isEmpty ? "fones" : safe)-\(Int(Date().timeIntervalSince1970)).png"
            do {
                try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent(file))
                profiles[i].image = file
            } catch {
                profiles[i].image = nil
            }
        } else {
            profiles[i].image = nil
        }
        save()
    }

    public func imageURL(for profile: BudsProfile?) -> URL? {
        guard let file = profile?.image else { return nil }
        let url = folder.appendingPathComponent(file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
