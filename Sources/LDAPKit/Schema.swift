import Foundation

/// Definição de schema parseada (RFC 4512), genérica para objectClasses, attributeTypes etc.
public struct SchemaDefinition: Hashable, Sendable, Identifiable {
    public var oid: String
    public var names: [String]
    public var fields: [String: [String]]
    public var flags: Set<String>
    public var raw: String

    public var id: String { oid + "|" + (names.first ?? "") }
    public var name: String { names.first ?? oid }
    public var desc: String? { fields["DESC"]?.first }
    public func list(_ key: String) -> [String] { fields[key] ?? [] }
}

public enum ObjectClassKind: String, Sendable { case structural = "STRUCTURAL", auxiliary = "AUXILIARY", abstract = "ABSTRACT" }

public extension SchemaDefinition {
    var kind: ObjectClassKind {
        if flags.contains("AUXILIARY") { return .auxiliary }
        if flags.contains("ABSTRACT") { return .abstract }
        return .structural
    }
    var must: [String] { list("MUST") }
    var may: [String] { list("MAY") }
    public var superiors: [String] { list("SUP") }
    var syntax: String? { fields["SYNTAX"]?.first.map { $0.components(separatedBy: "{").first ?? $0 } }
    var isSingleValue: Bool { flags.contains("SINGLE-VALUE") }
    var isOperational: Bool {
        if flags.contains("NO-USER-MODIFICATION") { return true }
        if let u = fields["USAGE"]?.first { return u != "userApplications" }
        return false
    }
}

public struct LDAPSchema: Sendable {
    public var objectClasses: [SchemaDefinition] = []
    public var attributeTypes: [SchemaDefinition] = []
    public var syntaxes: [SchemaDefinition] = []
    public var matchingRules: [SchemaDefinition] = []

    private var ocIndex: [String: Int] = [:]
    private var atIndex: [String: Int] = [:]

    public init() {}

    public init(entry: LDAPEntry) {
        func parseAll(_ name: String) -> [SchemaDefinition] {
            entry.strings(name).compactMap(SchemaParser.parse).sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }
        objectClasses = parseAll("objectClasses")
        attributeTypes = parseAll("attributeTypes")
        syntaxes = parseAll("ldapSyntaxes")
        matchingRules = parseAll("matchingRules")
        for (i, d) in objectClasses.enumerated() {
            ocIndex[d.oid.lowercased()] = i
            for n in d.names { ocIndex[n.lowercased()] = i }
        }
        for (i, d) in attributeTypes.enumerated() {
            atIndex[d.oid.lowercased()] = i
            for n in d.names { atIndex[n.lowercased()] = i }
        }
    }

    public var isEmpty: Bool { objectClasses.isEmpty && attributeTypes.isEmpty }

    public func objectClass(_ name: String) -> SchemaDefinition? {
        ocIndex[name.lowercased()].map { objectClasses[$0] }
    }

    public func attributeType(_ name: String) -> SchemaDefinition? {
        let base = name.components(separatedBy: ";").first ?? name
        return atIndex[base.lowercased()].map { attributeTypes[$0] }
    }

    /// Classe + todas as superclasses.
    public func hierarchy(of classes: [String]) -> [SchemaDefinition] {
        var seen = Set<String>()
        var out: [SchemaDefinition] = []
        var stack = classes
        while let c = stack.popLast() {
            guard let d = objectClass(c), seen.insert(d.oid).inserted else { continue }
            out.append(d)
            stack.append(contentsOf: d.superiors)
        }
        return out
    }

    public func mustAttributes(for classes: [String]) -> [String] {
        unique(hierarchy(of: classes).flatMap(\.must))
    }

    public func mayAttributes(for classes: [String]) -> [String] {
        let must = Set(mustAttributes(for: classes).map { $0.lowercased() })
        return unique(hierarchy(of: classes).flatMap(\.may)).filter { !must.contains($0.lowercased()) }
    }

    private func unique(_ a: [String]) -> [String] {
        var seen = Set<String>()
        return a.filter { seen.insert($0.lowercased()).inserted }
    }

    /// Sintaxes binárias conhecidas.
    static let binarySyntaxes: Set<String> = [
        "1.3.6.1.4.1.1466.115.121.1.5",  // Binary
        "1.3.6.1.4.1.1466.115.121.1.8",  // Certificate
        "1.3.6.1.4.1.1466.115.121.1.9",  // Certificate List
        "1.3.6.1.4.1.1466.115.121.1.10", // Certificate Pair
        "1.3.6.1.4.1.1466.115.121.1.28", // JPEG
        "1.3.6.1.4.1.1466.115.121.1.40", // Octet String
        "1.3.6.1.4.1.1466.115.121.1.49", // Supported Algorithm
    ]

    public func isBinary(_ attribute: String) -> Bool {
        if attribute.lowercased().hasSuffix(";binary") { return true }
        var at = attributeType(attribute)
        var guardCount = 0
        while let a = at, a.syntax == nil, let sup = a.superiors.first, guardCount < 10 {
            at = attributeType(sup); guardCount += 1
        }
        guard let s = at?.syntax else { return false }
        return Self.binarySyntaxes.contains(s)
    }
}

public enum SchemaParser {
    /// Parser tolerante de descrições do tipo `( 2.5.6.6 NAME 'person' SUP top STRUCTURAL MUST ( sn $ cn ) )`.
    public static func parse(_ text: String) -> SchemaDefinition? {
        // Valores do cn=config do OpenLDAP vêm com prefixo de ordem: "{12}( 1.2.3 … )".
        let body = text.replacingOccurrences(of: #"^\s*\{\d+\}"#, with: "", options: .regularExpression)
        let tokens = tokenize(body)
        guard tokens.count >= 3, tokens.first == "(" else { return nil }
        var i = 1
        let oid = tokens[i]; i += 1
        var fields: [String: [String]] = [:]
        var flags = Set<String>()
        while i < tokens.count {
            let t = tokens[i]
            if t == ")" { break }
            let key = t.uppercased()
            i += 1
            guard i < tokens.count else { flags.insert(key); break }
            let next = tokens[i]
            if next == "(" {
                var values: [String] = []
                i += 1
                while i < tokens.count && tokens[i] != ")" {
                    if tokens[i] != "$" { values.append(unquote(tokens[i])) }
                    i += 1
                }
                i += 1
                fields[key] = values
            } else if isKeyword(next) || next == ")" {
                flags.insert(key)
            } else {
                fields[key] = [unquote(next)]
                i += 1
            }
        }
        let names = fields.removeValue(forKey: "NAME") ?? []
        return SchemaDefinition(oid: oid, names: names, fields: fields, flags: flags, raw: text)
    }

    private static func isKeyword(_ t: String) -> Bool {
        guard !t.hasPrefix("'") else { return false }
        let known: Set<String> = ["NAME", "DESC", "OBSOLETE", "SUP", "ABSTRACT", "STRUCTURAL", "AUXILIARY",
                                  "MUST", "MAY", "EQUALITY", "ORDERING", "SUBSTR", "SYNTAX", "SINGLE-VALUE",
                                  "COLLECTIVE", "NO-USER-MODIFICATION", "USAGE", "APPLIES", "X-ORIGIN",
                                  "X-SCHEMA", "X-NOT-HUMAN-READABLE", "X-BINARY-TRANSFER-REQUIRED", "X-ORDERED"]
        // Palavras-chave do RFC 4512 são maiúsculas: "SUP name" não pode virar a chave NAME.
        return known.contains(t) || t.hasPrefix("X-")
    }

    private static func unquote(_ t: String) -> String {
        if t.count >= 2, t.hasPrefix("'"), t.hasSuffix("'") {
            // qdstring: \27 = ' e \5C = \ (RFC 4512).
            return String(t.dropFirst().dropLast())
                .replacingOccurrences(of: "\\27", with: "'")
                .replacingOccurrences(of: "\\5C", with: "\\", options: .caseInsensitive)
        }
        return t
    }

    private static func tokenize(_ s: String) -> [String] {
        var tokens: [String] = []
        var cur = ""
        var inQuote = false
        for ch in s {
            if inQuote {
                cur.append(ch)
                if ch == "'" { tokens.append(cur); cur = ""; inQuote = false }
                continue
            }
            switch ch {
            case "'":
                if !cur.isEmpty { tokens.append(cur); cur = "" }
                cur = "'"; inQuote = true
            case "(", ")", "$":
                if !cur.isEmpty { tokens.append(cur); cur = "" }
                tokens.append(String(ch))
            case " ", "\t", "\n":
                if !cur.isEmpty { tokens.append(cur); cur = "" }
            default:
                cur.append(ch)
            }
        }
        if !cur.isEmpty { tokens.append(cur) }
        return tokens
    }
}
