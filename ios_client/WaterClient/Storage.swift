import Foundation
import Security

final class KeychainStore {
    private let service: String
    init(service: String = "xin.uyxy.minimal-water") { self.service = service }
    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }
    func read(_ key: String) throws -> Data? {
        var request = query(key)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw ClientError.storage("Keychain 读取失败：\(status)")
        }
        return data
    }
    func write(_ data: Data, key: String) throws {
        let values: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query(key) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var request = query(key)
            values.forEach { request[$0.key] = $0.value }
            let added = SecItemAdd(request as CFDictionary, nil)
            guard added == errSecSuccess else { throw ClientError.storage("Keychain 保存失败：\(added)") }
        } else if status != errSecSuccess { throw ClientError.storage("Keychain 更新失败：\(status)") }
    }
    func delete(_ key: String) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ClientError.storage("Keychain 删除失败：\(status)")
        }
    }
}

struct FileTransactionStore: TransactionStorage {
    let url: URL
    init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("water-transaction.json")
    }
    func load() throws -> PendingTransaction? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(PendingTransaction.self, from: Data(contentsOf: url))
    }
    func save(_ transaction: PendingTransaction) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(transaction)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func clear() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
