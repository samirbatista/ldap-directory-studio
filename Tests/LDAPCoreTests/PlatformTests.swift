import Foundation
import Testing
@testable import LDAPCore

/// Partes da camada de plataforma que funcionam igual em qualquer sistema.
@Suite struct PlatformPortableTests {
    // Bytes arbitrários: derCertificates só extrai o base64, não valida o X.509.
    let der = Data((0..<200).map { UInt8($0 % 251) })

    @Test func pemRoundTrip() throws {
        let pem = ServerTrust.pem(der)
        #expect(pem.hasPrefix("-----BEGIN CERTIFICATE-----\n"))
        #expect(try ServerTrust.derCertificates(fromPEM: pem) == [der])
        // Vários blocos, com texto em volta e CRLF.
        let text = "Bag Attributes\r\n" + pem.replacingOccurrences(of: "\n", with: "\r\n") + "lixo\n" + pem
        #expect(try ServerTrust.derCertificates(fromPEM: text) == [der, der])
    }

    @Test func pemRejectsGarbage() {
        #expect(throws: LDAPError.self) { try ServerTrust.derCertificates(fromPEM: "nada aqui") }
        #expect(throws: LDAPError.self) {
            try ServerTrust.derCertificates(fromPEM: "-----BEGIN CERTIFICATE-----\n \n-----END CERTIFICATE-----")
        }
    }

    @Test func sha256Fingerprint() {
        // SHA-256 de "abc" (FIPS 180-2).
        let fp = ServerTrust.sha256Fingerprint(Data("abc".utf8))
        #expect(fp == "BA:78:16:BF:8F:01:CF:EA:41:41:40:DE:5D:AE:22:23:B0:03:61:A3:96:17:7A:9C:B4:10:FF:61:F2:00:15:AD")
    }

    @Test func trustModeLabelNamesSystem() {
        #expect(ServerTrustMode.system.label == "Confiança do \(PlatformInfo.systemName)")
        #if os(macOS)
        #expect(ServerTrustMode.system.label == "Confiança do macOS")
        #endif
    }

    @Test func passwordHashUsesPortableCrypto() {
        let stored = PasswordHash.ssha512.hash("segredo")
        #expect(stored.hasPrefix("{SSHA512}"))
        #expect(PasswordHash.verify("segredo", against: stored) == true)
        #expect(PasswordHash.verify("outra", against: stored) == false)
    }
}
