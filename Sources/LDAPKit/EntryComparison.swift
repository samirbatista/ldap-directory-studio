import Foundation

/// Diferença de um atributo entre duas entradas (A e B).
public struct AttributeDiff: Identifiable, Hashable, Sendable {
    public enum Status: Int, Comparable, Sendable {
        case different, onlyA, onlyB, same
        public static func < (a: Status, b: Status) -> Bool { a.rawValue < b.rawValue }
        public var label: String {
            switch self {
            case .different: return "diferente"
            case .onlyA: return "só em A"
            case .onlyB: return "só em B"
            case .same: return "igual"
            }
        }
    }

    /// Nome como aparece em A (ou em B, se só existir lá).
    public let name: String
    public let onlyA: [Data]
    public let onlyB: [Data]
    /// Valores presentes nas duas entradas (na ordem de A).
    public let common: [Data]
    public var id: String { name.lowercased() }

    public var status: Status {
        if onlyA.isEmpty && onlyB.isEmpty { return .same }
        if common.isEmpty && onlyB.isEmpty { return .onlyA }
        if common.isEmpty && onlyA.isEmpty { return .onlyB }
        return .different
    }

    public var valuesA: [Data] { common + onlyA }
    public var valuesB: [Data] { common + onlyB }
}

public enum EntryComparison {
    /// Compara atributo a atributo. Nomes de atributo são comparados sem caixa; valores, byte a
    /// byte (ou sem caixa para texto, se `ignoreCase`).
    /// - Parameter exclude: atributos a ignorar (minúsculas), ex.: operacionais.
    public static func compare(_ a: LDAPEntry, _ b: LDAPEntry, ignoreCase: Bool = false,
                               exclude: Set<String> = []) -> [AttributeDiff] {
        func key(_ v: Data) -> Data {
            guard ignoreCase, LDAPValue.isText(v), let s = String(data: v, encoding: .utf8) else { return v }
            return Data(s.lowercased().utf8)
        }
        var order: [String] = []
        var names: [String: String] = [:]
        for attr in a.attributes + b.attributes {
            let k = attr.name.lowercased()
            if exclude.contains(k) || names[k] != nil { continue }
            names[k] = attr.name
            order.append(k)
        }
        return order.map { k in
            let va = a.attribute(k)?.values ?? []
            let vb = b.attribute(k)?.values ?? []
            let kb = Set(vb.map(key))
            let ka = Set(va.map(key))
            return AttributeDiff(name: names[k]!,
                                 onlyA: va.filter { !kb.contains(key($0)) },
                                 onlyB: vb.filter { !ka.contains(key($0)) },
                                 common: va.filter { kb.contains(key($0)) })
        }
        .sorted { x, y in
            if x.status != y.status { return x.status < y.status }
            if x.id == "objectclass" { return true }
            if y.id == "objectclass" { return false }
            return x.name.localizedCaseInsensitiveCompare(y.name) == .orderedAscending
        }
    }

    public struct SyncPlan: Sendable {
        /// Modificações a aplicar em `target`.
        public let modifications: [LDAPModification]
        /// Atributos/valores que não podem ser alterados e foram deixados como estão.
        public let skipped: [String]
        public var isEmpty: Bool { modifications.isEmpty }
    }

    /// Modificações que deixam os `attributes` de `target` iguais aos de `source`.
    /// Usa delete/add por valor (não replace) para preservar o valor do RDN do alvo, que não
    /// pode ser removido; objectClass é tratado primeiro na adição e por último na remoção, para
    /// o servidor aceitar os atributos que dependem das classes.
    public static func syncPlan(from source: LDAPEntry, to target: LDAPEntry, attributes: [String],
                                readOnly: Set<String> = []) -> SyncPlan {
        var adds: [LDAPModification] = []
        var deletes: [LDAPModification] = []
        var skipped: [String] = []
        let rdnValues: [String: Set<Data>] = {
            var m: [String: Set<Data>] = [:]
            for part in DN.rdn(target.dn).split(separator: "+") {
                if let (attr, value) = DN.splitRDN(String(part)) { m[attr.lowercased(), default: []].insert(Data(value.utf8)) }
            }
            return m
        }()

        var wanted = attributes.map { $0.lowercased() }
        // objectClass primeiro (adições), para os novos atributos serem permitidos.
        if let i = wanted.firstIndex(of: "objectclass") { wanted.remove(at: i); wanted.insert("objectclass", at: 0) }
        var seen = Set<String>()
        for k in wanted where seen.insert(k).inserted {
            if readOnly.contains(k) { skipped.append("\(k): somente leitura (operacional)"); continue }
            let name = source.attribute(k)?.name ?? target.attribute(k)?.name ?? k
            let src = source.attribute(k)?.values ?? []
            let dst = target.attribute(k)?.values ?? []
            let missing = src.filter { !dst.contains($0) }
            var extra = dst.filter { !src.contains($0) }
            if let protected = rdnValues[k] {
                let kept = extra.filter { protected.contains($0) }
                if !kept.isEmpty {
                    skipped.append("\(name): o valor do RDN de B foi mantido")
                    extra.removeAll { protected.contains($0) }
                }
            }
            if !missing.isEmpty { adds.append(LDAPModification(.add, name, missing)) }
            if !extra.isEmpty {
                // Sem nenhum valor restante: remove o atributo inteiro (forma mais aceita pelos servidores).
                let remaining = dst.count - extra.count + missing.count
                deletes.append(LDAPModification(.delete, name, remaining == 0 ? [] : extra))
            }
        }
        // Remoções de objectClass por último.
        let ocDeletes = deletes.filter { $0.attribute.lowercased() == "objectclass" }
        let otherDeletes = deletes.filter { $0.attribute.lowercased() != "objectclass" }
        return SyncPlan(modifications: adds + otherDeletes + ocDeletes, skipped: skipped)
    }
}
