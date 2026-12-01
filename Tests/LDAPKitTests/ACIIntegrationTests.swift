import Foundation
import Testing
@testable import LDAPKit

/// olcAccess no OpenLDAP de teste (ldap-teste: cn=admin,cn=config / config). Restaura as regras no final.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_IT"] == "1"), .serialized)
struct OpenLDAPAccessIntegrationTests {
    let port = Int(ProcessInfo.processInfo.environment["LDAP_IT_PORT"] ?? "3389")!

    func connect(_ dn: String, _ pw: String) async throws -> LDAPConnection {
        let c = LDAPConnection(config: LDAPConnectionConfig(host: "127.0.0.1", port: port, bindDN: dn, sizeLimit: 0), password: pw)
        try await c.connect()
        return c
    }

    @Test func simulatorMatchesServer() async throws {
        let admin = try await connect("cn=admin,dc=example,dc=org", "admin")
        let u1 = "uid=user0001,ou=People,dc=example,dc=org", u2 = "uid=user0002,ou=People,dc=example,dc=org"
        for (dn, pw) in [(u1, "senha1"), (u2, "senha2")] {
            try await admin.modify(dn: dn, modifications: [LDAPModification(.replace, "userPassword", strings: [pw])])
        }

        let cfg = try await connect("cn=admin,cn=config", "config")
        let dbs = try await cfg.accessDatabases()
        let mdb = try #require(dbs.first { $0.suffixes.contains("dc=example,dc=org") })
        #expect(mdb.parseErrors.isEmpty)
        #expect(dbs.contains { $0.isFrontend } && dbs.contains { $0.isConfig })
        let frontend = dbs.first { $0.isFrontend }?.rules ?? []
        let original = mdb.rules

        var rules = original
        let groupsRule = try OpenLDAPAccess.parse(
            "to dn.subtree=\"ou=Groups,dc=example,dc=org\" by dn.exact=\"\(u1)\" read by * none")
        rules.insert(groupsRule, at: 1)
        try await cfg.replaceAccessRules(databaseDN: mdb.dn, rules: rules)

        do {
            let reread = try #require(try await cfg.accessDatabases().first { $0.dn == mdb.dn })
            #expect(reread.rules.map(\.text) == rules.map(\.text))

            func predict(_ target: String, _ attr: String, _ who: String) -> OpenLDAPAccessSimulator.Decision {
                OpenLDAPAccessSimulator.evaluate(rules, frontend: frontend, rootDN: mdb.rootDN,
                                                 request: .init(targetDN: target, attribute: attr, requesterDN: who))
            }
            let group = "cn=admins,ou=Groups,dc=example,dc=org"
            let c1 = try await connect(u1, "senha1")
            let c2 = try await connect(u2, "senha2")

            // user0001 lê o grupo; user0002 não.
            #expect(predict(group, "cn", u1).allows("read"))
            #expect(try await c1.entry(group, attributes: ["cn"])?.first("cn") == "admins")
            #expect(!predict(group, "cn", u2).allows("read"))
            #expect(try await c2.entry(group, attributes: ["cn"])?.first("cn") == nil)

            // Regra original {2}: self read, outros nada.
            #expect(predict(u1, "cn", u1).allows("read"))
            #expect(try await c1.entry(u1, attributes: ["cn"])?.first("cn") == "Usuário 1")
            #expect(!predict(u2, "cn", u1).allows("read"))
            #expect(try await c1.entry(u2, attributes: ["cn"])?.first("cn") == nil)
            // self write só na senha (regra {1} original, agora {2}).
            #expect(predict(u1, "userPassword", u1).allows("write"))
            #expect(!predict(u1, "cn", u1).allows("write"))
            await #expect(throws: LDAPError.self) {
                try await c1.modify(dn: u1, modifications: [LDAPModification(.replace, "cn", strings: ["x"])])
            }
        }
        try await cfg.replaceAccessRules(databaseDN: mdb.dn, rules: original)
        let restored = try #require(try await cfg.accessDatabases().first { $0.dn == mdb.dn })
        #expect(restored.rules.map(\.text) == original.map(\.text))
    }

    @Test func noPermissionHint() async throws {
        let admin = try await connect("cn=admin,dc=example,dc=org", "admin")
        do {
            try await admin.replaceAccessRules(databaseDN: "olcDatabase={1}mdb,cn=config", rules: [])
            Issue.record("deveria falhar")
        } catch let e as LDAPError {
            #expect(e.errorDescription?.contains("cn=admin,cn=config") == true)
        }
    }
}

/// ACIs no 389-DS de teste (ds389-teste, porta 3391, cn=Directory Manager / admin-teste).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_389_IT"] == "1"), .serialized)
struct DSACIIntegrationTests {
    let port = Int(ProcessInfo.processInfo.environment["LDAP_389_PORT"] ?? "3391")!
    let suffix = "dc=example,dc=com"

    func connect(_ dn: String, _ pw: String) async throws -> LDAPConnection {
        let c = LDAPConnection(config: LDAPConnectionConfig(host: "127.0.0.1", port: port, bindDN: dn, sizeLimit: 0), password: pw)
        try await c.connect()
        return c
    }

    @Test func parsesAllServerACIs() async throws {
        let dm = try await connect("cn=Directory Manager", "admin-teste")
        let r = try await dm.search(base: suffix, filter: "(aci=*)", attributes: ["aci"])
        let values = r.entries.flatMap { $0.strings("aci") }
        #expect(values.count >= 5)
        for v in values {
            let aci = try DSACIParser.parse(v)
            #expect(try DSACIParser.parse(aci.text) == aci)
        }
    }

    @Test func effectiveRightsAndRealAccess() async throws {
        let dm = try await connect("cn=Directory Manager", "admin-teste")
        let ana = "uid=ana,ou=people,\(suffix)"
        _ = try? await dm.delete(dn: ana)
        try await dm.add(dn: ana, attributes: [
            LDAPAttribute(name: "objectClass", strings: ["inetOrgPerson"]),
            LDAPAttribute(name: "uid", strings: ["ana"]), LDAPAttribute(name: "cn", strings: ["Ana"]),
            LDAPAttribute(name: "sn", strings: ["Teste"]), LDAPAttribute(name: "userPassword", strings: ["senha-ana"]),
        ])
        let target = "ou=services,\(suffix)"
        let original = try #require(try await dm.entry(target, attributes: ["aci"])).strings("aci").map { try DSACIParser.parse($0) }

        // Antes: ana não lê a descrição de ou=services.
        let before = try await dm.effectiveRights(on: target, for: ana)
        #expect(before.attributes.first { $0.name.lowercased() == "description" }?.rights.contains("r") != true)

        var aci = DSACI()
        aci.name = "LDAP Directory Studio teste: ana lê services"
        aci.targets = [DSACITarget(.targetattr, "*")]
        aci.permissions = [DSACIPermission(rights: ["read", "search", "compare"],
                                           conditions: [DSBindCondition(.userdn, "=", "ldap:///\(ana)")])]
        #expect(DSACIParser.issues(aci).allSatisfy { $0.severity != .error })
        try await dm.replaceACIs(dn: target, acis: original + [aci])

        do {
            let after = try await dm.effectiveRights(on: target, for: ana)
            #expect(after.entry.contains("v"))
            #expect(after.attributes.first { $0.name.lowercased() == "ou" }?.rights.contains("r") == true)
            // Anônimo continua sem acesso.
            let anon = try await dm.effectiveRights(on: target, for: nil)
            #expect(anon.attributes.first { $0.name.lowercased() == "description" }?.rights.contains("r") != true)

            let c = try await connect(ana, "senha-ana")
            #expect(try await c.entry(target, attributes: ["ou"])?.first("ou") == "services")
        }
        try await dm.replaceACIs(dn: target, acis: original)
        #expect(try await dm.entry(target, attributes: ["aci"])?.strings("aci").count == original.count)
        try await dm.delete(dn: ana)
    }
}
