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
    case anonymous, simple, sasl
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .anonymous: return "Anônima"
        case .simple: return "Simples (Bind DN + senha)"
        case .sasl: return "SASL (Kerberos, DIGEST-MD5, …)"
        }
    }
}

/// Origem do certificado de cliente TLS (autenticação mútua / SASL EXTERNAL).
public enum ClientCertificateSource: String, Codable, CaseIterable, Sendable, Identifiable {
    case none, keychain, pkcs12
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .none: return "Nenhum"
        case .keychain: return "Identidade do Keychain"
        case .pkcs12: return "Arquivo PKCS#12 (.p12)"
        }
    }
}

/// Mecanismos SASL disponíveis no Cyrus SASL do macOS (/usr/lib/sasl2).
public enum SASLMechanism: String, CaseIterable, Sendable, Identifiable {
    case gssapi = "GSSAPI"
    case gssSpnego = "GSS-SPNEGO"
    case digestMD5 = "DIGEST-MD5"
    case cramMD5 = "CRAM-MD5"
    case plain = "PLAIN"
    case ntlm = "NTLM"
    case external = "EXTERNAL"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .gssapi: return "GSSAPI (Kerberos)"
        case .gssSpnego: return "GSS-SPNEGO (Kerberos/AD)"
        case .digestMD5: return "DIGEST-MD5"
        case .cramMD5: return "CRAM-MD5"
        case .plain: return "PLAIN"
        case .ntlm: return "NTLM"
        case .external: return "EXTERNAL (certificado de cliente TLS)"
        }
    }

    /// Mecanismos Kerberos usam o ticket do cache de credenciais em vez de senha.
    public var usesKerberos: Bool { self == .gssapi || self == .gssSpnego }
    public var needsPassword: Bool { !usesKerberos && self != .external }
    /// EXTERNAL autentica pela identidade da camada TLS (certificado de cliente).
    public var usesClientCertificate: Bool { self == .external }
    public var usesRealm: Bool { self == .digestMD5 || self == .ntlm }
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

    // SASL
    /// Nome do mecanismo (ex.: "GSSAPI"); aceita mecanismos fora de `SASLMechanism`.
    public var saslMechanism: String
    /// Identidade de autenticação (authcid), ex.: "joao" — não usada pelo GSSAPI.
    public var saslUser: String
    public var saslRealm: String
    /// Identidade de autorização opcional (proxy), ex.: "dn:uid=outro,ou=People,…".
    public var saslAuthzID: String
    /// Propriedades de segurança SASL (LDAP_OPT_X_SASL_SECPROPS), ex.: "minssf=56".
    public var saslSecProps: String
    /// Não canonicalizar o host via DNS reverso (LDAP_OPT_X_SASL_NOCANON).
    public var saslNoCanonicalize: Bool
    /// Principal usado para obter ticket Kerberos com senha (ex.: joao@EXEMPLO.COM).
    public var kerberosPrincipal: String

    // Certificado de cliente TLS
    public var clientCertSource: ClientCertificateSource
    /// Referência persistente da identidade no Keychain (origem .keychain).
    public var clientCertRef: Data?
    /// Descrição exibida (subject do certificado).
    public var clientCertLabel: String
    /// Caminho do arquivo .p12 (origem .pkcs12); a senha do arquivo fica no Keychain.
    public var clientCertPath: String

    // Validação do certificado do servidor
    /// CA(s) confiáveis desta conexão, em PEM. Vazio = confiança do macOS.
    public var serverCAPEM: String
    /// Confiar apenas nas CAs desta conexão (ignora as raízes do sistema).
    public var serverCAOnly: Bool
    /// Modo escolhido explicitamente (nil = derivado de trustAllCertificates/serverCAPEM).
    public var serverTrust: ServerTrustMode?

    // Referrals
    /// O que fazer com referrals (continuações de busca e respostas "Referral").
    public var referralHandling: ReferralHandling = .manual
    /// Enviar o controle ManageDsaIT: objetos de referral aparecem e são editados como entradas comuns.
    public var manageDsaIT: Bool = false

    public init(
        id: UUID = UUID(), name: String = "Nova conexão", host: String = "localhost", port: Int = 389,
        encryption: LDAPEncryption = .none, trustAllCertificates: Bool = false,
        authMethod: LDAPAuthMethod = .simple, bindDN: String = "", savePassword: Bool = true,
        baseDN: String = "", timeoutSeconds: Int = 15, sizeLimit: Int = 1000, pageSize: Int = 500,
        saslMechanism: String = SASLMechanism.gssapi.rawValue, saslUser: String = "", saslRealm: String = "",
        saslAuthzID: String = "", saslSecProps: String = "", saslNoCanonicalize: Bool = false,
        kerberosPrincipal: String = "",
        clientCertSource: ClientCertificateSource = .none, clientCertRef: Data? = nil,
        clientCertLabel: String = "", clientCertPath: String = "",
        serverCAPEM: String = "", serverCAOnly: Bool = false
    ) {
        self.id = id; self.name = name; self.host = host; self.port = port
        self.encryption = encryption; self.trustAllCertificates = trustAllCertificates
        self.authMethod = authMethod; self.bindDN = bindDN; self.savePassword = savePassword
        self.baseDN = baseDN; self.timeoutSeconds = timeoutSeconds
        self.sizeLimit = sizeLimit; self.pageSize = pageSize
        self.saslMechanism = saslMechanism; self.saslUser = saslUser; self.saslRealm = saslRealm
        self.saslAuthzID = saslAuthzID; self.saslSecProps = saslSecProps
        self.saslNoCanonicalize = saslNoCanonicalize; self.kerberosPrincipal = kerberosPrincipal
        self.clientCertSource = clientCertSource; self.clientCertRef = clientCertRef
        self.clientCertLabel = clientCertLabel; self.clientCertPath = clientCertPath
        self.serverCAPEM = serverCAPEM; self.serverCAOnly = serverCAOnly
    }

    /// Decodificação tolerante: arquivos de versões anteriores não têm os campos SASL.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LDAPConnectionConfig()
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? d.host
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? d.port
        encryption = try c.decodeIfPresent(LDAPEncryption.self, forKey: .encryption) ?? d.encryption
        trustAllCertificates = try c.decodeIfPresent(Bool.self, forKey: .trustAllCertificates) ?? false
        authMethod = try c.decodeIfPresent(LDAPAuthMethod.self, forKey: .authMethod) ?? d.authMethod
        bindDN = try c.decodeIfPresent(String.self, forKey: .bindDN) ?? ""
        savePassword = try c.decodeIfPresent(Bool.self, forKey: .savePassword) ?? d.savePassword
        baseDN = try c.decodeIfPresent(String.self, forKey: .baseDN) ?? ""
        timeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .timeoutSeconds) ?? d.timeoutSeconds
        sizeLimit = try c.decodeIfPresent(Int.self, forKey: .sizeLimit) ?? d.sizeLimit
        pageSize = try c.decodeIfPresent(Int.self, forKey: .pageSize) ?? d.pageSize
        saslMechanism = try c.decodeIfPresent(String.self, forKey: .saslMechanism) ?? d.saslMechanism
        saslUser = try c.decodeIfPresent(String.self, forKey: .saslUser) ?? ""
        saslRealm = try c.decodeIfPresent(String.self, forKey: .saslRealm) ?? ""
        saslAuthzID = try c.decodeIfPresent(String.self, forKey: .saslAuthzID) ?? ""
        saslSecProps = try c.decodeIfPresent(String.self, forKey: .saslSecProps) ?? ""
        saslNoCanonicalize = try c.decodeIfPresent(Bool.self, forKey: .saslNoCanonicalize) ?? false
        kerberosPrincipal = try c.decodeIfPresent(String.self, forKey: .kerberosPrincipal) ?? ""
        clientCertSource = try c.decodeIfPresent(ClientCertificateSource.self, forKey: .clientCertSource) ?? .none
        clientCertRef = try c.decodeIfPresent(Data.self, forKey: .clientCertRef)
        clientCertLabel = try c.decodeIfPresent(String.self, forKey: .clientCertLabel) ?? ""
        clientCertPath = try c.decodeIfPresent(String.self, forKey: .clientCertPath) ?? ""
        serverCAPEM = try c.decodeIfPresent(String.self, forKey: .serverCAPEM) ?? ""
        serverCAOnly = try c.decodeIfPresent(Bool.self, forKey: .serverCAOnly) ?? false
        serverTrust = try c.decodeIfPresent(ServerTrustMode.self, forKey: .serverTrust)
        referralHandling = try c.decodeIfPresent(ReferralHandling.self, forKey: .referralHandling) ?? .manual
        manageDsaIT = try c.decodeIfPresent(Bool.self, forKey: .manageDsaIT) ?? false
    }

    public var url: String {
        let scheme = encryption == .ldaps ? "ldaps" : "ldap"
        let h = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(scheme)://\(h):\(port)"
    }

    public var mechanism: SASLMechanism? { SASLMechanism(rawValue: saslMechanism.uppercased()) }

    /// A conexão precisa de uma senha (do Keychain ou digitada)?
    public var needsPassword: Bool {
        switch authMethod {
        case .anonymous: return false
        case .simple: return true
        case .sasl: return mechanism?.needsPassword ?? true
        }
    }

    public var usesKerberos: Bool { authMethod == .sasl && (mechanism?.usesKerberos ?? false) }

    public var usesClientCertificate: Bool { encryption != .none && clientCertSource != .none }

    /// Modo de validação do servidor derivado das opções (compatível com trustAllCertificates).
    public var serverTrustMode: ServerTrustMode {
        get {
            if let m = serverTrust { return m }
            if trustAllCertificates { return .none }
            return serverCAPEM.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .system : .customCA
        }
        set {
            serverTrust = newValue
            trustAllCertificates = newValue == .none
        }
    }
    public var isExternal: Bool { authMethod == .sasl && mechanism == .external }

    /// Descrição curta da identidade usada no bind.
    public var identityDescription: String {
        switch authMethod {
        case .anonymous: return "anônimo"
        case .simple: return bindDN
        case .sasl:
            if usesKerberos { return kerberosPrincipal.isEmpty ? "ticket Kerberos (\(saslMechanism))" : "\(kerberosPrincipal) (\(saslMechanism))" }
            if isExternal { return "certificado \(clientCertLabel.isEmpty ? "de cliente" : clientCertLabel) (EXTERNAL)" }
            return "\(saslUser)\(saslRealm.isEmpty ? "" : "@\(saslRealm)") (\(saslMechanism))"
        }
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
    /// Continuações de busca (search references): partes da árvore em outros servidores.
    public var referrals: [String]
    /// A busca inteira foi desviada (resultado 10, Referral): a base está em outro servidor.
    public var referral: [String] = []
    /// Resultados obtidos seguindo referrals automaticamente.
    public var followed: [FollowedReferral] = []
    /// Resposta do controle de ordenação (nil = o servidor não respondeu, ex.: sem suporte).
    public var sort: SortResponse?
    /// O servidor não ordenou e o app ordenou os resultados.
    public var sortedLocally = false
    /// Resposta do controle VLV (posição e total).
    public var vlv: VLVResponse?
    /// A busca parou no limite de tempo.
    public var timeLimitExceeded = false

    public init(entries: [LDAPEntry], truncated: Bool, referrals: [String], referral: [String] = []) {
        self.entries = entries; self.truncated = truncated; self.referrals = referrals; self.referral = referral
    }
}

/// Controle LDAP enviado com a requisição (RFC 4511 §4.1.11).
public struct RequestControl: Sendable, Hashable {
    public var oid: String
    public var value: Data?
    public var critical: Bool
    public init(oid: String, value: Data? = nil, critical: Bool = false) {
        self.oid = oid; self.value = value; self.critical = critical
    }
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
