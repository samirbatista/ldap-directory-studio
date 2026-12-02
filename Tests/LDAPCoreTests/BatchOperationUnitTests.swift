import Foundation
import Testing
@testable import LDAPCore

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
