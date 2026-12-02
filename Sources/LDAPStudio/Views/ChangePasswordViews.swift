import AppKit
import LDAPKit
import SwiftUI

/// Pedido de troca de senha por Password Modify (RFC 3062).
struct PasswordChangeRequest: Identifiable {
    let id = UUID()
    /// Conta alvo; nil = a identidade autenticada.
    var dn: String?
    /// O usuário está trocando a própria senha (pede a senha atual e atualiza a senha da conexão).
    var isSelf: Bool
}

extension BrowserSession {
    var supportsPasswordModify: Bool { PasswordModify.isSupported(rootDSE) }

    /// Há uma identidade autenticada (não anônima) para "Trocar minha senha".
    var canChangeOwnPassword: Bool {
        supportsPasswordModify && config.authMethod != .anonymous && !isActiveDirectory
    }

    func isOwnEntry(_ dn: String) -> Bool {
        guard let me = authenticatedDN ?? (config.authMethod == .simple ? config.bindDN : nil) else { return false }
        return EntryTransfer.norm(me) == EntryTransfer.norm(dn)
    }

    /// Entradas que costumam ter senha.
    static func looksLikeAccount(_ e: LDAPEntry) -> Bool {
        if e.attribute("userPassword") != nil { return true }
        let oc = Set(e.objectClasses.map { $0.lowercased() })
        return !oc.isDisjoint(with: ["person", "inetorgperson", "organizationalperson", "posixaccount", "account",
                                     "simplesecurityobject", "shadowaccount"])
    }

    func requestPasswordChange(for dn: String?) {
        if isActiveDirectory, let dn { adPasswordDN = dn; return }
        let own = dn == nil || isOwnEntry(dn!)
        passwordChange = PasswordChangeRequest(dn: own ? nil : dn, isSelf: own)
    }

    /// Depois de trocar a própria senha: a conexão passa a usar a nova (e, se pedido, o Keychain também).
    func ownPasswordChanged(to newPassword: String, updateKeychain: Bool) {
        replaceBindPassword(newPassword)
        if updateKeychain && config.savePassword { Keychain.set(newPassword, account: config.id.uuidString) }
    }
}

struct ChangePasswordSheet: View {
    @Environment(\.dismiss) private var dismiss
    let session: BrowserSession
    let request: PasswordChangeRequest

    @ViewState private var oldPassword = ""
    @ViewState private var newPassword = ""
    @ViewState private var confirm = ""
    @ViewState private var generate = false
    @ViewState private var updateKeychain = true
    @ViewState private var working = false
    @ViewState private var error: String? = nil
    @ViewState private var result: PasswordModify.Result? = nil
    @ViewState private var revealed = false

    private var target: String {
        request.dn ?? session.authenticatedDN ?? (session.config.bindDN.isEmpty ? session.config.identityDescription : session.config.bindDN)
    }

    private var ready: Bool {
        (!request.isSelf || !oldPassword.isEmpty) && (generate || (!newPassword.isEmpty && newPassword == confirm))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(request.isSelf ? "Trocar minha senha" : "Trocar senha", systemImage: "key.horizontal").font(.headline)
            Text(target).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)

            if let result {
                done(result)
            } else {
                form
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            Form {
                if request.isSelf {
                    SecureField("Senha atual", text: $oldPassword)
                }
                Toggle("Deixar o servidor gerar a nova senha", isOn: $generate)
                if !generate {
                    SecureField("Nova senha", text: $newPassword)
                    SecureField("Confirmar", text: $confirm)
                }
                if request.isSelf && session.config.savePassword {
                    Toggle("Atualizar a senha salva no Keychain", isOn: $updateKeychain)
                }
            }
            .formStyle(.grouped)
            .frame(height: formHeight)
            if !confirm.isEmpty && confirm != newPassword && !generate {
                Text("As senhas não conferem.").font(.callout).foregroundStyle(.red)
            }
            if session.config.encryption == .none {
                Label("A conexão não é cifrada: a senha vai em texto claro pela rede. Prefira LDAPS ou StartTLS.",
                      systemImage: "lock.open.trianglebadge.exclamationmark")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text("Usa a operação Password Modify (RFC 3062): o servidor aplica o hash configurado e a política de senha, e explica o motivo quando recusa.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Trocar senha") { Task { await perform() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ready || working)
            }
        }
    }

    private var formHeight: CGFloat {
        var rows = 1 + (generate ? 0 : 2)
        if request.isSelf { rows += 1 }
        if request.isSelf && session.config.savePassword { rows += 1 }
        return CGFloat(rows) * 39 + 28
    }

    private func done(_ r: PasswordModify.Result) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Senha trocada.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            if let g = r.generatedPassword {
                Text("Senha gerada pelo servidor (anote agora; ela não será mostrada de novo):").font(.callout)
                HStack {
                    Text(revealed ? g : String(repeating: "•", count: max(g.count, 8)))
                        .font(.body.monospaced()).textSelection(.enabled)
                    Spacer()
                    Button(revealed ? "Ocultar" : "Mostrar") { revealed.toggle() }
                    Button("Copiar") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(g, forType: .string)
                    }
                }
                .padding(8)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            }
            if let s = r.expiresIn {
                Text("A nova senha expira em \(Self.duration(s)).").font(.callout).foregroundStyle(.secondary)
            }
            if let g = r.graceLoginsRemaining {
                Text("Logins de cortesia restantes: \(g).").font(.callout).foregroundStyle(.orange)
            }
            if request.isSelf {
                Text(session.config.savePassword && updateKeychain
                     ? "A conexão e a senha salva no Keychain passam a usar a nova senha."
                     : "Esta conexão passa a usar a nova senha até ser fechada.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Fechar") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    static func duration(_ seconds: Int) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = [.day, .hour, .minute]
        f.unitsStyle = .full
        f.maximumUnitCount = 2
        return f.string(from: TimeInterval(seconds)) ?? "\(seconds) s"
    }

    private func perform() async {
        working = true
        defer { working = false }
        error = nil
        let new = generate ? nil : newPassword
        let old = request.isSelf ? oldPassword : nil
        do {
            let r = try await session.connection.passwordModify(user: request.dn, oldPassword: old, newPassword: new)
            if request.isSelf, let pw = new ?? r.generatedPassword {
                session.ownPasswordChanged(to: pw, updateKeychain: updateKeychain)
            }
            session.addLog(.modification, "# Password Modify (RFC 3062)\n# conta: \(target)"
                           + (new == nil ? "\n# senha gerada pelo servidor" : ""))
            if let dn = request.dn ?? session.authenticatedDN, dn == session.selectedDN { await session.loadSelectedEntry() }
            result = r
        } catch {
            self.error = error.localizedDescription
            session.addLog(.error, "Password Modify (\(target)): \(error.localizedDescription)")
        }
    }
}
