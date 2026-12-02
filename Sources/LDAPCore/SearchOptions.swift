import Foundation

/// Desreferenciação de aliases na busca (LDAP_OPT_DEREF).
public enum AliasDereferencing: Int, Codable, CaseIterable, Sendable, Identifiable {
    case never = 0, searching = 1, finding = 2, always = 3
    public var id: Int { rawValue }
    public var label: String {
        switch self {
        case .never: return "Nunca"
        case .searching: return "Ao buscar (abaixo da base)"
        case .finding: return "Ao localizar a base"
        case .always: return "Sempre"
        }
    }
}

/// Chave de ordenação (Server Side Sort, RFC 2891).
public struct SortKey: Codable, Hashable, Sendable {
    public var attribute: String
    /// Regra de ordenação explícita (ex.: caseIgnoreOrderingMatch), para atributos sem ORDERING no schema.
    public var orderingRule: String?
    public var reverse: Bool

    public init(_ attribute: String, orderingRule: String? = nil, reverse: Bool = false) {
        self.attribute = attribute; self.orderingRule = orderingRule; self.reverse = reverse
    }
}

/// Opções avançadas de uma busca.
public struct SearchOptions: Codable, Hashable, Sendable {
    public var derefAliases: AliasDereferencing = .never
    /// Limite de tempo no servidor, em segundos (0 = sem limite).
    public var timeLimit: Int = 0
    /// Pedir só os nomes dos atributos, sem valores.
    public var typesOnly = false
    /// Ordenação no servidor; se ele não suportar, o app ordena os resultados.
    public var sortKeys: [SortKey] = []
    /// Navegar os resultados em páginas pelo servidor (VLV); exige ordenação.
    public var vlvPageSize: Int = 0

    public init() {}

    public var isDefault: Bool { self == SearchOptions() }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        derefAliases = try c.decodeIfPresent(AliasDereferencing.self, forKey: .derefAliases) ?? .never
        timeLimit = try c.decodeIfPresent(Int.self, forKey: .timeLimit) ?? 0
        typesOnly = try c.decodeIfPresent(Bool.self, forKey: .typesOnly) ?? false
        sortKeys = try c.decodeIfPresent([SortKey].self, forKey: .sortKeys) ?? []
        vlvPageSize = try c.decodeIfPresent(Int.self, forKey: .vlvPageSize) ?? 0
    }
}

/// Posição pedida numa navegação VLV.
public struct VLVRequest: Sendable, Equatable {
    /// Posição (1 = primeira entrada) da primeira entrada da página.
    public var offset: Int
    public var count: Int
    /// Total conhecido (0 = o servidor estima); usado para posicionar por proporção.
    public var contentCount: Int
    public var contextID: Data?

    public init(offset: Int, count: Int, contentCount: Int = 0, contextID: Data? = nil) {
        self.offset = max(1, offset); self.count = max(1, count); self.contentCount = contentCount; self.contextID = contextID
    }
}

public struct VLVResponse: Sendable, Equatable {
    public var targetPosition: Int
    public var contentCount: Int
    public var result: Int
    public var contextID: Data?
}

public struct SortResponse: Sendable, Equatable {
    public var result: Int
    public var attribute: String?
    public var ok: Bool { result == 0 }

    package init(result: Int, attribute: String?) { self.result = result; self.attribute = attribute }
}

/// Codificação BER mínima dos controles de ordenação e VLV.
public enum SearchControls {
    public static let sortRequest = "1.2.840.113556.1.4.473"
    public static let sortResponse = "1.2.840.113556.1.4.474"
    public static let vlvRequest = "2.16.840.1.113730.3.4.9"
    public static let vlvResponse = "2.16.840.1.113730.3.4.10"

    static func length(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        return [0x80 | UInt8(bytes.count)] + bytes
    }
    static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] { [tag] + length(content.count) + content }
    static func integer(_ v: Int, tag: UInt8 = 0x02) -> [UInt8] {
        var bytes: [UInt8] = []
        var x = Int64(v)
        repeat { bytes.insert(UInt8(truncatingIfNeeded: x), at: 0); x >>= 8 } while x != 0 && x != -1
        if v >= 0 && bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        if v < 0 && bytes[0] & 0x80 == 0 { bytes.insert(0xFF, at: 0) }
        return tlv(tag, bytes)
    }

    /// SortKeyList ::= SEQUENCE OF SEQUENCE { attributeType, orderingRule [0] OPTIONAL, reverseOrder [1] BOOLEAN DEFAULT FALSE }
    public static func sortValue(_ keys: [SortKey]) -> Data {
        let items = keys.flatMap { k -> [UInt8] in
            var c = tlv(0x04, Array(k.attribute.utf8))
            if let r = k.orderingRule, !r.isEmpty { c += tlv(0x80, Array(r.utf8)) }
            if k.reverse { c += tlv(0x81, [0xFF]) }
            return tlv(0x30, c)
        }
        return Data(tlv(0x30, items))
    }

    /// VirtualListViewRequest ::= SEQUENCE { beforeCount, afterCount, byOffset [0] SEQUENCE { offset, contentCount }, contextID OPTIONAL }
    public static func vlvValue(_ r: VLVRequest) -> Data {
        var c = integer(0) + integer(r.count - 1)
        c += tlv(0xA0, integer(r.offset) + integer(r.contentCount))
        if let ctx = r.contextID { c += tlv(0x04, Array(ctx)) }
        return Data(tlv(0x30, c))
    }

    // Leitura

    struct Reader {
        let b: [UInt8]
        func tlv(at i: Int) -> (tag: UInt8, start: Int, end: Int)? {
            guard i + 1 < b.count else { return nil }
            var len = Int(b[i + 1]), p = i + 2
            if len & 0x80 != 0 {
                let n = len & 0x7F
                guard n > 0, n <= 4, p + n <= b.count else { return nil }
                len = b[p..<(p + n)].reduce(0) { $0 << 8 | Int($1) }
                p += n
            }
            guard p + len <= b.count else { return nil }
            return (b[i], p, p + len)
        }
        func int(_ s: Int, _ e: Int) -> Int? {
            guard e > s, e - s <= 8 else { return nil }
            var v = Int(Int8(bitPattern: b[s]))
            for k in (s + 1)..<e { v = v << 8 | Int(b[k]) }
            return v
        }
    }

    /// SortResult ::= SEQUENCE { sortResult ENUMERATED, attributeType [0] OPTIONAL }
    public static func parseSortResponse(_ d: Data) -> SortResponse? {
        let r = Reader(b: [UInt8](d))
        guard let seq = r.tlv(at: 0), seq.tag == 0x30, let e = r.tlv(at: seq.start), e.tag == 0x0A,
              let code = r.int(e.start, e.end) else { return nil }
        var attr: String?
        if let a = r.tlv(at: e.end), a.end <= seq.end, a.tag == 0x80 {
            attr = String(decoding: r.b[a.start..<a.end], as: UTF8.self)
        }
        return SortResponse(result: code, attribute: attr)
    }

    /// VirtualListViewResponse ::= SEQUENCE { targetPosition, contentCount, virtualListViewResult ENUMERATED, contextID OPTIONAL }
    public static func parseVLVResponse(_ d: Data) -> VLVResponse? {
        let r = Reader(b: [UInt8](d))
        guard let seq = r.tlv(at: 0), seq.tag == 0x30,
              let t = r.tlv(at: seq.start), t.tag == 0x02, let target = r.int(t.start, t.end),
              let c = r.tlv(at: t.end), c.tag == 0x02, let count = r.int(c.start, c.end),
              let e = r.tlv(at: c.end), e.tag == 0x0A, let code = r.int(e.start, e.end) else { return nil }
        var ctx: Data?
        if e.end < seq.end, let x = r.tlv(at: e.end), x.tag == 0x04 { ctx = Data(r.b[x.start..<x.end]) }
        return VLVResponse(targetPosition: target, contentCount: count, result: code, contextID: ctx)
    }

    /// Ordenação feita no app (quando o servidor não ordena): compara números como números.
    public static func sortLocally(_ entries: [LDAPEntry], by keys: [SortKey]) -> [LDAPEntry] {
        guard !keys.isEmpty else { return entries }
        return entries.sorted { a, b in
            for k in keys {
                let x = a.first(k.attribute), y = b.first(k.attribute)
                if x == y { continue }
                guard let x else { return false }   // sem valor vai para o fim
                guard let y else { return true }
                let order: ComparisonResult
                if let i = Int(x), let j = Int(y) { order = i < j ? .orderedAscending : .orderedDescending }
                else { order = x.localizedStandardCompare(y) }
                if order == .orderedSame { continue }
                return (order == .orderedAscending) != k.reverse
            }
            return false
        }
    }
}

extension LDAPSchema {
    /// Regra de ordenação a pedir explicitamente quando o atributo não tem ORDERING no schema
    /// (ex.: cn e uid no OpenLDAP), deduzida da regra de igualdade. nil = o servidor já sabe ordenar.
    public func orderingRule(for attribute: String) -> String? {
        var seen = Set<String>()
        var current = attributeType(attribute)
        var equality: String?
        while let d = current, seen.insert(d.oid).inserted {
            if d.fields["ORDERING"]?.first != nil { return nil }
            if equality == nil { equality = d.fields["EQUALITY"]?.first }
            current = d.superiors.first.flatMap { attributeType($0) }
        }
        switch equality?.lowercased() {
        case "caseignorematch", "caseignoreia5match": return "caseIgnoreOrderingMatch"
        case "caseexactmatch", "caseexactia5match": return "caseExactOrderingMatch"
        case "integermatch": return "integerOrderingMatch"
        case "numericstringmatch": return "numericStringOrderingMatch"
        case "generalizedtimematch": return "generalizedTimeOrderingMatch"
        case "octetstringmatch": return "octetStringOrderingMatch"
        default: return nil
        }
    }
}
