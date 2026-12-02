import Foundation

/// Leitura e escrita de LDIF (RFC 2849).
public enum LDIF {
    // MARK: - Escrita

    public static func export(_ entries: [LDAPEntry], includeVersion: Bool = true) -> String {
        var out = includeVersion ? "version: 1\n\n" : ""
        for e in entries {
            out += record(e)
            out += "\n"
        }
        return out
    }

    public static func record(_ entry: LDAPEntry) -> String {
        var out = line("dn", Data(entry.dn.utf8))
        for a in entry.attributes {
            for v in a.values { out += line(a.name, v) }
        }
        return out
    }

    public static func addRecord(_ entry: LDAPEntry) -> String {
        var out = line("dn", Data(entry.dn.utf8)) + "changetype: add\n"
        for a in entry.attributes {
            for v in a.values { out += line(a.name, v) }
        }
        return out
    }

    public static func changeRecord(dn: String, modifications: [LDAPModification]) -> String {
        var out = line("dn", Data(dn.utf8)) + "changetype: modify\n"
        for m in modifications {
            let op: String
            switch m.operation {
            case .add: op = "add"
            case .delete: op = "delete"
            case .replace: op = "replace"
            }
            out += "\(op): \(m.attribute)\n"
            for v in m.values { out += line(m.attribute, v) }
            out += "-\n"
        }
        return out
    }

    public static func line(_ name: String, _ value: Data) -> String {
        let raw: String
        if isSafe(value), let s = String(data: value, encoding: .utf8) {
            raw = "\(name): \(s)"
        } else {
            raw = "\(name):: \(value.base64EncodedString())"
        }
        return fold(raw) + "\n"
    }

    /// SAFE-STRING do RFC 2849 (aceitamos também UTF-8 não-ASCII como texto? Não: o RFC exige base64).
    static func isSafe(_ data: Data) -> Bool {
        guard let first = data.first else { return true }
        if first == UInt8(ascii: " ") || first == UInt8(ascii: ":") || first == UInt8(ascii: "<") { return false }
        if data.last == UInt8(ascii: " ") { return false }
        for b in data where b == 0 || b == 10 || b == 13 || b > 127 { return false }
        return true
    }

    static func fold(_ s: String, width: Int = 76) -> String {
        guard s.utf8.count > width else { return s }
        var lines: [String] = []
        var current = ""
        var currentLen = 0
        var limit = width
        for ch in s {
            let l = String(ch).utf8.count
            if currentLen + l > limit {
                lines.append(current)
                current = ""; currentLen = 0; limit = width - 1
            }
            current.append(ch); currentLen += l
        }
        lines.append(current)
        return lines.joined(separator: "\n ")
    }

    // MARK: - Leitura

    public enum Record: Sendable, Equatable {
        case content(LDAPEntry)
        case add(LDAPEntry)
        case delete(dn: String)
        case modify(dn: String, [LDAPModification])
        case modrdn(dn: String, newRDN: String, deleteOldRDN: Bool, newSuperior: String?)

        public var dn: String {
            switch self {
            case .content(let e), .add(let e): return e.dn
            case .delete(let dn), .modify(let dn, _), .modrdn(let dn, _, _, _): return dn
            }
        }
    }

    public struct ParseError: Error, LocalizedError, Sendable, Equatable {
        public let line: Int
        public let message: String
        public var errorDescription: String? { "LDIF linha \(line): \(message)" }
    }

    public static func parse(_ text: String) throws -> [Record] {
        let doc = parseDocument(text)
        if let e = doc.errors.first { throw e }
        return doc.records.map(\.record)
    }

    /// Registro com a posição no texto (linhas 1-based, inclusive).
    public struct LocatedRecord: Sendable, Equatable {
        public let record: Record
        public let lines: ClosedRange<Int>
    }

    /// Documento LDIF analisado de forma tolerante: um erro num bloco não impede os outros.
    public struct Document: Sendable {
        public var records: [LocatedRecord]
        public var errors: [ParseError]
        /// Faixas de linhas de todos os blocos (registros válidos e inválidos).
        public var blocks: [ClosedRange<Int>]

        public init(records: [LocatedRecord] = [], errors: [ParseError] = [], blocks: [ClosedRange<Int>] = []) {
            self.records = records; self.errors = errors; self.blocks = blocks
        }

        public func record(atLine line: Int) -> LocatedRecord? { records.first { $0.lines.contains(line) } }
        public func records(inLines range: ClosedRange<Int>) -> [LocatedRecord] { records.filter { $0.lines.overlaps(range) } }
        public func errors(inLines range: ClosedRange<Int>) -> [ParseError] { errors.filter { range.contains($0.line) } }
    }

    public static func parseDocument(_ text: String) -> Document {
        // 1. Desdobra linhas e agrupa em blocos separados por linha em branco.
        typealias Block = (lines: [(Int, String)], range: ClosedRange<Int>)
        var blocks: [Block] = []
        var current: [(Int, String)] = []
        var first = 0, last = 0
        func close() {
            if !current.isEmpty { blocks.append((current, first...last)) }
            current = []; first = 0
        }
        let rawLines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var lastWasComment = false
        for (idx, l) in rawLines.enumerated() {
            let n = idx + 1
            if l.hasPrefix(" ") {
                // Continuação de comentário é ignorada junto com ele.
                if lastWasComment { last = n; continue }
                if var prev = current.popLast() {
                    prev.1 += String(l.dropFirst())
                    current.append(prev)
                    last = n
                }
                continue
            }
            lastWasComment = false
            if l.trimmingCharacters(in: .whitespaces).isEmpty { close(); continue }
            if l.hasPrefix("#") { lastWasComment = true; continue }
            if current.isEmpty { first = n }
            current.append((n, l))
            last = n
        }
        close()

        // 2. Interpreta cada bloco.
        var doc = Document(records: [], errors: [], blocks: blocks.map(\.range))
        for block in blocks {
            do {
                if let r = try record(from: block.lines) {
                    doc.records.append(LocatedRecord(record: r, lines: block.range))
                }
            } catch let e as ParseError {
                doc.errors.append(e)
            } catch {
                doc.errors.append(ParseError(line: block.range.lowerBound, message: error.localizedDescription))
            }
        }
        return doc
    }

    private static func record(from block: [(Int, String)]) throws -> Record? {
        var pairs: [(line: Int, name: String, value: Data)] = []
        for (n, l) in block {
            pairs.append(try parseLine(l, lineNumber: n))
        }
        if pairs.first?.name.lowercased() == "version" {
            let v = String(decoding: pairs[0].value, as: UTF8.self)
            if v != "1" { throw ParseError(line: pairs[0].line, message: "versão de LDIF não suportada: \(v)") }
            pairs.removeFirst()
        }
        guard let first = pairs.first else { return nil }
        guard first.name.lowercased() == "dn" else {
            throw ParseError(line: first.line, message: "esperado 'dn:' no início do registro")
        }
        let dn = String(decoding: first.value, as: UTF8.self)
        var rest = Array(pairs.dropFirst())
        // Ignora "control:"
        rest.removeAll { $0.name.lowercased() == "control" }

        if let ct = rest.first, ct.name.lowercased() == "changetype" {
            let type = String(decoding: ct.value, as: UTF8.self).lowercased()
            rest.removeFirst()
            switch type {
            case "add":
                if rest.isEmpty { throw ParseError(line: ct.line, message: "add sem atributos") }
                return .add(LDAPEntry(dn: dn, attributes: group(rest)))
            case "delete":
                if let extra = rest.first { throw ParseError(line: extra.line, message: "delete não aceita atributos") }
                return .delete(dn: dn)
            case "modrdn", "moddn":
                func val(_ k: String) -> String? {
                    rest.first { $0.name.lowercased() == k }.map { String(decoding: $0.value, as: UTF8.self) }
                }
                guard let newRDN = val("newrdn") else {
                    throw ParseError(line: ct.line, message: "modrdn sem newrdn")
                }
                if let d = val("deleteoldrdn"), d != "0" && d != "1" {
                    throw ParseError(line: ct.line, message: "deleteoldrdn deve ser 0 ou 1")
                }
                return .modrdn(dn: dn, newRDN: newRDN, deleteOldRDN: val("deleteoldrdn") != "0",
                               newSuperior: val("newsuperior"))
            case "modify":
                return .modify(dn: dn, try parseModify(rest))
            default:
                throw ParseError(line: ct.line, message: "changetype desconhecido: \(type)")
            }
        }
        if rest.isEmpty { throw ParseError(line: first.line, message: "registro sem atributos") }
        return .content(LDAPEntry(dn: dn, attributes: group(rest)))
    }

    private static func parseLine(_ l: String, lineNumber: Int) throws -> (line: Int, name: String, value: Data) {
        if l == "-" { return (lineNumber, "-", Data()) }
        guard let colon = l.firstIndex(of: ":") else {
            throw ParseError(line: lineNumber, message: "linha sem ':'")
        }
        let name = String(l[..<colon])
        var rest = l[l.index(after: colon)...]
        if rest.hasPrefix(":") {
            rest = rest.dropFirst()
            let b64 = rest.trimmingCharacters(in: .whitespaces)
            guard let d = Data(base64Encoded: b64) else {
                throw ParseError(line: lineNumber, message: "base64 inválido")
            }
            return (lineNumber, name, d)
        }
        if rest.hasPrefix("<") {
            let urlStr = rest.dropFirst().trimmingCharacters(in: .whitespaces)
            guard let url = URL(string: urlStr), url.isFileURL, let d = try? Data(contentsOf: url) else {
                throw ParseError(line: lineNumber, message: "não foi possível ler \(urlStr)")
            }
            return (lineNumber, name, d)
        }
        let v = rest.drop { $0 == " " }
        return (lineNumber, name, Data(String(v).utf8))
    }

    private static func group(_ pairs: [(line: Int, name: String, value: Data)]) -> [LDAPAttribute] {
        var order: [String] = []
        var map: [String: LDAPAttribute] = [:]
        for p in pairs {
            let k = p.name.lowercased()
            if map[k] == nil { order.append(k); map[k] = LDAPAttribute(name: p.name, values: []) }
            map[k]!.values.append(p.value)
        }
        return order.compactMap { map[$0] }
    }

    private static func parseModify(_ pairs: [(line: Int, name: String, value: Data)]) throws -> [LDAPModification] {
        var mods: [LDAPModification] = []
        var i = 0
        while i < pairs.count {
            let p = pairs[i]
            let opName = p.name.lowercased()
            let attr = String(decoding: p.value, as: UTF8.self)
            let op: LDAPModification.Operation
            switch opName {
            case "add": op = .add
            case "delete": op = .delete
            case "replace": op = .replace
            default: throw ParseError(line: p.line, message: "operação de modify inválida: \(p.name)")
            }
            if attr.trimmingCharacters(in: .whitespaces).isEmpty {
                throw ParseError(line: p.line, message: "\(opName) sem nome de atributo")
            }
            var values: [Data] = []
            i += 1
            let base = attr.lowercased().components(separatedBy: ";").first ?? attr.lowercased()
            while i < pairs.count && pairs[i].name != "-" {
                let vn = pairs[i].name.lowercased().components(separatedBy: ";").first ?? ""
                if vn != base {
                    throw ParseError(line: pairs[i].line,
                                     message: "valor de \"\(pairs[i].name)\" dentro de \"\(opName): \(attr)\" (falta \"-\" entre as operações?)")
                }
                values.append(pairs[i].value); i += 1
            }
            i += 1 // pula "-"
            mods.append(LDAPModification(op, attr, values))
        }
        if mods.isEmpty { throw ParseError(line: pairs.first?.line ?? 0, message: "modify sem operações") }
        return mods
    }
}
