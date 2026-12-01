import Foundation

/// Particularidades do Active Directory (e de servidores compatíveis, como o Samba AD).
public enum ActiveDirectory {
    // MARK: Detecção

    public static let capabilityAD = "1.2.840.113556.1.4.800"          // LDAP_CAP_ACTIVE_DIRECTORY_OID
    public static let treeDeleteControl = "1.2.840.113556.1.4.805"     // LDAP_SERVER_TREE_DELETE_OID

    public struct ServerInfo: Sendable, Equatable {
        public var dnsHostName: String?
        public var defaultNamingContext: String?
        public var configurationNamingContext: String?
        public var schemaNamingContext: String?
        public var rootDomainNamingContext: String?
        public var domainFunctionality: String?
        public var forestFunctionality: String?
        public var isGlobalCatalog: Bool
        public var supportsTreeDelete: Bool
    }

    public static func isActiveDirectory(_ rootDSE: LDAPEntry?) -> Bool {
        guard let r = rootDSE else { return false }
        return r.strings("supportedCapabilities").contains(capabilityAD)
    }

    public static func info(_ r: LDAPEntry) -> ServerInfo {
        func level(_ s: String?) -> String? { s.flatMap(Int.init).map(functionalLevel) }
        return ServerInfo(dnsHostName: r.first("dnsHostName"), defaultNamingContext: r.first("defaultNamingContext"),
                          configurationNamingContext: r.first("configurationNamingContext"),
                          schemaNamingContext: r.first("schemaNamingContext"),
                          rootDomainNamingContext: r.first("rootDomainNamingContext"),
                          domainFunctionality: level(r.first("domainFunctionality")),
                          forestFunctionality: level(r.first("forestFunctionality")),
                          isGlobalCatalog: r.first("isGlobalCatalogReady")?.uppercased() == "TRUE",
                          supportsTreeDelete: r.strings("supportedControl").contains(treeDeleteControl))
    }

    static func functionalLevel(_ n: Int) -> String {
        ["Windows 2000", "Windows Server 2003 (interim)", "Windows Server 2003", "Windows Server 2008",
         "Windows Server 2008 R2", "Windows Server 2012", "Windows Server 2012 R2", "Windows Server 2016",
         "Windows Server 2016", "Windows Server 2016", "Windows Server 2025"][safe: n] ?? "nível \(n)"
    }

    /// Bases a mostrar na árvore: o contexto padrão do domínio primeiro.
    public static func orderedBases(_ r: LDAPEntry) -> [String] {
        var bases = r.strings("namingContexts")
        if let d = r.first("defaultNamingContext") {
            bases.removeAll { $0.caseInsensitiveCompare(d) == .orderedSame }
            bases.insert(d, at: 0)
        }
        return bases
    }

    // MARK: Valores

    /// objectGUID: os três primeiros campos vêm em little-endian.
    public static func guid(_ d: Data) -> String? {
        guard d.count == 16 else { return nil }
        let b = [UInt8](d)
        func hex(_ r: [UInt8]) -> String { r.map { String(format: "%02x", $0) }.joined() }
        return "\(hex(b[0..<4].reversed()))-\(hex(b[4..<6].reversed()))-\(hex(b[6..<8].reversed()))-\(hex(Array(b[8..<10])))-\(hex(Array(b[10..<16])))"
    }

    /// GUID em texto → bytes no formato do AD (para filtros como (objectGUID=\xx\xx…)).
    public static func guidData(_ s: String) -> Data? {
        let hex = s.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
        guard hex.count == 32 else { return nil }
        var bytes: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let v = UInt8(hex[i..<j], radix: 16) else { return nil }
            bytes.append(v); i = j
        }
        let reordered = Array(bytes[0..<4].reversed()) + Array(bytes[4..<6].reversed()) + Array(bytes[6..<8].reversed()) + Array(bytes[8...])
        return Data(reordered)
    }

    /// Escapa bytes para um filtro LDAP (RFC 4515).
    public static func filterEscape(_ d: Data) -> String { d.map { String(format: "\\%02x", $0) }.joined() }

    /// objectSid binário → S-1-5-21-…
    public static func sid(_ d: Data) -> String? {
        let b = [UInt8](d)
        guard b.count >= 8, b[0] == 1 else { return nil }
        let count = Int(b[1])
        guard b.count == 8 + count * 4 else { return nil }
        var authority: UInt64 = 0
        for i in 2..<8 { authority = (authority << 8) | UInt64(b[i]) }
        var parts = ["S", "1", String(authority)]
        for i in 0..<count {
            let o = 8 + i * 4
            let v = UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
            parts.append(String(v))
        }
        return parts.joined(separator: "-")
    }

    /// FILETIME (intervalos de 100 ns desde 1601-01-01 UTC). nil para 0 e "nunca".
    public static func fileTime(_ s: String) -> Date? {
        guard let v = Int64(s), v > 0, v != Int64.max else { return nil }
        return Date(timeIntervalSince1970: Double(v) / 10_000_000 - 11_644_473_600)
    }

    public static let fileTimeAttributes: Set<String> = [
        "pwdlastset", "lastlogon", "lastlogontimestamp", "lastlogoff", "accountexpires", "badpasswordtime",
        "lockouttime", "ms-ds-user-password-expiry-time-computed", "msds-userpasswordexpirytimecomputed",
        "msds-lastsuccessfulinteractivelogontime", "msds-lastfailedinteractivelogontime", "creationtime",
    ]

    public static let uacFlags: [(Int, String)] = [
        (0x0001, "SCRIPT"), (0x0002, "ACCOUNTDISABLE"), (0x0008, "HOMEDIR_REQUIRED"), (0x0010, "LOCKOUT"),
        (0x0020, "PASSWD_NOTREQD"), (0x0040, "PASSWD_CANT_CHANGE"), (0x0080, "ENCRYPTED_TEXT_PWD_ALLOWED"),
        (0x0100, "TEMP_DUPLICATE_ACCOUNT"), (0x0200, "NORMAL_ACCOUNT"), (0x0800, "INTERDOMAIN_TRUST_ACCOUNT"),
        (0x1000, "WORKSTATION_TRUST_ACCOUNT"), (0x2000, "SERVER_TRUST_ACCOUNT"), (0x10000, "DONT_EXPIRE_PASSWORD"),
        (0x20000, "MNS_LOGON_ACCOUNT"), (0x40000, "SMARTCARD_REQUIRED"), (0x80000, "TRUSTED_FOR_DELEGATION"),
        (0x100000, "NOT_DELEGATED"), (0x200000, "USE_DES_KEY_ONLY"), (0x400000, "DONT_REQ_PREAUTH"),
        (0x800000, "PASSWORD_EXPIRED"), (0x1000000, "TRUSTED_TO_AUTH_FOR_DELEGATION"), (0x4000000, "PARTIAL_SECRETS_ACCOUNT"),
    ]

    public static func uacDescription(_ v: Int) -> String {
        let names = uacFlags.filter { v & $0.0 != 0 }.map(\.1)
        return names.isEmpty ? "\(v)" : "\(v) — " + names.joined(separator: " | ")
    }

    public static func groupTypeDescription(_ v: Int) -> String {
        let u = UInt32(bitPattern: Int32(truncatingIfNeeded: v))
        let security = u & 0x8000_0000 != 0
        let scope: String
        switch u & 0xF {
        case 0x2: scope = "global"
        case 0x4: scope = "local do domínio"
        case 0x8: scope = "universal"
        case 0x1: scope = "sistema (builtin)"
        default: scope = "?"
        }
        return "\(v) — grupo de \(security ? "segurança" : "distribuição"), escopo \(scope)"
    }

    public static func sAMAccountTypeDescription(_ v: Int) -> String {
        let names: [Int: String] = [0x30000000: "usuário", 0x30000001: "conta de máquina", 0x30000002: "trust",
                                    0x10000000: "grupo de segurança", 0x10000001: "grupo de distribuição",
                                    0x20000000: "alias de segurança", 0x20000001: "alias de distribuição"]
        return names[v].map { "\(v) — \($0)" } ?? "\(v)"
    }

    /// Texto amigável para um valor de atributo do AD (nil = mostrar como está).
    public static func describe(attribute: String, value: Data) -> String? {
        let a = attribute.lowercased()
        switch a {
        case "objectguid", "msexchmailboxguid", "msds-consistencyguid":
            return guid(value)
        case "objectsid", "securityidentifier", "sidhistory", "tokengroups", "tokengroupsglobalanduniversal":
            return sid(value)
        default: break
        }
        guard let s = String(data: value, encoding: .utf8) else { return nil }
        if fileTimeAttributes.contains(a) {
            if s == "0" { return a == "pwdlastset" ? "0 — troca obrigatória no próximo logon" : "0 — nunca" }
            if s == String(Int64.max) { return "\(s) — nunca expira" }
            if let d = fileTime(s) { return "\(s) — \(d.formatted(date: .abbreviated, time: .standard))" }
            return nil
        }
        guard let n = Int(s) else { return nil }
        switch a {
        case "useraccountcontrol", "msds-user-account-control-computed": return uacDescription(n)
        case "grouptype": return groupTypeDescription(n)
        case "samaccounttype": return sAMAccountTypeDescription(n)
        default: return nil
        }
    }

    // MARK: Contas

    public static let accountDisabled = 0x0002
    public static let dontExpirePassword = 0x10000

    /// Valor de unicodePwd: a senha entre aspas, em UTF-16LE.
    public static func unicodePwd(_ password: String) -> Data {
        Data(("\"" + password + "\"").utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
    }

    public struct AccountState: Sendable, Equatable {
        public var userAccountControl: Int
        public var lockoutTime: String?
        public var pwdLastSet: String?
        public var isDisabled: Bool { userAccountControl & ActiveDirectory.accountDisabled != 0 }
        public var isLocked: Bool { (lockoutTime.flatMap(Int64.init) ?? 0) > 0 }
        public var mustChangePassword: Bool { pwdLastSet == "0" }
    }

    public static func accountState(_ e: LDAPEntry) -> AccountState? {
        guard let uac = e.first("userAccountControl").flatMap(Int.init) else { return nil }
        return AccountState(userAccountControl: uac, lockoutTime: e.first("lockoutTime"), pwdLastSet: e.first("pwdLastSet"))
    }

    public static func isAccount(_ e: LDAPEntry) -> Bool {
        let oc = Set(e.objectClasses.map { $0.lowercased() })
        return oc.contains("user") || oc.contains("computer") || oc.contains("inetorgperson") && e.attribute("userAccountControl") != nil
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - Operações na conexão

extension LDAPConnection {
    /// Redefine a senha (administrativo: replace em unicodePwd). O AD exige conexão cifrada (LDAPS/StartTLS).
    public func setADPassword(dn: String, password: String) async throws {
        do {
            try await modify(dn: dn, modifications: [LDAPModification(.replace, "unicodePwd", [ActiveDirectory.unicodePwd(password)])])
        } catch let e as LDAPError {
            var hint: String?
            if [53, 19].contains(e.code) {
                hint = config.encryption == .none
                    ? "O Active Directory só aceita troca de senha em conexão cifrada (LDAPS ou StartTLS)."
                    : "A senha pode não atender à política do domínio (tamanho, complexidade, histórico)."
            } else if e.code == 50 {
                hint = "O usuário conectado não tem permissão para redefinir senhas nesta conta."
            }
            throw LDAPError(code: e.code, message: e.message, diagnostic: [e.diagnostic, hint].compactMap { $0 }.joined(separator: " — "))
        }
    }

    /// Liga/desliga um bit de userAccountControl (ex.: ACCOUNTDISABLE).
    public func setUserAccountControl(dn: String, flag: Int, enabled: Bool) async throws {
        guard let e = try await entry(dn, attributes: ["userAccountControl"]),
              let uac = e.first("userAccountControl").flatMap(Int.init) else {
            throw LDAPError(code: -1, message: "A entrada não tem userAccountControl")
        }
        let new = enabled ? uac | flag : uac & ~flag
        guard new != uac else { return }
        try await modify(dn: dn, modifications: [LDAPModification(.replace, "userAccountControl", strings: [String(new)])])
    }

    public func unlockADAccount(dn: String) async throws {
        try await modify(dn: dn, modifications: [LDAPModification(.replace, "lockoutTime", strings: ["0"])])
    }

    /// pwdLastSet=0 obriga a troca no próximo logon; -1 desfaz (marca como trocada agora).
    public func setMustChangePassword(dn: String, _ must: Bool) async throws {
        try await modify(dn: dn, modifications: [LDAPModification(.replace, "pwdLastSet", strings: [must ? "0" : "-1"])])
    }

    /// Exclui a entrada e a subárvore numa única operação (controle Tree Delete do AD).
    public func treeDelete(dn: String) async throws {
        try await delete(dn: dn, controls: [RequestControl(oid: ActiveDirectory.treeDeleteControl, critical: true)])
    }
}

/// Opção `;range=início-fim` de um nome de atributo (range retrieval do AD).
public struct RangeOption: Sendable, Equatable {
    public var base: String       // nome com as outras opções, sem a faixa
    public var low: Int
    public var high: Int?         // nil = "*" (última faixa)

    /// Início da próxima faixa, ou nil se esta é a última.
    public var next: Int? { high.map { $0 + 1 } }

    public static func parse(_ name: String) -> RangeOption? {
        let parts = name.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2,
              let idx = parts.indices.dropFirst().first(where: { parts[$0].lowercased().hasPrefix("range=") }) else { return nil }
        let spec = parts[idx].dropFirst("range=".count)
        let bounds = spec.split(separator: "-", maxSplits: 1).map(String.init)
        guard bounds.count == 2, let low = Int(bounds[0]) else { return nil }
        let high: Int?
        if bounds[1] == "*" { high = nil } else if let h = Int(bounds[1]), h >= low { high = h } else { return nil }
        var rest = parts; rest.remove(at: idx)
        return RangeOption(base: rest.joined(separator: ";"), low: low, high: high)
    }
}

public enum LDAPFilter {
    /// Escapa um valor para uso num filtro (RFC 4515).
    public static func escape(_ s: String) -> String {
        var out = ""
        for ch in s.unicodeScalars {
            switch ch {
            case "*": out += "\\2a"
            case "(": out += "\\28"
            case ")": out += "\\29"
            case "\\": out += "\\5c"
            case "\0": out += "\\00"
            default: out.unicodeScalars.append(ch)
            }
        }
        return out
    }
}
