import Foundation
import Testing
@testable import LDAPCore

@Suite struct SchemaEditingTests {
    /// Schema mínimo para validação.
    var schema: LDAPSchema {
        LDAPSchema(entry: LDAPEntry(dn: "cn=Subschema", attributes: [
            LDAPAttribute(name: "objectClasses", strings: [
                "( 2.5.6.0 NAME 'top' ABSTRACT MUST objectClass )",
                "( 2.5.6.6 NAME 'person' SUP top STRUCTURAL MUST ( sn $ cn ) MAY description )",
                "( 1.3.6.1.4.1.5322.13.1.1 NAME 'namedObject' SUP top AUXILIARY MAY cn )",
            ]),
            LDAPAttribute(name: "attributeTypes", strings: [
                "( 2.5.4.0 NAME 'objectClass' EQUALITY objectIdentifierMatch SYNTAX 1.3.6.1.4.1.1466.115.121.1.38 )",
                "( 2.5.4.41 NAME 'name' EQUALITY caseIgnoreMatch SUBSTR caseIgnoreSubstringsMatch SYNTAX 1.3.6.1.4.1.1466.115.121.1.15{32768} )",
                "( 2.5.4.3 NAME ( 'cn' 'commonName' ) SUP name )",
                "( 2.5.4.4 NAME ( 'sn' 'surname' ) SUP name )",
                "( 2.5.4.13 NAME 'description' SUP name )",
            ]),
            LDAPAttribute(name: "ldapSyntaxes", strings: [
                "( 1.3.6.1.4.1.1466.115.121.1.15 DESC 'Directory String' )",
                "( 1.3.6.1.4.1.1466.115.121.1.27 DESC 'Integer' )",
            ]),
            LDAPAttribute(name: "matchingRules", strings: [
                "( 2.5.13.2 NAME 'caseIgnoreMatch' SYNTAX 1.3.6.1.4.1.1466.115.121.1.15 )",
                "( 2.5.13.14 NAME 'integerMatch' SYNTAX 1.3.6.1.4.1.1466.115.121.1.27 )",
            ]),
        ]))
    }

    @Test func attributeRoundTrip() throws {
        var a = AttributeTypeDraft()
        a.oid = "1.3.6.1.4.1.99999.1.1"
        a.names = ["employeeBadge", "badge"]
        a.desc = "Crachá do funcionário (d'Ávila)"
        a.equality = "integerMatch"
        a.syntax = "1.3.6.1.4.1.1466.115.121.1.27"
        a.syntaxLength = 10
        a.singleValue = true
        a.extensions = [SchemaExtension(name: "X-ORIGIN", values: ["LDAP Directory Studio"])]
        #expect(a.definition == "( 1.3.6.1.4.1.99999.1.1 NAME ( 'employeeBadge' 'badge' ) DESC 'Crachá do funcionário (d\\27Ávila)' EQUALITY integerMatch SYNTAX 1.3.6.1.4.1.1466.115.121.1.27{10} SINGLE-VALUE X-ORIGIN 'LDAP Directory Studio' )")
        let parsed = try #require(SchemaParser.parse(a.definition))
        #expect(AttributeTypeDraft(parsed) == a)
    }

    @Test func objectClassRoundTrip() throws {
        var o = ObjectClassDraft()
        o.oid = "1.3.6.1.4.1.99999.2.1"
        o.names = ["badgeHolder"]
        o.kind = .auxiliary
        o.must = ["employeeBadge"]
        o.may = ["description", "cn"]
        #expect(o.definition == "( 1.3.6.1.4.1.99999.2.1 NAME 'badgeHolder' SUP top AUXILIARY MUST employeeBadge MAY ( description $ cn ) )")
        #expect(ObjectClassDraft(try #require(SchemaParser.parse(o.definition))) == o)
    }

    @Test func parsesConfigPrefixedValues() throws {
        let d = try #require(SchemaParser.parse("{12}( 1.2.3.4 NAME 'x' SUP name )"))
        #expect(d.oid == "1.2.3.4")
        #expect(d.name == "x")
    }

    @Test func roundTripsRealDefinitions() throws {
        // Definições reais devem sobreviver a parse → rascunho → texto → parse.
        for raw in [
            "( 2.5.4.3 NAME ( 'cn' 'commonName' ) DESC 'RFC4519: common name(s) for which the entity is known by' SUP name )",
            "( 1.3.6.1.1.1.1.0 NAME 'uidNumber' DESC 'RFC2307: An integer uniquely identifying a user in an administrative domain' EQUALITY integerMatch ORDERING integerOrderingMatch SYNTAX 1.3.6.1.4.1.1466.115.121.1.27 SINGLE-VALUE )",
            "( 2.5.18.1 NAME 'createTimestamp' EQUALITY generalizedTimeMatch ORDERING generalizedTimeOrderingMatch SYNTAX 1.3.6.1.4.1.1466.115.121.1.24 SINGLE-VALUE NO-USER-MODIFICATION USAGE directoryOperation )",
        ] {
            let a = AttributeTypeDraft(try #require(SchemaParser.parse(raw)))
            #expect(a.definition == raw)
        }
        let oc = "( 2.16.840.1.113730.3.2.2 NAME 'inetOrgPerson' DESC 'RFC2798: Internet Organizational Person' SUP organizationalPerson STRUCTURAL MAY ( audio $ businessCategory $ carLicense ) )"
        #expect(ObjectClassDraft(try #require(SchemaParser.parse(oc))).definition == oc)
    }

    @Test func validation() {
        func errors(_ d: SchemaDraft, original: String? = nil) -> [String] {
            SchemaValidator.validate(d, in: schema, original: original).filter { $0.severity == .error }.map(\.message)
        }
        var a = AttributeTypeDraft()
        a.oid = "1.2.3"
        a.names = ["novoAtributo"]
        a.syntax = "1.3.6.1.4.1.1466.115.121.1.15"
        #expect(errors(.attributeType(a)).isEmpty)

        var bad = a
        bad.oid = "1.2.03"
        bad.names = ["9x", "cn"]
        bad.syntax = ""
        let e = errors(.attributeType(bad))
        #expect(e.contains { $0.contains("OID inválido") })
        #expect(e.contains { $0.contains("Nome inválido \"9x\"") })
        #expect(e.contains { $0.contains("\"cn\" já é usado") })
        #expect(e.contains { $0.contains("SUP") })

        var dupOID = a
        dupOID.oid = "2.5.4.3"
        #expect(errors(.attributeType(dupOID)).contains { $0.contains("já é usado por cn") })
        // Editando o próprio elemento não há conflito.
        var editCN = AttributeTypeDraft(schema.attributeType("cn")!)
        editCN.desc = "nova descrição"
        #expect(errors(.attributeType(editCN), original: "2.5.4.3").isEmpty)

        var noUserMod = a
        noUserMod.noUserModification = true
        #expect(!errors(.attributeType(noUserMod)).isEmpty)

        var o = ObjectClassDraft()
        o.oid = "1.2.4"
        o.names = ["minhaClasse"]
        o.must = ["cn"]
        o.may = ["naoExiste"]
        o.sup = ["namedObject"] // estrutural herdando de auxiliar
        let oe = errors(.objectClass(o))
        #expect(oe.contains { $0.contains("naoExiste") })
        #expect(oe.contains { $0.contains("não pode herdar de classe auxiliar") })
    }

    @Test func uuidOID() {
        let oid = SchemaOID.uuidOID(UUID(uuidString: "f81d4fae-7dec-11d0-a765-00a0c91e6bf6")!)
        // Exemplo da ITU-T X.667 / RFC 4122.
        #expect(oid == "2.25.329800735698586629295641978511506172918")
        #expect(SchemaValidator.isNumericOID(SchemaOID.uuidOID()))
    }

    @Test func plans() {
        var a = AttributeTypeDraft(); a.oid = "1.2.3"; a.names = ["a1"]; a.syntax = "1.3.6.1.4.1.1466.115.121.1.15"
        var o = ObjectClassDraft(); o.oid = "1.2.4"; o.names = ["c1"]; o.must = ["a1"]
        // Classes depois dos atributos, mesmo se informadas antes.
        let changes = [SchemaChange(draft: .objectClass(o)), SchemaChange(draft: .attributeType(a))]

        let newEntry = SchemaChangePlan.make(changes, target: .configNewEntry(name: "empresa"))
        guard case .add(let dn, let attrs) = newEntry.operations.first else { Issue.record("esperado add"); return }
        #expect(dn == "cn=empresa,cn=schema,cn=config")
        #expect(attrs.first { $0.name == "olcAttributeTypes" }?.stringValues == [a.definition])
        #expect(attrs.first { $0.name == "olcObjectClasses" }?.stringValues == [o.definition])
        #expect(newEntry.ldif.contains("changetype: add"))

        let replace = SchemaChangePlan.make([SchemaChange(draft: .attributeType(a), replacing: "( 1.2.3 NAME 'a1' )")],
                                            target: .subschema(dn: "cn=schema"))
        guard case .modify(_, let mods) = replace.operations.first else { Issue.record("esperado modify"); return }
        #expect(mods.map(\.operation) == [.delete, .add])
        #expect(mods.allSatisfy { $0.attribute == "attributeTypes" })

        let file = SchemaExport.openLDAPSchemaFile([.objectClass(o), .attributeType(a)])
        #expect(file.hasPrefix("attributetype ( 1.2.3"))
        #expect(file.contains("objectclass ( 1.2.4"))
    }
}
