import Foundation
#if canImport(Security)
import Security
#endif
import Testing
@testable import LDAPKit

@Suite struct ServerTrustUnitTests {
    #if os(macOS)
    @Test func parsesPEMAndRejectsGarbage() throws {
        let pki = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../build/pki").standardizedFileURL
        guard let pem = try? String(contentsOf: pki.appendingPathComponent("ca.crt"), encoding: .utf8) else { return }
        let certs = try ServerTrust.certificates(fromPEM: pem + "\n" + pem)
        #expect(certs.count == 2)
        let info = ServerTrust.info(certs[0])
        #expect(info.subject == "Example Test CA")
        #expect(info.isSelfSigned)
        #expect(info.sha256.count == 95) // 32 bytes em hex com ":"
        // PEM gerado de volta é lido igual.
        #expect(try ServerTrust.certificates(fromPEM: info.pem).map { SecCertificateCopyData($0) as Data } == [info.der])
        // DER direto.
        #expect(try ServerTrust.certificates(from: info.der).count == 1)
        #expect(throws: LDAPError.self) { try ServerTrust.certificates(fromPEM: "nada aqui") }
        #expect(throws: LDAPError.self) { try ServerTrust.certificates(from: Data([1, 2, 3])) }
    }
    #endif

    @Test func trustModeMapping() {
        var c = LDAPConnectionConfig()
        #expect(c.serverTrustMode == .system)
        c.serverCAPEM = "-----BEGIN CERTIFICATE-----"
        #expect(c.serverTrustMode == .customCA)
        c.serverTrustMode = .none
        #expect(c.trustAllCertificates && c.serverTrustMode == .none)
        c.serverTrustMode = .system
        #expect(!c.trustAllCertificates && c.serverTrustMode == .system)
        // Escolher "CA específica" sem CA ainda continua nesse modo.
        var empty = LDAPConnectionConfig()
        empty.serverTrustMode = .customCA
        #expect(empty.serverTrustMode == .customCA)
        // Configuração antiga com trustAllCertificates continua "não validar".
        var old = LDAPConnectionConfig(); old.trustAllCertificates = true
        #expect(old.serverTrustMode == .none)
    }
}

/// Contra o servidor de `scripts/test-server-sasl.sh` (LDAPS :6637, StartTLS :3390, CA em build/pki/ca.crt).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_SASL_IT"] == "1"), .serialized)
struct ServerTrustIntegrationTests {
    let pki = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../build/pki").standardizedFileURL
    var caPEM: String { (try? String(contentsOf: pki.appendingPathComponent("ca.crt"), encoding: .utf8)) ?? "" }

    func config(_ enc: LDAPEncryption, host: String = "127.0.0.1", ca: String = "", caOnly: Bool = false) -> LDAPConnectionConfig {
        LDAPConnectionConfig(host: host, port: enc == .ldaps ? 6637 : 3390, encryption: enc,
                             bindDN: "cn=admin,dc=example,dc=org", serverCAPEM: ca, serverCAOnly: caOnly)
    }

    @Test func customModeWithoutCAFails() async throws {
        var cfg = config(.ldaps)
        cfg.serverTrustMode = .customCA
        let c = LDAPConnection(config: cfg, password: "admin")
        do { try await c.connect(); Issue.record("deveria falhar") } catch let e as LDAPError {
            #expect(e.message.contains("Nenhuma CA"))
        }
    }

    @Test func systemTrustRejectsTestCA() async throws {
        let c = LDAPConnection(config: config(.ldaps), password: "admin")
        await #expect(throws: LDAPError.self) { try await c.connect() }
    }

    @Test(arguments: [LDAPEncryption.ldaps, .startTLS])
    func customCAAccepts(_ enc: LDAPEncryption) async throws {
        for only in [false, true] {
            let c = LDAPConnection(config: config(enc, ca: caPEM, caOnly: only), password: "admin")
            try await c.connect()
            #expect(await c.whoAmI() == "dn:cn=admin,dc=example,dc=org")
            #expect(c.serverCertificates.contains { $0.subject == "Example Test CA" })
        }
    }

    @Test func wrongCAFailsBeforeSendingPassword() async throws {
        // CA nova, sem relação com o servidor.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("otherca-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        p.arguments = ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=Outra CA",
                       "-keyout", dir.appendingPathComponent("k.pem").path, "-out", dir.appendingPathComponent("c.pem").path]
        p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        let other = try String(contentsOf: dir.appendingPathComponent("c.pem"), encoding: .utf8)

        for enc in [LDAPEncryption.ldaps, .startTLS] {
            // Senha errada de propósito: se o bind fosse tentado, o erro seria 49 (invalidCredentials).
            let c = LDAPConnection(config: config(enc, ca: other, caOnly: true), password: "senha-errada")
            do {
                try await c.connect()
                Issue.record("deveria falhar")
            } catch let e as LDAPError {
                #expect(e.code != 49)
                #expect(e.message.contains("não confiável"))
            }
        }
    }

    @Test func hostnameIsVerified() async throws {
        // O certificado tem SAN para o IP da rede, 127.0.0.1 e localhost; o nome .local do Mac não está nele.
        let name = ProcessInfo.processInfo.hostName
        guard name.hasSuffix(".local") else { return }
        let c = LDAPConnection(config: config(.ldaps, host: name, ca: caPEM), password: "admin")
        do {
            try await c.connect()
            Issue.record("deveria falhar pelo nome do host")
        } catch let e as LDAPError {
            #expect(e.code != 49)
        }
    }

    @Test func fetchAndTrustOnFirstUse() async throws {
        let chain = try await LDAPConnection.fetchServerCertificates(config: config(.ldaps))
        #expect(chain.first?.subject.contains(".") == true || chain.first?.subject == "127.0.0.1" || !(chain.first?.subject.isEmpty ?? true))
        let root = try #require(chain.last { $0.isSelfSigned } ?? chain.last)
        #expect(root.subject == "Example Test CA")
        // Confiar na raiz obtida resolve a conexão.
        let c = LDAPConnection(config: config(.ldaps, ca: root.pem, caOnly: true), password: "admin")
        try await c.connect()
        let st = try await LDAPConnection.fetchServerCertificates(config: config(.startTLS))
        #expect(st.contains { $0.subject == "Example Test CA" })
        await #expect(throws: LDAPError.self) {
            _ = try await LDAPConnection.fetchServerCertificates(config: LDAPConnectionConfig(host: "127.0.0.1", port: 3390))
        }
    }
}
