#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

// Parte portável da validação do servidor TLS. A avaliação da cadeia e a leitura dos campos do
// certificado dependem do sistema: veja Platform/<sistema>/ServerTrust+*.swift.

/// Como validar o certificado do servidor numa conexão TLS.
public enum ServerTrustMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case system, customCA, none
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .system: return "Confiança do \(PlatformInfo.systemName)"
        case .customCA: return "CA específica desta conexão"
        case .none: return "Não validar (inseguro)"
        }
    }
}

/// Resumo de um certificado para exibição.
public struct CertificateInfo: Hashable, Sendable, Identifiable {
    public let subject: String
    public let issuer: String
    public let notAfter: Date?
    public let sha256: String
    public let isSelfSigned: Bool
    public let der: Data
    public var id: String { sha256 }
    public var isExpired: Bool { notAfter.map { $0 < Date() } ?? false }
    public var pem: String { ServerTrust.pem(der) }

    public init(subject: String, issuer: String, notAfter: Date?, sha256: String, isSelfSigned: Bool, der: Data) {
        self.subject = subject; self.issuer = issuer; self.notAfter = notAfter
        self.sha256 = sha256; self.isSelfSigned = isSelfSigned; self.der = der
    }
}

public enum ServerTrust {
    /// Extrai o DER de cada bloco `BEGIN CERTIFICATE` de um texto PEM (sem validar o X.509).
    public static func derCertificates(fromPEM text: String) throws -> [Data] {
        var out: [Data] = []
        let pattern = #"-----BEGIN CERTIFICATE-----([A-Za-z0-9+/=\s]+?)-----END CERTIFICATE-----"#
        let re = try NSRegularExpression(pattern: pattern)
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range(at: 1), in: text) else { continue }
            let b64 = text[r].components(separatedBy: .whitespacesAndNewlines).joined()
            guard let der = Data(base64Encoded: b64), !der.isEmpty else {
                throw LDAPError(code: -1, message: "Certificado PEM inválido")
            }
            out.append(der)
        }
        if out.isEmpty { throw LDAPError(code: -1, message: "Nenhum certificado PEM (BEGIN CERTIFICATE) encontrado") }
        return out
    }

    public static func pem(_ der: Data) -> String {
        let b64 = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN CERTIFICATE-----\n\(b64)\n-----END CERTIFICATE-----\n"
    }

    /// Impressão digital SHA-256 em hexadecimal separado por ":".
    public static func sha256Fingerprint(_ der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}
