import Foundation
import LDAPCore

extension BatchOperation {
    /// Prévia em LDIF para algumas entradas (lidas agora do servidor).
    public static func preview(_ steps: [Step], dns: [String], skipNoOps: Bool, on connection: LDAPConnection,
                               limit: Int = 5) async -> String {
        var parts: [String] = []
        for dn in dns.prefix(limit) {
            do {
                guard let e = try await connection.entry(dn, attributes: referencedAttributes(steps)) else {
                    parts.append("# \(dn): entrada não encontrada\n"); continue
                }
                let mods = try modifications(for: e, steps: steps, skipNoOps: skipNoOps)
                parts.append(mods.isEmpty ? "# \(dn): sem alteração\n" : LDIF.changeRecord(dn: dn, modifications: mods))
            } catch {
                parts.append("# \(dn): \(error.localizedDescription)\n")
            }
        }
        if dns.count > limit { parts.append("# … e mais \(dns.count - limit) entrada(s)\n") }
        return parts.joined(separator: "\n")
    }

    /// Aplica os passos a cada DN, relendo a entrada antes (para marcadores e para pular o que não muda).
    public static func modify(_ steps: [Step], dns: [String], skipNoOps: Bool, continueOnError: Bool,
                              on connection: LDAPConnection,
                              progress: @Sendable @escaping (Int) async -> Void = { _ in }) async -> Summary {
        var summary = Summary()
        let attrs = referencedAttributes(steps)
        for (i, dn) in dns.enumerated() {
            if Task.isCancelled { summary.cancelled = true; break }
            var outcome = Outcome(dn: dn, status: .unchanged)
            do {
                guard let e = try await connection.entry(dn, attributes: attrs.isEmpty ? ["1.1"] : attrs) else {
                    throw LDAPError(code: 32, message: "Entrada não encontrada")
                }
                let mods = try modifications(for: e, steps: steps, skipNoOps: skipNoOps)
                if !mods.isEmpty {
                    try await connection.modify(dn: dn, modifications: mods)
                    outcome.status = .applied
                    outcome.modifications = mods
                }
            } catch {
                outcome.status = .failed(error.localizedDescription)
            }
            summary.outcomes.append(outcome)
            await progress(i + 1)
            if case .failed = outcome.status, !continueOnError { break }
        }
        return summary
    }
}
