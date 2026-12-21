import Foundation

/// Localizações dos ficheiros do sistema FaceLogin.
public enum FaceLoginPaths {
    public static let base = URL(fileURLWithPath: "/Library/Application Support/FaceLogin")
    /// Só root (0700). Registos com modelos faciais, hash do PIN e palavra-passe cifrada.
    public static var secureDir: URL { base.appendingPathComponent("secure") }
    public static var usersDir: URL { secureDir.appendingPathComponent("users") }
    /// Legível por todos (0755). Lista de utilizadores registados (sem segredos) e configuração.
    public static var publicDir: URL { base.appendingPathComponent("public") }
    public static var backupDir: URL { base.appendingPathComponent("backup") }
    public static var binDir: URL { base.appendingPathComponent("bin") }
    public static var publicIndex: URL { publicDir.appendingPathComponent("users.json") }
    public static var configFile: URL { publicDir.appendingPathComponent("config.json") }
    /// Modelo Core ML opcional de reconhecimento facial (ex.: ArcFace convertido e compilado).
    public static var faceModel: URL { publicDir.appendingPathComponent("FaceEmbedding.mlmodelc") }
    /// Chave mestra AES (só root), separada dos dados.
    public static let keyDir = URL(fileURLWithPath: "/var/db/com.facelogin")
    public static var masterKey: URL { keyDir.appendingPathComponent("master.key") }
    public static let pluginBundle = URL(fileURLWithPath: "/Library/Security/SecurityAgentPlugins/FaceLogin.bundle")
    public static var ctlTool: URL { binDir.appendingPathComponent("faceloginctl") }

    public static func record(for username: String) -> URL {
        usersDir.appendingPathComponent(sanitize(username) + ".json")
    }

    public static func sanitize(_ username: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return String(username.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    }
}

public enum ScreenLightColor: String, Codable, CaseIterable {
    case white, warm
}

/// Configuração global (ficheiro público, editável pelo administrador).
public struct FaceLoginConfig: Codable, Equatable {
    /// Só aceitar a câmara integrada (bloqueia câmaras virtuais/externas que podem injetar vídeo).
    public var requireBuiltInCamera = true
    public var maxPinAttempts = 5
    public var maxFaceAttempts = 5
    public var livenessTimeout: Double = 25
    public var minEmbeddingFrames = 3
    /// Luminância média (0–1) abaixo da qual se liga a luz de ecrã.
    public var lowLightThreshold: Double = 0.22
    public var screenLightEnabled = true
    public var screenLightColor: ScreenLightColor = .warm
    /// Segundos sem imagens da câmara até passar ao PIN.
    public var cameraWatchdogSeconds: Double = 6
    /// Falha se houver mãos/dedos junto ao rosto (telemóvel ou foto seguros à mão).
    public var detectHands = true
    /// Falha se houver um retângulo (borda de ecrã/foto) à volta do rosto.
    public var detectScreenFrames = true
    /// Pisca cores no ecrã e confirma que o rosto as reflete (contra vídeos em ecrãs).
    public var flashChallenge = true
    /// Variação mínima de cor no rosto para contar como reflexo.
    public var flashMinDelta = 0.015

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FaceLoginConfig()
        requireBuiltInCamera = try c.decodeIfPresent(Bool.self, forKey: .requireBuiltInCamera) ?? d.requireBuiltInCamera
        maxPinAttempts = try c.decodeIfPresent(Int.self, forKey: .maxPinAttempts) ?? d.maxPinAttempts
        maxFaceAttempts = try c.decodeIfPresent(Int.self, forKey: .maxFaceAttempts) ?? d.maxFaceAttempts
        livenessTimeout = try c.decodeIfPresent(Double.self, forKey: .livenessTimeout) ?? d.livenessTimeout
        minEmbeddingFrames = try c.decodeIfPresent(Int.self, forKey: .minEmbeddingFrames) ?? d.minEmbeddingFrames
        lowLightThreshold = try c.decodeIfPresent(Double.self, forKey: .lowLightThreshold) ?? d.lowLightThreshold
        screenLightEnabled = try c.decodeIfPresent(Bool.self, forKey: .screenLightEnabled) ?? d.screenLightEnabled
        screenLightColor = try c.decodeIfPresent(ScreenLightColor.self, forKey: .screenLightColor) ?? d.screenLightColor
        cameraWatchdogSeconds = try c.decodeIfPresent(Double.self, forKey: .cameraWatchdogSeconds) ?? d.cameraWatchdogSeconds
        detectHands = try c.decodeIfPresent(Bool.self, forKey: .detectHands) ?? d.detectHands
        detectScreenFrames = try c.decodeIfPresent(Bool.self, forKey: .detectScreenFrames) ?? d.detectScreenFrames
        flashChallenge = try c.decodeIfPresent(Bool.self, forKey: .flashChallenge) ?? d.flashChallenge
        flashMinDelta = try c.decodeIfPresent(Double.self, forKey: .flashMinDelta) ?? d.flashMinDelta
    }

    public static func load(from url: URL = FaceLoginPaths.configFile) -> FaceLoginConfig {
        guard let data = try? Data(contentsOf: url),
              let cfg = try? JSONDecoder().decode(FaceLoginConfig.self, from: data) else {
            return FaceLoginConfig()
        }
        return cfg
    }
}

public struct PinHash: Codable, Equatable {
    public var salt: Data
    public var iterations: Int
    public var hash: Data
}

/// Registo secreto de um utilizador (só root).
public struct UserRecord: Codable {
    public var username: String
    public var fullName: String
    public var embedderID: String
    public var templates: [[Float]]
    public var matchThreshold: Float
    public var pin: PinHash?
    /// Palavra-passe cifrada com AES-GCM (chave mestra em /var/db/com.facelogin).
    public var sealedPassword: Data
    /// +1 ou -1: sinal do "yaw" do Vision quando o utilizador vira para a SUA esquerda.
    public var yawSignForUserLeft: Double
    public var failedPinAttempts: Int
    public var failedFaceAttempts: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(username: String, fullName: String, embedderID: String, templates: [[Float]], matchThreshold: Float,
                pin: PinHash?, sealedPassword: Data, yawSignForUserLeft: Double, failedPinAttempts: Int,
                failedFaceAttempts: Int, createdAt: Date, updatedAt: Date) {
        self.username = username; self.fullName = fullName; self.embedderID = embedderID
        self.templates = templates; self.matchThreshold = matchThreshold; self.pin = pin
        self.sealedPassword = sealedPassword; self.yawSignForUserLeft = yawSignForUserLeft
        self.failedPinAttempts = failedPinAttempts; self.failedFaceAttempts = failedFaceAttempts
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    public var publicInfo: PublicUserInfo {
        PublicUserInfo(username: username, fullName: fullName, hasPin: pin != nil,
                       yawSignForUserLeft: yawSignForUserLeft, embedderID: embedderID)
    }
}

/// Informação pública (sem segredos) usada pelo ecrã de login.
public struct PublicUserInfo: Codable, Equatable {
    public var username: String
    public var fullName: String
    public var hasPin: Bool
    public var yawSignForUserLeft: Double
    public var embedderID: String

    public var displayName: String { fullName.isEmpty ? username : "\(fullName) (\(username))" }
}

public enum PublicIndex {
    public static func load(from url: URL = FaceLoginPaths.publicIndex) -> [PublicUserInfo] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([PublicUserInfo].self, from: data)) ?? []
    }
}

/// Pedido de registo criado pela app e consumido pelo `faceloginctl enroll` (root).
public struct EnrollmentRequest: Codable {
    public var username: String
    public var fullName: String
    public var embedderID: String
    public var templates: [[Float]]
    public var matchThreshold: Float
    public var pin: String?
    public var password: String
    public var yawSignForUserLeft: Double
    /// true = acrescenta uma aparência (ex.: com óculos) ao registo existente, mantendo PIN e amostras.
    public var append: Bool?

    public init(username: String, fullName: String, embedderID: String, templates: [[Float]],
                matchThreshold: Float, pin: String?, password: String, yawSignForUserLeft: Double,
                append: Bool = false) {
        self.username = username; self.fullName = fullName; self.embedderID = embedderID
        self.templates = templates; self.matchThreshold = matchThreshold; self.pin = pin
        self.password = password; self.yawSignForUserLeft = yawSignForUserLeft
        self.append = append
    }
}

/// Chaves partilhadas no contexto de autorização entre os mecanismos do plugin.
public enum ContextKey {
    public static let method = "com.facelogin.method"         // face | pin | password
    public static let username = "com.facelogin.username"     // utilizador escolhido (pode ser vazio no modo rosto)
    public static let embeddings = "com.facelogin.embeddings" // JSON [[Float]]
    public static let embedder = "com.facelogin.embedder"     // identificador do modelo usado
    public static let pin = "com.facelogin.pin"
    public static let result = "com.facelogin.result"         // só no modo de teste
    public static let error = "com.facelogin.error"           // mensagem para a próxima tentativa (sticky)
    // Chaves standard do macOS (kAuthorizationEnvironmentUsername / Password)
    public static let systemUsername = "username"
    public static let systemPassword = "password"
}

public enum AuthMethod: String {
    case face, pin, password
}
