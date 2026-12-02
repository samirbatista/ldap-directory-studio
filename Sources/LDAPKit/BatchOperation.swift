import Foundation

/// Operações em lote: a mesma alteração aplicada a várias entradas (ex.: resultados de uma busca).
public enum BatchOperation {
    /// Uma alteração de atributo. Os valores podem ter marcadores `{atributo}`, `{dn}` e `{rdn}`,
    /// trocados pelos valores de cada entrada (ex.: `mail` = `{uid}@exemplo.com`).
    public struct Step: Sendable, Hashable, Identifiable {
        public var id = UUID()
        public var operation: LDAPModification.Operation
        public var attribute: String
        public var values: [String]

        public init(_ operation: LDAPModification.Operation, _ attribute: String, _ values: [String] = [], id: UUID = UUID()) {
            self.id = id; self.operation = operation; self.attribute = attribute; self.values = values
        }
    }

    public enum Problem: Error, LocalizedError, Equatable, Sendable {
        case noSteps, emptyAttribute, addWithoutValues, invalidAttribute(String), unknownPlaceholder(String), missingValue(String)

        public var errorDescription: String? {
            switch self {
            case .noSteps: return "Inclua pelo menos uma alteração."
            case .emptyAttribute: return "Informe o atributo de cada alteração."
            case .addWithoutValues: return "\"Adicionar\" precisa de pelo menos um valor."
            case .invalidAttribute(let a): return "Nome de atributo inválido: \(a)"
            case .unknownPlaceholder(let p): return "Marcador sem fechamento ou vazio: \(p)"
            case .missingValue(let a): return "a entrada não tem \(a) (usado num marcador)"
            }
        }
    }

    /// Checa os passos antes de rodar.
    public static func validate(_ steps: [Step]) -> Problem? {
        if steps.isEmpty { return .noSteps }
        for s in steps {
            let a = s.attribute.trimmingCharacters(in: .whitespaces)
            if a.isEmpty { return .emptyAttribute }
            if a.range(of: #"^[A-Za-z0-9][A-Za-z0-9.\-]*(;[A-Za-z0-9\-=]+)*$"#, options: .regularExpression) == nil {
                return .invalidAttribute(a)
            }
            if s.operation == .add && s.values.isEmpty { return .addWithoutValues }
            for v in s.values { if case .failure(let p) = placeholders(in: v) { return p } }
        }
        return nil
    }

    /// Atributos citados em marcadores (para ler das entradas antes de aplicar).
    public static func referencedAttributes(_ steps: [Step]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for s in steps {
            for name in [s.attribute] + s.values.flatMap({ (try? placeholders(in: $0).get()) ?? [] })
            where !["dn", "rdn"].contains(name.lowercased()) && seen.insert(name.lowercased()).inserted {
                out.append(name)
            }
        }
        return out
    }

    static func placeholders(in template: String) -> Result<[String], Problem> {
        var names: [String] = []
        var rest = template[...]
        while let open = rest.firstIndex(of: "{") {
            guard let close = rest[open...].firstIndex(of: "}") else { return .failure(.unknownPlaceholder(String(rest[open...]))) }
            let name = rest[rest.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            if name.isEmpty { return .failure(.unknownPlaceholder("{}")) }
            names.append(name)
            rest = rest[rest.index(after: close)...]
        }
        return .success(names)
    }

    /// Troca os marcadores pelo primeiro valor do atributo na entrada.
    public static func expand(_ template: String, entry: LDAPEntry) throws -> String {
        var out = ""
        var rest = template[...]
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            out += rest[..<open]
            let name = rest[rest.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            switch name.lowercased() {
            case "dn": out += entry.dn
            case "rdn": out += DN.splitRDN(DN.rdn(entry.dn))?.value ?? DN.rdn(entry.dn)
            default:
                guard let v = entry.first(name) else { throw Problem.missingValue(name) }
                out += v
            }
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }

    static func same(_ a: Data, _ b: Data) -> Bool {
        if a == b { return true }
        guard let x = String(data: a, encoding: .utf8), let y = String(data: b, encoding: .utf8) else { return false }
        return x.caseInsensitiveCompare(y) == .orderedSame
    }

    /// Modificações para uma entrada. Com `skipNoOps`, deixa de fora o que não mudaria nada
    /// (valor já presente, valor a remover ausente, substituição pelos mesmos valores), o que evita
    /// erros como "valor já existe" ao repetir um lote.
    public static func modifications(for entry: LDAPEntry, steps: [Step], skipNoOps: Bool) throws -> [LDAPModification] {
        var out: [LDAPModification] = []
        for s in steps {
            let attr = s.attribute.trimmingCharacters(in: .whitespaces)
            var values = try s.values.map { Data(try expand($0, entry: entry).utf8) }
            // Sem valores repetidos dentro do próprio passo.
            values = values.reduce(into: [Data]()) { acc, v in if !acc.contains(where: { same($0, v) }) { acc.append(v) } }
            let current = entry.attribute(attr)?.values ?? []
            if skipNoOps {
                switch s.operation {
                case .add:
                    values.removeAll { v in current.contains { same($0, v) } }
                    if values.isEmpty { continue }
                case .delete:
                    if current.isEmpty { continue }
                    if !values.isEmpty {
                        values.removeAll { v in !current.contains { same($0, v) } }
                        if values.isEmpty { continue }
                    }
                case .replace:
                    if current.count == values.count && values.allSatisfy({ v in current.contains { same($0, v) } }) { continue }
                    if values.isEmpty && current.isEmpty { continue }
                }
            }
            out.append(LDAPModification(s.operation, attr, values))
        }
        return out
    }

    // MARK: Execução

    public enum Status: Sendable, Equatable {
        case applied, unchanged, failed(String)
    }

    public struct Outcome: Sendable, Identifiable {
        public var id: String { dn }
        public var dn: String
        public var status: Status
        public var modifications: [LDAPModification] = []
    }

    public struct Summary: Sendable {
        public var outcomes: [Outcome] = []
        public var cancelled = false
        public var applied: Int { outcomes.filter { $0.status == .applied }.count }
        public var unchanged: Int { outcomes.filter { $0.status == .unchanged }.count }
        public var failed: [Outcome] { outcomes.filter { if case .failed = $0.status { return true }; return false } }

        /// LDIF das alterações aplicadas (para o log).
        public var appliedLDIF: String {
            outcomes.filter { $0.status == .applied }.map { o in
                o.modifications.isEmpty ? "dn: \(o.dn)\nchangetype: delete\n" : LDIF.changeRecord(dn: o.dn, modifications: o.modifications)
            }.joined(separator: "\n")
        }
    }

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

    /// Exclui as entradas (as mais profundas primeiro, para que filhos saiam antes dos pais).
    /// - Parameter deleteOne: como excluir cada DN (ex.: recursivo ou com Tree Delete).
    public static func delete(dns: [String], continueOnError: Bool,
                              deleteOne: @Sendable (String) async throws -> Void,
                              progress: @Sendable @escaping (Int) async -> Void = { _ in }) async -> Summary {
        var summary = Summary()
        let ordered = dns.sorted { DN.components($0).count > DN.components($1).count }
        for (i, dn) in ordered.enumerated() {
            if Task.isCancelled { summary.cancelled = true; break }
            do {
                try await deleteOne(dn)
                summary.outcomes.append(Outcome(dn: dn, status: .applied))
            } catch {
                summary.outcomes.append(Outcome(dn: dn, status: .failed(error.localizedDescription)))
                if !continueOnError { await progress(i + 1); break }
            }
            await progress(i + 1)
        }
        return summary
    }
}
