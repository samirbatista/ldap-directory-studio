import Foundation
import Testing
@testable import LDAPCore

@Suite struct DNTests {
    @Test func splitsWithEscapes() {
        #expect(DN.components("cn=Silva\\, João,ou=People,dc=example,dc=org")
                == ["cn=Silva\\, João", "ou=People", "dc=example", "dc=org"])
        #expect(DN.rdn("ou=People,dc=example,dc=org") == "ou=People")
        #expect(DN.parent("ou=People,dc=example,dc=org") == "dc=example,dc=org")
        #expect(DN.splitRDN("cn=Silva\\, João")?.value == "Silva, João")
        #expect(DN.isDescendant("cn=a,ou=People,dc=x", of: "dc=X"))
        #expect(!DN.isDescendant("dc=x", of: "dc=x"))
    }
}

@Suite struct LDIFTests {
    @Test func roundTrip() throws {
        let e = LDAPEntry(dn: "cn=João,dc=example,dc=org", attributes: [
            LDAPAttribute(name: "objectClass", strings: ["top", "person"]),
            LDAPAttribute(name: "cn", strings: ["João"]),
            LDAPAttribute(name: "description", strings: [String(repeating: "x", count: 200)]),
            LDAPAttribute(name: "jpegPhoto", values: [Data([0, 1, 2, 255])]),
        ])
        let text = LDIF.export([e])
        #expect(text.contains("dn:: "))
        let recs = try LDIF.parse(text)
        #expect(recs == [.content(e)])
    }

    @Test func modify() throws {
        let text = """
        dn: cn=a,dc=x
        changetype: modify
        replace: mail
        mail: a@x
        -
        delete: description
        -

        dn: cn=b,dc=x
        changetype: delete
        """
        let recs = try LDIF.parse(text)
        #expect(recs.count == 2)
        #expect(recs[0] == .modify(dn: "cn=a,dc=x", [
            LDAPModification(.replace, "mail", strings: ["a@x"]),
            LDAPModification(.delete, "description", []),
        ]))
        #expect(recs[1] == .delete(dn: "cn=b,dc=x"))
    }
}

@Suite struct SchemaTests {
    @Test func parsesObjectClass() {
        let entry = LDAPEntry(dn: "cn=Subschema", attributes: [
            LDAPAttribute(name: "objectClasses", strings: [
                "( 2.5.6.0 NAME 'top' ABSTRACT MUST objectClass )",
                "( 2.5.6.6 NAME 'person' DESC 'RFC2256: a person' SUP top STRUCTURAL MUST ( sn $ cn ) MAY ( userPassword $ telephoneNumber ) )",
            ]),
            LDAPAttribute(name: "attributeTypes", strings: [
                "( 2.5.4.3 NAME ( 'cn' 'commonName' ) SUP name )",
                "( 2.5.4.41 NAME 'name' EQUALITY caseIgnoreMatch SYNTAX 1.3.6.1.4.1.1466.115.121.1.15{32768} )",
                "( 0.9.2342.19200300.100.1.60 NAME 'jpegPhoto' SYNTAX 1.3.6.1.4.1.1466.115.121.1.28 )",
            ]),
        ])
        let s = LDAPSchema(entry: entry)
        let person = s.objectClass("PERSON")
        #expect(person?.kind == .structural)
        #expect(person?.desc == "RFC2256: a person")
        #expect(s.mustAttributes(for: ["person"]) == ["sn", "cn", "objectClass"])
        #expect(s.attributeType("commonName")?.oid == "2.5.4.3")
        #expect(s.isBinary("jpegPhoto"))
        #expect(!s.isBinary("cn"))
        #expect(s.objectClass("top")?.kind == .abstract)
    }
}

@Suite struct PasswordTests {
    @Test func hashes() {
        for h in PasswordHash.allCases where h != .plain {
            #expect(PasswordHash.verify("segredo", against: h.hash("segredo")) == true)
            #expect(PasswordHash.verify("errado", against: h.hash("segredo")) == false)
        }
    }
}
