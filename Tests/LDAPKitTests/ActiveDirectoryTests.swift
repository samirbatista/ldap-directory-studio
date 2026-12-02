import Foundation
import Testing
@testable import LDAPKit

/// Requer `scripts/test-server-ad.sh` (Samba AD DC em 127.0.0.1:3392/6638).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_AD_IT"] == "1"), .serialized)
struct ActiveDirectoryIntegrationTests {
    static let base = "DC=ad,DC=example,DC=test"

    func connect(bind: String = "Administrator@ad.example.test", password: String = "Senha-Teste-1",
                 ldaps: Bool = false) async throws -> LDAPConnection {
        var cfg = LDAPConnectionConfig(host: "127.0.0.1", port: ldaps ? 6638 : 3392, bindDN: bind, sizeLimit: 0)
        if ldaps { cfg.encryption = .ldaps; cfg.trustAllCertificates = true }
        let c = LDAPConnection(config: cfg, password: password)
        try await c.connect()
        return c
    }

    @Test func bindFormsAndDetection() async throws {
        for bind in ["Administrator@ad.example.test", "ADEXAMPLE\\Administrator",
                     "CN=Administrator,CN=Users,\(Self.base)"] {
            let c = try await connect(bind: bind)
            let root = try await c.rootDSE()
            #expect(ActiveDirectory.isActiveDirectory(root))
            #expect(ActiveDirectory.orderedBases(root).first == Self.base)
            await c.disconnect()
        }
    }

    @Test func decodesUser() async throws {
        let c = try await connect()
        let r = try await c.search(base: Self.base, scope: .subtree, filter: "(sAMAccountName=ana.silva)",
                                   attributes: ["objectGUID", "objectSid", "userAccountControl", "pwdLastSet"])
        let e = try #require(r.entries.first)
        let sid = try #require(ActiveDirectory.sid(e.attribute("objectSid")!.values[0]))
        #expect(sid.hasPrefix("S-1-5-21-"))
        let guid = try #require(ActiveDirectory.guid(e.attribute("objectGUID")!.values[0]))
        // Busca pelo GUID com o valor escapado.
        let byGuid = try await c.search(base: Self.base, scope: .subtree,
                                        filter: "(objectGUID=\(ActiveDirectory.filterEscape(ActiveDirectory.guidData(guid)!)))",
                                        attributes: ["sAMAccountName"])
        #expect(byGuid.entries.first?.first("sAMAccountName") == "ana.silva")
    }

    @Test func rangeRetrievalFollowsAllRanges() async throws {
        let c = try await connect()
        let dn = "CN=Grupo Grande,CN=Users,\(Self.base)"
        // O Samba só usa faixas se pedidas; o AD real responde sempre member;range=0-1499.
        let e = try #require(try await c.entry(dn, attributes: ["member;range=0-99"]))
        #expect(e.attribute("member")?.values.count == 1600)
        #expect(!e.attributes.contains { $0.name.contains(";") })
    }

    @Test func accountActions() async throws {
        let c = try await connect(ldaps: true)
        let dn = "CN=Conta Teste,CN=Users,\(Self.base)"
        _ = try? await c.delete(dn: dn)
        try await c.add(dn: dn, attributes: [
            LDAPAttribute(name: "objectClass", strings: ["user"]),
            LDAPAttribute(name: "sAMAccountName", strings: ["conta.teste"]),
            LDAPAttribute(name: "userPrincipalName", strings: ["conta.teste@ad.example.test"]),
        ])
        // Sem senha a conta nasce desabilitada (514).
        func state() async throws -> ActiveDirectory.AccountState {
            let e = try #require(try await c.entry(dn, attributes: ["userAccountControl", "lockoutTime", "pwdLastSet"]))
            return try #require(ActiveDirectory.accountState(e))
        }
        #expect(try await state().isDisabled)

        try await c.setADPassword(dn: dn, password: "Nova-Senha-1")
        try await c.setUserAccountControl(dn: dn, flag: ActiveDirectory.accountDisabled, enabled: false)
        #expect(try await !state().isDisabled)

        // A nova senha funciona.
        let user = try await connect(bind: "conta.teste@ad.example.test", password: "Nova-Senha-1")
        // (o Samba não implementa WhoAmI; uma busca autenticada basta)
        let me = try await user.search(base: Self.base, scope: .subtree, filter: "(sAMAccountName=conta.teste)", attributes: ["cn"])
        #expect(me.entries.first?.dn == dn)
        await user.disconnect()

        try await c.setMustChangePassword(dn: dn, true)
        #expect(try await state().mustChangePassword)
        try await c.setMustChangePassword(dn: dn, false)
        #expect(try await !state().mustChangePassword)

        try await c.unlockADAccount(dn: dn)
        #expect(try await !state().isLocked)

        try await c.setUserAccountControl(dn: dn, flag: ActiveDirectory.accountDisabled, enabled: true)
        #expect(try await state().isDisabled)
        try await c.delete(dn: dn)
    }

    @Test func treeDelete() async throws {
        let c = try await connect()
        let ou = "OU=Arvore,\(Self.base)"
        _ = try? await c.treeDelete(dn: ou)
        try await c.add(dn: ou, attributes: [LDAPAttribute(name: "objectClass", strings: ["organizationalUnit"])])
        try await c.add(dn: "OU=Filha,\(ou)", attributes: [LDAPAttribute(name: "objectClass", strings: ["organizationalUnit"])])
        try await c.add(dn: "CN=Contato,OU=Filha,\(ou)", attributes: [LDAPAttribute(name: "objectClass", strings: ["contact"])])
        await #expect(throws: LDAPError.self) { try await c.delete(dn: ou) }  // notAllowedOnNonLeaf
        try await c.treeDelete(dn: ou)
        #expect(try await c.entry(ou) == nil)
    }
}
