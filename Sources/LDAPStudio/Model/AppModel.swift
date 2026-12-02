import Foundation
import LDAPKit
import Observation

@Observable @MainActor
final class AppModel {
    let store = ConnectionStore()
    /// Atualização automática pelas releases do GitHub.
    let updater = Updater()
    /// Favoritos, buscas salvas e histórico de todas as conexões.
    let library = LibraryFile(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LDAPStudio/library.json"))
    var sessions: [UUID: BrowserSession] = [:]
    var selectedConnectionID: UUID?

    /// Conexão sendo editada (nova ou existente).
    var editing: LDAPConnectionConfig?
    /// Conexão aguardando digitação de senha.
    var passwordPrompt: LDAPConnectionConfig?
    /// Conexão Kerberos aguardando obtenção de ticket.
    var kerberosPrompt: LDAPConnectionConfig?
    /// Entrada marcada como "A" para comparação e comparação aberta.
    var compareA: EntryRef?
    var comparison: ComparisonRequest?
    /// Arrastar e soltar / recortar-copiar-colar de entradas.
    var dragging: EntryRef?
    var entryClipboard: EntryClipboard?
    var transfer: TransferRequest?
    /// Importação e exportação de conexões.
    var connectionImport: ConnectionImportRequest?
    var exportingConnections = false
    /// DN a mostrar quando a conexão abrir (aberta a partir de um referral).
    var pendingReveals: [UUID: String] = [:]

    /// Cola a entrada da área de transferência como filha de `parent`.
    func paste(into session: BrowserSession, parent: String) {
        guard let clip = entryClipboard else { return }
        let mode: EntryTransfer.Mode = clip.ref.connectionID == session.id ? clip.mode : .copy
        transfer = TransferRequest(source: clip.ref, targetParent: EntryRef(connectionID: session.id, dn: parent), mode: mode)
        if clip.mode == .move { entryClipboard = nil }
    }

    /// "Conexão: rdn" para menus.
    func label(for ref: EntryRef) -> String {
        let name = sessions[ref.connectionID]?.config.name ?? store.connections.first { $0.id == ref.connectionID }?.name ?? "?"
        return "\(name): \(ref.dn.isEmpty ? "Root DSE" : DN.rdn(ref.dn))"
    }

    var selectedSession: BrowserSession? {
        selectedConnectionID.flatMap { sessions[$0] }
    }

    /// Abre o servidor indicado por um referral: usa uma conexão salva para o mesmo host e porta ou
    /// prepara uma nova (copiada da atual) para o usuário revisar antes de salvar.
    func openReferral(_ text: String, from session: BrowserSession) {
        guard let url = LDAPURL(text) else {
            session.report(LDAPError(code: 10, message: "URL de referral inválida", diagnostic: text))
            return
        }
        let dn = url.dn ?? ""
        if let existing = store.connections.first(where: { url.matches($0) }) {
            selectedConnectionID = existing.id
            if let s = sessions[existing.id], s.state == .connected {
                if !dn.isEmpty { Task { await s.reveal(dn) } }
            } else {
                if !dn.isEmpty { pendingReveals[existing.id] = dn }
                connect(existing)
            }
        } else {
            // Um duplo clique pode chamar isto mais de uma vez: não abre outro editor por cima.
            guard editing == nil else { return }
            let c = Referrals.targetConfig(for: url, from: session.config)
            if !dn.isEmpty { pendingReveals[c.id] = dn }
            editing = c
        }
    }

    func newConnection() {
        editing = LDAPConnectionConfig()
    }

    func connect(_ config: LDAPConnectionConfig, password: String? = nil) {
        if let s = sessions[config.id], s.state == .connected || s.state == .connecting { return }
        if config.usesKerberos && password == nil && !hasKerberosTicket(for: config) {
            kerberosPrompt = config
            return
        }
        if config.needsPassword && password == nil {
            // A leitura do Keychain pode exibir um pedido de autorização do sistema e
            // bloquear: nunca na main thread.
            let account = config.id.uuidString
            Task {
                let saved = await Task.detached { Keychain.get(account: account) }.value
                if let saved {
                    startSession(config, password: saved)
                } else {
                    passwordPrompt = config
                }
            }
            return
        }
        startSession(config, password: password ?? "")
    }

    private func startSession(_ config: LDAPConnectionConfig, password: String) {
        if let s = sessions[config.id], s.state == .connected || s.state == .connecting { return }
        let session = BrowserSession(config: config, password: password, libraryFile: library)
        session.pendingReveal = pendingReveals.removeValue(forKey: config.id)
        sessions[config.id] = session
        selectedConnectionID = config.id
        Task { await session.connect() }
    }

    func disconnect(_ id: UUID) {
        guard let s = sessions[id] else { return }
        if compareA?.connectionID == id { compareA = nil }
        Task {
            await s.disconnect()
            sessions[id] = nil
        }
    }

    func delete(_ id: UUID) {
        disconnect(id)
        store.remove(id)
        try? library.remove(id)
        if selectedConnectionID == id { selectedConnectionID = nil }
    }

    func isConnected(_ id: UUID) -> Bool { sessions[id]?.state == .connected }

    /// Duplica a conexão levando favoritos e buscas salvas.
    func duplicate(_ id: UUID) {
        guard let newID = store.duplicate(id) else { return }
        try? library.copy(from: id, to: newID)
    }

    /// Há ticket válido para o principal configurado (ou qualquer ticket, se não houver principal)?
    func hasKerberosTicket(for config: LDAPConnectionConfig) -> Bool {
        let creds = Kerberos.credentials().filter { !$0.isExpired }
        if config.kerberosPrincipal.isEmpty { return !creds.isEmpty }
        return creds.contains { $0.principal.caseInsensitiveCompare(config.kerberosPrincipal) == .orderedSame }
    }
}
