import Foundation
import Testing
@testable import LDAPKit

@Suite struct ActiveDirectoryUnitTests {
    @Test func guidAndSid() throws {
        let g = try #require(Data(base64Encoded: "vcWbuC3hNEijjmJlGOC06w=="))
        #expect(ActiveDirectory.guid(g) == "b89bc5bd-e12d-4834-a38e-626518e0b4eb")
        #expect(ActiveDirectory.guidData("{B89BC5BD-E12D-4834-A38E-626518E0B4EB}") == g)
        #expect(ActiveDirectory.guid(Data([1, 2])) == nil)
        #expect(ActiveDirectory.filterEscape(Data([0xbd, 0x0a])) == "\\bd\\0a")

        let s = try #require(Data(base64Encoded: "AQUAAAAAAAUVAAAA2kRLr64RGoLvJ2+eTwQAAA=="))
        #expect(ActiveDirectory.sid(s) == "S-1-5-21-2940945626-2182746542-2658084847-1103")
        #expect(ActiveDirectory.sid(Data([1, 1, 0, 0, 0, 0, 0, 5, 18, 0, 0, 0])) == "S-1-5-18")  // SYSTEM
        #expect(ActiveDirectory.sid(Data([1, 5, 0])) == nil)
    }

    @Test func fileTimeAndFlags() {
        let d = ActiveDirectory.fileTime("134405638158346690")!
        let c = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: d)
        #expect((c.year, c.month, c.day, c.hour, c.minute, c.second) == (2026, 12, 1, 1, 56, 55))
        #expect(ActiveDirectory.fileTime("0") == nil)
        #expect(ActiveDirectory.fileTime("9223372036854775807") == nil)
        #expect(ActiveDirectory.describe(attribute: "accountExpires", value: Data("9223372036854775807".utf8))!.contains("nunca expira"))
        #expect(ActiveDirectory.describe(attribute: "pwdLastSet", value: Data("0".utf8)) == "0 — troca obrigatória no próximo logon")
        #expect(ActiveDirectory.describe(attribute: "lastLogon", value: Data("0".utf8)) == "0 — nunca")

        #expect(ActiveDirectory.uacDescription(514) == "514 — ACCOUNTDISABLE | NORMAL_ACCOUNT")
        #expect(ActiveDirectory.uacDescription(66048) == "66048 — NORMAL_ACCOUNT | DONT_EXPIRE_PASSWORD")
        #expect(ActiveDirectory.groupTypeDescription(-2147483646).contains("segurança, escopo global"))
        #expect(ActiveDirectory.groupTypeDescription(8).contains("distribuição, escopo universal"))
        #expect(ActiveDirectory.describe(attribute: "sAMAccountType", value: Data("805306368".utf8)) == "805306368 — usuário")
        #expect(ActiveDirectory.describe(attribute: "cn", value: Data("x".utf8)) == nil)
    }

    @Test func detectionAndBases() {
        let root = LDAPEntry(dn: "", attributes: [
            LDAPAttribute(name: "supportedCapabilities", strings: ["1.2.840.113556.1.4.800", "1.2.840.113556.1.4.1670"]),
            LDAPAttribute(name: "namingContexts", strings: ["CN=Configuration,DC=ad,DC=x", "DC=ad,DC=x", "DC=DomainDnsZones,DC=ad,DC=x"]),
            LDAPAttribute(name: "defaultNamingContext", strings: ["DC=ad,DC=x"]),
            LDAPAttribute(name: "domainFunctionality", strings: ["4"]),
            LDAPAttribute(name: "supportedControl", strings: ["1.2.840.113556.1.4.805"]),
        ])
        #expect(ActiveDirectory.isActiveDirectory(root))
        #expect(!ActiveDirectory.isActiveDirectory(LDAPEntry(dn: "", attributes: [])))
        #expect(ActiveDirectory.orderedBases(root).first == "DC=ad,DC=x")
        #expect(ActiveDirectory.orderedBases(root).count == 3)
        let info = ActiveDirectory.info(root)
        #expect(info.domainFunctionality == "Windows Server 2008 R2")
        #expect(info.supportsTreeDelete)
    }

    @Test func rangeOption() {
        #expect(RangeOption.parse("member;range=0-1499") == RangeOption(base: "member", low: 0, high: 1499))
        #expect(RangeOption.parse("member;range=1500-*") == RangeOption(base: "member", low: 1500, high: nil))
        #expect(RangeOption.parse("member;range=1500-*")?.next == nil)
        #expect(RangeOption.parse("member;range=0-1499")?.next == 1500)
        #expect(RangeOption.parse("userCertificate;binary;Range=0-9")?.base == "userCertificate;binary")
        #expect(RangeOption.parse("member") == nil)
        #expect(RangeOption.parse("member;range=a-b") == nil)
        #expect(RangeOption.parse("member;range=10-5") == nil)
    }

    @Test func unicodePwd() {
        #expect(ActiveDirectory.unicodePwd("ab") == Data([0x22, 0, 0x61, 0, 0x62, 0, 0x22, 0]))
        #expect(ActiveDirectory.unicodePwd("é").count == 6)
    }

    @Test func accountState() {
        let e = LDAPEntry(dn: "cn=x", attributes: [
            LDAPAttribute(name: "objectClass", strings: ["top", "person", "user"]),
            LDAPAttribute(name: "userAccountControl", strings: ["514"]),
            LDAPAttribute(name: "lockoutTime", strings: ["134405638158346690"]),
            LDAPAttribute(name: "pwdLastSet", strings: ["0"]),
        ])
        let s = ActiveDirectory.accountState(e)!
        #expect(s.isDisabled && s.isLocked && s.mustChangePassword)
        #expect(ActiveDirectory.isAccount(e))
    }
}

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
