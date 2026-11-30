import Foundation

// MARK: - Erros

public struct LDAPError: Error, LocalizedError, Sendable {
    public let code: Int32
    public let message: String
    public let diagnostic: String?

    public init(code: Int32, message: String, diagnostic: String? = nil) {
        self.code = code
        self.message = message
        self.diagnostic = diagnostic
    }

    public var errorDescription: String? {
        var s = "[\(code)] \(message)"
        if let d = diagnostic, !d.isEmpty { s += " — \(d)" }
        return s
    }

    public static func notConnected() -> LDAPError {
        LDAPError(code: -1, message: "Não conectado")
    }
}

// MARK: - Configuração de conexão

public enum LDAPEncryption: String, Codable, CaseIterable, Sendable, Identifiable {
    case none, ldaps, startTLS
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .none: return "Sem criptografia"
        case .ldaps: return "LDAPS (SSL/TLS)"
        case .startTLS: return "StartTLS"
        }
    }
    public var defaultPort: Int { self == .ldaps ? 636 : 389 }
}

public enum LDAPAuthMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    case anonymous, simple
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .anonymous: return "Anônima"
        case .simple: return "Simples (Bind DN + senha)"
        }
    }
}

public struct LDAPConnectionConfig: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public var encryption: LDAPEncryption
    public var trustAllCertificates: Bool
    public var authMethod: LDAPAuthMethod
    public var bindDN: String
    public var savePassword: Bool
    /// Vazio = descobrir via namingContexts do Root DSE.
    public var baseDN: String
    public var timeoutSeconds: Int
    public var sizeLimit: Int
    public var pageSize: Int

    public init(
        id: UUID = UUID(), name: String = "Nova conexão", host: String = "localhost", port: Int = 389,
        encryption: LDAPEncryption = .none, trustAllCertificates: Bool = false,
        authMethod: LDAPAuthMethod = .simple, bindDN: String = "", savePassword: Bool = true,
        baseDN: String = "", timeoutSeconds: Int = 15, sizeLimit: Int = 1000, pageSize: Int = 500
    ) {
        self.id = id; self.name = name; self.host = host; self.port = port
        self.encryption = encryption; self.trustAllCertificates = trustAllCertificates
        self.authMethod = authMethod; self.bindDN = bindDN; self.savePassword = savePassword
        self.baseDN = baseDN; self.timeoutSeconds = timeoutSeconds
        self.sizeLimit = sizeLimit; self.pageSize = pageSize
    }

    public var url: String {
        let scheme = encryption == .ldaps ? "ldaps" : "ldap"
        let h = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(scheme)://\(h):\(port)"
    }
}

// MARK: - Entradas e atributos

public enum LDAPScope: Int32, CaseIterable, Sendable, Identifiable, Codable {
    case base = 0, oneLevel = 1, subtree = 2
    public var id: Int32 { rawValue }
    public var label: String {
        switch self {
        case .base: return "Objeto (base)"
        case .oneLevel: return "Um nível"
        case .subtree: return "Subárvore"
        }
    }
}

public struct LDAPAttribute: Hashable, Sendable, Identifiable {
    public var name: String
    public var values: [Data]
    public var id: String { name.lowercased() }

    public init(name: String, values: [Data]) {
        self.name = name
        self.values = values
    }

    public init(name: String, strings: [String]) {
        self.name = name
        self.values = strings.map { Data($0.utf8) }
    }

    public var stringValues: [String] { values.map { LDAPValue.displayString($0) } }
}

public struct LDAPEntry: Hashable, Sendable, Identifiable {
    public var dn: String
    public var attributes: [LDAPAttribute]
    public var id: String { dn }

    public init(dn: String, attributes: [LDAPAttribute]) {
        self.dn = dn
        self.attributes = attributes
    }

    public func attribute(_ name: String) -> LDAPAttribute? {
        let l = name.lowercased()
        return attributes.first { $0.name.lowercased() == l }
    }

    public func strings(_ name: String) -> [String] {
        attribute(name)?.values.compactMap { String(data: $0, encoding: .utf8) } ?? []
    }

    public func first(_ name: String) -> String? { strings(name).first }

    public var objectClasses: [String] { strings("objectClass") }
}

public struct LDAPSearchResult: Sendable {
    public var entries: [LDAPEntry]
    public var truncated: Bool
    public var referrals: [String]
}

public struct LDAPModification: Sendable, Hashable {
    public enum Operation: Sendable, Hashable { case add, delete, replace }
    public var operation: Operation
    public var attribute: String
    public var values: [Data]

    public init(_ operation: Operation, _ attribute: String, _ values: [Data]) {
        self.operation = operation
        self.attribute = attribute
        self.values = values
    }

    public init(_ operation: Operation, _ attribute: String, strings: [String]) {
        self.init(operation, attribute, strings.map { Data($0.utf8) })
    }
}

// MARK: - Utilidades de valor

public enum LDAPValue {
    /// Verdadeiro quando o valor é texto UTF-8 "imprimível".
    public static func isText(_ data: Data) -> Bool {
        guard let s = String(data: data, encoding: .utf8) else { return false }
        for scalar in s.unicodeScalars {
            if scalar.value < 0x20 && scalar != "\n" && scalar != "\r" && scalar != "\t" { return false }
            if scalar.value == 0x7F { return false }
        }
        return true
    }

    public static func displayString(_ data: Data, maxBinary: Int = 32) -> String {
        if isText(data), let s = String(data: data, encoding: .utf8) { return s }
        let hex = data.prefix(maxBinary).map { String(format: "%02X", $0) }.joined(separator: " ")
        return "Binário (\(data.count) bytes) \(hex)\(data.count > maxBinary ? " …" : "")"
    }
}
