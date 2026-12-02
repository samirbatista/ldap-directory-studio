#if os(macOS)  // Keychain e SecIdentity
import Foundation
import Testing
@testable import LDAPKit

/// Certificado de cliente TLS e SASL EXTERNAL contra `scripts/test-server-sasl.sh`:
///   LDAP_SASL_IT=1 LDAP_SASL_HOST=<ip> swift test --filter ClientCertificate
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_SASL_IT"] == "1"), .serialized)
struct ClientCertificateTests {
    let host = ProcessInfo.processInfo.environment["LDAP_SASL_HOST"] ?? "127.0.0.1"
    let p12 = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../build/pki/joao.p12").standardizedFileURL
    let expectedDN = "dn:uid=joao,ou=people,dc=example,dc=org"

    func config(_ enc: LDAPEncryption, auth: LDAPAuthMethod = .sasl, mech: SASLMechanism = .external) -> LDAPConnectionConfig {
        LDAPConnectionConfig(host: host, port: enc == .ldaps ? 6637 : 3390, encryption: enc,
                             trustAllCertificates: true, authMethod: auth, bindDN: "cn=admin,dc=example,dc=org",
                             saslMechanism: mech.rawValue, clientCertSource: .pkcs12, clientCertPath: p12.path)
    }

    @Test func pkcs12Import() throws {
        let id = try ClientCertificates.identity(pkcs12: p12, password: "senha-teste")
        #expect(id.subject == "joao")
        #expect(CFGetTypeID(id.certificates[0] as CFTypeRef) == SecIdentityGetTypeID())
        #expect(throws: LDAPError.self) { try ClientCertificates.identity(pkcs12: p12, password: "errada") }
    }

    @Test(arguments: [LDAPEncryption.ldaps, .startTLS])
    func externalBind(_ enc: LDAPEncryption) async throws {
        let id = try ClientCertificates.identity(pkcs12: p12, password: "senha-teste")
        let c = LDAPConnection(config: config(enc), password: "", clientIdentity: id)
        try await c.connect()
        #expect(c.clientCertificatePresented)
        #expect(await c.whoAmI()?.lowercased() == expectedDN)
    }

    @Test func externalWithoutCertificateFails() async throws {
        let c = LDAPConnection(config: config(.ldaps), password: "")
        await #expect(throws: LDAPError.self) { try await c.connect() }
    }

    @Test func mutualTLSWithSimpleBind() async throws {
        // Certificado de cliente também funciona com bind simples (TLS mútuo).
        let id = try ClientCertificates.identity(pkcs12: p12, password: "senha-teste")
        let c = LDAPConnection(config: config(.startTLS, auth: .simple), password: "admin", clientIdentity: id)
        try await c.connect()
        #expect(c.clientCertificatePresented)
        #expect(await c.whoAmI()?.lowercased() == "dn:cn=admin,dc=example,dc=org")
    }
}

extension ClientCertificateTests {
    @Test func externalWithAuthzid() async throws {
        // authzid igual à própria identidade é sempre permitido.
        let id = try ClientCertificates.identity(pkcs12: p12, password: "senha-teste")
        var cfg = config(.ldaps)
        cfg.saslAuthzID = "dn:uid=joao,ou=People,dc=example,dc=org"
        let c = LDAPConnection(config: cfg, password: "", clientIdentity: id)
        try await c.connect()
        #expect(await c.whoAmI()?.lowercased() == expectedDN)
    }

    @Test func externalWithoutTLSClientCertOnServer() async throws {
        // Contra o servidor sem certificado de cliente aceito (porta do OpenLDAP simples), deve falhar com dica.
        let id = try ClientCertificates.identity(pkcs12: p12, password: "senha-teste")
        var cfg = config(.startTLS)
        cfg.port = 3389 // ldap-teste: TLS sem verificação de cliente
        let c = LDAPConnection(config: cfg, password: "", clientIdentity: id)
        do {
            try await c.connect()
            Issue.record("deveria falhar")
        } catch let e as LDAPError {
            #expect(e.code != 0)
        }
    }
}

extension ClientCertificateTests {
    /// Identidade vinda de um keychain (o mesmo caminho da opção "Identidade do Keychain").
    @Test func keychainIdentityByPersistentRef() async throws {
        let path = p12.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("keychain/test.keychain-db").path
        var kc: SecKeychain?
        try #require(SecKeychainOpen(path, &kc) == errSecSuccess)
        let keychain = try #require(kc)
        _ = SecKeychainUnlock(keychain, UInt32("senha-teste".utf8.count), "senha-teste", true)

        let q: [String: Any] = [kSecClass as String: kSecClassIdentity,
                                kSecMatchSearchList as String: [keychain],
                                kSecMatchLimit as String: kSecMatchLimitOne,
                                kSecReturnPersistentRef as String: true]
        var out: CFTypeRef?
        try #require(SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess)
        let ref = try #require(out as? Data)

        let id = try ClientCertificates.identity(persistentRef: ref, keychains: [keychain])
        #expect(id.subject == "joao")
        let c = LDAPConnection(config: config(.ldaps), password: "", clientIdentity: id)
        try await c.connect()
        #expect(await c.whoAmI()?.lowercased() == expectedDN)

        #expect(throws: LDAPError.self) { try ClientCertificates.identity(persistentRef: Data([1, 2, 3])) }
    }
}
#endif
