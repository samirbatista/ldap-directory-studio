import Foundation
import LDAPCore

extension Referrals {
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
