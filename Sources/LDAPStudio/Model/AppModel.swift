import Foundation
import LDAPKit
import Observation

@Observable @MainActor
final class AppModel {
    let store = ConnectionStore()
    var sessions: [UUID: BrowserSession] = [:]
    var selectedConnectionID: UUID?

    /// Conexão sendo editada (nova ou existente).
    var editing: LDAPConnectionConfig?
    /// Conexão aguardando digitação de senha.
    var passwordPrompt: LDAPConnectionConfig?

    var selectedSession: BrowserSession? {
        selectedConnectionID.flatMap { sessions[$0] }
    }

    func newConnection() {
        editing = LDAPConnectionConfig()
    }

    func connect(_ config: LDAPConnectionConfig, password: String? = nil) {
        if let s = sessions[config.id], s.state == .connected || s.state == .connecting { return }
        var pw = password ?? ""
        if config.authMethod == .simple && password == nil {
            if let saved = store.savedPassword(for: config.id) {
                pw = saved
            } else {
                passwordPrompt = config
                return
            }
        }
        let session = BrowserSession(config: config, password: pw)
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
        if selectedConnectionID == id { selectedConnectionID = nil }
    }

    func isConnected(_ id: UUID) -> Bool { sessions[id]?.state == .connected }
}
