import CryptoKit
import Foundation
import Security

/// Como validar o certificado do servidor numa conexão TLS.
public enum ServerTrustMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case system, customCA, none
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .system: return "Confiança do macOS"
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
}

public enum ServerTrust {
    // MARK: PEM / DER

    /// Lê certificados de texto PEM (um ou mais blocos) ou de dados DER.
    public static func certificates(from data: Data) throws -> [SecCertificate] {
        if let text = String(data: data, encoding: .utf8), text.contains("-----BEGIN") {
            return try certificates(fromPEM: text)
        }
        guard let c = SecCertificateCreateWithData(nil, data as CFData) else {
            throw LDAPError(code: -1, message: "Arquivo não contém um certificado X.509 (PEM ou DER)")
        }
        return [c]
    }

    public static func certificates(fromPEM text: String) throws -> [SecCertificate] {
        var out: [SecCertificate] = []
        let pattern = #"-----BEGIN CERTIFICATE-----([A-Za-z0-9+/=\s]+?)-----END CERTIFICATE-----"#
        let re = try NSRegularExpression(pattern: pattern)
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range(at: 1), in: text) else { continue }
            let b64 = text[r].components(separatedBy: .whitespacesAndNewlines).joined()
            guard let der = Data(base64Encoded: b64), let c = SecCertificateCreateWithData(nil, der as CFData) else {
                throw LDAPError(code: -1, message: "Certificado PEM inválido")
            }
            out.append(c)
        }
        if out.isEmpty { throw LDAPError(code: -1, message: "Nenhum certificado PEM (BEGIN CERTIFICATE) encontrado") }
        return out
    }

    public static func pem(_ der: Data) -> String {
        let b64 = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN CERTIFICATE-----\n\(b64)\n-----END CERTIFICATE-----\n"
    }

    public static func info(_ c: SecCertificate) -> CertificateInfo {
        let der = SecCertificateCopyData(c) as Data
        let keys = [kSecOIDX509V1IssuerName, kSecOIDX509V1ValidityNotAfter] as CFArray
        var issuer = ""
        var notAfter: Date?
        if let values = SecCertificateCopyValues(c, keys, nil) as? [String: [String: Any]] {
            if let v = values[kSecOIDX509V1ValidityNotAfter as String]?[kSecPropertyKeyValue as String] as? NSNumber {
                notAfter = Date(timeIntervalSinceReferenceDate: v.doubleValue)
            }
            if let parts = values[kSecOIDX509V1IssuerName as String]?[kSecPropertyKeyValue as String] as? [[String: Any]] {
                let cn = parts.first { ($0[kSecPropertyKeyLabel as String] as? String) == (kSecOIDCommonName as String) }
                issuer = (cn?[kSecPropertyKeyValue as String] as? String)
                    ?? parts.compactMap { $0[kSecPropertyKeyValue as String] as? String }.joined(separator: ", ")
            }
        }
        let digest = SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: ":")
        return CertificateInfo(subject: SecCertificateCopySubjectSummary(c) as String? ?? "?", issuer: issuer,
                               notAfter: notAfter, sha256: digest,
                               isSelfSigned: ClientCertificates.isSelfSigned(c), der: der)
    }

    // MARK: Avaliação

    /// Valida a cadeia do servidor contra `anchors` (e, se `anchorsOnly` for falso, também as raízes do
    /// sistema), incluindo o nome do host (SAN/CN).
    public static func evaluate(_ trust: SecTrust, host: String, anchors: [SecCertificate], anchorsOnly: Bool) throws {
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
        SecTrustSetAnchorCertificates(trust, anchors as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, anchorsOnly)
        var error: CFError?
        if !SecTrustEvaluateWithError(trust, &error) {
            let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first.map(info)
            let reason = error.map { CFErrorCopyDescription($0) as String } ?? "cadeia não confiável"
            throw LDAPError(code: -1, message: "Certificado do servidor não confiável — a conexão foi encerrada antes de enviar credenciais",
                            diagnostic: reason + (leaf.map { " (certificado: \($0.subject), emitido por \($0.issuer))" } ?? ""))
        }
    }

    static func chain(_ trust: SecTrust) -> [SecCertificate] {
        (SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []
    }
}
