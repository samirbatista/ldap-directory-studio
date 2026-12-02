#if os(macOS)
import Foundation
import Security

/// Certificados X.509 e avaliação da cadeia com o Security.framework.
extension ServerTrust {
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
        try derCertificates(fromPEM: text).map { der in
            guard let c = SecCertificateCreateWithData(nil, der as CFData) else {
                throw LDAPError(code: -1, message: "Certificado PEM inválido")
            }
            return c
        }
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
        return CertificateInfo(subject: SecCertificateCopySubjectSummary(c) as String? ?? "?", issuer: issuer,
                               notAfter: notAfter, sha256: sha256Fingerprint(der),
                               isSelfSigned: ClientCertificates.isSelfSigned(c), der: der)
    }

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
#endif
