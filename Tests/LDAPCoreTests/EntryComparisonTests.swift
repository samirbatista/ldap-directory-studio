import Foundation
import Testing
@testable import LDAPCore

@Suite struct EntryComparisonTests {
    let a = LDAPEntry(dn: "uid=ana,ou=People,dc=x", attributes: [
        LDAPAttribute(name: "objectClass", strings: ["top", "inetOrgPerson"]),
        LDAPAttribute(name: "uid", strings: ["ana"]),
        LDAPAttribute(name: "cn", strings: ["Ana Silva"]),
        LDAPAttribute(name: "mail", strings: ["ana@x", "a.silva@x"]),
        LDAPAttribute(name: "title", strings: ["Analista"]),
        LDAPAttribute(name: "jpegPhoto", values: [Data([0xFF, 0xD8, 1])]),
        LDAPAttribute(name: "createTimestamp", strings: ["20260101000000Z"]),
    ])
    let b = LDAPEntry(dn: "uid=bruno,ou=People,dc=x", attributes: [
        LDAPAttribute(name: "objectclass", strings: ["top", "inetOrgPerson"]),
        LDAPAttribute(name: "UID", strings: ["bruno"]),
        LDAPAttribute(name: "cn", strings: ["ana silva"]),
        LDAPAttribute(name: "mail", strings: ["ana@x"]),
        LDAPAttribute(name: "telephoneNumber", strings: ["123"]),
        LDAPAttribute(name: "jpegPhoto", values: [Data([0xFF, 0xD8, 1])]),
        LDAPAttribute(name: "createTimestamp", strings: ["20260202000000Z"]),
    ])

    @Test func diff() {
        let d = EntryComparison.compare(a, b, exclude: ["createtimestamp"])
        func s(_ n: String) -> AttributeDiff.Status? { d.first { $0.id == n }?.status }
        #expect(s("objectclass") == .same)
        #expect(s("uid") == .different)
        #expect(s("cn") == .different)
        #expect(s("mail") == .different)
        #expect(d.first { $0.id == "mail" }?.onlyA == [Data("a.silva@x".utf8)])
        #expect(s("title") == .onlyA)
        #expect(s("telephonenumber") == .onlyB)
        #expect(s("jpegphoto") == .same)
        #expect(d.first { $0.id == "createtimestamp" } == nil)
        // Ordem: diferenças antes, iguais por último.
        #expect(d.last?.status == .same)
        #expect(d.first?.status == .different)
    }

    @Test func ignoreCase() {
        let d = EntryComparison.compare(a, b, ignoreCase: true)
        #expect(d.first { $0.id == "cn" }?.status == .same)
        #expect(d.first { $0.id == "uid" }?.status == .different)
    }

    @Test func syncPlanKeepsRDNAndOrdersObjectClass() {
        let plan = EntryComparison.syncPlan(from: a, to: b, attributes: ["mail", "title", "telephoneNumber", "uid", "createTimestamp"],
                                            readOnly: ["createtimestamp"])
        let mods = plan.modifications
        #expect(mods.contains(LDAPModification(.add, "mail", strings: ["a.silva@x"])))
        #expect(mods.contains(LDAPModification(.add, "title", strings: ["Analista"])))
        // Atributo sem valores restantes é removido por inteiro.
        #expect(mods.contains(LDAPModification(.delete, "telephoneNumber", [])))
        // uid=bruno é o RDN de B: adiciona "ana" mas não remove "bruno".
        #expect(mods.contains(LDAPModification(.add, "uid", strings: ["ana"])))
        #expect(!mods.contains { $0.operation == .delete && $0.attribute.lowercased() == "uid" })
        #expect(plan.skipped.contains { $0.contains("RDN") })
        #expect(plan.skipped.contains { $0.contains("createtimestamp") })
        // Adições antes das remoções.
        let firstDelete = mods.firstIndex { $0.operation == .delete } ?? mods.count
        #expect(mods[..<firstDelete].allSatisfy { $0.operation == .add })

        let classes = LDAPEntry(dn: "cn=c,dc=x", attributes: [LDAPAttribute(name: "objectClass", strings: ["top", "device"])])
        let other = LDAPEntry(dn: "cn=d,dc=x", attributes: [LDAPAttribute(name: "objectClass", strings: ["top", "person"]),
                                                             LDAPAttribute(name: "sn", strings: ["x"])])
        let p2 = EntryComparison.syncPlan(from: classes, to: other, attributes: ["sn", "objectClass"]).modifications
        #expect(p2.first == LDAPModification(.add, "objectClass", strings: ["device"]))
        #expect(p2.last == LDAPModification(.delete, "objectClass", strings: ["person"]))

        #expect(EntryComparison.syncPlan(from: a, to: a, attributes: ["mail", "cn"]).isEmpty)
    }
}
