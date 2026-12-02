import Foundation
import LDAPCore

extension EntryTransfer {
    /// Lê a subárvore (ou só a entrada) na conexão de origem.
    public static func read(_ source: String, subtree: Bool, from connection: LDAPConnection) async throws -> [LDAPEntry] {
        try await connection.search(base: source, scope: subtree ? .subtree : .base, filter: "(objectClass=*)",
                                    attributes: ["*"], sizeLimit: 0).entries
    }

    /// Cria as entradas na conexão de destino, em ordem; para no primeiro erro (um filho sem o pai falharia).
    public static func create(_ plan: [LDAPEntry], on connection: LDAPConnection) async -> CopyResult {
        var r = CopyResult()
        for e in plan {
            do {
                try await connection.add(dn: e.dn, attributes: e.attributes)
                r.created.append(e.dn)
            } catch {
                r.failed.append((e.dn, error.localizedDescription))
                break
            }
        }
        return r
    }

    /// Desfaz uma cópia parcial (remove o que foi criado, filhos primeiro).
    public static func rollback(_ created: [String], on connection: LDAPConnection) async {
        for dn in created.reversed() { _ = try? await connection.delete(dn: dn) }
    }
}
