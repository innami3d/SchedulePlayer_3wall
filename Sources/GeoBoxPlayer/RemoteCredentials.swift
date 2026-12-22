import Foundation
import Security

// Keep the address and key together so changing the form cannot redirect a saved key.
struct RemoteCredentials: Codable, Equatable, Sendable {
    let url: URL
    let key: String
}

actor RemoteVault {
    private let service: String
    init(service: String = "jp.namipi.SchedulePlayerDev.WebRemote") {
        self.service = service
    }
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "player"]
    }
    struct Failure: Error { let status: OSStatus }

    func read() throws -> RemoteCredentials? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return try JSONDecoder().decode(RemoteCredentials.self, from: data)
    }

    func save(_ credentials: RemoteCredentials) throws {
        let values = [kSecValueData as String: try JSONEncoder().encode(credentials)]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var fields = query
            fields[kSecValueData as String] = values[kSecValueData as String]
            fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(fields as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
