import Foundation
import Testing
@testable import LDAPCore

@Suite struct EntryTransferUnitTests {
    @Test func validation() {
        typealias P = EntryTransfer.Problem
        func v(_ s: String, _ t: String, _ m: EntryTransfer.Mode = .move, same: Bool = true, rdn: String? = nil) -> P? {
            EntryTransfer.validate(source: s, targetParent: t, mode: m, sameConnection: same, newRDN: rdn)
        }
        #expect(v("", "dc=x") == .rootDSE)
        #expect(v("ou=a,dc=x", "OU=A,dc=x") == .sameEntry)
        #expect(v("ou=a,dc=x", "ou=b,ou=a,dc=x") == .intoOwnSubtree)
        #expect(v("ou=a,dc=x", "ou=b,ou=a,dc=x", .copy) == .intoOwnSubtree)
        #expect(v("ou=a,dc=x", "dc=x") == .alreadyThere)
        #expect(v("ou=a,dc=x", "dc=x", .copy, rdn: "ou=a2") == nil)  // cópia no mesmo pai com outro nome
        #expect(v("ou=a,dc=x", "dc=x", rdn: "ou=a2") == nil)         // "mover" no mesmo pai = renomear
        #expect(v("ou=a,dc=x", "ou=b,dc=x", same: false) == .crossConnectionMove)
        #expect(v("ou=a,dc=x", "ou=b,dc=x", .copy, same: false) == nil)
        #expect(v("ou=a,dc=x", "ou=b,dc=x", rdn: " ") == .emptyRDN)
        #expect(v("ou=a,dc=x", "ou=b,dc=x", rdn: "semigual") == .invalidRDN)
        #expect(v("ou=a,dc=x", "ou=b,dc=x", rdn: "ou=a,ou=c") == .invalidRDN)
        #expect(v("ou=a,dc=x", "ou=b,dc=x") == nil)
        #expect(EntryTransfer.destinationDN(source: "uid=a,ou=p,dc=x", targetParent: "ou=q,dc=x") == "uid=a,ou=q,dc=x")
        #expect(EntryTransfer.destinationDN(source: "uid=a,ou=p,dc=x", targetParent: "ou=q,dc=x", newRDN: "uid=b") == "uid=b,ou=q,dc=x")
    }

    @Test func copyPlan() {
        let entries = [
            LDAPEntry(dn: "uid=a,ou=src,dc=x", attributes: [LDAPAttribute(name: "uid", strings: ["a"]),
                                                            LDAPAttribute(name: "cn", strings: ["A"])]),
            LDAPEntry(dn: "ou=src,dc=x", attributes: [LDAPAttribute(name: "objectClass", strings: ["organizationalUnit"]),
                                                      LDAPAttribute(name: "ou", strings: ["src"]),
                                                      LDAPAttribute(name: "entryUUID", strings: ["123"])]),
            LDAPEntry(dn: "cn=g,ou=sub,ou=src,dc=x", attributes: [LDAPAttribute(name: "cn", strings: ["g"])]),
            LDAPEntry(dn: "ou=sub,ou=src,dc=x", attributes: [LDAPAttribute(name: "ou", strings: ["sub"])]),
            LDAPEntry(dn: "ou=outra,dc=x", attributes: []),
        ]
        let plan = EntryTransfer.copyPlan(entries: entries, source: "ou=src,dc=x", targetParent: "ou=dst,dc=y",
                                          newRDN: "ou=copia", exclude: ["entryuuid"])
        #expect(plan.map(\.dn) == ["ou=copia,ou=dst,dc=y", "uid=a,ou=copia,ou=dst,dc=y",
                                   "ou=sub,ou=copia,ou=dst,dc=y", "cn=g,ou=sub,ou=copia,ou=dst,dc=y"])
        // RDN novo com o mesmo atributo: troca o valor; operacional excluído.
        #expect(plan[0].strings("ou") == ["copia"])
        #expect(plan[0].attribute("entryUUID") == nil)
        // Filhos mantêm os próprios atributos.
        #expect(plan[1].strings("uid") == ["a"])

        // RDN com outro atributo: acrescenta o valor.
        let p2 = EntryTransfer.copyPlan(entries: [entries[0]], source: "uid=a,ou=src,dc=x", targetParent: "ou=src,dc=x",
                                        newRDN: "cn=Copia de A")
        #expect(p2[0].dn == "cn=Copia de A,ou=src,dc=x")
        #expect(Set(p2[0].strings("cn")) == ["A", "Copia de A"])
        #expect(p2[0].strings("uid") == ["a"])
    }
}
