import Foundation
import Testing
@testable import LDAPKit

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
