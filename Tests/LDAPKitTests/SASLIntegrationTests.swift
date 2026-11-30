import Foundation
import Testing
@testable import LDAPKit

/// Testes SASL/Kerberos contra o servidor de `scripts/test-server-sasl.sh`. Rode com:
///   ./scripts/test-server-sasl.sh
///   KRB5_CONFIG=$PWD/build/krb5-test.conf LDAP_SASL_IT=1 LDAP_SASL_HOST=<ip> swift test --filter SASL
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_SASL_IT"] == "1"), .serialized)
struct SASLIntegrationTests {
    let host = ProcessInfo.processInfo.environment["LDAP_SASL_HOST"] ?? "127.0.0.1"
    let principal = "joao@EXAMPLE.ORG"
    let expectedDN = "dn:uid=joao,ou=people,dc=example,dc=org"

    func config(_ mech: SASLMechanism, user: String = "joao", secprops: String = "") -> LDAPConnectionConfig {
        LDAPConnectionConfig(host: host, port: 3390, authMethod: .sasl,
                             saslMechanism: mech.rawValue, saslUser: user, saslRealm: "EXAMPLE.ORG",
                             saslSecProps: secprops, saslNoCanonicalize: true, kerberosPrincipal: principal)
    }

    @Test(arguments: [SASLMechanism.digestMD5, .cramMD5])
    func passwordMechanisms(_ mech: SASLMechanism) async throws {
        let c = LDAPConnection(config: config(mech), password: "senha-teste")
        try await c.connect()
        #expect(await c.whoAmI()?.lowercased() == expectedDN)
        // A conexão autenticada lê a própria entrada (a ACL padrão só permite "self").
        let e = try await c.entry("uid=joao,ou=People,dc=example,dc=org", attributes: ["cn"])
        #expect(e?.first("cn") == "João Teste")
    }

    @Test func plainNeedsSecprops() async throws {
        // Sem TLS o Cyrus SASL recusa PLAIN por padrão ("noplain")…
        let refused = LDAPConnection(config: config(.plain), password: "senha-teste")
        await #expect(throws: LDAPError.self) { try await refused.connect() }
        // …mas aceita se o usuário liberar explicitamente.
        let ok = LDAPConnection(config: config(.plain, secprops: "none"), password: "senha-teste")
        try await ok.connect()
        #expect(await ok.whoAmI()?.lowercased() == expectedDN)
    }

    @Test func wrongPassword() async throws {
        let c = LDAPConnection(config: config(.digestMD5), password: "errada")
        do {
            try await c.connect()
            Issue.record("deveria falhar")
        } catch let e as LDAPError {
            #expect(e.code == 49) // invalidCredentials
        }
    }

    @Test func kerberosTicketAndGSSAPI() async throws {
        Kerberos.destroyTicket(principal: principal)
        #expect(!Kerberos.credentials().contains { $0.principal == principal })

        // Sem ticket: falha com dica.
        let noTicket = LDAPConnection(config: config(.gssapi), password: "")
        do {
            try await noTicket.connect()
        } catch let e as LDAPError {
            #expect(e.errorDescription?.contains("ticket") == true)
        }

        await #expect(throws: LDAPError.self) {
            try Kerberos.acquireTicket(principal: principal, password: "errada")
        }
        try Kerberos.acquireTicket(principal: principal, password: "senha-teste")
        let cred = try #require(Kerberos.credentials().first { $0.principal == principal })
        #expect(cred.lifetime > 3600)

        let c = LDAPConnection(config: config(.gssapi), password: "")
        try await c.connect()
        #expect(await c.whoAmI()?.lowercased() == expectedDN)

        Kerberos.destroyTicket(principal: principal)
        #expect(!Kerberos.credentials().contains { $0.principal == principal })
    }

    @Test func legacyConfigDecodes() throws {
        // connections.json salvo pela versão anterior (sem campos SASL).
        let json = #"[{"authMethod":"simple","baseDN":"","bindDN":"cn=admin","encryption":"none","host":"h","id":"6C1E1A2B-0000-4000-8000-000000000001","name":"n","pageSize":500,"port":389,"savePassword":true,"sizeLimit":1000,"timeoutSeconds":15,"trustAllCertificates":false}]"#
        let list = try JSONDecoder().decode([LDAPConnectionConfig].self, from: Data(json.utf8))
        #expect(list.first?.saslMechanism == "GSSAPI")
        #expect(list.first?.authMethod == .simple)
    }
}
