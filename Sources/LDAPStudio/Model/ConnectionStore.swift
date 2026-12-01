import Foundation
import LDAPKit
import Observation
import Security

/// Persistência das conexões (JSON em Application Support) e senhas (Keychain).
@Observable @MainActor
final class ConnectionStore {
    private(set) var connections: [LDAPConnectionConfig] = []

    private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LDAPStudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("connections.json")
    }()

    init() { load() }

    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([LDAPConnectionConfig].self, from: data) else { return }
        connections = list
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(connections) { try? data.write(to: fileURL, options: .atomic) }
    }

    func savedPasswordAsync(for id: UUID) async -> String? {
        let account = id.uuidString
        return await Task.detached { Keychain.get(account: account) }.value
    }

    /// Senha do arquivo PKCS#12 do certificado de cliente (conta "<uuid>.p12" no Keychain).
    func setPKCS12Password(_ password: String?, for id: UUID, keep: Bool) {
        let account = id.uuidString + ".p12"
        if let password {
            Task.detached { Keychain.set(password, account: account) }
        } else if !keep {
            Task.detached { Keychain.delete(account: account) }
        }
    }

    func upsert(_ config: LDAPConnectionConfig, password: String?) {
        if let i = connections.firstIndex(where: { $0.id == config.id }) {
            connections[i] = config
        } else {
            connections.append(config)
        }
        let account = config.id.uuidString
        if config.savePassword, config.needsPassword, let password {
            Task.detached { Keychain.set(password, account: account) }
        } else if !config.savePassword || !config.needsPassword {
            Task.detached { Keychain.delete(account: account) }
        }
        save()
    }

    func remove(_ id: UUID) {
        connections.removeAll { $0.id == id }
        let account = id.uuidString
        Task.detached {
            Keychain.delete(account: account)
            Keychain.delete(account: account + ".p12")
        }
        save()
    }

    /// Duplica e devolve o id da cópia.
    @discardableResult
    func duplicate(_ id: UUID) -> UUID? {
        guard var c = connections.first(where: { $0.id == id }) else { return nil }
        c.id = UUID()
        c.name += " (cópia)"
        upsert(c, password: nil)
        let copy = c
        Task {
            if let pw = await savedPasswordAsync(for: id) { upsert(copy, password: pw) }
        }
        return c.id
    }

    func move(from: IndexSet, to: Int) {
        connections.move(fromOffsets: from, toOffset: to)
        save()
    }

    func savedPassword(for id: UUID) -> String? { Keychain.get(account: id.uuidString) }
}

enum Keychain {
    static let service = "LDAPStudio"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func set(_ value: String, account: String) {
        let data = Data(value.utf8)
        let q = query(account)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func get(account: String) -> String? {
        if case .found(let v) = read(account: account) { return v }
        return nil
    }

    enum ReadResult: Sendable {
        case found(String)
        case notFound
        case failed(OSStatus)
    }

    /// Leitura com o status do Keychain (distingue "não salvo" de "acesso negado").
    static func read(account: String) -> ReadResult {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        switch st {
        case errSecSuccess:
            guard let d = out as? Data, let s = String(data: d, encoding: .utf8) else { return .failed(errSecDecode) }
            return .found(s)
        case errSecItemNotFound:
            return .notFound
        default:
            return .failed(st)
        }
    }

    static func describe(_ status: OSStatus) -> String {
        let msg = (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
        return "\(msg) (\(status))"
    }

    static func delete(account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
