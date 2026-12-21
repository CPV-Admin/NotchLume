import Foundation
import CommonCrypto
import Security

public enum PinHasher {
    public static let defaultIterations = 310_000

    public static func isValidFormat(_ pin: String) -> Bool {
        (4...8).contains(pin.count) && pin.allSatisfy { $0.isASCII && $0.isNumber }
    }

    public static func hash(pin: String, iterations: Int = defaultIterations) -> PinHash {
        let salt = randomBytes(16)
        return PinHash(salt: salt, iterations: iterations, hash: derive(pin: pin, salt: salt, iterations: iterations))
    }

    public static func verify(pin: String, against stored: PinHash) -> Bool {
        let candidate = derive(pin: pin, salt: stored.salt, iterations: stored.iterations)
        return constantTimeEquals(candidate, stored.hash)
    }

    static func derive(pin: String, salt: Data, iterations: Int) -> Data {
        let pinBytes = Array(pin.utf8).map { Int8(bitPattern: $0) }
        var out = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltPtr in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                 pinBytes, pinBytes.count,
                                 saltPtr.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                 UInt32(iterations), &out, out.count)
        }
        precondition(status == kCCSuccess, "PBKDF2 falhou")
        return Data(out)
    }

    public static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "Gerador aleatório falhou")
        return Data(bytes)
    }

    public static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }
}
