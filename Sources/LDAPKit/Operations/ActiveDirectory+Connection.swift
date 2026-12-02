import Foundation
import LDAPCore

// MARK: - Operações na conexão

extension LDAPConnection {
    /// Redefine a senha (administrativo: replace em unicodePwd). O AD exige conexão cifrada (LDAPS/StartTLS).
    public func setADPassword(dn: String, password: String) async throws {
        do {
            try await modify(dn: dn, modifications: [LDAPModification(.replace, "unicodePwd", [ActiveDirectory.unicodePwd(password)])])
        } catch let e as LDAPError {
            var hint: String?
            if [53, 19].contains(e.code) {
                hint = config.encryption == .none
                    ? "O Active Directory só aceita troca de senha em conexão cifrada (LDAPS ou StartTLS)."
                    : "A senha pode não atender à política do domínio (tamanho, complexidade, histórico)."
            } else if e.code == 50 {
                hint = "O usuário conectado não tem permissão para redefinir senhas nesta conta."
            }
            throw LDAPError(code: e.code, message: e.message, diagnostic: [e.diagnostic, hint].compactMap { $0 }.joined(separator: " — "))
        }
    }

    /// Liga/desliga um bit de userAccountControl (ex.: ACCOUNTDISABLE).
    public func setUserAccountControl(dn: String, flag: Int, enabled: Bool) async throws {
        guard let e = try await entry(dn, attributes: ["userAccountControl"]),
              let uac = e.first("userAccountControl").flatMap(Int.init) else {
            throw LDAPError(code: -1, message: "A entrada não tem userAccountControl")
        }
        let new = enabled ? uac | flag : uac & ~flag
        guard new != uac else { return }
        try await modify(dn: dn, modifications: [LDAPModification(.replace, "userAccountControl", strings: [String(new)])])
    }

    public func unlockADAccount(dn: String) async throws {
        try await modify(dn: dn, modifications: [LDAPModification(.replace, "lockoutTime", strings: ["0"])])
    }

    /// pwdLastSet=0 obriga a troca no próximo logon; -1 desfaz (marca como trocada agora).
    public func setMustChangePassword(dn: String, _ must: Bool) async throws {
        try await modify(dn: dn, modifications: [LDAPModification(.replace, "pwdLastSet", strings: [must ? "0" : "-1"])])
    }

    /// Exclui a entrada e a subárvore numa única operação (controle Tree Delete do AD).
    public func treeDelete(dn: String) async throws {
        try await delete(dn: dn, controls: [RequestControl(oid: ActiveDirectory.treeDeleteControl, critical: true)])
    }
}
