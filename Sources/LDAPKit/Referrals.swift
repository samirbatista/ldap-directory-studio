import Foundation

/// O que fazer quando o servidor responde com referrals.
public enum ReferralHandling: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Mostrar os referrals e deixar o usuário segui-los.
    case manual
    /// Seguir automaticamente, com as mesmas credenciais desta conexão.
    case follow
    /// Não mostrar.
    case ignore

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .manual: return "Mostrar e seguir manualmente"
        case .follow: return "Seguir automaticamente"
        case .ignore: return "Ignorar"
        }
    }
}

/// URL LDAP (RFC 4516): ldap://host:porta/dn?atributos?escopo?filtro?extensões
public struct LDAPURL: Sendable, Hashable {
    public var secure: Bool
    public var host: String
    public var port: Int
    public var dn: String?
    public var attributes: [String]
    public var scope: LDAPScope?
    public var filter: String?

    public init?(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        let lower = t.lowercased()
        let rest: Substring
        if lower.hasPrefix("ldaps://") { secure = true; rest = t.dropFirst(8) }
        else if lower.hasPrefix("ldap://") { secure = false; rest = t.dropFirst(7) }
        else { return nil }

        let hostPart = rest.prefix { $0 != "/" }
        var path = rest.dropFirst(hostPart.count)
        if path.hasPrefix("/") { path = path.dropFirst() }

        // host[:porta], com IPv6 entre colchetes
        var h = String(hostPart), p: Int? = nil
        if h.hasPrefix("[") {
            guard let close = h.firstIndex(of: "]") else { return nil }
            let after = h[h.index(after: close)...]
            if after.hasPrefix(":") { p = Int(after.dropFirst()); if p == nil { return nil } }
            h = String(h[h.index(after: h.startIndex)..<close])
        } else if let colon = h.lastIndex(of: ":") {
            guard let n = Int(h[h.index(after: colon)...]) else { return nil }
            p = n
            h = String(h[..<colon])
        }
        guard !h.isEmpty else { return nil }   // sem host: não dá para seguir
        host = h.removingPercentEncoding ?? h
        port = p ?? (secure ? 636 : 389)

        let parts = path.split(separator: "?", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
        func decode(_ s: String) -> String { s.removingPercentEncoding ?? s }
        let d = parts.first.map(decode) ?? ""
        dn = d.isEmpty ? nil : d
        attributes = parts.count > 1 && !parts[1].isEmpty ? parts[1].split(separator: ",").map { decode(String($0)) } : []
        if parts.count > 2 {
            switch parts[2].lowercased() {
            case "base": scope = .base
            case "one": scope = .oneLevel
            case "sub": scope = .subtree
            case "": scope = nil
            default: return nil
            }
        } else { scope = nil }
        filter = parts.count > 3 && !parts[3].isEmpty ? decode(parts[3]) : nil
    }

    public var serverURL: String {
        let h = host.contains(":") ? "[\(host)]" : host
        return "\(secure ? "ldaps" : "ldap")://\(h):\(port)"
    }

    /// Mesmo servidor de uma conexão?
    public func matches(_ c: LDAPConnectionConfig) -> Bool {
        c.host.lowercased() == host.lowercased() && c.port == port
    }
}

/// Resultado de seguir um referral.
public struct FollowedReferral: Sendable, Identifiable {
    public var id: String { url }
    public var url: String
    public var server: String
    public var entries: [LDAPEntry] = []
    public var error: String?
    /// Referrals que ficaram sem seguir (limite de saltos ou URL repetida).
    public var unresolved: [String] = []
}

public enum Referrals {
    public static let manageDsaITControl = "2.16.840.1.113730.3.4.2"

    /// Conexão para o servidor indicado, com as mesmas credenciais e opções da original.
    public static func targetConfig(for url: LDAPURL, from c: LDAPConnectionConfig) -> LDAPConnectionConfig {
        var t = c
        t.id = UUID()
        t.name = "\(c.name) → \(url.host):\(url.port)"
        t.host = url.host
        t.port = url.port
        t.encryption = url.secure ? .ldaps : (c.encryption == .startTLS ? .startTLS : .none)
        t.baseDN = ""
        // A CA específica da conexão original não vale necessariamente para outro servidor.
        if url.host.lowercased() != c.host.lowercased() { t.serverCAPEM = ""; t.serverTrust = nil }
        return t
    }

    /// Segue os referrals de uma busca: conecta em cada servidor indicado (mesmas credenciais),
    /// repete a busca na base/escopo/filtro da URL e segue os referrals de lá, até `maxHops` saltos.
    public static func follow(_ urls: [String], base: String, scope: LDAPScope, filter: String, attributes: [String],
                              sizeLimit: Int, from config: LDAPConnectionConfig, password: String,
                              maxHops: Int = 3) async -> [FollowedReferral] {
        var out: [FollowedReferral] = []
        var visited = Set<String>()
        var queue = urls.map { ($0, 1) }
        var connections: [String: LDAPConnection] = [:]
        defer { let cs = Array(connections.values); Task { for c in cs { await c.disconnect() } } }

        while !queue.isEmpty {
            let (text, hop) = queue.removeFirst()
            let key = text.lowercased()
            guard visited.insert(key).inserted else { continue }
            guard let url = LDAPURL(text) else {
                out.append(FollowedReferral(url: text, server: text, error: "URL de referral inválida ou sem servidor"))
                continue
            }
            var f = FollowedReferral(url: text, server: url.serverURL)
            do {
                let conn: LDAPConnection
                if let c = connections[url.serverURL] { conn = c } else {
                    conn = LDAPConnection(config: targetConfig(for: url, from: config), password: password)
                    try await conn.connect()
                    connections[url.serverURL] = conn
                }
                // Continuações de uma busca em subárvore vêm com "??sub"; sem escopo, mantém o da busca.
                let r = try await conn.search(base: url.dn ?? base, scope: url.scope ?? scope,
                                              filter: url.filter ?? filter, attributes: attributes, sizeLimit: sizeLimit)
                f.entries = r.entries
                let more = r.referrals + r.referral
                if hop < maxHops {
                    queue.append(contentsOf: more.map { ($0, hop + 1) })
                } else {
                    f.unresolved = more
                }
            } catch {
                f.error = error.localizedDescription
            }
            out.append(f)
        }
        return out
    }
}
