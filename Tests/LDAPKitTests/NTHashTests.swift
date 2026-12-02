import Foundation
import Testing
@testable import LDAPKit

@Suite struct NTHashTests {
    private func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

    @Test func md4MatchesRFC1320Vectors() {
        let vectors = [
            ("", "31d6cfe0d16ae931b73c59d7e0c089c0"),
            ("a", "bde52cb31de33e46245e05fbdbd6fb24"),
            ("abc", "a448017aaf21d8525fc10ae87aa6729d"),
            ("message digest", "d9130a8164549fe818874806e1c7014b"),
            ("abcdefghijklmnopqrstuvwxyz", "d79e1c308aa5bbcdeea8ed63df412da9"),
            ("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789", "043f8582f241db351ce627e153e7f0e4"),
            (String(repeating: "1234567890", count: 8), "e33b4ddc9c38f2199c3e7b164fcc0536"),
        ]
        for (msg, expected) in vectors { #expect(hex(MD4.digest(Data(msg.utf8))) == expected, "\(msg)") }
    }

    @Test func ntHashIsUppercaseHexOfUTF16LE() {
        #expect(NTHash.hash("password") == "8846F7EAEE8FB117AD06BDD830B7586C")
        #expect(NTHash.hash("") == "31D6CFE0D16AE931B73C59D7E0C089C0")
        // Conferidos com hashlib (MD4 sobre UTF-16LE), inclusive fora do BMP (par substituto).
        #expect(NTHash.hash("Senha@2025") == "5D4989AE43D14AA25522C9B051B55624")
        #expect(NTHash.hash("ção€😀") == "13E95A3216069732AE7DDBEAD8DA2177")
    }

    @Test func verifiesStoredValues() {
        #expect(NTHash.verify("password", against: "8846F7EAEE8FB117AD06BDD830B7586C") == true)
        #expect(NTHash.verify("password", against: "8846f7eaee8fb117ad06bdd830b7586c") == true)
        #expect(NTHash.verify("Password", against: "8846F7EAEE8FB117AD06BDD830B7586C") == false)
        #expect(NTHash.verify("password", against: "{SSHA}abc") == nil)
        #expect(NTHash.isValid("8846F7EAEE8FB117AD06BDD830B7586C") && !NTHash.isValid("8846F7"))
    }

    @Test func buildsSambaModifications() {
        let e = LDAPEntry(dn: "uid=ana,ou=People,dc=x", attributes: [
            LDAPAttribute(name: "objectClass", strings: ["inetOrgPerson", "sambaSamAccount"]),
            LDAPAttribute(name: "sambaLMPassword", strings: ["E52CAC67419A9A224A3B108F3FA6CB6D"]),
        ])
        #expect(NTHash.isSambaAccount(e))
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let all = NTHash.modifications(for: "password", entry: e, updatePwdLastSet: true, removeLM: true, now: now)
        #expect(all.count == 3)
        #expect(all[0].attribute == "sambaNTPassword" && all[0].values == [Data("8846F7EAEE8FB117AD06BDD830B7586C".utf8)])
        #expect(all[1].attribute == "sambaPwdLastSet" && all[1].values == [Data("1796000000".utf8)])
        #expect(all[2].attribute == "sambaLMPassword" && all[2].values == [Data("E52CAC67419A9A224A3B108F3FA6CB6D".utf8)])
        #expect(NTHash.modifications(for: "x", entry: e, updatePwdLastSet: false, removeLM: false).count == 1)

        let plain = LDAPEntry(dn: "uid=b,dc=x", attributes: [LDAPAttribute(name: "objectClass", strings: ["person"])])
        #expect(!NTHash.isSambaAccount(plain))
        #expect(NTHash.modifications(for: "x", entry: plain, updatePwdLastSet: false, removeLM: true).count == 1)
    }
}

/// Troca da senha Samba num OpenLDAP com o schema samba carregado (o container de teste em 127.0.0.1:3389).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_IT"] == "1"), .serialized)
struct NTHashIntegrationTests {
    static let base = "ou=samba-it,dc=example,dc=org"
    static let user = "uid=smb,\(base)"

    func connect(_ dn: String, _ pw: String) async throws -> LDAPConnection {
        let c = LDAPConnection(config: LDAPConnectionConfig(host: "127.0.0.1", port: 3389, bindDN: dn, sizeLimit: 0), password: pw)
        try await c.connect()
        return c
    }

    @Test func changesSambaPassword() async throws {
        let admin = try await connect("cn=admin,dc=example,dc=org", "admin")
        _ = try? await admin.deleteRecursive(dn: Self.base)
        try await admin.add(dn: Self.base, attributes: [LDAPAttribute(name: "objectClass", strings: ["organizationalUnit"]),
                                                        LDAPAttribute(name: "ou", strings: ["samba-it"])])
        try await admin.add(dn: Self.user, attributes: [
            LDAPAttribute(name: "objectClass", strings: ["inetOrgPerson", "sambaSamAccount"]),
            LDAPAttribute(name: "uid", strings: ["smb"]), LDAPAttribute(name: "cn", strings: ["smb"]),
            LDAPAttribute(name: "sn", strings: ["smb"]),
            LDAPAttribute(name: "sambaSID", strings: ["S-1-5-21-1-2-3-1001"]),
            LDAPAttribute(name: "sambaLMPassword", strings: ["E52CAC67419A9A224A3B108F3FA6CB6D"]),
        ])
        let before = try #require(try await admin.entry(Self.user, attributes: ["*"]))
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        try await admin.modify(dn: Self.user, modifications:
            NTHash.modifications(for: "Senha@2025", entry: before, updatePwdLastSet: true, removeLM: true, now: now))

        let after = try #require(try await admin.entry(Self.user, attributes: ["*"]))
        #expect(after.strings("sambaNTPassword") == ["5D4989AE43D14AA25522C9B051B55624"])
        #expect(after.strings("sambaPwdLastSet") == ["1796000000"])
        #expect(after.attribute("sambaLMPassword") == nil)
        #expect(NTHash.verify("Senha@2025", against: after.strings("sambaNTPassword")[0]) == true)

        _ = try? await admin.deleteRecursive(dn: Self.base)
        await admin.disconnect()
    }
}
