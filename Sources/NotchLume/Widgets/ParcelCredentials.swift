import Foundation
import Security

/// Credencial exclusiva da edição pública, sem importação das preferências de outras edições.
actor ParcelCredentials {
    private enum CredentialError: Error { case invalidKey }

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
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = item as? Data, let key = String(data: data, encoding: .utf8),
              let value = Self.normalize(key) else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }

    func store(_ key: String?) throws {
        guard let key else {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
            return
        }
        guard let value = Self.normalize(key) else { throw CredentialError.invalidKey }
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
