import Foundation
import Testing
@testable import LDAPKit

/// Escrita de schema no cn=config do OpenLDAP (servidor `ldap-teste`, admin do cn=config: cn=admin,cn=config / config).
/// O OpenLDAP 2.4 não remove elementos de schema, então cada execução usa nomes/OIDs novos.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_IT"] == "1"), .serialized)
struct SchemaWriteIntegrationTests {
    let suffix = String(Int(Date().timeIntervalSince1970))
    let port = Int(ProcessInfo.processInfo.environment["LDAP_IT_PORT"] ?? "3389")!

    func configConnection() async throws -> LDAPConnection {
        let c = LDAPConnection(config: LDAPConnectionConfig(host: "127.0.0.1", port: port, bindDN: "cn=admin,cn=config",
                                                            baseDN: "cn=config"), password: "config")
        try await c.connect()
        return c
    }

    func dataConnection() async throws -> LDAPConnection {
        let c = LDAPConnection(config: LDAPConnectionConfig(host: "127.0.0.1", port: port, bindDN: "cn=admin,dc=example,dc=org",
                                                            baseDN: "dc=example,dc=org"), password: "admin")
        try await c.connect()
        return c
    }

    func schema(_ c: LDAPConnection) async throws -> LDAPSchema {
        let e = try #require(try await c.entry("cn=Subschema", attributes: ["objectClasses", "attributeTypes", "ldapSyntaxes", "matchingRules"]))
        return LDAPSchema(entry: e)
    }

    @Test func createEntryUseItAndExtend() async throws {
        let cfg = try await configConnection()
        let before = try await schema(cfg)

        var attr = AttributeTypeDraft()
        attr.oid = SchemaOID.uuidOID()
        attr.names = ["lsBadge\(suffix)"]
        attr.desc = "Crachá (teste do LDAP Directory Studio)"
        attr.equality = "caseIgnoreMatch"
        attr.syntax = "1.3.6.1.4.1.1466.115.121.1.15"
        attr.syntaxLength = 64
        attr.singleValue = true

        var cls = ObjectClassDraft()
        cls.oid = SchemaOID.uuidOID()
        cls.names = ["lsBadgeHolder\(suffix)"]
        cls.kind = .auxiliary
        cls.must = [attr.names[0]]

        // A validação considera os atributos ainda não gravados no mesmo lote.
        #expect(SchemaValidator.validate(.attributeType(attr), in: before).allSatisfy { $0.severity != .error })

        let entryName = "lstest\(suffix)"
        try await cfg.apply(SchemaChangePlan.make([SchemaChange(draft: .objectClass(cls)), SchemaChange(draft: .attributeType(attr))],
                                                  target: .configNewEntry(name: entryName)))

        let after = try await schema(cfg)
        let at = try #require(after.attributeType(attr.names[0]))
        #expect(AttributeTypeDraft(at) == attr)
        #expect(after.objectClass(cls.names[0])?.kind == .auxiliary)

        let entries = try await cfg.configSchemaEntries()
        let created = try #require(entries.first { $0.name == entryName })
        #expect(created.rawValue(forOID: attr.oid, kind: .attributeType) != nil)

        // A nova classe auxiliar funciona numa entrada real.
        let data = try await dataConnection()
        let dn = "uid=user0003,ou=People,dc=example,dc=org"
        try await data.modify(dn: dn, modifications: [
            LDAPModification(.add, "objectClass", strings: [cls.names[0]]),
            LDAPModification(.add, attr.names[0], strings: ["ABC-123"]),
        ])
        #expect(try await data.entry(dn)?.first(attr.names[0]) == "ABC-123")
        try await data.modify(dn: dn, modifications: [
            LDAPModification(.delete, "objectClass", strings: [cls.names[0]]),
            LDAPModification(.delete, attr.names[0], []),
        ])

        // Acrescenta mais um atributo na entrada de schema existente.
        var extra = AttributeTypeDraft()
        extra.oid = SchemaOID.uuidOID()
        extra.names = ["lsExtra\(suffix)"]
        extra.sup = "name"
        try await cfg.apply(SchemaChangePlan.make([SchemaChange(draft: .attributeType(extra))], target: .configEntry(created)))
        #expect(try await schema(cfg).attributeType(extra.names[0]) != nil)

        // Alterar um elemento existente (delete + add do valor). O 2.4.57 aceita; se o servidor recusar, a dica deve aparecer.
        var changed = attr
        changed.desc = "alterado"
        let raw = try #require(try await cfg.configSchemaEntries().first { $0.name == entryName }?
            .rawValue(forOID: attr.oid, kind: .attributeType))
        do {
            try await cfg.apply(SchemaChangePlan.make([SchemaChange(draft: .attributeType(changed), replacing: raw)],
                                                      target: .configEntry(created)))
            // Servidores mais novos aceitam; aí a descrição deve ter mudado.
            #expect(try await schema(cfg).attributeType(attr.names[0])?.desc == "alterado")
        } catch let e as LDAPError {
            #expect(e.errorDescription?.contains("outro OID") == true)
        }
    }

    @Test func subschemaWriteIsRejectedWithHint() async throws {
        let data = try await dataConnection()
        var a = AttributeTypeDraft()
        a.oid = SchemaOID.uuidOID(); a.names = ["lsSub\(suffix)"]; a.sup = "name"
        do {
            try await data.apply(SchemaChangePlan.make([SchemaChange(draft: .attributeType(a))], target: .subschema(dn: "cn=Subschema")))
            Issue.record("o OpenLDAP não deveria aceitar")
        } catch let e as LDAPError {
            #expect(e.errorDescription?.contains("cn=config") == true)
        }
    }

    @Test func noPermissionHint() async throws {
        // O admin dos dados não pode escrever no cn=config.
        let data = try await dataConnection()
        var a = AttributeTypeDraft()
        a.oid = SchemaOID.uuidOID(); a.names = ["lsNoPerm\(suffix)"]; a.sup = "name"
        do {
            try await data.apply(SchemaChangePlan.make([SchemaChange(draft: .attributeType(a))], target: .configNewEntry(name: "np\(suffix)")))
            Issue.record("deveria falhar")
        } catch let e as LDAPError {
            #expect(e.errorDescription?.contains("cn=admin,cn=config") == true)
        }
    }
}
