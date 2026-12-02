import Foundation
import Testing
@testable import LDAPKit

@Suite struct ReferralUnitTests {
    @Test func parsesLDAPURLs() throws {
        let u = try #require(LDAPURL("ldap://127.0.0.1:3390/ou=remoto,dc=example,dc=org??sub"))
        #expect(!u.secure && u.host == "127.0.0.1" && u.port == 3390)
        #expect(u.dn == "ou=remoto,dc=example,dc=org" && u.scope == .subtree && u.filter == nil && u.attributes.isEmpty)
        #expect(u.serverURL == "ldap://127.0.0.1:3390")

        let s = try #require(LDAPURL("LDAPS://ldap.exemplo.com/cn=Jo%C3%A3o%20Silva,dc=x?cn,mail?one?(uid=j*)"))
        #expect(s.secure && s.port == 636 && s.dn == "cn=João Silva,dc=x")
        #expect(s.attributes == ["cn", "mail"] && s.scope == .oneLevel && s.filter == "(uid=j*)")

        let v6 = try #require(LDAPURL("ldap://[2001:db8::1]:1389/dc=x??base"))
        #expect(v6.host == "2001:db8::1" && v6.port == 1389 && v6.scope == .base)
        #expect(v6.serverURL == "ldap://[2001:db8::1]:1389")

        #expect(LDAPURL("ldap://host")?.dn == nil)
        #expect(LDAPURL("ldap:///dc=x") == nil)          // sem servidor
        #expect(LDAPURL("http://x/dc=y") == nil)
        #expect(LDAPURL("ldap://h:abc/dc=y") == nil)
        #expect(LDAPURL("ldap://h/dc=y??sideways") == nil)
    }

    @Test func targetConfigKeepsIdentity() {
        var c = LDAPConnectionConfig(name: "Matriz", host: "a.exemplo.com", port: 389, encryption: .startTLS,
                                     bindDN: "cn=admin,dc=x", baseDN: "dc=x")
        c.serverCAPEM = "PEM"; c.serverTrust = .customCA
        let t = Referrals.targetConfig(for: LDAPURL("ldap://b.exemplo.com:1389/ou=y,dc=x")!, from: c)
        #expect(t.id != c.id && t.host == "b.exemplo.com" && t.port == 1389)
        #expect(t.encryption == .startTLS && t.bindDN == "cn=admin,dc=x" && t.baseDN.isEmpty)
        #expect(t.serverCAPEM.isEmpty && t.serverTrust == nil)   // outra máquina: CA própria não vale
        #expect(t.name == "Matriz → b.exemplo.com:1389")
        #expect(Referrals.targetConfig(for: LDAPURL("ldaps://b/")!, from: c).encryption == .ldaps)
        #expect(LDAPURL("ldap://A.exemplo.com:389/")!.matches(c))
    }

    @Test func configDefaultsAndDecoding() throws {
        #expect(LDAPConnectionConfig().referralHandling == .manual)
        let old = #"{"id":"6C1E1A2B-0000-4000-8000-000000000001","host":"x"}"#
        let c = try JSONDecoder().decode(LDAPConnectionConfig.self, from: Data(old.utf8))
        #expect(c.referralHandling == .manual && !c.manageDsaIT)
    }
}

/// Dois OpenLDAP: 3389 (ou=remoto é um objeto referral) e 3390 (onde ou=remoto existe de fato).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_REF_IT"] == "1"), .serialized)
struct ReferralIntegrationTests {
    static let base = "dc=example,dc=org"
    static let remote = "ou=remoto,dc=example,dc=org"

    func connect(port: Int, manageDsaIT: Bool = false, handling: ReferralHandling = .manual) async throws -> LDAPConnection {
        var cfg = LDAPConnectionConfig(host: "127.0.0.1", port: port, bindDN: "cn=admin,dc=example,dc=org", sizeLimit: 0)
        cfg.manageDsaIT = manageDsaIT
        cfg.referralHandling = handling
        let c = LDAPConnection(config: cfg, password: "admin")
        try await c.connect()
        return c
    }

    func setUp() async throws {
        let b = try await connect(port: 3390)
        _ = try? await b.deleteRecursive(dn: Self.remote)
        try await b.add(dn: Self.remote, attributes: [LDAPAttribute(name: "objectClass", strings: ["organizationalUnit"]),
                                                      LDAPAttribute(name: "ou", strings: ["remoto"])])
        for i in 1...2 {
            try await b.add(dn: "uid=r\(i),\(Self.remote)", attributes: [
                LDAPAttribute(name: "objectClass", strings: ["inetOrgPerson"]), LDAPAttribute(name: "uid", strings: ["r\(i)"]),
                LDAPAttribute(name: "cn", strings: ["Remota \(i)"]), LDAPAttribute(name: "sn", strings: ["R"])])
        }
        let a = try await connect(port: 3389, manageDsaIT: true)
        _ = try? await a.delete(dn: Self.remote)
        try await a.add(dn: Self.remote, attributes: [
            LDAPAttribute(name: "objectClass", strings: ["referral", "extensibleObject"]),
            LDAPAttribute(name: "ou", strings: ["remoto"]),
            LDAPAttribute(name: "ref", strings: ["ldap://127.0.0.1:3390/\(Self.remote)"]),
        ])
    }

    @Test func referralsAreReportedAndFollowed() async throws {
        try await setUp()
        let a = try await connect(port: 3389)

        // Listar a base: ou=remoto vem como continuação (não como entrada).
        let kids = try await a.children(of: Self.base)
        #expect(!kids.entries.contains { $0.dn == Self.remote })
        #expect(kids.referrals.contains { LDAPURL($0)?.dn == Self.remote })

        // Base dentro do referral: resultado 10 com a URL, sem erro.
        let under = try await a.search(base: "uid=r1,\(Self.remote)", scope: .base, attributes: ["cn"], paged: false)
        #expect(under.entries.isEmpty)
        #expect(under.referral.first.flatMap { LDAPURL($0)?.dn } == "uid=r1,\(Self.remote)")
        #expect(try await a.entry("uid=r1,\(Self.remote)") == nil)

        // Busca em subárvore: as pessoas remotas só aparecem seguindo o referral.
        let r = try await a.search(base: Self.base, filter: "(cn=Remota*)", attributes: ["cn"])
        #expect(r.entries.isEmpty && r.referrals.count == 1)
        let f = await Referrals.follow(r.referrals, base: Self.base, scope: .subtree, filter: "(cn=Remota*)",
                                       attributes: ["cn"], sizeLimit: 0, from: a.config, password: "admin")
        #expect(f.count == 1 && f[0].error == nil && f[0].server == "ldap://127.0.0.1:3390")
        #expect(Set(f[0].entries.map { $0.first("cn") ?? "" }) == ["Remota 1", "Remota 2"])

        // Seguir a entrada (escopo base) a partir da resposta Referral.
        let e = await Referrals.follow(under.referral, base: "uid=r1,\(Self.remote)", scope: .base, filter: "(objectClass=*)",
                                       attributes: ["cn"], sizeLimit: 1, from: a.config, password: "admin")
        #expect(e.first?.entries.first?.first("cn") == "Remota 1")

        // Servidor inexistente: erro no próprio referral, sem lançar.
        let bad = await Referrals.follow(["ldap://127.0.0.1:1/dc=x??sub"], base: "dc=x", scope: .subtree, filter: "(x=*)",
                                         attributes: ["1.1"], sizeLimit: 0, from: a.config, password: "admin")
        #expect(bad.first?.error != nil)
        // URL repetida é seguida uma vez só.
        let dup = await Referrals.follow(r.referrals + r.referrals, base: Self.base, scope: .subtree, filter: "(cn=Remota*)",
                                         attributes: ["cn"], sizeLimit: 0, from: a.config, password: "admin")
        #expect(dup.count == 1)
    }

    @Test func manageDsaITShowsAndEditsReferralObject() async throws {
        try await setUp()
        let m = try await connect(port: 3389, manageDsaIT: true)
        let obj = try #require(try await m.entry(Self.remote, attributes: ["objectClass", "ref"]))
        #expect(obj.objectClasses.contains("referral"))
        #expect(obj.first("ref") == "ldap://127.0.0.1:3390/\(Self.remote)")
        // Editar o ref só funciona com ManageDsaIT (sem ele o servidor desviaria a operação).
        try await m.modify(dn: Self.remote, modifications: [
            LDAPModification(.replace, "ref", strings: ["ldap://127.0.0.1:3390/\(Self.remote)", "ldap://localhost:3390/\(Self.remote)"])])
        #expect(try await m.entry(Self.remote, attributes: ["ref"])?.strings("ref").count == 2)
        let plain = try await connect(port: 3389)
        await #expect(throws: LDAPError.self) {
            try await plain.modify(dn: Self.remote, modifications: [LDAPModification(.replace, "description", strings: ["x"])])
        }
        // Limpa: remove o objeto referral e os dados do outro servidor.
        try await m.delete(dn: Self.remote)
        _ = try await connect(port: 3390).deleteRecursive(dn: Self.remote)
    }
}
