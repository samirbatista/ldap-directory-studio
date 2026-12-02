import Foundation

/// Mover/copiar entradas entre pontos da árvore (e, ao copiar, entre conexões).
public enum EntryTransfer {
    public enum Mode: String, Sendable { case move, copy }

    public enum Problem: Error, LocalizedError, Equatable, Sendable {
        case rootDSE, sameEntry, intoOwnSubtree, alreadyThere, crossConnectionMove, emptyRDN, invalidRDN

        public var errorDescription: String? {
            switch self {
            case .rootDSE: return "O Root DSE não pode ser movido nem receber entradas."
            case .sameEntry: return "Não é possível soltar uma entrada sobre ela mesma."
            case .intoOwnSubtree: return "Não é possível mover uma entrada para dentro da própria subárvore."
            case .alreadyThere: return "A entrada já está nesse lugar."
            case .crossConnectionMove: return "Entre conexões diferentes só é possível copiar."
            case .emptyRDN: return "Informe o RDN da entrada no destino."
            case .invalidRDN: return "RDN inválido: use atributo=valor (ex.: cn=nome)."
            }
        }
    }

    public static func norm(_ dn: String) -> String { DN.components(dn).map { $0.lowercased() }.joined(separator: ",") }

    /// Verifica se `source` pode ir para debaixo de `targetParent`.
    public static func validate(source: String, targetParent: String, mode: Mode, sameConnection: Bool,
                                newRDN: String? = nil) -> Problem? {
        if source.isEmpty { return .rootDSE }
        if !sameConnection && mode == .move { return .crossConnectionMove }
        if sameConnection {
            let s = norm(source), t = norm(targetParent)
            if s == t { return .sameEntry }
            if mode == .move && DN.isDescendant(t, of: s) { return .intoOwnSubtree }
            if mode == .copy && DN.isDescendant(t, of: s) { return .intoOwnSubtree }
            let rdn = newRDN ?? DN.rdn(source)
            if mode == .move && norm(DN.parent(source)) == t && norm(rdn) == norm(DN.rdn(source)) { return .alreadyThere }
        }
        if let r = newRDN {
            let t = r.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return .emptyRDN }
            if DN.splitRDN(t) == nil || DN.components(t).count != 1 { return .invalidRDN }
        }
        return nil
    }

    /// DN final no destino.
    public static func destinationDN(source: String, targetParent: String, newRDN: String? = nil) -> String {
        let rdn = (newRDN?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 } ?? DN.rdn(source)
        return targetParent.isEmpty ? rdn : "\(rdn),\(targetParent)"
    }

    /// Entradas a criar ao copiar `entries` (a entrada `source` e, opcionalmente, sua subárvore) para
    /// debaixo de `targetParent`. Pais vêm antes dos filhos. Se `newRDN` mudar o valor do RDN da raiz,
    /// o atributo correspondente é ajustado para o servidor aceitar a entrada.
    /// - Parameter exclude: atributos a não copiar (minúsculas), ex.: operacionais.
    public static func copyPlan(entries: [LDAPEntry], source: String, targetParent: String, newRDN: String? = nil,
                                exclude: Set<String> = []) -> [LDAPEntry] {
        let src = norm(source)
        let rootDN = destinationDN(source: source, targetParent: targetParent, newRDN: newRDN)
        let sourceDepth = DN.components(source).count
        let relevant = entries.filter { norm($0.dn) == src || DN.isDescendant(norm($0.dn), of: src) }
            .sorted { DN.components($0.dn).count < DN.components($1.dn).count }
        return relevant.map { e in
            let comps = DN.components(e.dn)
            let keep = comps.count - sourceDepth
            let newDN = (Array(comps.prefix(keep)) + DN.components(rootDN)).joined(separator: ",")
            var attrs = e.attributes.filter { !exclude.contains($0.name.lowercased()) }
            if keep == 0, let (oldAttr, oldValue) = DN.splitRDN(DN.rdn(source)),
               let (newAttr, newValue) = DN.splitRDN(DN.rdn(rootDN)),
               oldAttr.lowercased() != newAttr.lowercased() || oldValue != newValue {
                // Garante que o valor do novo RDN exista e remove o antigo (se o atributo for o mesmo).
                if let i = attrs.firstIndex(where: { $0.name.lowercased() == oldAttr.lowercased() }),
                   oldAttr.lowercased() == newAttr.lowercased() {
                    attrs[i].values.removeAll { $0 == Data(oldValue.utf8) }
                    if attrs[i].values.isEmpty { attrs.remove(at: i) }
                }
                if let i = attrs.firstIndex(where: { $0.name.lowercased() == newAttr.lowercased() }) {
                    if !attrs[i].values.contains(Data(newValue.utf8)) { attrs[i].values.append(Data(newValue.utf8)) }
                } else {
                    attrs.append(LDAPAttribute(name: newAttr, strings: [newValue]))
                }
            }
            return LDAPEntry(dn: newDN, attributes: attrs)
        }
    }

    public struct CopyResult: Sendable {
        public var created: [String] = []
        public var failed: [(dn: String, error: String)] = []
        public var ok: Bool { failed.isEmpty }
    }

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
