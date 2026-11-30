import Foundation
import Security

/// Identidade de cliente TLS (certificado + chave privada) pronta para a conexão.
/// `certificates` = [SecIdentity, SecCertificate intermediários…], formato do SSLSetCertificate.
public final class TLSClientIdentity: @unchecked Sendable {
    public let certificates: [AnyObject]
    public let subject: String

    init(identity: SecIdentity, chain: [SecCertificate] = []) {
        var certs: [AnyObject] = [identity]
        var leafData: Data?
        var cert: SecCertificate?
        if SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert {
            leafData = SecCertificateCopyData(cert) as Data
        }
        // Intermediários (sem repetir o próprio certificado nem incluir raízes autoassinadas).
        for c in chain {
            let d = SecCertificateCopyData(c) as Data
            if d == leafData { continue }
            if ClientCertificates.isSelfSigned(c) { continue }
            certs.append(c)
        }
        self.certificates = certs
        self.subject = cert.flatMap { SecCertificateCopySubjectSummary($0) as String? } ?? "?"
    }
}

/// Identidade disponível no Keychain, para o seletor da interface.
public struct ClientIdentityInfo: Identifiable, Hashable, Sendable {
    public let persistentRef: Data
    public let subject: String
    public let issuer: String
    public let notAfter: Date?
    public var id: Data { persistentRef }
    public var isExpired: Bool { notAfter.map { $0 < Date() } ?? false }
}

public enum ClientCertificates {
    /// Identidades (certificado com chave privada) nos keychains do usuário, incluindo cartões inteligentes.
    public static func keychainIdentities() -> [ClientIdentityInfo] {
        let q: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnRef as String: true,
            kSecReturnPersistentRef as String: true,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let items = out as? [[String: Any]] else { return [] }
        var seen = Set<Data>()
        return items.compactMap { item -> ClientIdentityInfo? in
            guard let ref = item[kSecValuePersistentRef as String] as? Data,
                  let any = item[kSecValueRef as String],
                  CFGetTypeID(any as CFTypeRef) == SecIdentityGetTypeID() else { return nil }
            let identity = any as! SecIdentity
            var cert: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert else { return nil }
            guard seen.insert(SecCertificateCopyData(cert) as Data).inserted else { return nil }
            let (issuer, notAfter) = details(cert)
            return ClientIdentityInfo(persistentRef: ref,
                                      subject: SecCertificateCopySubjectSummary(cert) as String? ?? "?",
                                      issuer: issuer, notAfter: notAfter)
        }
        .sorted { $0.subject.localizedCaseInsensitiveCompare($1.subject) == .orderedAscending }
    }

    /// Carrega uma identidade do Keychain pela referência persistente salva na conexão.
    /// - Parameter keychains: keychains extras fora da lista de busca (usado nos testes).
    public static func identity(persistentRef: Data, keychains: [AnyObject]? = nil) throws -> TLSClientIdentity {
        var q: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecValuePersistentRef as String: persistentRef,
            kSecReturnRef as String: true,
        ]
        if let keychains { q[kSecMatchSearchList as String] = keychains }
        var out: CFTypeRef?
        var st = SecItemCopyMatching(q as CFDictionary, &out)
        if st != errSecSuccess {
            // Sem a classe, a referência pode resolver para o certificado da identidade.
            q.removeValue(forKey: kSecClass as String)
            st = SecItemCopyMatching(q as CFDictionary, &out)
        }
        var identity: SecIdentity?
        if st == errSecSuccess, let out {
            if CFGetTypeID(out) == SecIdentityGetTypeID() {
                identity = (out as! SecIdentity)
            } else if CFGetTypeID(out) == SecCertificateGetTypeID() {
                var id: SecIdentity?
                let kc = keychains.map { $0 as CFArray as CFTypeRef }
                if SecIdentityCreateWithCertificate(kc, out as! SecCertificate, &id) == errSecSuccess { identity = id }
            }
        }
        guard let identity else {
            throw LDAPError(code: -1, message: "Certificado de cliente não encontrado no Keychain",
                            diagnostic: st == errSecSuccess ? "o item não é uma identidade (certificado + chave privada)" : message(st))
        }
        return TLSClientIdentity(identity: identity, chain: chain(for: identity))
    }

    /// Lê um arquivo PKCS#12 (.p12/.pfx). No macOS 15+ fica só em memória (não grava no Keychain).
    public static func identity(pkcs12 url: URL, password: String) throws -> TLSClientIdentity {
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw LDAPError(code: -1, message: "Não foi possível ler \(url.lastPathComponent)",
                            diagnostic: error.localizedDescription)
        }
        var options: [String: Any] = [kSecImportExportPassphrase as String: password]
        if #available(macOS 15.0, *) {
            options[kSecImportToMemoryOnly as String] = true
        }
        var items: CFArray?
        let st = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard st == errSecSuccess, let list = items as? [[String: Any]], let first = list.first,
              let any = first[kSecImportItemIdentity as String] else {
            let msg = st == errSecAuthFailed || st == errSecPkcs12VerifyFailure
                ? "Senha do arquivo PKCS#12 incorreta" : "Falha ao importar \(url.lastPathComponent)"
            throw LDAPError(code: -1, message: msg, diagnostic: message(st))
        }
        let identity = any as! SecIdentity
        let chain = (first[kSecImportItemCertChain as String] as? [SecCertificate]) ?? []
        return TLSClientIdentity(identity: identity, chain: chain)
    }

    // MARK: - Auxiliares

    static func isSelfSigned(_ cert: SecCertificate) -> Bool {
        guard let subj = SecCertificateCopyNormalizedSubjectSequence(cert),
              let iss = SecCertificateCopyNormalizedIssuerSequence(cert) else { return false }
        return (subj as Data) == (iss as Data)
    }

    /// Monta a cadeia via SecTrust (usa intermediários do Keychain, se houver).
    static func chain(for identity: SecIdentity) -> [SecCertificate] {
        var cert: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert else { return [] }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(cert, SecPolicyCreateBasicX509(), &trust) == errSecSuccess,
              let trust else { return [] }
        _ = SecTrustEvaluateWithError(trust, nil)
        return (SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []
    }

    private static func details(_ cert: SecCertificate) -> (issuer: String, notAfter: Date?) {
        let keys = [kSecOIDX509V1IssuerName, kSecOIDX509V1ValidityNotAfter] as CFArray
        guard let values = SecCertificateCopyValues(cert, keys, nil) as? [String: [String: Any]] else { return ("", nil) }
        var notAfter: Date?
        if let v = values[kSecOIDX509V1ValidityNotAfter as String]?[kSecPropertyKeyValue as String] as? NSNumber {
            notAfter = Date(timeIntervalSinceReferenceDate: v.doubleValue)
        }
        var issuer = ""
        if let parts = values[kSecOIDX509V1IssuerName as String]?[kSecPropertyKeyValue as String] as? [[String: Any]] {
            // Prefere o CN do emissor.
            let cn = parts.first { ($0[kSecPropertyKeyLabel as String] as? String) == (kSecOIDCommonName as String) }
            issuer = (cn?[kSecPropertyKeyValue as String] as? String)
                ?? parts.compactMap { $0[kSecPropertyKeyValue as String] as? String }.joined(separator: ", ")
        }
        return (issuer, notAfter)
    }

    static func message(_ status: OSStatus) -> String {
        (SecCopyErrorMessageString(status, nil) as String?).map { "\($0) (\(status))" } ?? "OSStatus \(status)"
    }
}

extension Result where Failure == Error {
    var error: Error? { if case .failure(let e) = self { return e } else { return nil } }
}
