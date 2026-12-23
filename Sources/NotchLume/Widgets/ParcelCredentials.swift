import Foundation
import NotchLumeFace
import Security

/// Credencial exclusiva da edição pública, sem importação das preferências de outras edições.
/// Quem a guarda é o cofre (ver `Vault`), para não se perder quando a app é atualizada.
actor ParcelCredentials {
    private enum CredentialError: Error { case invalidKey }
    private static let name = "17track"
    private static let label = "NotchLume – chave do 17TRACK"

    /// Registo feito pela própria app: era o único até à 1.1.2 e continua a servir nas compilações sem cofre.
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.notchlume.public.17track",
         kSecAttrAccount as String: "17TRACK"]
    }

    nonisolated static func normalize(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains("://"), value.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return value
    }

    func read() throws -> String? {
        guard Vault.isAvailable else { return try readOwn() }
        let (data, status) = Vault.read(Self.name)
        if status != errSecItemNotFound {
            try check(status)
            return try Self.decode(data)
        }
        // Guardada por uma versão anterior: passa para o cofre. O macOS pode pedir autorização, pela última vez.
        guard let value = try readOwn() else { return nil }
        if Vault.save(Self.name, Data(value.utf8), label: Self.label) == errSecSuccess { try? deleteOwn() }
        return value
    }

    func store(_ key: String?) throws {
        guard let key else {
            if Vault.isAvailable { try check(Vault.remove(Self.name)) }
            return try deleteOwn()
        }
        guard let value = Self.normalize(key) else { throw CredentialError.invalidKey }
        guard Vault.isAvailable else { return try storeOwn(value) }
        try check(Vault.save(Self.name, Data(value.utf8), label: Self.label))
        try? deleteOwn()
    }

    private static func decode(_ data: Data?) throws -> String {
        guard let data, let key = String(data: data, encoding: .utf8),
              let value = normalize(key) else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }

    // MARK: Registo da própria app

    private func readOwn() throws -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return try Self.decode(item as? Data)
    }

    private func deleteOwn() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func storeOwn(_ value: String) throws {
        let attributes = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = Data(value.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            try check(SecItemAdd(item as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}
