import CLDAPSASL
import Foundation
#if canImport(ldap)
import ldap
#endif

/// Troca de senha pela operação estendida Password Modify (RFC 3062), com o controle de política de
/// senha (draft-behera-ldap-password-policy) para explicar recusas do servidor.
public enum PasswordModify {
    public static let oid = "1.3.6.1.4.1.4203.1.11.1"
    public static let policyControl = "1.3.6.1.4.1.42.2.27.8.5.1"

    public static func isSupported(_ rootDSE: LDAPEntry?) -> Bool {
        rootDSE?.strings("supportedExtension").contains(oid) == true
    }

    /// Erros da política de senha (valores do controle de resposta).
    public enum PolicyViolation: Int, Sendable, Equatable {
        case passwordExpired = 0, accountLocked, changeAfterReset, passwordModNotAllowed, mustSupplyOldPassword,
             insufficientPasswordQuality, passwordTooShort, passwordTooYoung, passwordInHistory

        public var text: String {
            switch self {
            case .passwordExpired: return "a senha expirou"
            case .accountLocked: return "a conta está bloqueada"
            case .changeAfterReset: return "a senha foi redefinida e precisa ser trocada antes de qualquer outra operação"
            case .passwordModNotAllowed: return "a política não permite que o usuário troque a própria senha"
            case .mustSupplyOldPassword: return "é preciso informar a senha atual"
            case .insufficientPasswordQuality: return "a senha não atende aos requisitos de qualidade"
            case .passwordTooShort: return "a senha é curta demais"
            case .passwordTooYoung: return "a senha foi trocada há pouco tempo; aguarde para trocar de novo"
            case .passwordInHistory: return "a senha já foi usada recentemente"
            }
        }
    }

    public struct Failure: Error, LocalizedError, Sendable {
        public var code: Int32
        public var message: String
        public var diagnostic: String?
        public var policy: PolicyViolation?

        public var errorDescription: String? {
            var s = "[\(code)] \(message)"
            if let policy { s += " — política de senha: \(policy.text)" }
            if let d = diagnostic, !d.isEmpty { s += " (\(d))" }
            if code == LDAP_INVALID_CREDENTIALS || (code == LDAP_UNWILLING_TO_PERFORM && diagnostic?.lowercased().contains("old") == true) {
                s += "\nVerifique a senha atual."
            } else if code == LDAP_INSUFFICIENT_ACCESS {
                s += "\nO usuário conectado não pode alterar a senha desta entrada."
            } else if code == LDAP_CONFIDENTIALITY_REQUIRED {
                s += "\nO servidor exige conexão cifrada (LDAPS ou StartTLS) para trocar senhas."
            }
            return s
        }
    }

    public struct Result: Sendable, Equatable {
        /// Senha gerada pelo servidor (quando nenhuma nova senha foi enviada).
        public var generatedPassword: String?
        /// Segundos até a senha expirar, se a política informar.
        public var expiresIn: Int?
        /// Logins de cortesia restantes, se a política informar.
        public var graceLoginsRemaining: Int?
    }
}

extension PasswordModify {
    public struct PolicyResponse: Sendable, Equatable {
        public var expiresIn: Int?
        public var graceLoginsRemaining: Int?
        public var violation: PolicyViolation?
    }

    /// Decodifica o valor do controle de resposta:
    /// SEQUENCE { warning [0] CHOICE { timeBeforeExpiration [0] INTEGER, graceAuthNsRemaining [1] INTEGER } OPTIONAL,
    ///            error [1] ENUMERATED OPTIONAL }
    public static func parsePolicyResponse(_ data: Data) -> PolicyResponse? {
        let b = [UInt8](data)
        // Lê (tag, conteúdo) a partir de i; nil se malformado.
        func tlv(_ i: Int) -> (tag: UInt8, start: Int, end: Int)? {
            guard i < b.count - 1 else { return nil }
            let tag = b[i]
            var len = Int(b[i + 1]), p = i + 2
            if len & 0x80 != 0 {
                let n = len & 0x7F
                guard n > 0, n <= 4, p + n <= b.count else { return nil }
                len = b[p..<(p + n)].reduce(0) { $0 << 8 | Int($1) }
                p += n
            }
            guard p + len <= b.count else { return nil }
            return (tag, p, p + len)
        }
        func integer(_ s: Int, _ e: Int) -> Int? {
            guard e > s, e - s <= 8 else { return e == s ? 0 : nil }
            var v = Int(Int8(bitPattern: b[s]))   // sinal
            for k in (s + 1)..<e { v = v << 8 | Int(b[k]) }
            return v
        }
        guard let seq = tlv(0), seq.tag == 0x30 else { return nil }
        var r = PolicyResponse()
        var i = seq.start
        while i < seq.end, let el = tlv(i) {
            switch el.tag {
            case 0xA0:  // warning (CHOICE, explícito)
                if let w = tlv(el.start), let v = integer(w.start, w.end) {
                    if w.tag == 0x80 { r.expiresIn = v } else if w.tag == 0x81 { r.graceLoginsRemaining = v }
                }
            case 0x81:  // error
                if let v = integer(el.start, el.end) { r.violation = PolicyViolation(rawValue: v) }
            default: break
            }
            i = el.end
        }
        return r
    }
}

extension LDAPConnection {
    /// Troca a senha com a operação Password Modify.
    /// - Parameters:
    ///   - user: DN (ou identidade) da conta; nil = a identidade autenticada nesta conexão.
    ///   - oldPassword: senha atual (normalmente exigida quando o usuário troca a própria senha).
    ///   - newPassword: nova senha; nil pede ao servidor que gere uma.
    public func passwordModify(user: String?, oldPassword: String?, newPassword: String?) async throws -> PasswordModify.Result {
        let timeout = config.timeoutSeconds
        return try await run { ld in
            func bv(_ s: String?) -> UnsafeMutablePointer<berval>? {
                guard let s else { return nil }
                return ber_str2bv(s, 0, 1, nil)   // copia; liberado com ber_bvfree
            }
            let u = bv(user), o = bv(oldPassword), n = bv(newPassword)
            defer { [u, o, n].forEach { if let p = $0 { ber_bvfree(p) } } }

            // Controle de política de senha (sem valor, não crítico: servidores sem ppolicy ignoram).
            let pp = (try? Self.makeControls(ld, [RequestControl(oid: PasswordModify.policyControl)]))?.first ?? nil
            defer { if pp != nil { ldap_control_free(pp) } }
            var ctrls: [UnsafeMutablePointer<LDAPControl>?] = pp.map { [$0, nil] } ?? [nil]

            var msgid: Int32 = 0
            let rc = ctrls.withUnsafeMutableBufferPointer { c in
                ldap_passwd(ld, u, o, n, pp == nil ? nil : c.baseAddress, nil, &msgid)
            }
            try Self.check(ld, rc)

            var res: OpaquePointer? = nil
            var tv = timeval(tv_sec: timeout, tv_usec: 0)
            let t = ldap_result(ld, msgid, 1, &tv, &res)
            defer { if res != nil { ldap_msgfree(res) } }
            if t == 0 {
                ldap_abandon_ext(ld, msgid, nil, nil)
                throw LDAPError(code: LDAP_TIMEOUT, message: "Tempo esgotado esperando o servidor")
            }
            guard t > 0, let res else { throw Self.error(ld, -1) }

            var code: Int32 = 0
            var matched: UnsafeMutablePointer<CChar>? = nil, text: UnsafeMutablePointer<CChar>? = nil
            var returned: UnsafeMutablePointer<UnsafeMutablePointer<LDAPControl>?>? = nil
            let prc = ldap_parse_result(ld, res, &code, &matched, &text, nil, &returned, 0)
            defer {
                if matched != nil { ldap_memfree(matched) }
                if text != nil { ldap_memfree(text) }
                if returned != nil { ldap_controls_free(returned) }
            }
            try Self.check(ld, prc)

            var result = PasswordModify.Result()
            var violation: PasswordModify.PolicyViolation?
            if let returned, let c = ldap_control_find(PasswordModify.policyControl, returned, nil),
               let v = c.pointee.ldctl_value.bv_val {
                let data = Data(bytes: v, count: Int(c.pointee.ldctl_value.bv_len))
                if let r = PasswordModify.parsePolicyResponse(data) {
                    result.expiresIn = r.expiresIn
                    result.graceLoginsRemaining = r.graceLoginsRemaining
                    violation = r.violation
                }
            }
            if code != LDAP_SUCCESS {
                throw PasswordModify.Failure(code: code, message: String(cString: ldap_err2string(code)),
                                             diagnostic: text.map { String(cString: $0) }, policy: violation)
            }

            var generated = berval(bv_len: 0, bv_val: nil)
            if ldap_parse_passwd(ld, res, &generated) == LDAP_SUCCESS, generated.bv_len > 0, let p = generated.bv_val {
                result.generatedPassword = String(decoding: UnsafeRawBufferPointer(start: p, count: Int(generated.bv_len)), as: UTF8.self)
            }
            if generated.bv_val != nil { ber_memfree(generated.bv_val) }
            return result
        }
    }
}
