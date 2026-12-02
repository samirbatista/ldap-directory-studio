import Foundation

/// Parâmetros de uma busca LDAP, persistíveis.
public struct SearchSpec: Codable, Hashable, Sendable {
    public var base: String
    public var filter: String
    public var scope: LDAPScope
    public var attributes: String
    public var sizeLimit: Int
    /// Opções avançadas (aliases, tempo, ordenação, VLV).
    public var options: SearchOptions

    public init(base: String = "", filter: String = "(objectClass=*)", scope: LDAPScope = .subtree,
                attributes: String = "*", sizeLimit: Int = 1000, options: SearchOptions = SearchOptions()) {
        self.base = base; self.filter = filter; self.scope = scope; self.attributes = attributes; self.sizeLimit = sizeLimit
        self.options = options
    }

    /// Tolerante: históricos e buscas salvas de versões anteriores não têm `options`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        base = try c.decodeIfPresent(String.self, forKey: .base) ?? ""
        filter = try c.decodeIfPresent(String.self, forKey: .filter) ?? "(objectClass=*)"
        scope = try c.decodeIfPresent(LDAPScope.self, forKey: .scope) ?? .subtree
        attributes = try c.decodeIfPresent(String.self, forKey: .attributes) ?? "*"
        sizeLimit = try c.decodeIfPresent(Int.self, forKey: .sizeLimit) ?? 1000
        options = try c.decodeIfPresent(SearchOptions.self, forKey: .options) ?? SearchOptions()
    }

    /// Lista de atributos a pedir ao servidor.
    public var attributeList: [String] {
        let list = attributes.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
        return list.isEmpty ? ["*"] : list
    }

    /// Texto curto para menus: filtro e base.
    public var summary: String { "\(filter) — \(base.isEmpty ? "(raiz)" : base)" }
}

/// Entrada marcada como favorita.
public struct Bookmark: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var dn: String
    public var created: Date

    public init(id: UUID = UUID(), name: String, dn: String, created: Date = Date()) {
        self.id = id; self.name = name; self.dn = dn; self.created = created
    }
}

/// Busca salva com nome.
public struct SavedSearch: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var spec: SearchSpec
    public var created: Date
    public var lastRun: Date?

    public init(id: UUID = UUID(), name: String, spec: SearchSpec, created: Date = Date(), lastRun: Date? = nil) {
        self.id = id; self.name = name; self.spec = spec; self.created = created; self.lastRun = lastRun
    }
}

/// Favoritos, buscas salvas e histórico de uma conexão.
public struct ConnectionLibrary: Codable, Hashable, Sendable {
    public static let historyLimit = 20

    public var bookmarks: [Bookmark] = []
    public var searches: [SavedSearch] = []
    public var history: [SearchSpec] = []

    public init() {}

    /// Decodificação tolerante: campos ausentes viram listas vazias.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookmarks = try c.decodeIfPresent([Bookmark].self, forKey: .bookmarks) ?? []
        searches = try c.decodeIfPresent([SavedSearch].self, forKey: .searches) ?? []
        history = try c.decodeIfPresent([SearchSpec].self, forKey: .history) ?? []
    }

    // MARK: Favoritos

    public func bookmark(for dn: String) -> Bookmark? {
        let n = Self.normalize(dn)
        return bookmarks.first { Self.normalize($0.dn) == n }
    }

    public func isBookmarked(_ dn: String) -> Bool { bookmark(for: dn) != nil }

    /// Adiciona (ou devolve o existente, sem duplicar o mesmo DN).
    @discardableResult
    public mutating func addBookmark(dn: String, name: String? = nil) -> Bookmark {
        if let existing = bookmark(for: dn) { return existing }
        let b = Bookmark(name: name ?? Self.defaultName(for: dn), dn: dn)
        bookmarks.append(b)
        return b
    }

    public mutating func removeBookmark(_ id: UUID) { bookmarks.removeAll { $0.id == id } }

    public mutating func renameBookmark(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, let i = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        bookmarks[i].name = n
    }

    /// Atualiza favoritos e bases de buscas após renomear/mover `old` para `new` (inclui a subárvore).
    public mutating func entryMoved(from old: String, to new: String) {
        func moved(_ dn: String) -> String? {
            let n = Self.normalize(dn), o = Self.normalize(old)
            if n == o { return new }
            guard DN.isDescendant(n, of: o) else { return nil }
            let keep = DN.components(dn).count - DN.components(old).count
            return (DN.components(dn).prefix(keep) + DN.components(new)).joined(separator: ",")
        }
        for i in bookmarks.indices {
            if let m = moved(bookmarks[i].dn) {
                if bookmarks[i].name == Self.defaultName(for: bookmarks[i].dn) { bookmarks[i].name = Self.defaultName(for: m) }
                bookmarks[i].dn = m
            }
        }
        for i in searches.indices {
            if let m = moved(searches[i].spec.base) { searches[i].spec.base = m }
        }
    }

    // MARK: Buscas

    @discardableResult
    public mutating func saveSearch(name: String, spec: SearchSpec) -> SavedSearch {
        let n = name.trimmingCharacters(in: .whitespaces)
        // Mesmo nome substitui a busca existente.
        if let i = searches.firstIndex(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) {
            searches[i].spec = spec
            return searches[i]
        }
        let s = SavedSearch(name: n, spec: spec)
        searches.append(s)
        return s
    }

    public mutating func removeSearch(_ id: UUID) { searches.removeAll { $0.id == id } }

    public mutating func renameSearch(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, let i = searches.firstIndex(where: { $0.id == id }) else { return }
        searches[i].name = n
    }

    public mutating func markRun(_ id: UUID, at date: Date = Date()) {
        if let i = searches.firstIndex(where: { $0.id == id }) { searches[i].lastRun = date }
    }

    /// Registra uma busca executada no histórico (mais recente primeiro, sem repetição).
    public mutating func recordHistory(_ spec: SearchSpec) {
        history.removeAll { $0 == spec }
        history.insert(spec, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
    }

    public mutating func clearHistory() { history.removeAll() }

    // MARK: Util

    static func normalize(_ dn: String) -> String {
        DN.components(dn).map { $0.lowercased() }.joined(separator: ",")
    }

    public static func defaultName(for dn: String) -> String {
        if dn.isEmpty { return "Root DSE" }
        return DN.splitRDN(DN.rdn(dn))?.value ?? DN.rdn(dn)
    }
}

/// Arquivo com as bibliotecas de todas as conexões (JSON), gravado de forma atômica.
public final class LibraryFile: @unchecked Sendable {
    public let url: URL
    private var libraries: [UUID: ConnectionLibrary]
    private let lock = NSLock()

    public init(url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder.library.decode([String: ConnectionLibrary].self, from: data) {
            libraries = Dictionary(uniqueKeysWithValues: decoded.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
        } else {
            libraries = [:]
        }
    }

    public func library(for id: UUID) -> ConnectionLibrary {
        lock.lock(); defer { lock.unlock() }
        return libraries[id] ?? ConnectionLibrary()
    }

    public func update(_ id: UUID, _ change: (inout ConnectionLibrary) -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        var lib = libraries[id] ?? ConnectionLibrary()
        change(&lib)
        libraries[id] = lib
        try writeLocked()
    }

    public func remove(_ id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        libraries[id] = nil
        try writeLocked()
    }

    public func copy(from source: UUID, to target: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        libraries[target] = libraries[source]
        try writeLocked()
    }

    private func writeLocked() throws {
        let dict = Dictionary(uniqueKeysWithValues: libraries.map { ($0.key.uuidString, $0.value) })
        let data = try JSONEncoder.library.encode(dict)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

extension JSONEncoder {
    static var library: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

extension JSONDecoder {
    static var library: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
