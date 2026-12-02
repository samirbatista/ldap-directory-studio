import Foundation
import Testing
@testable import LDAPKit

@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_IT"] == "1"), .serialized)
struct BatchOperationIntegrationTests {
    let base = "ou=lote,dc=example,dc=org"

    func connect() async throws -> LDAPConnection {
        let c = LDAPConnection(config: LDAPConnectionConfig(host: "127.0.0.1", port: 3389, bindDN: "cn=admin,dc=example,dc=org",
                                                            sizeLimit: 0), password: "admin")
        try await c.connect()
        return c
    }

    func setUp(_ c: LDAPConnection) async throws -> [String] {
        _ = try? await c.deleteRecursive(dn: base)
        try await c.add(dn: base, attributes: [LDAPAttribute(name: "objectClass", strings: ["organizationalUnit"]),
                                               LDAPAttribute(name: "ou", strings: ["lote"])])
        var dns: [String] = []
        for i in 1...5 {
            let dn = "uid=p\(i),\(base)"
            var attrs = [LDAPAttribute(name: "objectClass", strings: ["inetOrgPerson"]),
                         LDAPAttribute(name: "uid", strings: ["p\(i)"]), LDAPAttribute(name: "cn", strings: ["Pessoa \(i)"]),
                         LDAPAttribute(name: "sn", strings: ["P"])]
            if i <= 2 { attrs.append(LDAPAttribute(name: "description", strings: ["temporário"])) }
            try await c.add(dn: dn, attributes: attrs)
            dns.append(dn)
        }
        return dns
    }

    @Test func modifyManyEntries() async throws {
        let c = try await connect()
        let dns = try await setUp(c)
        let steps = [BatchOperation.Step(.replace, "mail", ["{uid}@lote.example.org"]),
                     BatchOperation.Step(.add, "title", ["Equipe {rdn}"]),
                     BatchOperation.Step(.delete, "description", ["temporário"])]

        let preview = await BatchOperation.preview(steps, dns: dns, skipNoOps: true, on: c, limit: 2)
        #expect(preview.contains("mail: p1@lote.example.org"))
        #expect(preview.contains("… e mais 3 entrada(s)"))

        let s = await BatchOperation.modify(steps, dns: dns, skipNoOps: true, continueOnError: true, on: c)
        #expect(s.applied == 5 && s.failed.isEmpty)
        let p1 = try #require(try await c.entry(dns[0]))
        #expect(p1.first("mail") == "p1@lote.example.org")
        #expect(p1.first("title") == "Equipe p1")
        #expect(p1.attribute("description") == nil)

        // Repetir não muda nada (e não dá "valor já existe").
        let again = await BatchOperation.modify(steps, dns: dns, skipNoOps: true, continueOnError: true, on: c)
        #expect(again.unchanged == 5 && again.applied == 0)

        // Sem pular no-ops, "add" repetido falha; com continueOnError=false para no primeiro.
        let strict = await BatchOperation.modify([BatchOperation.Step(.add, "title", ["Equipe {rdn}"])], dns: dns,
                                                 skipNoOps: false, continueOnError: false, on: c)
        #expect(strict.outcomes.count == 1 && strict.failed.count == 1)

        // Entrada sem o atributo do marcador falha só ela.
        let missing = await BatchOperation.modify([BatchOperation.Step(.replace, "title", ["{employeeNumber}"])],
                                                  dns: dns, skipNoOps: true, continueOnError: true, on: c)
        #expect(missing.failed.count == 5)

        _ = try await c.deleteRecursive(dn: base)
    }

    @Test func deleteMany() async throws {
        let c = try await connect()
        let dns = try await setUp(c)
        let s = await BatchOperation.delete(dns: dns + [base], continueOnError: true) { dn in try await c.delete(dn: dn) }
        #expect(s.applied == 6 && s.failed.isEmpty)
        #expect(try await c.entry(base) == nil)
    }
}
