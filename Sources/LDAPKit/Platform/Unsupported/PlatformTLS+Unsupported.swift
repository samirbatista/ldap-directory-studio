#if !os(macOS)
import Foundation

/// TLS sem integração com o sistema: a libldap usa a própria configuração (raízes padrão, se
/// houver). O que depende da integração falha de forma segura — com CA própria a conexão é
/// recusada antes do bind, nunca aceita sem validação.
final class PlatformTLS {
    private let hasIdentity: Bool

    init?(identity: TLSClientIdentity?) { hasIdentity = identity != nil }

    static func anchors(fromPEM pem: String) throws -> [Data] {
        try ServerTrust.derCertificates(fromPEM: pem)
    }

    func install(on ld: OpaquePointer) throws {}

    func verifyServer(host: String, anchors: [Data], anchorsOnly: Bool) throws {
        throw PlatformInfo.unsupported("Validação do servidor por CA específica da conexão")
    }

    func checkClientCertificate() throws {
        if hasIdentity { throw PlatformInfo.unsupported("Certificado de cliente TLS") }
    }

    var clientCertificatePresented: Bool { false }

    func serverCertificates(completeChain: Bool = false) -> [CertificateInfo]? { nil }
}
#endif
