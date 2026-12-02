#if !os(macOS)
import Foundation

/// Identidade de cliente TLS. Sem implementação neste sistema, não há como criá-la.
public final class TLSClientIdentity: @unchecked Sendable {
    public let subject: String
    private init(subject: String) { self.subject = subject }
}

/// Certificados de cliente ainda não implementados neste sistema
/// (no Windows o caminho previsto é o repositório de certificados do usuário via CryptoAPI/CNG).
public enum ClientCertificates {
    public static func keychainIdentities() -> [ClientIdentityInfo] { [] }

    public static func identity(persistentRef: Data) throws -> TLSClientIdentity {
        throw PlatformInfo.unsupported("Certificado de cliente do repositório do sistema")
    }

    public static func identity(pkcs12 url: URL, password: String) throws -> TLSClientIdentity {
        throw PlatformInfo.unsupported("Certificado de cliente PKCS#12")
    }
}
#endif
