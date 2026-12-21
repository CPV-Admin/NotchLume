import CryptoKit
import Foundation

/// Criptografia da partilha (igual à do Android, ver ShareCore.kt).
/// ECDH P-256 efémero + segredo de emparelhamento (quando já existe) → HKDF-SHA256 → AES-256-GCM.
public enum ShareCrypto {
    public static func sha256(_ parts: Data...) -> Data {
        var h = SHA256()
        parts.forEach { h.update(data: $0) }
        return Data(h.finalize())
    }

    public static func hkdf(_ ikm: Data, salt: Data, info: String, length: Int) -> Data {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt,
                                         info: Data(info.utf8), outputByteCount: length)
        return key.withUnsafeBytes { Data($0) }
    }

    /// Chaves de sessão (cliente→servidor, servidor→cliente), código de emparelhamento e segredo a guardar.
    public struct Session: Equatable {
        public let clientKey: Data
        public let serverKey: Data
        public let code: String
        public let pairSecret: Data
    }

    public static func session(ecdh: Data, clientNonce: Data, serverNonce: Data, stored: Data?) -> Session {
        let salt = clientNonce + serverNonce
        let ikm = ecdh + (stored ?? Data())
        let keys = hkdf(ikm, salt: salt, info: "nlshare keys", length: 64)
        let codeBytes = hkdf(ecdh, salt: salt, info: "nlshare code", length: 4)
        let number = codeBytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        return Session(clientKey: keys.prefix(32), serverKey: Data(keys.suffix(32)),
                       code: String(format: "%06d", number),
                       pairSecret: hkdf(ecdh, salt: salt, info: "nlshare pair", length: 32))
    }

    /// Nonce = 4 zeros + contador de 8 bytes (cada direção tem a sua chave, nunca se repete).
    static func nonce(_ counter: UInt64) -> AES.GCM.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        return try! AES.GCM.Nonce(data: bytes)
    }

    public static func seal(_ plain: Data, key: Data, counter: UInt64) throws -> Data {
        let box = try AES.GCM.seal(plain, using: SymmetricKey(data: key), nonce: nonce(counter))
        return box.ciphertext + box.tag
    }

    public static func open(_ sealed: Data, key: Data, counter: UInt64) throws -> Data {
        guard sealed.count >= 16 else { throw ShareError.protocolError("frame curto") }
        let box = try AES.GCM.SealedBox(nonce: nonce(counter), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        return try AES.GCM.open(box, using: SymmetricKey(data: key))
    }

    public static func random(_ count: Int) -> Data {
        var rng = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &rng) })
    }
}

public enum ShareError: Error, LocalizedError {
    case closed
    case protocolError(String)
    case declined
    case cancelled
    case timeout

    public var errorDescription: String? {
        switch self {
        case .closed: return "A ligação fechou"
        case .protocolError(let m): return "Erro no protocolo: \(m)"
        case .declined: return "Recusado no outro dispositivo"
        case .cancelled: return "Cancelado"
        case .timeout: return "Sem resposta"
        }
    }
}
