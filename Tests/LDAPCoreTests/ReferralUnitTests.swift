import Foundation
import Testing
@testable import LDAPCore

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
