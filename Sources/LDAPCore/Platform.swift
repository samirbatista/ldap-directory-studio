import Foundation

// Tipos compartilhados da camada de plataforma. Cada sistema implementa, em Platform/<sistema>/:
//
//   • Kerberos            — listar, obter e remover tickets (macOS: GSS.framework)
//   • ClientCertificates  — identidades de cliente TLS e PKCS#12 (macOS: Keychain/Security)
//   • TLSClientIdentity   — identidade pronta para o handshake
//   • ServerTrust (ext.)  — ler certificados e avaliar a cadeia do servidor (macOS: SecTrust)
//   • PlatformTLS         — liga o TLS da libldap ao sistema: apresenta o certificado de cliente,
//                           captura a cadeia do servidor e a valida (macOS: SecureTransport)
//
// Sistemas sem implementação usam Platform/Unsupported/, que compila e responde com erros
// "não suportado neste sistema" — o resto do LDAPKit funciona igual.

public enum PlatformInfo {
    /// Nome do sistema para mensagens ("Confiança do macOS").
    public static var systemName: String {
        #if os(macOS)
        return "macOS"
        #elseif os(Windows)
        return "Windows"
        #elseif os(Linux)
        return "Linux"
        #else
        return "sistema"
        #endif
    }

    package static func unsupported(_ feature: String) -> LDAPError {
        LDAPError(code: -1, message: "\(feature) ainda não é suportado no \(systemName)")
    }
}

/// Ticket Kerberos presente no cache de credenciais do usuário (o mesmo de `klist` / Ticket Viewer).
public struct KerberosCredential: Hashable, Sendable, Identifiable {
    public let principal: String
    /// Segundos restantes de validade (0 = expirado).
    public let lifetime: UInt32
    public var id: String { principal }
    public var isExpired: Bool { lifetime == 0 }
    public var expiration: Date { Date().addingTimeInterval(TimeInterval(lifetime)) }

    public init(principal: String, lifetime: UInt32) {
        self.principal = principal; self.lifetime = lifetime
    }
}

/// Identidade de cliente disponível no repositório do sistema, para o seletor da interface.
/// `persistentRef` é opaca e própria de cada sistema (no macOS, a referência persistente do Keychain).
public struct ClientIdentityInfo: Identifiable, Hashable, Sendable {
    public let persistentRef: Data
    public let subject: String
    public let issuer: String
    public let notAfter: Date?
    public var id: Data { persistentRef }
    public var isExpired: Bool { notAfter.map { $0 < Date() } ?? false }

    public init(persistentRef: Data, subject: String, issuer: String, notAfter: Date?) {
        self.persistentRef = persistentRef; self.subject = subject; self.issuer = issuer; self.notAfter = notAfter
    }
}

extension Result where Failure == Error {
    package var error: Error? { if case .failure(let e) = self { return e } else { return nil } }
}
