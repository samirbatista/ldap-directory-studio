import Foundation
import Testing
@testable import LDAPKit

@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_IT"] == "1"))
struct PagingDupTests {
    @Test func noDuplicates() async throws {
        for (limit, page) in [(1000, 500), (0, 200), (0, 0), (50, 20)] {
            let cfg = LDAPConnectionConfig(host: "127.0.0.1", port: 3389, bindDN: "cn=admin,dc=example,dc=org",
                                           sizeLimit: limit, pageSize: page)
            let c = LDAPConnection(config: cfg, password: "admin")
            try await c.connect()
            let r = try await c.children(of: "ou=People,dc=example,dc=org")
            let dns = r.entries.map(\.dn)
            print("limit=\(limit) page=\(page) count=\(dns.count) unique=\(Set(dns).count) truncated=\(r.truncated)")
            #expect(dns.count == Set(dns).count)
        }
    }
}
