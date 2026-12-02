import Foundation
import Testing
@testable import LDAPKit

@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_IT"] == "1"), .serialized)
struct EntryTransferIntegrationTests {
    func connect(port: Int = 3389, host: String = "127.0.0.1") async throws -> LDAPConnection {
        let c = LDAPConnection(config: LDAPConnectionConfig(host: host, port: port, bindDN: "cn=admin,dc=example,dc=org",
                                                            sizeLimit: 0), password: "admin")
        try await c.connect()
        return c
    }

    func ou(_ dn: String) -> [LDAPAttribute] {
        [LDAPAttribute(name: "objectClass", strings: ["organizationalUnit"]),
         LDAPAttribute(name: "ou", strings: [DN.splitRDN(DN.rdn(dn))!.value])]
    }

    @Test func moveEntryAndSubtreeThenCopy() async throws {
        let c = try await connect()
        let base = "dc=example,dc=org"
        for dn in ["ou=dndSrc,\(base)", "ou=dndDst,\(base)", "ou=dndCopia,\(base)"] { _ = try? await c.deleteRecursive(dn: dn) }

        try await c.add(dn: "ou=dndSrc,\(base)", attributes: ou("ou=dndSrc"))
        try await c.add(dn: "ou=dndDst,\(base)", attributes: ou("ou=dndDst"))
        try await c.add(dn: "uid=m1,ou=dndSrc,\(base)", attributes: [
            LDAPAttribute(name: "objectClass", strings: ["account"]), LDAPAttribute(name: "uid", strings: ["m1"])])
        try await c.add(dn: "ou=filho,ou=dndSrc,\(base)", attributes: ou("ou=filho"))
        try await c.add(dn: "uid=m2,ou=filho,ou=dndSrc,\(base)", attributes: [
            LDAPAttribute(name: "objectClass", strings: ["account"]), LDAPAttribute(name: "uid", strings: ["m2"])])

        // Mover uma folha.
        try await c.rename(dn: "uid=m1,ou=dndSrc,\(base)", newRDN: "uid=m1", newParent: "ou=dndDst,\(base)", deleteOldRDN: true)
        #expect(try await c.entry("uid=m1,ou=dndDst,\(base)") != nil)
        #expect(try await c.entry("uid=m1,ou=dndSrc,\(base)") == nil)

        // Mover uma subárvore inteira (o back-mdb do OpenLDAP suporta).
        try await c.rename(dn: "ou=dndSrc,\(base)", newRDN: "ou=dndSrc", newParent: "ou=dndDst,\(base)", deleteOldRDN: true)
        #expect(try await c.entry("uid=m2,ou=filho,ou=dndSrc,ou=dndDst,\(base)") != nil)

        // Copiar a subárvore ou=dndDst como ou=dndCopia.
        let src = "ou=dndDst,\(base)"
        let entries = try await EntryTransfer.read(src, subtree: true, from: c)
        let plan = EntryTransfer.copyPlan(entries: entries, source: src, targetParent: base, newRDN: "ou=dndCopia")
        let r = await EntryTransfer.create(plan, on: c)
        #expect(r.ok)
        #expect(r.created.count == entries.count)
        #expect(try await c.entry("uid=m2,ou=filho,ou=dndSrc,ou=dndCopia,\(base)") != nil)
        #expect(try await c.entry("ou=dndCopia,\(base)")?.strings("ou") == ["dndCopia"])
        // Original intacto.
        #expect(try await c.entry("uid=m2,ou=filho,ou=dndSrc,ou=dndDst,\(base)") != nil)

        // Copiar de novo para o mesmo lugar falha no primeiro (já existe) e não cria nada.
        let again = await EntryTransfer.create(plan, on: c)
        #expect(!again.ok && again.created.isEmpty)
        #expect(again.failed.first?.dn == "ou=dndCopia,\(base)")

        for dn in ["ou=dndDst,\(base)", "ou=dndCopia,\(base)"] { _ = try await c.deleteRecursive(dn: dn) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LDAP_SASL_IT"] == "1"))
    func copyBetweenServers() async throws {
        let a = try await connect()
        let b = try await connect(port: 3390, host: ProcessInfo.processInfo.environment["LDAP_SASL_HOST"] ?? "127.0.0.1")
        let src = "uid=user0003,ou=People,dc=example,dc=org"
        let dst = "uid=user0003,ou=People,dc=example,dc=org"
        _ = try? await b.delete(dn: dst)
        let entries = try await EntryTransfer.read(src, subtree: false, from: a)
        let plan = EntryTransfer.copyPlan(entries: entries, source: src, targetParent: "ou=People,dc=example,dc=org")
        let r = await EntryTransfer.create(plan, on: b)
        #expect(r.ok)
        #expect(try await b.entry(dst)?.first("cn") == "Usuário 3")
        try await b.delete(dn: dst)
    }
}
