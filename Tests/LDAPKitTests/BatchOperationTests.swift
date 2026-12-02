import Foundation
import Testing
@testable import LDAPKit

@Suite struct BatchOperationUnitTests {
    typealias S = BatchOperation.Step
    let ana = LDAPEntry(dn: "uid=ana,ou=People,dc=x", attributes: [
        LDAPAttribute(name: "uid", strings: ["ana"]),
        LDAPAttribute(name: "cn", strings: ["Ana Souza"]),
        LDAPAttribute(name: "description", strings: ["Antigo", "Outro"]),
        LDAPAttribute(name: "mail", strings: ["ana@x.org"]),
    ])

    @Test func validation() {
        #expect(BatchOperation.validate([]) == .noSteps)
        #expect(BatchOperation.validate([S(.replace, " ")]) == .emptyAttribute)
        #expect(BatchOperation.validate([S(.add, "mail")]) == .addWithoutValues)
        #expect(BatchOperation.validate([S(.replace, "mail x")]) == .invalidAttribute("mail x"))
        #expect(BatchOperation.validate([S(.replace, "mail", ["{uid@x"])]) == .unknownPlaceholder("{uid@x"))
        #expect(BatchOperation.validate([S(.replace, "mail", ["{}"])]) == .unknownPlaceholder("{}"))
        #expect(BatchOperation.validate([S(.delete, "description")]) == nil)
        #expect(BatchOperation.validate([S(.replace, "userCertificate;binary", [])]) == nil)
    }

    @Test func placeholders() throws {
        #expect(try BatchOperation.expand("{uid}@exemplo.com", entry: ana) == "ana@exemplo.com")
        #expect(try BatchOperation.expand("{rdn} — {CN} ({dn})", entry: ana) == "ana — Ana Souza (uid=ana,ou=People,dc=x)")
        #expect(throws: BatchOperation.Problem.missingValue("title")) { try BatchOperation.expand("{title}", entry: ana) }
        #expect(BatchOperation.referencedAttributes([S(.replace, "mail", ["{uid}.{cn}@x", "{dn}"]), S(.add, "MAIL", ["a"])])
                == ["mail", "uid", "cn"])
    }

    @Test func skipsNoOps() throws {
        func mods(_ steps: [S], skip: Bool = true) throws -> [LDAPModification] {
            try BatchOperation.modifications(for: ana, steps: steps, skipNoOps: skip)
        }
        // add: valor já presente (ignorando maiúsculas) some; o novo fica.
        #expect(try mods([S(.add, "description", ["antigo", "Novo"])]) == [LDAPModification(.add, "description", strings: ["Novo"])])
        #expect(try mods([S(.add, "description", ["Antigo"])]).isEmpty)
        #expect(try mods([S(.add, "description", ["Antigo"])], skip: false).count == 1)
        // delete: valores ausentes somem; atributo ausente não gera nada.
        #expect(try mods([S(.delete, "description", ["Outro", "Nada"])]) == [LDAPModification(.delete, "description", strings: ["Outro"])])
        #expect(try mods([S(.delete, "title")]).isEmpty)
        #expect(try mods([S(.delete, "description")]) == [LDAPModification(.delete, "description", [])])
        // replace: mesmos valores = nada a fazer.
        #expect(try mods([S(.replace, "mail", ["{uid}@x.org"])]).isEmpty)
        #expect(try mods([S(.replace, "mail", ["{uid}@y.org"])]) == [LDAPModification(.replace, "mail", strings: ["ana@y.org"])])
        #expect(try mods([S(.replace, "title", [])]).isEmpty)
        // Valores repetidos no próprio passo viram um só.
        #expect(try mods([S(.add, "title", ["A", "a"])]) == [LDAPModification(.add, "title", strings: ["A"])])
    }

    @Test func summaryLDIF() {
        var s = BatchOperation.Summary()
        s.outcomes = [
            .init(dn: "uid=a,dc=x", status: .applied, modifications: [LDAPModification(.replace, "title", strings: ["T"])]),
            .init(dn: "uid=b,dc=x", status: .unchanged),
            .init(dn: "uid=c,dc=x", status: .failed("erro")),
            .init(dn: "uid=d,dc=x", status: .applied),
        ]
        #expect(s.applied == 2 && s.unchanged == 1 && s.failed.map(\.dn) == ["uid=c,dc=x"])
        #expect(s.appliedLDIF.contains("dn: uid=a,dc=x\nchangetype: modify\nreplace: title\ntitle: T\n-"))
        #expect(s.appliedLDIF.contains("dn: uid=d,dc=x\nchangetype: delete"))
    }

    @Test func deleteOrderAndStop() async {
        actor Seen { var dns: [String] = []; func add(_ d: String) { dns.append(d) } }
        let seen = Seen()
        let dns = ["ou=a,dc=x", "uid=1,ou=b,ou=a,dc=x", "ou=b,ou=a,dc=x"]
        let s = await BatchOperation.delete(dns: dns, continueOnError: true) { dn in await seen.add(dn) }
        #expect(await seen.dns == ["uid=1,ou=b,ou=a,dc=x", "ou=b,ou=a,dc=x", "ou=a,dc=x"])
        #expect(s.applied == 3)

        struct Boom: Error {}
        let stop = await BatchOperation.delete(dns: dns, continueOnError: false) { _ in throw Boom() }
        #expect(stop.outcomes.count == 1 && stop.failed.count == 1)
    }
}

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
