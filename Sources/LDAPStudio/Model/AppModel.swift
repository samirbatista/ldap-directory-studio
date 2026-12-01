import Foundation
import LDAPKit
import Observation

@Observable @MainActor
final class AppModel {
    let store = ConnectionStore()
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

    var selectedSession: BrowserSession? {
        selectedConnectionID.flatMap { sessions[$0] }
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
        sessions[config.id] = session
        selectedConnectionID = config.id
        Task { await session.connect() }
    }

    func disconnect(_ id: UUID) {
        guard let s = sessions[id] else { return }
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
