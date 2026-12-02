#if os(macOS)
import CLDAPSASL
import Foundation
import Security
import ldap

/// TLS da libldap da Apple (SecureTransport): um callback de conexão apresenta o certificado de
/// cliente e captura a sessão, de onde se lê a cadeia do servidor para validar com SecTrust.
/// Precisa viver enquanto o handle `ld` em que foi instalado existir.
final class PlatformTLS {
    private let client: UnsafeMutablePointer<ldapstudio_tls_client>

    init?(identity: TLSClientIdentity?) {
        guard let c = ldapstudio_tls_client_create(identity.map { $0.certificates as CFArray }) else { return nil }
        client = c
    }

    deinit { ldapstudio_tls_client_free(client) }

    /// CAs da conexão em DER, validadas como X.509 antes de conectar.
    static func anchors(fromPEM pem: String) throws -> [Data] {
        try ServerTrust.certificates(fromPEM: pem).map { SecCertificateCopyData($0) as Data }
    }

    /// Registra o callback no handle; chamar antes de ldap_start_tls_s / da conexão LDAPS.
    func install(on ld: OpaquePointer) throws {
        let rc = ldapstudio_tls_set_client(ld, client)
        if rc != LDAP_OPT_SUCCESS {
            throw LDAPError(code: rc, message: "Não foi possível registrar o callback TLS")
        }
    }

    /// Valida a cadeia apresentada pelo servidor na sessão capturada.
    func verifyServer(host: String, anchors: [Data], anchorsOnly: Bool) throws {
        if client.pointee.layout_mismatch != 0 {
            throw LDAPError(code: -1, message: "Validação por CA própria não suportada por esta versão da libldap do macOS",
                            diagnostic: "a sessão TLS interna não tem o formato esperado")
        }
        let (st, trust) = peerTrust()
        guard let trust else {
            throw LDAPError(code: -1, message: "Não foi possível obter o certificado do servidor",
                            diagnostic: "verifique host e porta (\(ClientCertificates.message(st)))")
        }
        let certs = try anchors.map { der -> SecCertificate in
            guard let c = SecCertificateCreateWithData(nil, der as CFData) else {
                throw LDAPError(code: -1, message: "Certificado PEM inválido")
            }
            return c
        }
        try ServerTrust.evaluate(trust, host: host, anchors: certs, anchorsOnly: anchorsOnly)
    }

    /// Lança erro se o callback não conseguiu apresentar o certificado de cliente.
    func checkClientCertificate() throws {
        let c = client.pointee
        if c.layout_mismatch != 0 {
            throw LDAPError(code: -1, message: "Certificado de cliente não suportado por esta versão da libldap do macOS",
                            diagnostic: "a sessão TLS interna não tem o formato esperado")
        }
        if c.status != 0 {
            throw LDAPError(code: -1, message: "O certificado de cliente foi recusado pelo TLS",
                            diagnostic: ClientCertificates.message(OSStatus(c.status)))
        }
    }

    var clientCertificatePresented: Bool { client.pointee.applied != 0 }

    /// Cadeia do servidor na última sessão, ou nil se não houve sessão TLS.
    /// - Parameter completeChain: avalia a confiança (sem exigir sucesso) para o sistema completar
    ///   a cadeia com intermediários conhecidos.
    func serverCertificates(completeChain: Bool = false) -> [CertificateInfo]? {
        guard let trust = peerTrust().1 else { return nil }
        if completeChain { _ = SecTrustEvaluateWithError(trust, nil) }
        return ServerTrust.chain(trust).map(ServerTrust.info)
    }

    /// SecTrust da última sessão TLS (o C devolve o objeto já retido).
    private func peerTrust() -> (OSStatus, SecTrust?) {
        var out: Unmanaged<CFTypeRef>?
        let st = OSStatus(ldapstudio_tls_copy_peer_trust(client, &out))
        guard st == errSecSuccess, let obj = out?.takeRetainedValue(), CFGetTypeID(obj) == SecTrustGetTypeID() else {
            return (st == errSecSuccess ? errSecItemNotFound : st, nil)
        }
        return (st, (obj as! SecTrust))
    }
}
#endif
