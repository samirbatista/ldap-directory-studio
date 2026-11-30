import Foundation

// ACIs no formato Netscape/Sun, usado por 389-DS, Red Hat DS e Oracle DSEE (atributo `aci`):
//   (target…)(targetattr="a || b")(version 3.0; acl "nome"; allow (read,search) userdn="ldap:///anyone";)

public struct DSACITarget: Hashable, Sendable, Identifiable {
    public enum Keyword: String, CaseIterable, Sendable, Identifiable {
        case target, targetattr, targetfilter, targattrfilters, targetscope, targetcontrol, extop, target_to, target_from
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .target: return "Entrada alvo (target)"
            case .targetattr: return "Atributos (targetattr)"
            case .targetfilter: return "Filtro (targetfilter)"
            case .targattrfilters: return "Filtros de valores (targattrfilters)"
            case .targetscope: return "Escopo (targetscope)"
            case .targetcontrol: return "Controles (targetcontrol)"
            case .extop: return "Operações estendidas (extop)"
            case .target_to: return "Destino de modrdn (target_to)"
            case .target_from: return "Origem de modrdn (target_from)"
            }
        }
    }
    public var id = UUID()
    public var keyword: Keyword
    /// "=" ou "!="
    public var negated = false
    public var value: String

    public init(_ keyword: Keyword, _ value: String, negated: Bool = false) {
        self.keyword = keyword; self.value = value; self.negated = negated
    }
    public static func == (a: DSACITarget, b: DSACITarget) -> Bool { a.text == b.text }
    public func hash(into h: inout Hasher) { h.combine(text) }

    public var text: String { "(\(keyword.rawValue)\(negated ? "!=" : "=")\"\(value)\")" }

    /// targetattr como lista.
    public var attributes: [String] {
        value.components(separatedBy: "||").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

/// Condição simples de bind rule: userdn="ldap:///self", ssf>="128"…
public struct DSBindCondition: Hashable, Sendable, Identifiable {
    public enum Keyword: String, CaseIterable, Sendable, Identifiable {
        case userdn, groupdn, roledn, userattr, ip, dns, dayofweek, timeofday, authmethod, ssf
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .userdn: return "Usuário (userdn)"
            case .groupdn: return "Grupo (groupdn)"
            case .roledn: return "Papel (roledn)"
            case .userattr: return "Atributo do alvo (userattr)"
            case .ip: return "Endereço IP"
            case .dns: return "Nome DNS do cliente"
            case .dayofweek: return "Dia da semana"
            case .timeofday: return "Horário"
            case .authmethod: return "Método de autenticação"
            case .ssf: return "Força de segurança (ssf)"
            }
        }
    }
    public var id = UUID()
    public var keyword: Keyword
    /// =, !=, >=, <=, >, <
    public var op: String
    public var value: String

    public init(_ keyword: Keyword, _ op: String = "=", _ value: String) {
        self.keyword = keyword; self.op = op; self.value = value
    }
    public static func == (a: DSBindCondition, b: DSBindCondition) -> Bool { a.text == b.text }
    public func hash(into h: inout Hasher) { h.combine(text) }

    public var text: String { "\(keyword.rawValue)\(op)\"\(value)\"" }
}

/// `allow|deny (direitos) bind-rule;`
public struct DSACIPermission: Hashable, Sendable, Identifiable {
    public static let allRights = ["read", "write", "add", "delete", "search", "compare", "selfwrite", "proxy", "all"]

    public var id = UUID()
    public var allow = true
    public var rights: [String]
    /// Condições estruturadas (quando representáveis); senão `rawBindRule`.
    public var conditions: [DSBindCondition]
    /// "or" ou "and" entre as condições estruturadas.
    public var joiner: String
    /// Bind rule textual quando a expressão é complexa (parênteses aninhados, not, mistura de and/or).
    public var rawBindRule: String?

    public init(allow: Bool = true, rights: [String], conditions: [DSBindCondition], joiner: String = "or", rawBindRule: String? = nil) {
        self.allow = allow; self.rights = rights; self.conditions = conditions; self.joiner = joiner; self.rawBindRule = rawBindRule
    }
    public static func == (a: DSACIPermission, b: DSACIPermission) -> Bool { a.text == b.text }
    public func hash(into h: inout Hasher) { h.combine(text) }

    public var bindRule: String {
        if let raw = rawBindRule { return raw }
        return conditions.map { "(\($0.text))" }.joined(separator: " \(joiner) ")
    }

    public var text: String { "\(allow ? "allow" : "deny") (\(rights.joined(separator: ","))) \(bindRule);" }
}

public struct DSACI: Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var targets: [DSACITarget] = []
    public var name = ""
    public var permissions: [DSACIPermission] = []

    public init() {}
    public static func == (a: DSACI, b: DSACI) -> Bool { a.text == b.text }
    public func hash(into h: inout Hasher) { h.combine(text) }

    public var text: String {
        targets.map(\.text).joined() + "(version 3.0; acl \"\(name)\"; " + permissions.map(\.text).joined(separator: " ") + ")"
    }

    public func target(_ k: DSACITarget.Keyword) -> DSACITarget? { targets.first { $0.keyword == k } }
}

public enum DSACIParser {
    public struct ParseError: Error, LocalizedError, Sendable {
        public let message: String
        public var errorDescription: String? { "ACI inválida: \(message)" }
    }

    public static func parse(_ text: String) throws -> DSACI {
        var s = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        var aci = DSACI()

        func skipSpaces() { while s.first?.isWhitespace == true { s.removeFirst() } }
        func readQuoted() throws -> String {
            guard s.first == "\"" else { throw ParseError(message: "esperado valor entre aspas perto de \"\(s.prefix(20))\"") }
            s.removeFirst()
            var out = ""
            while let c = s.first, c != "\"" {
                if c == "\\", s.count > 1 { s.removeFirst(); out.append(s.removeFirst()); continue }
                out.append(s.removeFirst())
            }
            guard s.first == "\"" else { throw ParseError(message: "aspas não fechadas") }
            s.removeFirst()
            return out
        }

        // Alvos: (keyword op "valor")
        while true {
            skipSpaces()
            guard s.first == "(" else { throw ParseError(message: "esperado \"(\"") }
            let save = s
            s.removeFirst(); skipSpaces()
            if s.lowercased().hasPrefix("version") { s = save; break }
            var key = ""
            while let c = s.first, c.isLetter || c == "_" { key.append(s.removeFirst()) }
            guard let kw = DSACITarget.Keyword(rawValue: key.lowercased()) else { throw ParseError(message: "alvo desconhecido \"\(key)\"") }
            skipSpaces()
            var negated = false
            if s.hasPrefix("!=") { negated = true; s.removeFirst(2) } else if s.first == "=" { s.removeFirst() }
            else { throw ParseError(message: "esperado = ou != após \(key)") }
            skipSpaces()
            let v = try readQuoted()
            skipSpaces()
            guard s.first == ")" else { throw ParseError(message: "esperado \")\" após \(key)") }
            s.removeFirst()
            aci.targets.append(DSACITarget(kw, v, negated: negated))
        }

        // (version 3.0; acl "nome"; permissões…)
        s.removeFirst(); skipSpaces()
        guard let semi = s.firstIndex(of: ";") else { throw ParseError(message: "esperado \";\" após version") }
        s = s[s.index(after: semi)...]; skipSpaces()
        guard s.lowercased().hasPrefix("acl") else { throw ParseError(message: "esperado acl \"nome\"") }
        s.removeFirst(3); skipSpaces()
        aci.name = try readQuoted()
        skipSpaces()
        guard s.first == ";" else { throw ParseError(message: "esperado \";\" após o nome") }
        s.removeFirst()

        while true {
            skipSpaces()
            if s.first == ")" { s.removeFirst(); break }
            guard !s.isEmpty else { throw ParseError(message: "\")\" final ausente") }
            var word = ""
            while let c = s.first, c.isLetter { word.append(s.removeFirst()) }
            let allow: Bool
            switch word.lowercased() {
            case "allow": allow = true
            case "deny": allow = false
            default: throw ParseError(message: "esperado allow/deny, encontrado \"\(word)\"")
            }
            skipSpaces()
            guard s.first == "(" else { throw ParseError(message: "esperado (direitos)") }
            s.removeFirst()
            guard let close = s.firstIndex(of: ")") else { throw ParseError(message: "direitos sem \")\"") }
            let rights = s[..<close].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            s = s[s.index(after: close)...]
            // Bind rule até ";" fora de aspas.
            var rule = ""
            var inQuote = false
            while let c = s.first {
                if c == "\"" { inQuote.toggle() }
                if c == ";" && !inQuote { break }
                rule.append(s.removeFirst())
            }
            guard s.first == ";" else { throw ParseError(message: "bind rule sem \";\"") }
            s.removeFirst()
            aci.permissions.append(permission(allow: allow, rights: rights, bindRule: rule.trimmingCharacters(in: .whitespaces)))
        }
        if aci.permissions.isEmpty { throw ParseError(message: "nenhuma permissão (allow/deny)") }
        return aci
    }

    /// Tenta estruturar a bind rule como condições unidas por um único and/or.
    static func permission(allow: Bool, rights: [String], bindRule: String) -> DSACIPermission {
        if let (conds, joiner) = structured(bindRule) {
            return DSACIPermission(allow: allow, rights: rights, conditions: conds, joiner: joiner)
        }
        return DSACIPermission(allow: allow, rights: rights, conditions: [], rawBindRule: bindRule)
    }

    static func structured(_ rule: String) -> ([DSBindCondition], String)? {
        var s = Substring(rule)
        var conds: [DSBindCondition] = []
        var joiner: String?
        func skip() { while s.first?.isWhitespace == true { s.removeFirst() } }
        while true {
            skip()
            var paren = false
            if s.first == "(" { paren = true; s.removeFirst(); skip() }
            var key = ""
            while let c = s.first, c.isLetter { key.append(s.removeFirst()) }
            guard let kw = DSBindCondition.Keyword(rawValue: key.lowercased()) else { return nil }
            skip()
            var op = ""
            while let c = s.first, "!=<>".contains(c) { op.append(s.removeFirst()) }
            guard ["=", "!=", ">=", "<=", ">", "<"].contains(op) else { return nil }
            skip()
            guard s.first == "\"" else { return nil }
            s.removeFirst()
            guard let end = s.firstIndex(of: "\"") else { return nil }
            let value = String(s[..<end])
            s = s[s.index(after: end)...]
            skip()
            if paren { guard s.first == ")" else { return nil }; s.removeFirst() }
            conds.append(DSBindCondition(kw, op, value))
            skip()
            if s.isEmpty { break }
            var word = ""
            while let c = s.first, c.isLetter { word.append(s.removeFirst()) }
            let w = word.lowercased()
            guard w == "and" || w == "or" else { return nil }
            if let j = joiner, j != w { return nil }
            joiner = w
        }
        return conds.isEmpty ? nil : (conds, joiner ?? "or")
    }

    public static func issues(_ aci: DSACI) -> [SchemaIssue] {
        var out: [SchemaIssue] = []
        func error(_ m: String) { out.append(SchemaIssue(severity: .error, message: m)) }
        func warning(_ m: String) { out.append(SchemaIssue(severity: .warning, message: m)) }
        if aci.name.trimmingCharacters(in: .whitespaces).isEmpty { error("Informe o nome da ACI.") }
        if aci.name.contains("\"") { error("O nome não pode conter aspas.") }
        if aci.permissions.isEmpty { error("Adicione ao menos uma permissão (allow/deny).") }
        if aci.target(.targetattr) == nil { warning("Sem targetattr: no 389-DS a ACI não se aplica a nenhum atributo (use \"*\" para todos).") }
        if let t = aci.target(.target), !t.value.lowercased().hasPrefix("ldap:///") { error("target deve ser uma URL ldap:///<DN>.") }
        if let f = aci.target(.targetfilter), !(f.value.hasPrefix("(") && f.value.hasSuffix(")")) { error("targetfilter deve estar entre parênteses.") }
        if let sc = aci.target(.targetscope), !["base", "onelevel", "subtree", "subordinate"].contains(sc.value.lowercased()) {
            error("targetscope deve ser base, onelevel, subtree ou subordinate.")
        }
        for (i, p) in aci.permissions.enumerated() {
            let n = i + 1
            if p.rights.isEmpty { error("Permissão #\(n): escolha ao menos um direito.") }
            for r in p.rights where !DSACIPermission.allRights.contains(r) { error("Permissão #\(n): direito desconhecido \"\(r)\".") }
            if p.rawBindRule == nil && p.conditions.isEmpty { error("Permissão #\(n): informe quem (bind rule).") }
            for c in p.conditions where [.userdn, .groupdn, .roledn].contains(c.keyword) {
                if !c.value.lowercased().hasPrefix("ldap:///") { error("Permissão #\(n): \(c.keyword.rawValue) deve começar com ldap:///.") }
            }
            if !p.allow && p.rights.contains("all") && p.conditions.contains(where: { $0.value.lowercased() == "ldap:///anyone" }) {
                warning("Permissão #\(n): \"deny all\" para anyone bloqueia todos, inclusive administradores que não sejam o Directory Manager.")
            }
            if p.allow && p.conditions.contains(where: { $0.value.lowercased() == "ldap:///anyone" })
                && p.rights.contains(where: { ["write", "add", "delete", "all", "selfwrite"].contains($0) }) {
                warning("Permissão #\(n): escrita para anyone inclui usuários anônimos.")
            }
        }
        return out
    }
}

// MARK: - Get Effective Rights (389-DS / DSEE)

public struct EffectiveRights: Sendable {
    /// v=view, a=add, d=delete, n=rename
    public let entry: String
    /// atributo → r s c w o (read, search, compare, write, obliterate/selfwrite)
    public let attributes: [(name: String, rights: String)]

    public static func describeEntry(_ s: String) -> String {
        if s.lowercased() == "none" { return "nenhum" }
        let map: [Character: String] = ["v": "ver", "a": "adicionar filhos", "d": "excluir", "n": "renomear"]
        return s.compactMap { map[$0] }.joined(separator: ", ")
    }

    public static func describeAttribute(_ s: String) -> String {
        if s.lowercased() == "none" { return "nenhum" }
        let map: [Character: String] = ["r": "ler", "s": "buscar", "c": "comparar", "w": "escrever", "o": "remover", "W": "escrever o próprio DN", "O": "remover o próprio DN"]
        return s.compactMap { map[$0] }.joined(separator: ", ")
    }
}

extension LDAPConnection {
    public static let getEffectiveRightsOID = "1.3.6.1.4.1.42.2.27.9.5.2"

    /// Direitos efetivos de `authzDN` (nil = anônimo) sobre a entrada, calculados pelo servidor.
    public func effectiveRights(on dn: String, for authzDN: String?, attributes: [String] = ["*"]) async throws -> EffectiveRights {
        let value = Data(("dn:" + (authzDN ?? "")).utf8)
        let r = try await search(base: dn, scope: .base, filter: "(objectClass=*)",
                                 attributes: attributes + ["entryLevelRights", "attributeLevelRights"],
                                 sizeLimit: 1, paged: false,
                                 controls: [RequestControl(oid: Self.getEffectiveRightsOID, value: value, critical: true)])
        guard let e = r.entries.first else { throw LDAPError(code: 32, message: "Entrada não encontrada") }
        let attrs = (e.first("attributeLevelRights") ?? "").components(separatedBy: ", ").compactMap { item -> (String, String)? in
            let parts = item.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            return (parts[0], parts[1])
        }.filter { !["entrylevelrights", "attributelevelrights"].contains($0.0.lowercased()) }
        return EffectiveRights(entry: e.first("entryLevelRights") ?? "none", attributes: attrs)
    }

    /// Substitui todas as ACIs de uma entrada.
    public func replaceACIs(dn: String, acis: [DSACI]) async throws {
        try await modify(dn: dn, modifications: [
            acis.isEmpty ? LDAPModification(.delete, "aci", []) : LDAPModification(.replace, "aci", strings: acis.map(\.text)),
        ])
    }
}
