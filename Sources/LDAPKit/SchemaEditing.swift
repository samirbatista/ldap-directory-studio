import Foundation

// MARK: - Tipos de elemento

public enum SchemaElementKind: String, CaseIterable, Sendable, Identifiable {
    case attributeType, objectClass
    public var id: String { rawValue }

    public var label: String { self == .attributeType ? "Tipo de atributo" : "Object class" }
    /// Atributo no subschema (RFC 4512).
    public var subschemaAttribute: String { self == .attributeType ? "attributeTypes" : "objectClasses" }
    /// Atributo no cn=config do OpenLDAP.
    public var configAttribute: String { self == .attributeType ? "olcAttributeTypes" : "olcObjectClasses" }
    /// Palavra-chave em arquivos .schema do OpenLDAP.
    public var schemaFileKeyword: String { self == .attributeType ? "attributetype" : "objectclass" }
}

public enum AttributeUsage: String, CaseIterable, Sendable, Identifiable {
    case userApplications, directoryOperation, distributedOperation, dSAOperation
    public var id: String { rawValue }
}

public struct SchemaExtension: Hashable, Sendable {
    public var name: String
    public var values: [String]
    public init(name: String, values: [String]) { self.name = name; self.values = values }
}

// MARK: - Rascunhos editáveis

/// Tipo de atributo editável (RFC 4512 §4.1.2).
public struct AttributeTypeDraft: Hashable, Sendable {
    public var oid = ""
    public var names: [String] = []
    public var desc = ""
    public var obsolete = false
    public var sup = ""
    public var equality = ""
    public var ordering = ""
    public var substr = ""
    public var syntax = ""
    /// Limite sugerido de tamanho, ex. SYNTAX 1.3.6.1.4.1.1466.115.121.1.15{256}.
    public var syntaxLength: Int?
    public var singleValue = false
    public var collective = false
    public var noUserModification = false
    public var usage: AttributeUsage = .userApplications
    public var extensions: [SchemaExtension] = []

    public init() {}

    public init(_ def: SchemaDefinition) {
        oid = def.oid
        names = def.names
        desc = def.desc ?? ""
        obsolete = def.flags.contains("OBSOLETE")
        sup = def.fields["SUP"]?.first ?? ""
        equality = def.fields["EQUALITY"]?.first ?? ""
        ordering = def.fields["ORDERING"]?.first ?? ""
        substr = def.fields["SUBSTR"]?.first ?? ""
        if let raw = def.fields["SYNTAX"]?.first {
            let parts = raw.split(separator: "{", maxSplits: 1)
            syntax = String(parts[0])
            if parts.count == 2 { syntaxLength = Int(parts[1].dropLast()) }
        }
        singleValue = def.flags.contains("SINGLE-VALUE")
        collective = def.flags.contains("COLLECTIVE")
        noUserModification = def.flags.contains("NO-USER-MODIFICATION")
        usage = def.fields["USAGE"]?.first.flatMap(AttributeUsage.init(rawValue:)) ?? .userApplications
        extensions = SchemaWriter.extensions(of: def)
    }

    public var name: String { names.first ?? oid }

    /// Descrição no formato RFC 4512, na ordem canônica dos campos.
    public var definition: String {
        var p = ["(", oid]
        SchemaWriter.appendNames(names, to: &p)
        if !desc.isEmpty { p += ["DESC", SchemaWriter.qdstring(desc)] }
        if obsolete { p.append("OBSOLETE") }
        if !sup.isEmpty { p += ["SUP", sup] }
        if !equality.isEmpty { p += ["EQUALITY", equality] }
        if !ordering.isEmpty { p += ["ORDERING", ordering] }
        if !substr.isEmpty { p += ["SUBSTR", substr] }
        if !syntax.isEmpty { p += ["SYNTAX", syntax + (syntaxLength.map { "{\($0)}" } ?? "")] }
        if singleValue { p.append("SINGLE-VALUE") }
        if collective { p.append("COLLECTIVE") }
        if noUserModification { p.append("NO-USER-MODIFICATION") }
        if usage != .userApplications { p += ["USAGE", usage.rawValue] }
        SchemaWriter.appendExtensions(extensions, to: &p)
        p.append(")")
        return p.joined(separator: " ")
    }
}

/// Object class editável (RFC 4512 §4.1.1).
public struct ObjectClassDraft: Hashable, Sendable {
    public var oid = ""
    public var names: [String] = []
    public var desc = ""
    public var obsolete = false
    public var sup: [String] = ["top"]
    public var kind: ObjectClassKind = .structural
    public var must: [String] = []
    public var may: [String] = []
    public var extensions: [SchemaExtension] = []

    public init() {}

    public init(_ def: SchemaDefinition) {
        oid = def.oid
        names = def.names
        desc = def.desc ?? ""
        obsolete = def.flags.contains("OBSOLETE")
        sup = def.superiors
        kind = def.kind
        must = def.must
        may = def.may
        extensions = SchemaWriter.extensions(of: def)
    }

    public var name: String { names.first ?? oid }

    public var definition: String {
        var p = ["(", oid]
        SchemaWriter.appendNames(names, to: &p)
        if !desc.isEmpty { p += ["DESC", SchemaWriter.qdstring(desc)] }
        if obsolete { p.append("OBSOLETE") }
        SchemaWriter.appendOIDs("SUP", sup, to: &p)
        p.append(kind.rawValue)
        SchemaWriter.appendOIDs("MUST", must, to: &p)
        SchemaWriter.appendOIDs("MAY", may, to: &p)
        SchemaWriter.appendExtensions(extensions, to: &p)
        p.append(")")
        return p.joined(separator: " ")
    }
}

/// Um elemento de schema sendo criado ou alterado.
public enum SchemaDraft: Hashable, Sendable {
    case attributeType(AttributeTypeDraft)
    case objectClass(ObjectClassDraft)

    public var kind: SchemaElementKind {
        if case .attributeType = self { return .attributeType }
        return .objectClass
    }
    public var oid: String {
        switch self { case .attributeType(let a): return a.oid; case .objectClass(let o): return o.oid }
    }
    public var names: [String] {
        switch self { case .attributeType(let a): return a.names; case .objectClass(let o): return o.names }
    }
    public var name: String { names.first ?? oid }
    public var definition: String {
        switch self { case .attributeType(let a): return a.definition; case .objectClass(let o): return o.definition }
    }
}

// MARK: - Escrita

public enum SchemaWriter {
    static let standardKeys: Set<String> = ["DESC", "SUP", "EQUALITY", "ORDERING", "SUBSTR", "SYNTAX", "USAGE", "MUST", "MAY"]

    static func extensions(of def: SchemaDefinition) -> [SchemaExtension] {
        def.fields.filter { $0.key.hasPrefix("X-") }
            .map { SchemaExtension(name: $0.key, values: $0.value) }
            .sorted { $0.name < $1.name }
    }

    /// qdstring do RFC 4512: aspas simples, com `'` e `\` escapados como \27 e \5C.
    public static func qdstring(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "\\", with: "\\5C").replacingOccurrences(of: "'", with: "\\27") + "'"
    }

    static func appendNames(_ names: [String], to p: inout [String]) {
        let n = names.filter { !$0.isEmpty }
        guard !n.isEmpty else { return }
        p.append("NAME")
        if n.count == 1 { p.append(qdstring(n[0])) } else { p += ["("] + n.map(qdstring) + [")"] }
    }

    static func appendOIDs(_ key: String, _ list: [String], to p: inout [String]) {
        let l = list.filter { !$0.isEmpty }
        guard !l.isEmpty else { return }
        p.append(key)
        if l.count == 1 { p.append(l[0]) } else { p.append("( " + l.joined(separator: " $ ") + " )") }
    }

    static func appendExtensions(_ ext: [SchemaExtension], to p: inout [String]) {
        for e in ext where !e.values.isEmpty {
            p.append(e.name)
            if e.values.count == 1 { p.append(qdstring(e.values[0])) } else { p += ["("] + e.values.map(qdstring) + [")"] }
        }
    }
}

// MARK: - Validação

public struct SchemaIssue: Hashable, Sendable, Identifiable {
    public enum Severity: Sendable { case error, warning }
    public let severity: Severity
    public let message: String
    public var id: String { message }
}

public enum SchemaValidator {
    public static func isNumericOID(_ s: String) -> Bool {
        s.range(of: #"^[0-2](\.(0|[1-9][0-9]*))+$"#, options: .regularExpression) != nil
    }

    public static func isDescr(_ s: String) -> Bool {
        s.range(of: #"^[A-Za-z][A-Za-z0-9-]*$"#, options: .regularExpression) != nil
    }

    /// - Parameter original: OID do elemento sendo editado (para não acusar conflito consigo mesmo).
    public static func validate(_ draft: SchemaDraft, in schema: LDAPSchema, original: String? = nil) -> [SchemaIssue] {
        var issues: [SchemaIssue] = []
        func error(_ m: String) { issues.append(SchemaIssue(severity: .error, message: m)) }
        func warning(_ m: String) { issues.append(SchemaIssue(severity: .warning, message: m)) }
        let originalOID = original?.lowercased()

        // OID e nomes
        if draft.oid.isEmpty { error("Informe o OID.") }
        else if !isNumericOID(draft.oid) { error("OID inválido: use a forma numérica (ex.: 1.3.6.1.4.1.99999.1.1).") }
        if draft.names.isEmpty { warning("Sem NAME: o elemento só poderá ser referenciado pelo OID.") }
        for n in draft.names where !isDescr(n) {
            error("Nome inválido \"\(n)\": deve começar com letra e conter só letras, dígitos e hífen.")
        }
        let lowerNames = draft.names.map { $0.lowercased() }
        if Set(lowerNames).count != lowerNames.count { error("Nomes repetidos.") }

        let all = schema.attributeTypes + schema.objectClasses
        if draft.oid.lowercased() != originalOID,
           let other = all.first(where: { $0.oid.lowercased() == draft.oid.lowercased() }) {
            error("O OID \(draft.oid) já é usado por \(other.name).")
        }
        let sameKind = draft.kind == .attributeType ? schema.attributeTypes : schema.objectClasses
        for n in draft.names {
            if let other = sameKind.first(where: { d in d.names.contains { $0.caseInsensitiveCompare(n) == .orderedSame } }),
               other.oid.lowercased() != originalOID {
                error("O nome \"\(n)\" já é usado por \(other.oid).")
            }
        }

        switch draft {
        case .attributeType(let a):
            if a.sup.isEmpty && a.syntax.isEmpty { error("Informe SUP (atributo superior) ou SYNTAX.") }
            if !a.sup.isEmpty, schema.attributeType(a.sup) == nil { error("Atributo superior desconhecido: \(a.sup).") }
            if !a.sup.isEmpty, a.sup.lowercased() == a.name.lowercased() { error("Um atributo não pode ser superior de si mesmo.") }
            if !a.syntax.isEmpty {
                if !isNumericOID(a.syntax) { error("SYNTAX deve ser um OID numérico.") }
                else if !schema.syntaxes.isEmpty, !schema.syntaxes.contains(where: { $0.oid == a.syntax }) {
                    warning("Sintaxe \(a.syntax) não é anunciada pelo servidor.")
                }
            }
            if let len = a.syntaxLength, len <= 0 { error("O limite de tamanho da sintaxe deve ser positivo.") }
            for (label, rule) in [("EQUALITY", a.equality), ("ORDERING", a.ordering), ("SUBSTR", a.substr)] where !rule.isEmpty {
                if !schema.matchingRules.isEmpty,
                   !schema.matchingRules.contains(where: { d in d.oid == rule || d.names.contains { $0.caseInsensitiveCompare(rule) == .orderedSame } }) {
                    warning("Regra \(label) desconhecida pelo servidor: \(rule).")
                }
            }
            if a.collective && a.usage != .userApplications { error("Atributos COLLECTIVE devem ter USAGE userApplications.") }
            if a.noUserModification && a.usage == .userApplications {
                error("NO-USER-MODIFICATION só é permitido em atributos operacionais (USAGE diferente de userApplications).")
            }
        case .objectClass(let o):
            if o.sup.isEmpty { warning("Sem SUP: normalmente use \"top\".") }
            for s in o.sup {
                guard let sup = schema.objectClass(s) else { error("Classe superior desconhecida: \(s)."); continue }
                if s.lowercased() == o.name.lowercased() { error("Uma classe não pode ser superior de si mesma.") }
                if o.kind == .structural && sup.kind == .auxiliary { error("Classe estrutural não pode herdar de classe auxiliar (\(s)).") }
                if o.kind == .auxiliary && sup.kind == .structural { error("Classe auxiliar não pode herdar de classe estrutural (\(s)).") }
                if o.kind == .abstract && sup.kind != .abstract { error("Classe abstrata só pode herdar de classes abstratas (\(s)).") }
            }
            for a in o.must + o.may where schema.attributeType(a) == nil {
                error("Atributo desconhecido: \(a).")
            }
            let overlap = Set(o.must.map { $0.lowercased() }).intersection(o.may.map { $0.lowercased() })
            if !overlap.isEmpty { warning("Em MUST e MAY ao mesmo tempo: \(overlap.sorted().joined(separator: ", ")).") }
        }
        return issues
    }
}

// MARK: - OIDs

public enum SchemaOID {
    /// OID derivado de UUID (arco 2.25, ITU-T X.667): único sem registro de arco próprio.
    public static func uuidOID(_ uuid: UUID = UUID()) -> String {
        var bytes = withUnsafeBytes(of: uuid.uuid) { Array($0) }
        // Converte o inteiro de 128 bits (big-endian) para decimal por divisões sucessivas.
        var digits: [UInt8] = []
        while bytes.contains(where: { $0 != 0 }) {
            var remainder = 0
            for i in bytes.indices {
                let v = remainder * 256 + Int(bytes[i])
                bytes[i] = UInt8(v / 10)
                remainder = v % 10
            }
            digits.append(UInt8(remainder))
        }
        let decimal = digits.isEmpty ? "0" : String(digits.reversed().map { Character(String($0)) })
        return "2.25." + decimal
    }
}

// MARK: - cn=config do OpenLDAP

/// Entrada de schema em cn=schema,cn=config.
public struct ConfigSchemaEntry: Hashable, Sendable, Identifiable {
    public let dn: String
    public let name: String
    /// Valores brutos, com o prefixo de ordem "{n}".
    public let attributeTypes: [String]
    public let objectClasses: [String]
    public var id: String { dn }

    public func rawValue(forOID oid: String, kind: SchemaElementKind) -> String? {
        let values = kind == .attributeType ? attributeTypes : objectClasses
        return values.first { SchemaParser.parse($0)?.oid.lowercased() == oid.lowercased() }
    }
}

public enum OpenLDAPConfig {
    public static let schemaBase = "cn=schema,cn=config"

    public static func schemaEntryDN(name: String) -> String { "cn=\(DN.escape(name)),\(schemaBase)" }

    /// Nome sem o prefixo de ordem: "cn={3}inetorgperson" → "inetorgperson".
    public static func displayName(_ cn: String) -> String {
        cn.replacingOccurrences(of: #"^\{\d+\}"#, with: "", options: .regularExpression)
    }
}

extension LDAPConnection {
    /// Lista as entradas de schema do cn=config (requer permissão de leitura em cn=config).
    public func configSchemaEntries() async throws -> [ConfigSchemaEntry] {
        let r = try await search(base: OpenLDAPConfig.schemaBase, scope: .oneLevel, filter: "(objectClass=olcSchemaConfig)",
                                 attributes: ["cn", "olcAttributeTypes", "olcObjectClasses"], sizeLimit: 0, paged: false)
        return r.entries.map { e in
            ConfigSchemaEntry(dn: e.dn, name: OpenLDAPConfig.displayName(e.first("cn") ?? DN.rdn(e.dn)),
                              attributeTypes: e.strings("olcAttributeTypes"), objectClasses: e.strings("olcObjectClasses"))
        }
        .sorted { a, b in
            func order(_ dn: String) -> Int {
                Int(dn.firstMatch(of: /\{(\d+)\}/)?.1 ?? "") ?? Int.max
            }
            return order(a.dn) < order(b.dn)
        }
    }
}

// MARK: - Planos de alteração

/// Onde gravar as alterações de schema.
public enum SchemaWriteTarget: Hashable, Sendable {
    /// Nova entrada cn=<nome>,cn=schema,cn=config (OpenLDAP).
    case configNewEntry(name: String)
    /// Entrada de schema existente no cn=config (OpenLDAP).
    case configEntry(ConfigSchemaEntry)
    /// Entrada de subschema, modificando attributeTypes/objectClasses (RFC 4512: 389-DS, OpenDJ…).
    case subschema(dn: String)
}

public struct SchemaChange: Hashable, Sendable {
    public var draft: SchemaDraft
    /// Valor atual (bruto) quando é uma alteração de um elemento existente.
    public var replacing: String?
    public init(draft: SchemaDraft, replacing: String? = nil) { self.draft = draft; self.replacing = replacing }
}

public struct SchemaChangePlan: Sendable {
    public enum Operation: Sendable {
        case add(dn: String, attributes: [LDAPAttribute])
        case modify(dn: String, modifications: [LDAPModification])
    }
    public var operations: [Operation]

    public var ldif: String {
        operations.map { op -> String in
            switch op {
            case .add(let dn, let attrs): return LDIF.addRecord(LDAPEntry(dn: dn, attributes: attrs))
            case .modify(let dn, let mods): return LDIF.changeRecord(dn: dn, modifications: mods)
            }
        }.joined(separator: "\n")
    }

    /// Ordena atributos antes de classes (classes referenciam atributos).
    static func sorted(_ changes: [SchemaChange]) -> [SchemaChange] {
        changes.filter { $0.draft.kind == .attributeType } + changes.filter { $0.draft.kind == .objectClass }
    }

    public static func make(_ changes: [SchemaChange], target: SchemaWriteTarget) -> SchemaChangePlan {
        let ordered = sorted(changes)
        switch target {
        case .configNewEntry(let name):
            var attrs = [LDAPAttribute(name: "objectClass", strings: ["olcSchemaConfig"]),
                         LDAPAttribute(name: "cn", strings: [name])]
            let at = ordered.filter { $0.draft.kind == .attributeType }.map(\.draft.definition)
            let oc = ordered.filter { $0.draft.kind == .objectClass }.map(\.draft.definition)
            if !at.isEmpty { attrs.append(LDAPAttribute(name: "olcAttributeTypes", strings: at)) }
            if !oc.isEmpty { attrs.append(LDAPAttribute(name: "olcObjectClasses", strings: oc)) }
            return SchemaChangePlan(operations: [.add(dn: OpenLDAPConfig.schemaEntryDN(name: name), attributes: attrs)])
        case .configEntry(let entry):
            return SchemaChangePlan(operations: [.modify(dn: entry.dn, modifications: modifications(ordered, config: true))])
        case .subschema(let dn):
            return SchemaChangePlan(operations: [.modify(dn: dn, modifications: modifications(ordered, config: false))])
        }
    }

    private static func modifications(_ changes: [SchemaChange], config: Bool) -> [LDAPModification] {
        var mods: [LDAPModification] = []
        for c in changes {
            let attr = config ? c.draft.kind.configAttribute : c.draft.kind.subschemaAttribute
            if let old = c.replacing { mods.append(LDAPModification(.delete, attr, strings: [old])) }
            mods.append(LDAPModification(.add, attr, strings: [c.draft.definition]))
        }
        return mods
    }
}

extension LDAPConnection {
    public func apply(_ plan: SchemaChangePlan) async throws {
        for op in plan.operations {
            do {
                switch op {
                case .add(let dn, let attrs): try await add(dn: dn, attributes: attrs)
                case .modify(let dn, let mods): try await modify(dn: dn, modifications: mods)
                }
            } catch let e as LDAPError {
                throw SchemaWriteError.explain(e, operation: op)
            }
        }
    }
}

enum SchemaWriteError {
    static func explain(_ e: LDAPError, operation: SchemaChangePlan.Operation) -> LDAPError {
        let dn: String
        let isDelete: Bool
        switch operation {
        case .add(let d, _): dn = d; isDelete = false
        case .modify(let d, let mods): dn = d; isDelete = mods.contains { $0.operation == .delete }
        }
        var hint: String?
        switch e.code {
        case 50: hint = "Sem permissão: grave o schema com um usuário que administre \(dn.lowercased().hasSuffix("cn=config") ? "o cn=config (ex.: cn=admin,cn=config)" : "o schema do servidor")."
        case 53 where isDelete:
            hint = "O servidor recusou alterar/remover o elemento existente (versões antigas do OpenLDAP não suportam, e nenhum servidor remove elementos em uso por outras definições ou entradas). Alternativa: crie um elemento novo com outro OID."
        case 21 where dn.lowercased().hasPrefix("cn=subschema"):
            hint = "Este servidor não aceita alterações no subschema; no OpenLDAP grave no cn=config."
        case 32: hint = "Entrada \(dn) não existe."
        case 68: hint = "Já existe uma entrada de schema com esse nome."
        default: break
        }
        guard let hint else { return e }
        return LDAPError(code: e.code, message: e.message, diagnostic: [e.diagnostic, hint].compactMap { $0 }.joined(separator: " — "))
    }
}

// MARK: - Exportação

public enum SchemaExport {
    /// Arquivo .schema do OpenLDAP (slapd.conf / ldap-schema-manager).
    public static func openLDAPSchemaFile(_ drafts: [SchemaDraft], header: String? = nil) -> String {
        var out = header.map { "# \($0)\n\n" } ?? ""
        for d in drafts.filter({ $0.kind == .attributeType }) + drafts.filter({ $0.kind == .objectClass }) {
            out += "\(d.kind.schemaFileKeyword) \(d.definition)\n\n"
        }
        return out
    }
}
