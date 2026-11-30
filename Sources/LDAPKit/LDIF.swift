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

    public struct ParseError: Error, LocalizedError {
        public let line: Int
        public let message: String
        public var errorDescription: String? { "LDIF linha \(line): \(message)" }
    }

    public static func parse(_ text: String) throws -> [Record] {
        // 1. Desdobra linhas e agrupa em blocos.
        var blocks: [[(Int, String)]] = []
        var current: [(Int, String)] = []
        let rawLines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for (idx, l) in rawLines.enumerated() {
            let n = idx + 1
            if l.hasPrefix(" ") {
                if var last = current.popLast() {
                    last.1 += String(l.dropFirst())
                    current.append(last)
                }
                continue
            }
            if l.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty { blocks.append(current); current = [] }
                continue
            }
            if l.hasPrefix("#") { continue }
            current.append((n, l))
        }
        if !current.isEmpty { blocks.append(current) }

        // 2. Interpreta cada bloco.
        var records: [Record] = []
        for block in blocks {
            var pairs: [(line: Int, name: String, value: Data)] = []
            for (n, l) in block {
                pairs.append(try parseLine(l, lineNumber: n))
            }
            if pairs.first?.name.lowercased() == "version" { pairs.removeFirst() }
            guard let first = pairs.first else { continue }
            guard first.name.lowercased() == "dn" else {
                throw ParseError(line: first.line, message: "esperado 'dn:'")
            }
            let dn = String(decoding: first.value, as: UTF8.self)
            var rest = Array(pairs.dropFirst())
            // Ignora "control:"
            rest.removeAll { $0.name.lowercased() == "control" }

            if let ct = rest.first, ct.name.lowercased() == "changetype" {
                let type = String(decoding: ct.value, as: UTF8.self).lowercased()
                rest.removeFirst()
                switch type {
                case "add": records.append(.add(LDAPEntry(dn: dn, attributes: group(rest))))
                case "delete": records.append(.delete(dn: dn))
                case "modrdn", "moddn":
                    func val(_ k: String) -> String? {
                        rest.first { $0.name.lowercased() == k }.map { String(decoding: $0.value, as: UTF8.self) }
                    }
                    guard let newRDN = val("newrdn") else {
                        throw ParseError(line: ct.line, message: "modrdn sem newrdn")
                    }
                    records.append(.modrdn(dn: dn, newRDN: newRDN, deleteOldRDN: val("deleteoldrdn") != "0",
                                           newSuperior: val("newsuperior")))
                case "modify":
                    records.append(.modify(dn: dn, try parseModify(rest)))
                default:
                    throw ParseError(line: ct.line, message: "changetype desconhecido: \(type)")
                }
            } else {
                records.append(.content(LDAPEntry(dn: dn, attributes: group(rest))))
            }
        }
        return records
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
            var values: [Data] = []
            i += 1
            while i < pairs.count && pairs[i].name != "-" {
                values.append(pairs[i].value); i += 1
            }
            i += 1 // pula "-"
            mods.append(LDAPModification(op, attr, values))
        }
        return mods
    }
}
