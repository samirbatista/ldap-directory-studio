import Foundation
import LDAPCore

extension LDIFExecutor {
    /// Executa em ordem. Com `continueOnError` falso, para no primeiro erro (os seguintes não são tentados).
    public static func apply(_ records: [LDIF.Record], on connection: LDAPConnection, continueOnError: Bool,
                             progress: (@Sendable (Int) -> Void)? = nil) async -> [Result] {
        var results: [Result] = []
        for (i, rec) in records.enumerated() {
            progress?(i)
            do {
                switch rec {
                case .content(let e), .add(let e):
                    try await connection.add(dn: e.dn, attributes: e.attributes)
                case .delete(let dn):
                    try await connection.delete(dn: dn)
                case .modify(let dn, let mods):
                    try await connection.modify(dn: dn, modifications: mods)
                case .modrdn(let dn, let newRDN, let del, let sup):
                    try await connection.rename(dn: dn, newRDN: newRDN, newParent: sup, deleteOldRDN: del)
                }
                results.append(Result(index: i, dn: rec.dn, operation: operation(rec), error: nil))
            } catch {
                results.append(Result(index: i, dn: rec.dn, operation: operation(rec), error: error.localizedDescription))
                if !continueOnError { break }
            }
        }
        return results
    }
}
