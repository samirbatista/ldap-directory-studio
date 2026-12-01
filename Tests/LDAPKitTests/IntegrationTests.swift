import Foundation
import Testing
@testable import LDAPKit

/// Testes contra um servidor real. Rode com:
///   docker run -d --name ldap-teste -p 3389:389 -e LDAP_DOMAIN=example.org -e LDAP_ADMIN_PASSWORD=admin osixia/openldap:1.5.0
///   LDAP_IT=1 swift test
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_IT"] == "1"))
struct IntegrationTests {
    let config = LDAPConnectionConfig(
        name: "teste", host: "127.0.0.1",
        port: Int(ProcessInfo.processInfo.environment["LDAP_IT_PORT"] ?? "3389")!,
        bindDN: "cn=admin,dc=example,dc=org", baseDN: "dc=example,dc=org", sizeLimit: 0, pageSize: 200)

    func connect() async throws -> LDAPConnection {
        let c = LDAPConnection(config: config, password: ProcessInfo.processInfo.environment["LDAP_IT_PASSWORD"] ?? "admin")
        try await c.connect()
        return c
    }

    @Test func rootDSEAndPaging() async throws {
        let c = try await connect()
        let dse = try await c.rootDSE()
        #expect(dse.strings("namingContexts").contains("dc=example,dc=org"))
        #expect(c.supportsPaging)
        let r = try await c.search(base: "dc=example,dc=org", filter: "(objectClass=inetOrgPerson)", attributes: ["1.1"])
        #expect(r.entries.count >= 1200)
        let limited = try await c.search(base: "dc=example,dc=org", filter: "(objectClass=inetOrgPerson)",
                                         attributes: ["uid"], sizeLimit: 10)
        #expect(limited.entries.count == 10)
        #expect(limited.truncated)
    }

    @Test func wrongPassword() async throws {
        let c = LDAPConnection(config: config, password: "errada")
        await #expect(throws: LDAPError.self) { try await c.connect() }
    }

    @Test func crud() async throws {
        let c = try await connect()
        let dn = "cn=Teste Integração,dc=example,dc=org"
        _ = try? await c.deleteRecursive(dn: dn)
        try await c.add(dn: dn, attributes: [
            LDAPAttribute(name: "objectClass", strings: ["inetOrgPerson"]),
            LDAPAttribute(name: "cn", strings: ["Teste Integração"]),
            LDAPAttribute(name: "sn", strings: ["Integração"]),
            LDAPAttribute(name: "jpegPhoto", values: [Data([0xFF, 0xD8, 0x00, 0x01])]),
        ])
        try await c.modify(dn: dn, modifications: [
            LDAPModification(.add, "mail", strings: ["a@example.org", "b@example.org"]),
            LDAPModification(.replace, "sn", strings: ["Novo"]),
        ])
        var e = try #require(try await c.entry(dn))
        #expect(e.strings("mail").sorted() == ["a@example.org", "b@example.org"])
        #expect(e.first("sn") == "Novo")
        #expect(e.attribute("jpegPhoto")?.values.first == Data([0xFF, 0xD8, 0x00, 0x01]))
        #expect(e.first("hasSubordinates") == "FALSE")

        try await c.add(dn: "cn=filho," + dn, attributes: [
            LDAPAttribute(name: "objectClass", strings: ["organizationalRole"]),
            LDAPAttribute(name: "cn", strings: ["filho"]),
        ])
        try await c.rename(dn: dn, newRDN: "cn=Renomeado", newParent: nil, deleteOldRDN: true)
        e = try #require(try await c.entry("cn=Renomeado,dc=example,dc=org"))
        #expect(e.strings("cn") == ["Renomeado"])
        let n = try await c.deleteRecursive(dn: "cn=Renomeado,dc=example,dc=org")
        #expect(n == 2)
        #expect(try await c.entry("cn=Renomeado,dc=example,dc=org") == nil)
    }

    @Test func schema() async throws {
        let c = try await connect()
        let dse = try await c.rootDSE()
        let sub = try #require(dse.first("subschemaSubentry"))
        let e = try #require(try await c.entry(sub, attributes: ["objectClasses", "attributeTypes", "ldapSyntaxes", "matchingRules"]))
        let s = LDAPSchema(entry: e)
        #expect(s.objectClasses.count > 50)
        #expect(s.mustAttributes(for: ["inetOrgPerson"]).map { $0.lowercased() }.contains("sn"))
        #expect(s.isBinary("jpegPhoto"))
        #expect(s.isBinary("userPassword"))
    }
}

/// Comparação e sincronização de entradas no servidor real (restaura no final).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_IT"] == "1"), .serialized)
struct EntryComparisonIntegrationTests {
    @Test func syncAndRestore() async throws {
        let c = LDAPConnection(config: LDAPConnectionConfig(host: "127.0.0.1", port: 3389, bindDN: "cn=admin,dc=example,dc=org"),
                               password: "admin")
        try await c.connect()
        let dnA = "uid=user0001,ou=People,dc=example,dc=org", dnB = "uid=user0002,ou=People,dc=example,dc=org"
        let a = try #require(try await c.entry(dnA, attributes: ["*"]))
        let original = try #require(try await c.entry(dnB, attributes: ["*"]))

        let attrs = ["mail", "cn", "uid"]
        let plan = EntryComparison.syncPlan(from: a, to: original, attributes: attrs)
        #expect(plan.skipped.contains { $0.contains("RDN") })
        try await c.modify(dn: dnB, modifications: plan.modifications)

        let synced = try #require(try await c.entry(dnB, attributes: ["*"]))
        let diff = EntryComparison.compare(a, synced)
        #expect(diff.first { $0.id == "mail" }?.status == .same)
        #expect(diff.first { $0.id == "cn" }?.status == .same)
        // O RDN (user0002) continua lá, junto com o valor copiado.
        #expect(Set(synced.strings("uid")) == ["user0001", "user0002"])

        // Restaura B usando a própria cópia original como fonte.
        let restore = EntryComparison.syncPlan(from: original, to: synced, attributes: attrs)
        try await c.modify(dn: dnB, modifications: restore.modifications)
        let back = try #require(try await c.entry(dnB, attributes: ["*"]))
        #expect(EntryComparison.compare(original, back).allSatisfy { $0.status == .same })
    }
}
