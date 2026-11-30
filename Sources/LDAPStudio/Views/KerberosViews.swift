import LDAPKit
import SwiftUI

/// Linha de status com os tickets Kerberos atuais (equivalente ao `klist`).
struct KerberosTicketsRow: View {
    let principal: String
    let obtain: () -> Void
    @ViewState private var creds: [KerberosCredential] = []

    private var relevant: [KerberosCredential] {
        principal.isEmpty ? creds : creds.filter { $0.principal.caseInsensitiveCompare(principal) == .orderedSame }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Tickets Kerberos")
                Spacer()
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Atualizar lista de tickets")
                Button("Obter ticket…", action: obtain)
            }
            if relevant.isEmpty {
                Label(principal.isEmpty ? "Nenhum ticket no cache de credenciais."
                                        : "Nenhum ticket para \(principal).",
                      systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                    .font(.callout)
            } else {
                ForEach(relevant) { c in
                    HStack {
                        Image(systemName: c.isExpired ? "clock.badge.xmark" : "checkmark.seal.fill")
                            .foregroundStyle(c.isExpired ? .red : .green)
                        Text(c.principal).textSelection(.enabled)
                        Spacer()
                        Text(c.isExpired ? "expirado" : "expira \(c.expiration.formatted(.relative(presentation: .named)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: .kerberosTicketsChanged)) { _ in refresh() }
    }

    private func refresh() { creds = Kerberos.credentials() }
}

extension Notification.Name {
    static let kerberosTicketsChanged = Notification.Name("LDAPStudio.kerberosTicketsChanged")
}

/// Obtém um TGT com principal + senha (como `kinit`). A senha não é armazenada.
struct KerberosTicketSheet: View {
    @ViewState var principal: String
    var subtitle: String?
    let onSuccess: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var password = ""
    @ViewState private var working = false
    @ViewState private var error: String?

    init(principal: String, subtitle: String? = nil, onSuccess: @escaping (String) -> Void) {
        _principal = State(initialValue: principal)
        self.subtitle = subtitle
        self.onSuccess = onSuccess
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Obter ticket Kerberos", systemImage: "key.horizontal").font(.headline)
            if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
            Form {
                TextField("Principal", text: $principal, prompt: Text("joao@EXEMPLO.COM"))
                SecureField("Senha", text: $password)
            }
            .formStyle(.grouped)
            .frame(height: 120)
            if let error {
                Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled)
            }
            Text("O ticket fica no cache de credenciais do macOS (visível no `klist` e no Ticket Viewer) e vale para outros apps até expirar. A senha não é salva.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Obter ticket") { Task { await obtain() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || principal.isEmpty || password.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func obtain() async {
        working = true
        defer { working = false }
        let p = principal.trimmingCharacters(in: .whitespaces)
        let pw = password
        do {
            // A obtenção do ticket fala com o KDC (rede): fora da main thread.
            try await Task.detached { try Kerberos.acquireTicket(principal: p, password: pw) }.value
            password = ""
            NotificationCenter.default.post(name: .kerberosTicketsChanged, object: nil)
            onSuccess(p)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
