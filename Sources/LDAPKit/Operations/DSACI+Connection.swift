import Foundation
import LDAPCore

extension LDAPConnection {
    public static let getEffectiveRightsOID = "1.3.6.1.4.1.42.2.27.9.5.2"

    /// Direitos efetivos de `authzDN` (nil = anônimo) sobre a entrada, calculados pelo servidor.
    public func effectiveRights(on dn: String, for authzDN: String?, attributes: [String] = ["*"]) async throws -> EffectiveRights {
        let value = Data(("dn:" + (authzDN ?? "")).utf8)
        let r = try await search(base: dn, scope: .base, filter: "(objectClass=*)",
                                 attributes: attributes + ["entryLevelRights", "attributeLevelRights"],
                                 sizeLimit: 1, paged: false,
                                 controls: [RequestControl(oid: Self.getEffectiveRightsOID, value: value, critical: true)])
        guard let e = r.entries.first else { throw LDAPError(code: 32, message: "Entrada não encontrada") }
        let attrs = (e.first("attributeLevelRights") ?? "").components(separatedBy: ", ").compactMap { item -> (String, String)? in
            let parts = item.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            return (parts[0], parts[1])
        }.filter { !["entrylevelrights", "attributelevelrights"].contains($0.0.lowercased()) }
        return EffectiveRights(entry: e.first("entryLevelRights") ?? "none", attributes: attrs)
    }

    /// Substitui todas as ACIs de uma entrada.
    public func replaceACIs(dn: String, acis: [DSACI]) async throws {
        try await modify(dn: dn, modifications: [
            acis.isEmpty ? LDAPModification(.delete, "aci", []) : LDAPModification(.replace, "aci", strings: acis.map(\.text)),
        ])
    }
}
