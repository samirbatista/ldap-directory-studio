import CLDAPSASL
import Foundation
import GSS

/// Ticket Kerberos presente no cache de credenciais do usuário (o mesmo de `klist` / Ticket Viewer).
public struct KerberosCredential: Hashable, Sendable, Identifiable {
    public let principal: String
    /// Segundos restantes de validade (0 = expirado).
    public let lifetime: UInt32
    public var id: String { principal }
    public var isExpired: Bool { lifetime == 0 }
    public var expiration: Date { Date().addingTimeInterval(TimeInterval(lifetime)) }
}

/// Acesso ao Kerberos do macOS (Heimdal) via GSS.framework.
public enum Kerberos {
    private static var krb5Mech: gss_OID { ldapstudio_gss_krb5_mechanism() }
    private static var userNameType: gss_OID { ldapstudio_gss_nt_user_name() }

    /// Lista os tickets Kerberos (TGTs) atuais.
    public static func credentials() -> [KerberosCredential] {
        var out: [KerberosCredential] = []
        var minor: OM_uint32 = 0
        let lock = NSLock()
        _ = gss_iter_creds(&minor, 0, krb5Mech) { _, cred in
            guard let cred else { return }
            var m: OM_uint32 = 0
            var name: gss_name_t?
            var lifetime: OM_uint32 = 0
            if gss_inquire_cred(&m, cred, &name, &lifetime, nil, nil) == GSS_S_COMPLETE, let name {
                let principal = displayName(name) ?? "?"
                lock.lock(); out.append(KerberosCredential(principal: principal, lifetime: lifetime)); lock.unlock()
                var n: gss_name_t? = name
                gss_release_name(&m, &n)
            }
            var c: gss_cred_id_t? = cred
            gss_release_cred(&m, &c)
        }
        return out.sorted { $0.principal < $1.principal }
    }

    /// Obtém um ticket (TGT) para `principal` usando a senha, como `kinit`.
    /// O ticket fica no cache padrão e passa a ser usado pelo SASL/GSSAPI.
    public static func acquireTicket(principal: String, password: String) throws {
        var minor: OM_uint32 = 0
        var name: gss_name_t?
        var bytes = Array(principal.utf8)
        let major = bytes.withUnsafeMutableBytes { buf -> OM_uint32 in
            var desc = gss_buffer_desc(length: buf.count, value: buf.baseAddress)
            return gss_import_name(&minor, &desc, userNameType, &name)
        }
        guard major == GSS_S_COMPLETE, let name else {
            throw LDAPError(code: -1, message: "Principal Kerberos inválido: \(principal)")
        }
        defer { var n: gss_name_t? = name; gss_release_name(&minor, &n) }

        let attrs = [kGSSICPassword as String: password] as CFDictionary
        var cred: gss_cred_id_t?
        var cfError: Unmanaged<CFError>?
        let st = gss_aapl_initial_cred(name, krb5Mech, attrs, &cred, &cfError)
        if cred != nil { gss_release_cred(&minor, &cred) }
        guard st == GSS_S_COMPLETE else {
            let msg = cfError.map { CFErrorCopyDescription($0.takeRetainedValue()) as String } ?? "código GSS \(st)"
            throw LDAPError(code: -1, message: "Falha ao obter ticket Kerberos", diagnostic: msg)
        }
    }

    /// Remove o ticket do principal informado (como `kdestroy -p`).
    public static func destroyTicket(principal: String) {
        var minor: OM_uint32 = 0
        _ = gss_iter_creds(&minor, 0, krb5Mech) { _, cred in
            guard let cred else { return }
            var m: OM_uint32 = 0
            var name: gss_name_t?
            var c: gss_cred_id_t? = cred
            if gss_inquire_cred(&m, cred, &name, nil, nil, nil) == GSS_S_COMPLETE, let name {
                let p = displayName(name)
                var n: gss_name_t? = name
                gss_release_name(&m, &n)
                if p == principal {
                    gss_destroy_cred(&m, &c)
                    return
                }
            }
            gss_release_cred(&m, &c)
        }
    }

    private static func displayName(_ name: gss_name_t) -> String? {
        var minor: OM_uint32 = 0
        var buf = gss_buffer_desc(length: 0, value: nil)
        guard gss_display_name(&minor, name, &buf, nil) == GSS_S_COMPLETE, let v = buf.value else { return nil }
        defer { gss_release_buffer(&minor, &buf) }
        return String(decoding: UnsafeRawBufferPointer(start: v, count: buf.length), as: UTF8.self)
    }
}
