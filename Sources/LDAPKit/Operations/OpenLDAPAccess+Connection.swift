import Foundation
import LDAPCore

extension LDAPConnection {
    /// Bancos do cn=config (olcDatabase=…) com suas regras de acesso.
    public func accessDatabases() async throws -> [AccessDatabase] {
        let r = try await search(base: "cn=config", scope: .oneLevel, filter: "(objectClass=olcDatabaseConfig)",
                                 attributes: ["olcDatabase", "olcSuffix", "olcRootDN", "olcAccess"], sizeLimit: 0, paged: false)
        return r.entries.map { e in
            let raw = e.strings("olcAccess")
            var rules: [AccessRule] = []
            var errors: [String] = []
            for v in raw {
                do { rules.append(try OpenLDAPAccess.parse(v)) } catch { errors.append("\(v): \(error.localizedDescription)") }
            }
            return AccessDatabase(dn: e.dn, name: e.first("olcDatabase") ?? DN.rdn(e.dn), suffixes: e.strings("olcSuffix"),
                                  rootDN: e.first("olcRootDN"), rules: rules, rawValues: raw, parseErrors: errors)
        }
        .sorted { a, b in
            func order(_ s: String) -> Int { Int(s.firstMatch(of: /\{(-?\d+)\}/)?.1 ?? "") ?? 99 }
            return order(a.name) < order(b.name)
        }
    }

    /// Substitui todas as regras do banco (a ordem do array vira {0}, {1}, …).
    public func replaceAccessRules(databaseDN: String, rules: [AccessRule]) async throws {
        let values = rules.enumerated().map { "{\($0.offset)}\($0.element.text)" }
        do {
            try await modify(dn: databaseDN, modifications: [
                values.isEmpty ? LDAPModification(.delete, "olcAccess", []) : LDAPModification(.replace, "olcAccess", strings: values),
            ])
        } catch let e as LDAPError where e.code == 50 {
            throw LDAPError(code: e.code, message: e.message,
                            diagnostic: [e.diagnostic, "Grave com um usuário que administre o cn=config (ex.: cn=admin,cn=config)."]
                                .compactMap { $0 }.joined(separator: " — "))
        }
    }

    public static func accessChangeLDIF(databaseDN: String, rules: [AccessRule]) -> String {
        let values = rules.enumerated().map { "{\($0.offset)}\($0.element.text)" }
        return LDIF.changeRecord(dn: databaseDN, modifications: [LDAPModification(.replace, "olcAccess", strings: values)])
    }
}
