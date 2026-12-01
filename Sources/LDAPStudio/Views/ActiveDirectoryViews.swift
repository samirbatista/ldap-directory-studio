import LDAPKit
import SwiftUI

extension BrowserSession {
    var isActiveDirectory: Bool { ActiveDirectory.isActiveDirectory(rootDSE) }
    var adInfo: ActiveDirectory.ServerInfo? { isActiveDirectory ? rootDSE.map(ActiveDirectory.info) : nil }

    /// No AD o WhoAmI devolve "u:DOMÍNIO\usuário" (ou não existe, no Samba): procura a entrada
    /// pelo UPN, DOMÍNIO\usuário ou DN informado no bind.
    func adIdentityDN() async -> String? {
        let bind = config.bindDN.trimmingCharacters(in: .whitespaces)
        guard !bind.isEmpty, let base = rootDSE?.first("defaultNamingContext") else { return nil }
        if DN.splitRDN(DN.rdn(bind)) != nil, bind.contains("=") { return bind }
        let filter: String
        if let slash = bind.firstIndex(of: "\\") {
            filter = "(sAMAccountName=\(LDAPFilter.escape(String(bind[bind.index(after: slash)...]))))"
        } else if bind.contains("@") {
            filter = "(userPrincipalName=\(LDAPFilter.escape(bind)))"
        } else {
            filter = "(sAMAccountName=\(LDAPFilter.escape(bind)))"
        }
        return try? await connection.search(base: base, scope: .subtree, filter: filter, attributes: ["1.1"],
                                            sizeLimit: 1, paged: false).entries.first?.dn
    }

    /// Executa uma ação de conta do AD, registra no log e recarrega a entrada.
    @discardableResult
    func adAction(_ dn: String, log: String, _ body: @escaping (LDAPConnection) async throws -> Void) async -> Bool {
        do {
            try await body(connection)
            addLog(.modification, "dn: \(dn)\n# Active Directory: \(log)")
            if dn == selectedDN { await loadSelectedEntry() }
            return true
        } catch {
            report(error)
            return false
        }
    }
}

/// Situação da conta (desabilitada, bloqueada, troca de senha pendente) no cabeçalho da entrada.
struct ADAccountBadges: View {
    let entry: LDAPEntry

    var body: some View {
        if let s = ActiveDirectory.accountState(entry) {
            HStack(spacing: 6) {
                if s.isDisabled { badge("Desabilitada", "nosign", .red) } else { badge("Habilitada", "checkmark.circle", .green) }
                if s.isLocked { badge("Bloqueada", "lock.fill", .orange) }
                if s.mustChangePassword { badge("Troca de senha no próximo logon", "key.horizontal", .blue) }
                if s.userAccountControl & ActiveDirectory.dontExpirePassword != 0 { badge("Senha não expira", "infinity", .secondary) }
            }
        }
    }

    private func badge(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
            .foregroundStyle(color)
    }
}

/// Ações de conta do AD (barra de ferramentas e menu LDAP).
struct ADAccountMenuItems: View {
    let session: BrowserSession
    let entry: LDAPEntry

    var body: some View {
        let s = ActiveDirectory.accountState(entry)
        let dn = entry.dn
        Button("Redefinir senha…") { session.adPasswordDN = dn }
        Divider()
        if s?.isDisabled == true {
            Button("Habilitar conta") { run("conta habilitada") { try await $0.setUserAccountControl(dn: dn, flag: ActiveDirectory.accountDisabled, enabled: false) } }
        } else {
            Button("Desabilitar conta") { run("conta desabilitada") { try await $0.setUserAccountControl(dn: dn, flag: ActiveDirectory.accountDisabled, enabled: true) } }
        }
        Button("Desbloquear conta") { run("conta desbloqueada (lockoutTime=0)") { try await $0.unlockADAccount(dn: dn) } }
            .disabled(s?.isLocked != true)
        Divider()
        if s?.mustChangePassword == true {
            Button("Não exigir troca de senha") { run("pwdLastSet=-1") { try await $0.setMustChangePassword(dn: dn, false) } }
        } else {
            Button("Exigir troca de senha no próximo logon") { run("pwdLastSet=0") { try await $0.setMustChangePassword(dn: dn, true) } }
        }
        let noExpire = (s?.userAccountControl ?? 0) & ActiveDirectory.dontExpirePassword != 0
        Button(noExpire ? "Permitir que a senha expire" : "Senha nunca expira") {
            run(noExpire ? "senha volta a expirar" : "senha nunca expira") {
                try await $0.setUserAccountControl(dn: dn, flag: ActiveDirectory.dontExpirePassword, enabled: !noExpire)
            }
        }
    }

    private func run(_ log: String, _ body: @escaping (LDAPConnection) async throws -> Void) {
        let session = session, dn = entry.dn
        Task { await session.adAction(dn, log: log, body) }
    }
}

/// Menu "Conta" da barra de ferramentas (só em contas do AD).
struct ADAccountMenu: View {
    let session: BrowserSession
    let entry: LDAPEntry

    var body: some View {
        Menu {
            ADAccountMenuItems(session: session, entry: entry)
        } label: {
            Label("Conta", systemImage: "person.badge.key")
        }
        .help("Ações de conta do Active Directory")
    }
}

/// Redefinição de senha (unicodePwd).
struct ADPasswordSheet: View {
    @Environment(\.dismiss) private var dismiss
    let session: BrowserSession
    let dn: String

    @ViewState private var password = ""
    @ViewState private var confirm = ""
    @ViewState private var mustChange = true
    @ViewState private var unlock = true
    @ViewState private var working = false

    private var encrypted: Bool { session.config.encryption != .none }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Redefinir senha", systemImage: "key.horizontal").font(.headline)
            Text(dn).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            Form {
                SecureField("Nova senha", text: $password)
                SecureField("Confirmar", text: $confirm)
                Toggle("Exigir troca no próximo logon", isOn: $mustChange)
                Toggle("Desbloquear a conta", isOn: $unlock)
            }
            .formStyle(.grouped)
            .frame(height: 190)
            if !encrypted {
                Label("O Active Directory só aceita troca de senha em conexão cifrada. Use LDAPS ou StartTLS nesta conexão.",
                      systemImage: "lock.open.trianglebadge.exclamationmark")
                    .font(.callout).foregroundStyle(.orange)
            }
            if !confirm.isEmpty && confirm != password {
                Text("As senhas não conferem.").font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Redefinir") { Task { await perform() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty || password != confirm || working)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func perform() async {
        working = true
        defer { working = false }
        let pw = password, must = mustChange, unl = unlock, dn = dn
        let ok = await session.adAction(dn, log: "senha redefinida" + (must ? "; troca exigida" : "") + (unl ? "; desbloqueada" : "")) { c in
            try await c.setADPassword(dn: dn, password: pw)
            if must { try await c.setMustChangePassword(dn: dn, true) }
            if unl { try await c.unlockADAccount(dn: dn) }
        }
        if ok { dismiss() }
    }
}

struct IdentifiedDN: Identifiable { let id: String }
