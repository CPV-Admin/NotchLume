import Foundation
import FaceLoginCore

/// Uma aparência registada (ex.: "Sem óculos", "Com óculos").
struct Appearance: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var templates: [[Float]]
    /// Amostras de outros ângulos (registo em círculo). Não entram no cálculo do limite.
    var angleTemplates: [[Float]]?
    var created = Date()
}

/// Rosto do utilizador desta conta. Fica só na pasta da conta (0600), nunca sai do Mac.
struct FaceProfile: Codable, Equatable {
    var embedderID: String
    /// +1/-1: sinal do yaw do Vision quando o utilizador vira para a SUA esquerda.
    var yawSignForUserLeft: Double
    var appearances: [Appearance]

    var allTemplates: [[Float]] { appearances.flatMap { $0.templates + ($0.angleTemplates ?? []) } }
    var hasAngles: Bool { appearances.contains { !($0.angleTemplates ?? []).isEmpty } }

    /// Limite de distância: o de cada aparência, mas sempre entre 0,08 e 0,20
    /// (no FaceLogin, 0,35 deixava passar um vídeo no telemóvel a 0,317).
    var threshold: Float {
        let per = appearances.map { FaceMatcher.suggestedThreshold(templates: $0.templates) }
        return min(max(per.max() ?? 0.12, 0.08), 0.20)
    }
}

final class ProfileStore: ObservableObject {
    static let shared = ProfileStore()

    @Published private(set) var profile: FaceProfile?

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/FaceNotch")
    }
    private var url: URL { Self.directory.appendingPathComponent("profile.json") }

    private init() { load() }

    var isEnrolled: Bool { !(profile?.appearances.isEmpty ?? true) }

    func load() {
        guard let data = try? Data(contentsOf: url),
              let p = try? JSONDecoder().decode(FaceProfile.self, from: data) else { profile = nil; return }
        profile = p
    }

    private func save(_ p: FaceProfile?) {
        profile = p
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let p else { try? fm.removeItem(at: url); return }
        guard let data = try? JSONEncoder().encode(p) else { return }
        fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    /// Primeiro registo (substitui tudo) ou nova aparência.
    func add(_ appearance: Appearance, embedderID: String, yawSign: Double?) {
        if var p = profile, p.embedderID == embedderID {
            p.appearances.append(appearance)
            if let yawSign { p.yawSignForUserLeft = yawSign }
            save(p)
        } else {
            save(FaceProfile(embedderID: embedderID, yawSignForUserLeft: yawSign ?? 1, appearances: [appearance]))
        }
    }

    func remove(_ id: UUID) {
        guard var p = profile else { return }
        p.appearances.removeAll { $0.id == id }
        save(p.appearances.isEmpty ? nil : p)
    }

    func reset() { save(nil) }
}

/// Definições (UserDefaults).
final class Settings: ObservableObject {
    static let shared = Settings()
    /// Mantém as preferências da FaceNotch original (domínio com.facenotch.app).
    private let d = UserDefaults(suiteName: "com.facenotch.app") ?? .standard

    @Published var lockedApps: [String] { didSet { d.set(lockedApps, forKey: "lockedApps") } }
    @Published var awayLock: Bool { didSet { d.set(awayLock, forKey: "awayLock") } }
    @Published var awaySeconds: Double { didSet { d.set(awaySeconds, forKey: "awaySeconds") } }
    @Published var peekShield: Bool { didSet { d.set(peekShield, forKey: "peekShield") } }
    @Published var flashCheck: Bool { didSet { d.set(flashCheck, forKey: "flashCheck") } }
    /// A palavra-passe do ecrã bloqueado perdeu-se numa atualização e ainda não foi escrita outra vez.
    @Published var passwordLost: Bool { didSet { d.set(passwordLost, forKey: "passwordLost") } }
    @Published var screenUnlock: Bool { didSet { d.set(screenUnlock, forKey: "screenUnlock") } }
    @Published var notchHover: Bool { didSet { d.set(notchHover, forKey: "notchHover") } }

    private init() {
        lockedApps = d.stringArray(forKey: "lockedApps") ?? []
        awayLock = d.object(forKey: "awayLock") as? Bool ?? false
        awaySeconds = d.object(forKey: "awaySeconds") as? Double ?? 30
        peekShield = d.object(forKey: "peekShield") as? Bool ?? false
        passwordLost = d.bool(forKey: "passwordLost")
        flashCheck = d.object(forKey: "flashCheck") as? Bool ?? false
        screenUnlock = d.object(forKey: "screenUnlock") as? Bool ?? false
        notchHover = d.object(forKey: "notchHover") as? Bool ?? false
    }

    /// Configuração do motor (liveness, anti-spoof, flash, luz).
    var engineConfig: FaceLoginConfig {
        var c = FaceLoginConfig()
        c.flashChallenge = flashCheck
        c.livenessTimeout = 20
        return c
    }
}
