import Foundation

// Regras de acesso do OpenLDAP (olcAccess, slapd.access(5)):
//   to <what> [ by <who> [<access>] [<control>] ]+

/// Tokeniza respeitando aspas duplas (com escapes `\"`), mesmo no meio do token: dn.exact="a b".
enum AccessTokenizer {
    static func tokens(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var inQuote = false
        var escaped = false
        var hasToken = false
        for ch in s {
            if escaped { cur.append(ch); escaped = false; continue }
            if ch == "\\" && inQuote { cur.append(ch); escaped = true; continue }
            if ch == "\"" { inQuote.toggle(); cur.append(ch); hasToken = true; continue }
            if ch.isWhitespace && !inQuote {
                if hasToken { out.append(cur); cur = ""; hasToken = false }
                continue
            }
            cur.append(ch); hasToken = true
        }
        if hasToken { out.append(cur) }
        return out
    }

    static func unquote(_ v: String) -> String {
        guard v.count >= 2, v.hasPrefix("\""), v.hasSuffix("\"") else { return v }
        return String(v.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
    }

    static func quote(_ v: String) -> String {
        "\"" + v.replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// "chave=valor" → (chave, valor sem aspas, valor tinha '=').
    static func split(_ token: String) -> (key: String, value: String?) {
        guard let eq = token.firstIndex(of: "=") else { return (token, nil) }
        return (String(token[..<eq]), unquote(String(token[token.index(after: eq)...])))
    }
}

/// Estilo de DN do slapd.access.
public enum AccessDNStyle: String, CaseIterable, Sendable, Identifiable {
    case base, one, subtree, children, exact, regex
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .base, .exact: return "exatamente o DN"
        case .one: return "filhos diretos"
        case .subtree: return "o DN e toda a subárvore"
        case .children: return "toda a subárvore (sem o DN)"
        case .regex: return "expressão regular"
        }
    }
}

/// Parte `to <what>`.
public struct AccessWhat: Hashable, Sendable {
    /// nil = qualquer entrada.
    public var dnStyle: AccessDNStyle?
    public var dn = ""
    public var filter = ""
    public var attrs: [String] = []
    /// Token "val…=…" opcional após attrs (preservado como texto).
    public var attrValue = ""
    /// Tokens não reconhecidos (preservados).
    public var extra: [String] = []

    public init() {}

    public var isAnything: Bool { dnStyle == nil && filter.isEmpty && attrs.isEmpty && attrValue.isEmpty && extra.isEmpty }

    var tokens: [String] {
        var t: [String] = []
        if let s = dnStyle {
            t.append("dn.\(s.rawValue)=" + AccessTokenizer.quote(dn))
        }
        if !filter.isEmpty { t.append("filter=" + filter) }
        if !attrs.isEmpty { t.append("attrs=" + attrs.joined(separator: ",")) }
        if !attrValue.isEmpty { t.append(attrValue) }
        t += extra
        return t.isEmpty ? ["*"] : t
    }
}

/// Uma condição de `by <who>` (várias condições no mesmo `by` precisam ser todas verdadeiras).
public struct AccessWho: Hashable, Sendable, Identifiable {
    public enum Kind: String, CaseIterable, Sendable, Identifiable {
        case anyone = "*", anonymous, users, `self`, dn, realdn, dnattr, group, set, ssf, tls_ssf, sasl_ssf, transport_ssf, peername, sockname, domain, sockurl, other
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .anyone: return "Qualquer um (*)"
            case .anonymous: return "Anônimos"
            case .users: return "Usuários autenticados"
            case .self: return "A própria entrada (self)"
            case .dn: return "DN"
            case .realdn: return "DN real (realdn)"
            case .dnattr: return "DN em atributo da entrada (dnattr)"
            case .group: return "Membros de grupo"
            case .set: return "Conjunto (set)"
            case .ssf: return "Força de segurança mínima (ssf)"
            case .tls_ssf: return "SSF mínimo do TLS"
            case .sasl_ssf: return "SSF mínimo do SASL"
            case .transport_ssf: return "SSF mínimo do transporte"
            case .peername: return "Endereço do cliente (peername)"
            case .sockname: return "Socket (sockname)"
            case .domain: return "Domínio do cliente"
            case .sockurl: return "URL do listener"
            case .other: return "Outro"
            }
        }
        public var takesValue: Bool { ![.anyone, .anonymous, .users, .self].contains(self) }
        public var hasDNStyle: Bool { [.dn, .realdn, .group].contains(self) }
    }

    public var id = UUID()
    public var kind: Kind
    /// Estilo (exact, subtree, regex, level{1}, expand…).
    public var style = ""
    public var value = ""
    /// group/<objectClass>/<atributo>
    public var groupObjectClass = ""
    public var groupAttribute = ""
    /// Texto original quando kind == .other.
    public var raw = ""

    public init(kind: Kind, style: String = "", value: String = "") {
        self.kind = kind; self.style = style; self.value = value
    }

    public static func == (a: AccessWho, b: AccessWho) -> Bool { a.token == b.token }
    public func hash(into h: inout Hasher) { h.combine(token) }

    static func parse(_ token: String) -> AccessWho {
        if token == "*" { return AccessWho(kind: .anyone) }
        let (key, value) = AccessTokenizer.split(token)
        var parts = key.split(separator: ".", maxSplits: 1).map(String.init)
        guard !parts.isEmpty else { var w = AccessWho(kind: .other); w.raw = token; return w }
        let head = parts.removeFirst()
        let style = parts.first ?? ""
        let pathParts = head.split(separator: "/").map(String.init)
        guard let base = pathParts.first, let kind = Kind(rawValue: base), kind != .other, kind != .anyone else {
            var w = AccessWho(kind: .other); w.raw = token; return w
        }
        var w = AccessWho(kind: kind, style: style, value: value ?? "")
        if kind == .group {
            if pathParts.count > 1 { w.groupObjectClass = pathParts[1] }
            if pathParts.count > 2 { w.groupAttribute = pathParts[2] }
        }
        return w
    }

    public var token: String {
        switch kind {
        case .anyone: return "*"
        case .other: return raw
        case .anonymous, .users: return kind.rawValue
        case .self: return style.isEmpty ? "self" : "self.\(style)"
        default:
            var key = kind.rawValue
            if kind == .group, !groupObjectClass.isEmpty {
                key += "/" + groupObjectClass + (groupAttribute.isEmpty ? "" : "/" + groupAttribute)
            }
            if !style.isEmpty { key += "." + style }
            let quoteValue = kind.hasDNStyle || kind == .set || value.contains(where: \.isWhitespace) || value.isEmpty
            return key + "=" + (quoteValue ? AccessTokenizer.quote(value) : value)
        }
    }
}

/// `by <who> <access> [<control>]`
public struct AccessByClause: Hashable, Sendable, Identifiable {
    public enum Control: String, CaseIterable, Sendable, Identifiable {
        case stop, `continue`, `break`
        public var id: String { rawValue }
    }
    public var id = UUID()
    public var who: [AccessWho]
    /// Nível (none…manage, com prefixo self/realself opcional) ou privilégios (=rs, +w, -x…).
    public var access: String
    public var control: Control?

    public init(who: [AccessWho], access: String, control: Control? = nil) {
        self.who = who; self.access = access; self.control = control
    }

    public static func == (a: AccessByClause, b: AccessByClause) -> Bool { a.tokens == b.tokens }
    public func hash(into h: inout Hasher) { h.combine(tokens) }

    var tokens: [String] {
        ["by"] + who.map(\.token) + (access.isEmpty ? [] : [access]) + (control.map { [$0.rawValue] } ?? [])
    }
}

public struct AccessRule: Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var what = AccessWhat()
    public var clauses: [AccessByClause] = []

    public init() {}

    public static func == (a: AccessRule, b: AccessRule) -> Bool { a.text == b.text }
    public func hash(into h: inout Hasher) { h.combine(text) }

    /// Texto no formato do olcAccess (sem o prefixo {n}).
    public var text: String {
        (["to"] + what.tokens + clauses.flatMap(\.tokens)).joined(separator: " ")
    }
}

public enum OpenLDAPAccess {
    public static let levels = ["none", "disclose", "auth", "compare", "search", "read", "write", "add", "delete", "manage"]

    static func isAccessToken(_ t: String) -> Bool {
        t.range(of: #"^(real)?(self)?(none|disclose|auth|compare|search|read|write|add|delete|manage|[=+-][0dxcrswazm]+)$"#,
                options: .regularExpression) != nil
    }

    public struct ParseError: Error, LocalizedError, Sendable {
        public let message: String
        public var errorDescription: String? { message }
    }

    public static func parse(_ value: String) throws -> AccessRule {
        let body = value.replacingOccurrences(of: #"^\s*\{-?\d+\}"#, with: "", options: .regularExpression)
        var tokens = AccessTokenizer.tokens(body)
        guard tokens.first?.lowercased() == "to" else { throw ParseError(message: "A regra deve começar com \"to\".") }
        tokens.removeFirst()
        var rule = AccessRule()

        // <what>
        while let t = tokens.first, t.lowercased() != "by" {
            tokens.removeFirst()
            if t == "*" { continue }
            let (key, value) = AccessTokenizer.split(t)
            let lk = key.lowercased()
            if lk == "dn" || lk.hasPrefix("dn.") {
                let style = lk == "dn" ? "exact" : String(lk.dropFirst(3))
                guard let s = AccessDNStyle(rawValue: style) else { rule.what.extra.append(t); continue }
                rule.what.dnStyle = s
                rule.what.dn = value ?? ""
            } else if lk == "filter" {
                rule.what.filter = value ?? ""
            } else if lk == "attrs" || lk == "attr" {
                rule.what.attrs = (value ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            } else if lk.hasPrefix("val") {
                rule.what.attrValue = t
            } else {
                rule.what.extra.append(t)
            }
        }

        // by …
        while !tokens.isEmpty {
            guard tokens.removeFirst().lowercased() == "by" else { throw ParseError(message: "Esperado \"by\".") }
            var who: [AccessWho] = []
            var access = ""
            var control: AccessByClause.Control?
            while let t = tokens.first, t.lowercased() != "by" {
                tokens.removeFirst()
                if access.isEmpty && !who.isEmpty && isAccessToken(t) { access = t; continue }
                if !access.isEmpty || (!who.isEmpty && control == nil), let c = AccessByClause.Control(rawValue: t.lowercased()) {
                    control = c; continue
                }
                who.append(AccessWho.parse(t))
            }
            guard !who.isEmpty else { throw ParseError(message: "\"by\" sem quem (who).") }
            rule.clauses.append(AccessByClause(who: who, access: access, control: control))
        }
        if rule.clauses.isEmpty { throw ParseError(message: "A regra precisa de ao menos um \"by\".") }
        return rule
    }

    /// Valida uma regra (texto gerado) e devolve problemas.
    public static func issues(_ rule: AccessRule) -> [SchemaIssue] {
        var out: [SchemaIssue] = []
        func error(_ m: String) { out.append(SchemaIssue(severity: .error, message: m)) }
        func warning(_ m: String) { out.append(SchemaIssue(severity: .warning, message: m)) }
        if rule.clauses.isEmpty { error("Adicione ao menos uma cláusula \"by\".") }
        if let s = rule.what.dnStyle {
            if rule.what.dn.isEmpty && s != .exact && s != .base { error("Informe o DN do alvo.") }
            if s == .regex, (try? NSRegularExpression(pattern: rule.what.dn)) == nil { error("Expressão regular do DN inválida.") }
        }
        if !rule.what.filter.isEmpty, !(rule.what.filter.hasPrefix("(") && rule.what.filter.hasSuffix(")")) {
            error("O filtro deve estar entre parênteses, ex.: (objectClass=person).")
        }
        for (i, c) in rule.clauses.enumerated() {
            let n = i + 1
            if c.access.isEmpty && c.control != .break { warning("by #\(n): sem nível de acesso (equivale a \"none\").") }
            if !c.access.isEmpty && !isAccessToken(c.access) { error("by #\(n): nível de acesso inválido \"\(c.access)\".") }
            for w in c.who where w.kind.takesValue && w.kind != .other && w.value.isEmpty {
                error("by #\(n): informe o valor de \(w.kind.label).")
            }
            if c.who.contains(where: { $0.kind == .anyone }) && i < rule.clauses.count - 1 && c.control != .continue && c.control != .break {
                warning("by #\(n): \"*\" captura todos; as cláusulas seguintes nunca serão avaliadas.")
            }
        }
        let attrs = Set(rule.what.attrs.map { $0.lowercased() })
        if attrs.contains("userpassword"),
           !rule.clauses.contains(where: { c in c.who.contains { $0.kind == .anonymous || $0.kind == .anyone } && (c.access.hasSuffix("auth") || c.access.hasSuffix("compare") || c.access.hasSuffix("search") || c.access.hasSuffix("read") || c.access.hasSuffix("write") || c.access.hasSuffix("manage")) }) {
            warning("userPassword sem \"by anonymous auth\": usuários não conseguirão autenticar (bind).")
        }
        return out
    }
}

// MARK: - Bancos com olcAccess no cn=config

public struct AccessDatabase: Hashable, Sendable, Identifiable {
    public let dn: String
    /// ex.: "{1}mdb", "{-1}frontend", "{0}config"
    public let name: String
    public let suffixes: [String]
    public let rootDN: String?
    public var rules: [AccessRule]
    /// Valores brutos com prefixo {n}, para comparação/replace.
    public let rawValues: [String]
    public let parseErrors: [String]
    public var id: String { dn }

    public var isConfig: Bool { name.lowercased().hasSuffix("}config") }
    public var isFrontend: Bool { name.lowercased().hasSuffix("}frontend") }
    public var label: String {
        if isFrontend { return "Frontend (regras globais)" }
        if isConfig { return "cn=config" }
        return suffixes.first.map { "\(OpenLDAPConfig.displayName(name)) — \($0)" } ?? OpenLDAPConfig.displayName(name)
    }
}

extension LDAPConnection {
    /// Bancos do cn=config (olcDatabase=…) com suas regras de acesso.
    public func accessDatabases() async throws -> [AccessDatabase] {
        let r = try await search(base: "cn=config", scope: .oneLevel, filter: "(objectClass=olcDatabaseConfig)",
                                 attributes: ["olcDatabase", "olcSuffix", "olcRootDN", "olcAccess"], sizeLimit: 0, paged: false)
        return r.entries.map { e in
            let raw = e.strings("olcAccess")
            var rules: [AccessRule] = []
            var errors: [String] = []
            for v in raw {
                do { rules.append(try OpenLDAPAccess.parse(v)) } catch { errors.append("\(v): \(error.localizedDescription)") }
            }
            return AccessDatabase(dn: e.dn, name: e.first("olcDatabase") ?? DN.rdn(e.dn), suffixes: e.strings("olcSuffix"),
                                  rootDN: e.first("olcRootDN"), rules: rules, rawValues: raw, parseErrors: errors)
        }
        .sorted { a, b in
            func order(_ s: String) -> Int { Int(s.firstMatch(of: /\{(-?\d+)\}/)?.1 ?? "") ?? 99 }
            return order(a.name) < order(b.name)
        }
    }

    /// Substitui todas as regras do banco (a ordem do array vira {0}, {1}, …).
    public func replaceAccessRules(databaseDN: String, rules: [AccessRule]) async throws {
        let values = rules.enumerated().map { "{\($0.offset)}\($0.element.text)" }
        do {
            try await modify(dn: databaseDN, modifications: [
                values.isEmpty ? LDAPModification(.delete, "olcAccess", []) : LDAPModification(.replace, "olcAccess", strings: values),
            ])
        } catch let e as LDAPError where e.code == 50 {
            throw LDAPError(code: e.code, message: e.message,
                            diagnostic: [e.diagnostic, "Grave com um usuário que administre o cn=config (ex.: cn=admin,cn=config)."]
                                .compactMap { $0 }.joined(separator: " — "))
        }
    }

    public static func accessChangeLDIF(databaseDN: String, rules: [AccessRule]) -> String {
        let values = rules.enumerated().map { "{\($0.offset)}\($0.element.text)" }
        return LDIF.changeRecord(dn: databaseDN, modifications: [LDAPModification(.replace, "olcAccess", strings: values)])
    }
}

// MARK: - Simulador

/// Avaliação local das regras, seguindo slapd.access(5), para prever uma decisão antes de gravar.
public enum OpenLDAPAccessSimulator {
    public struct Request: Sendable {
        public var targetDN: String
        /// Atributo pedido; "entry" para acesso à entrada em si.
        public var attribute: String
        /// nil = anônimo.
        public var requesterDN: String?
        public init(targetDN: String, attribute: String, requesterDN: String?) {
            self.targetDN = targetDN; self.attribute = attribute; self.requesterDN = requesterDN
        }
    }

    public struct Step: Sendable, Hashable {
        public let ruleIndex: Int
        public let clauseIndex: Int?
        public let note: String
    }

    public struct Decision: Sendable {
        /// Nível efetivo (none…manage) ou privilégios.
        public let access: String
        public let steps: [Step]
        /// Condições que o simulador não consegue avaliar sozinho (filtro, grupo, set, ssf…).
        public let uncertainties: [String]
        public let rootDN: Bool
        public func allows(_ level: String) -> Bool { OpenLDAPAccessSimulator.allows(access, level) }
    }

    static func rank(_ level: String) -> Int {
        var l = level.lowercased()
        if l.hasPrefix("real") { l.removeFirst(4) }
        if l.hasPrefix("self") { l.removeFirst(4) }
        switch l {
        case "none": return 0
        case "disclose": return 1
        case "auth": return 2
        case "compare": return 3
        case "search": return 4
        case "read": return 5
        case "add", "delete", "write": return 6
        case "manage": return 7
        default: return -1
        }
    }

    /// O nível/privilégio concedido inclui `level`?
    public static func allows(_ granted: String, _ level: String) -> Bool {
        let g = granted.lowercased()
        if let first = g.first, "=+-".contains(first) {
            let privs = Set(g.dropFirst())
            let needed: Character
            switch level {
            case "disclose": needed = "d"
            case "auth": needed = "x"
            case "compare": needed = "c"
            case "search": needed = "s"
            case "read": needed = "r"
            case "write": needed = "w"
            case "add": needed = "a"
            case "delete": needed = "z"
            case "manage": needed = "m"
            default: return false
            }
            return first != "-" && (privs.contains(needed) || (needed == "a" || needed == "z") && privs.contains("w"))
        }
        let r = rank(g)
        return r >= 0 && r >= rank(level)
    }

    static func norm(_ dn: String) -> String {
        DN.components(dn).map { $0.replacingOccurrences(of: " = ", with: "=").lowercased() }.joined(separator: ",")
    }

    static func dnMatches(style: String, pattern: String, dn: String) -> Bool? {
        let d = norm(dn), p = norm(pattern)
        switch style {
        case "", "base", "exact", "baseobject": return d == p
        case "one", "onelevel": return DN.parent(d) == p && !d.isEmpty
        case "subtree", "sub": return d == p || DN.isDescendant(d, of: p) || p.isEmpty
        case "children": return DN.isDescendant(d, of: p) || (p.isEmpty && !d.isEmpty)
        case "regex":
            guard let re = try? NSRegularExpression(pattern: "^(?:" + pattern + ")$", options: [.caseInsensitive]) else { return nil }
            return re.firstMatch(in: dn, range: NSRange(dn.startIndex..., in: dn)) != nil
                || re.firstMatch(in: d, range: NSRange(d.startIndex..., in: d)) != nil
        default: return nil
        }
    }

    /// Capacidades básicas que uma alteração pode tirar sem querer (comparando antes × depois).
    public struct Capability: Sendable, Hashable {
        public let description: String
        public let request: Request
        public let level: String
        public static func == (a: Capability, b: Capability) -> Bool { a.description == b.description }
        public func hash(into h: inout Hasher) { h.combine(description) }
    }

    public static func basicCapabilities(suffix: String) -> [Capability] {
        let user = "uid=exemplo" + (suffix.isEmpty ? "" : "," + suffix)
        return [
            Capability(description: "usuários autenticarem (bind) com a senha — anônimo precisa de auth em userPassword",
                       request: Request(targetDN: user, attribute: "userPassword", requesterDN: nil), level: "auth"),
            Capability(description: "um usuário ler a própria entrada",
                       request: Request(targetDN: user, attribute: "cn", requesterDN: user), level: "read"),
            Capability(description: "um usuário trocar a própria senha",
                       request: Request(targetDN: user, attribute: "userPassword", requesterDN: user), level: "write"),
        ]
    }

    /// Capacidades que existiam com `old` e deixam de existir com `new`.
    public static func lostCapabilities(old: [AccessRule], new: [AccessRule], frontend: [AccessRule] = [],
                                        rootDN: String? = nil, suffix: String) -> [Capability] {
        basicCapabilities(suffix: suffix).filter { cap in
            evaluate(old, frontend: frontend, rootDN: rootDN, request: cap.request).allows(cap.level)
                && !evaluate(new, frontend: frontend, rootDN: rootDN, request: cap.request).allows(cap.level)
        }
    }

    public static func evaluate(_ rules: [AccessRule], frontend: [AccessRule] = [], rootDN: String? = nil,
                                request: Request) -> Decision {
        if let root = rootDN, let req = request.requesterDN, norm(root) == norm(req) {
            return Decision(access: "manage", steps: [], uncertainties: [], rootDN: true)
        }
        let all = rules + frontend
        if all.isEmpty {
            // Sem nenhuma diretiva, o padrão do slapd é "access to * by * read".
            return Decision(access: "read", steps: [], uncertainties: ["Nenhuma regra: vale o padrão \"to * by * read\"."], rootDN: false)
        }
        var steps: [Step] = []
        var uncertain: [String] = []
        let attr = request.attribute.lowercased()

        for (ri, rule) in all.enumerated() {
            // <what>
            if let s = rule.what.dnStyle {
                guard let m = dnMatches(style: s.rawValue, pattern: rule.what.dn, dn: request.targetDN) else {
                    uncertain.append("Regra #\(ri): estilo de DN não avaliado."); continue
                }
                if !m { continue }
            }
            if !rule.what.attrs.isEmpty {
                let list = rule.what.attrs.map { $0.lowercased() }
                if list.contains(where: { $0.hasPrefix("@") || $0.hasPrefix("!") }) {
                    uncertain.append("Regra #\(ri): attrs com @objectClass/!objectClass depende do schema da entrada.")
                }
                let matches = list.contains(attr) || (attr == "entry" && list.contains("entry"))
                    || (list.contains("children") && attr == "children")
                if !matches { continue }
            }
            if !rule.what.filter.isEmpty {
                uncertain.append("Regra #\(ri): o filtro \(rule.what.filter) depende do conteúdo da entrada (assumido verdadeiro).")
            }
            if !rule.what.extra.isEmpty || !rule.what.attrValue.isEmpty {
                uncertain.append("Regra #\(ri): condições extras do alvo não avaliadas.")
            }
            steps.append(Step(ruleIndex: ri, clauseIndex: nil, note: "alvo corresponde"))

            // by …
            var breakToNext = false
            for (ci, c) in rule.clauses.enumerated() {
                var match = true
                for w in c.who {
                    switch w.kind {
                    case .anyone: break
                    case .anonymous: if request.requesterDN != nil { match = false }
                    case .users: if request.requesterDN == nil { match = false }
                    case .self:
                        if request.requesterDN.map({ norm($0) }) != norm(request.targetDN) { match = false }
                    case .dn, .realdn:
                        guard let req = request.requesterDN else { match = false; break }
                        if w.value == "*" { break }
                        if let m = dnMatches(style: w.style, pattern: w.value, dn: req) { if !m { match = false } }
                        else { uncertain.append("Regra #\(ri) by #\(ci): estilo \(w.style) não avaliado."); match = false }
                    default:
                        uncertain.append("Regra #\(ri) by #\(ci): \(w.kind.label) depende do servidor (assumido falso).")
                        match = false
                    }
                    if !match { break }
                }
                guard match else { continue }
                let effect: String
                switch c.control ?? .stop {
                case .stop: effect = c.access.isEmpty ? "none" : c.access
                case .continue: effect = "\(c.access.isEmpty ? "none" : c.access), continua nas próximas cláusulas (continue)"
                case .break: effect = "segue para a próxima regra (break)"
                }
                steps.append(Step(ruleIndex: ri, clauseIndex: ci, note: "quem corresponde → \(effect)"))
                switch c.control ?? .stop {
                case .stop:
                    return Decision(access: c.access.isEmpty ? "none" : c.access, steps: steps, uncertainties: uncertain, rootDN: false)
                case .continue:
                    continue
                case .break:
                    breakToNext = true
                }
                if breakToNext { break }
            }
            if breakToNext { continue }
            // Nenhum by correspondeu: "by * none" implícito.
            steps.append(Step(ruleIndex: ri, clauseIndex: nil, note: "nenhum \"by\" corresponde: by * none implícito"))
            return Decision(access: "none", steps: steps, uncertainties: uncertain, rootDN: false)
        }
        steps.append(Step(ruleIndex: -1, clauseIndex: nil, note: "nenhuma regra corresponde: acesso negado"))
        return Decision(access: "none", steps: steps, uncertainties: uncertain, rootDN: false)
    }
}
