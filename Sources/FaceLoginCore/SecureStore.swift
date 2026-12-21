import Foundation
import CryptoKit
import OpenDirectory

public enum SecureStoreError: LocalizedError {
    case notRoot, keyMissing, decryptFailed, io(String)
    public var errorDescription: String? {
        switch self {
        case .notRoot: return "Esta operação tem de correr como root (sudo)."
        case .keyMissing: return "Chave mestra em falta. Corre 'faceloginctl setup'."
        case .decryptFailed: return "Não foi possível decifrar a palavra-passe guardada."
        case .io(let why): return why
        }
    }
}

/// Acesso aos registos secretos. Só funciona como root.
public final class SecureStore {
    private let fm = FileManager.default
    public init() {}

    public static var isRoot: Bool { geteuid() == 0 }

    public func prepareDirectories() throws {
        guard Self.isRoot else { throw SecureStoreError.notRoot }
        try makeDir(FaceLoginPaths.base, mode: 0o755)
        try makeDir(FaceLoginPaths.secureDir, mode: 0o700)
        try makeDir(FaceLoginPaths.usersDir, mode: 0o700)
        try makeDir(FaceLoginPaths.publicDir, mode: 0o755)
        try makeDir(FaceLoginPaths.backupDir, mode: 0o700)
        try makeDir(FaceLoginPaths.binDir, mode: 0o755)
        try makeDir(FaceLoginPaths.keyDir, mode: 0o700)
        if !fm.fileExists(atPath: FaceLoginPaths.masterKey.path) {
            try writeSecure(PinHasher.randomBytes(32), to: FaceLoginPaths.masterKey)
        }
        if !fm.fileExists(atPath: FaceLoginPaths.configFile.path) {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(FaceLoginConfig()).write(to: FaceLoginPaths.configFile)
            try fm.setAttributes([.posixPermissions: 0o644, .ownerAccountID: 0, .groupOwnerAccountID: 0],
                                 ofItemAtPath: FaceLoginPaths.configFile.path)
        }
        if !fm.fileExists(atPath: FaceLoginPaths.publicIndex.path) { try rebuildPublicIndex() }
    }

    private func makeDir(_ url: URL, mode: Int) throws {
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try fm.setAttributes([.posixPermissions: mode, .ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: url.path)
    }

    private func writeSecure(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o600, .ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: url.path)
    }

    // MARK: Registos

    public func loadRecord(_ username: String) throws -> UserRecord? {
        let url = FaceLoginPaths.record(for: username)
        guard fm.fileExists(atPath: url.path) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try dec.decode(UserRecord.self, from: Data(contentsOf: url))
    }

    public func saveRecord(_ record: UserRecord) throws {
        guard Self.isRoot else { throw SecureStoreError.notRoot }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try writeSecure(try enc.encode(record), to: FaceLoginPaths.record(for: record.username))
    }

    public func deleteRecord(_ username: String) throws {
        guard Self.isRoot else { throw SecureStoreError.notRoot }
        let url = FaceLoginPaths.record(for: username)
        if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        try rebuildPublicIndex()
    }

    public func allRecords() -> [UserRecord] {
        guard let files = try? fm.contentsOfDirectory(at: FaceLoginPaths.usersDir, includingPropertiesForKeys: nil) else {
            return []
        }
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? loadRecord($0.deletingPathExtension().lastPathComponent) }
            .sorted { $0.username < $1.username }
    }

    public func rebuildPublicIndex() throws {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(allRecords().map(\.publicInfo))
        try data.write(to: FaceLoginPaths.publicIndex, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o644, .ownerAccountID: 0, .groupOwnerAccountID: 0],
                             ofItemAtPath: FaceLoginPaths.publicIndex.path)
    }

    // MARK: Palavra-passe cifrada

    private func masterKey() throws -> SymmetricKey {
        guard let data = try? Data(contentsOf: FaceLoginPaths.masterKey), data.count == 32 else {
            throw SecureStoreError.keyMissing
        }
        return SymmetricKey(data: data)
    }

    public func seal(password: String, username: String) throws -> Data {
        let box = try AES.GCM.seal(Data(password.utf8), using: masterKey(),
                                   authenticating: Data(username.utf8))
        guard let combined = box.combined else { throw SecureStoreError.io("Falha a cifrar") }
        return combined
    }

    public func unseal(_ data: Data, username: String) throws -> String {
        do {
            let box = try AES.GCM.SealedBox(combined: data)
            let plain = try AES.GCM.open(box, using: masterKey(), authenticating: Data(username.utf8))
            guard let s = String(data: plain, encoding: .utf8) else { throw SecureStoreError.decryptFailed }
            return s
        } catch let e as SecureStoreError {
            throw e
        } catch {
            throw SecureStoreError.decryptFailed
        }
    }
}

/// Verificação de palavra-passe e dados de conta via OpenDirectory.
public enum AccountDirectory {
    private static func record(_ username: String) throws -> ODRecord {
        let node = try ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeAuthentication))
        return try node.record(withRecordType: kODRecordTypeUsers, name: username, attributes: nil)
    }

    public static func verifyPassword(username: String, password: String) -> Bool {
        guard let rec = try? record(username) else { return false }
        return (try? rec.verifyPassword(password)) != nil
    }

    public static func fullName(_ username: String) -> String? {
        guard let rec = try? record(username),
              let values = try? rec.values(forAttribute: kODAttributeTypeFullName) else { return nil }
        return values.first as? String
    }

    public static func exists(_ username: String) -> Bool { (try? record(username)) != nil }
}
