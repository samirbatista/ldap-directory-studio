import AppKit
import Foundation
import LDAPKit
import Observation

@Observable @MainActor
final class TreeNode: Identifiable {
    let dn: String
    var label: String
    var objectClasses: [String]
    var children: [TreeNode]?
    var hasChildren: Bool?
    var isExpanded = false
    var isLoading = false
    var truncated = false
    /// Erro ao listar os filhos (ex.: sem permissão), exibido na própria árvore.
    var loadError: String?
    let isRootDSE: Bool

    nonisolated var id: String { dn }

    let isIdentity: Bool
    /// Continuação de busca (referral): a entrada está em outro servidor.
    var referralURLs: [String] = []
    var isReferral: Bool { !referralURLs.isEmpty }

    init(dn: String, label: String? = nil, objectClasses: [String] = [], hasChildren: Bool? = nil,
         isRootDSE: Bool = false, isIdentity: Bool = false, referralURLs: [String] = []) {
        self.isIdentity = isIdentity
        self.referralURLs = referralURLs
        self.dn = dn
        self.label = label ?? DN.rdn(dn)
        self.objectClasses = objectClasses
        self.hasChildren = hasChildren
        self.isRootDSE = isRootDSE
    }

    var symbol: String {
        if isReferral { return "arrow.triangle.turn.up.right.diamond" }
        return isIdentity ? "person.crop.circle.badge.checkmark" : EntryIcon.symbol(for: objectClasses, isRootDSE: isRootDSE)
    }
}

enum EntryIcon {
    static func symbol(for classes: [String], isRootDSE: Bool = false) -> String {
        if isRootDSE { return "server.rack" }
        let oc = Set(classes.map { $0.lowercased() })
        if !oc.isDisjoint(with: ["computer", "device", "iphost"]) { return "desktopcomputer" }
        if !oc.isDisjoint(with: ["person", "inetorgperson", "organizationalperson", "user", "posixaccount"]) { return "person" }
        if !oc.isDisjoint(with: ["groupofnames", "groupofuniquenames", "posixgroup", "group", "groupofmembers"]) { return "person.3" }
        if !oc.isDisjoint(with: ["organizationalunit"]) { return "folder" }
        if !oc.isDisjoint(with: ["organization", "dcobject", "domain", "domaindns"]) { return "building.2" }
        if !oc.isDisjoint(with: ["organizationalrole", "simplesecurityobject"]) { return "person.badge.key" }
        if !oc.isDisjoint(with: ["container", "builtindomain"]) { return "shippingbox" }
        if !oc.isDisjoint(with: ["subschema", "subentry"]) { return "list.bullet.rectangle" }
        if oc.contains("referral") { return "arrow.triangle.turn.up.right.diamond" }
        return "doc"
    }
}

struct LogEntry: Identifiable, Hashable {
    enum Kind: String { case modification = "Modificação", search = "Busca", error = "Erro", info = "Info" }
    let id = UUID()
    let date = Date()
    let kind: Kind
    let text: String
}

enum DetailMode: String, CaseIterable, Identifiable {
    case entry = "Entrada", search = "Busca", ldif = "LDIF", schema = "Esquema", access = "Acesso", log = "Log"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .entry: return "doc.text"
        case .search: return "magnifyingglass"
        case .schema: return "list.bullet.rectangle"
        case .access: return "lock.shield"
        case .ldif: return "doc.plaintext"
        case .log: return "clock.arrow.circlepath"
        }
    }
}

typealias SearchParameters = SearchSpec

@Observable @MainActor
final class BrowserSession: Identifiable {
    enum State: Equatable { case disconnected, connecting, connected, failed(String) }

    let config: LDAPConnectionConfig
    private(set) var connection: LDAPConnection
    nonisolated var id: UUID { config.id }

    var state: State = .disconnected
    var rootDSE: LDAPEntry?
    /// DN autenticado segundo o servidor ("Who am I?").
    var authenticatedDN: String?
    /// Conta do AD cuja senha está sendo redefinida (abre a folha).
    var adPasswordDN: String?
    /// Troca de senha por Password Modify em andamento (abre a folha).
    var passwordChange: PasswordChangeRequest?
    var schema = LDAPSchema()
    var roots: [TreeNode] = []
    private var index: [String: TreeNode] = [:]

    var selectedDN: String? {
        didSet { if selectedDN != oldValue { Task { await loadSelectedEntry() } } }
    }
    var currentEntry: LDAPEntry?
    var entryLoading = false
    /// A entrada selecionada está em outro servidor (resposta Referral): URLs indicadas.
    var currentReferral: [String] = []
    /// Servidor de onde a entrada mostrada foi lida, quando veio seguindo um referral (somente leitura).
    var currentEntryOrigin: String?
    /// Como o servidor tratou a ordenação e a navegação VLV da última busca.
    var searchSortedLocally = false
    var searchSort: SortResponse?
    var searchVLV: VLVResponse?
    var searchVLVOffset = 1
    var searchTimeLimitExceeded = false
    /// Referrals da última busca e resultados obtidos ao segui-los.
    var searchReferrals: [String] = []
    var searchFollowed: [FollowedReferral] = []
    /// DN a mostrar assim que a conexão abrir (ex.: aberta a partir de um referral).
    var pendingReveal: String?
    var showOperational = false
    var detailMode: DetailMode = .entry

    var searchParams = SearchParameters()
    var searchResults: [LDAPEntry] = []
    var searchTruncated = false
    var searchRunning = false
    var searchDuration: TimeInterval = 0
    /// Favoritos, buscas salvas e histórico desta conexão (persistidos em library.json).
    private(set) var library: ConnectionLibrary
    private let libraryFile: LibraryFile?
    /// Busca salva carregada no formulário (para "Salvar" sobrescrever).
    var activeSavedSearchID: UUID?

    var searchHistory: [SearchParameters] { library.history }

    var log: [LogEntry] = []
    var errorMessage: String?

    // Editor LDIF (o texto fica na sessão para sobreviver à troca de aba).
    var ldifText = ""
    var ldifSavedText = ""
    var ldifFileURL: URL?
    var ldifResults: [LDIFRunResult] = []
    var ldifRunning = false
    var ldifDirty: Bool { ldifText != ldifSavedText }

    struct LDIFRunResult: Identifiable, Equatable {
        let result: LDIFExecutor.Result
        let lines: ClosedRange<Int>
        var id: Int { result.index }
    }

    private(set) var password: String

    init(config: LDAPConnectionConfig, password: String, libraryFile: LibraryFile? = nil) {
        self.config = config
        self.password = password
        self.connection = LDAPConnection(config: config, password: password)
        self.libraryFile = libraryFile
        self.library = libraryFile?.library(for: config.id) ?? ConnectionLibrary()
        self.searchParams.sizeLimit = config.sizeLimit
    }

    // MARK: - Conexão

    func connect() async {
        state = .connecting
        do {
            if config.usesClientCertificate {
                let identity = try await ClientIdentityLoader.load(config)
                connection = LDAPConnection(config: config, password: password, clientIdentity: identity)
            }
            try await connection.connect()
            state = .connected
            let who = await connection.whoAmI()
            addLog(.info, "Conectado a \(config.url) — \(config.identityDescription)"
                   + (connection.clientCertificatePresented ? "\nCertificado de cliente apresentado: \(config.clientCertLabel)" : "")
                   + (who.map { "\nIdentidade no servidor: \($0.isEmpty ? "anônimo" : $0)" } ?? ""))
            await loadRoot()
        } catch {
            state = .failed(error.localizedDescription)
            addLog(.error, "Falha ao conectar: \(error.localizedDescription)")
        }
    }

    func disconnect() async {
        await connection.disconnect()
        state = .disconnected
        roots = []
        index = [:]
        currentEntry = nil
        selectedDN = nil
        addLog(.info, "Desconectado")
    }

    private func loadRoot() async {
        do {
            let dse = try await connection.rootDSE()
            rootDSE = dse
            var bases = config.baseDN.isEmpty ? ActiveDirectory.orderedBases(dse) : [config.baseDN]
            if bases.isEmpty { bases = dse.strings("defaultNamingContext") }

            let dseNode = TreeNode(dn: "", label: "Root DSE", objectClasses: [], hasChildren: false, isRootDSE: true)
            var nodes = [dseNode]
            for b in bases {
                let e = try? await connection.entry(b, attributes: ["objectClass", "hasSubordinates"])
                let n = TreeNode(dn: b, label: b, objectClasses: e?.objectClasses ?? [],
                                 hasChildren: Self.hasSubordinates(e))
                nodes.append(n)
            }
            var identity: String?
            if let who = await connection.whoAmI(), who.lowercased().hasPrefix("dn:") {
                identity = String(who.dropFirst(3))
            } else if ActiveDirectory.isActiveDirectory(dse) {
                identity = await adIdentityDN()
            }
            if let dn = identity {
                authenticatedDN = dn
                if !dn.isEmpty, !nodes.contains(where: { $0.dn.lowercased() == dn.lowercased() }) {
                    let e = try? await connection.entry(dn, attributes: ["objectClass", "hasSubordinates"])
                    nodes.append(TreeNode(dn: dn, label: "Minha entrada: \(DN.rdn(dn))", objectClasses: e?.objectClasses ?? [],
                                          hasChildren: Self.hasSubordinates(e), isIdentity: true))
                }
            }
            roots = nodes
            nodes.forEach { index[$0.dn.lowercased()] = $0 }
            if nodes.count > 1 {
                nodes[1].isExpanded = true
                await loadChildren(nodes[1])
            }
            await loadSchema()
            if let dn = pendingReveal {
                pendingReveal = nil
                await reveal(dn)
            }
        } catch {
            report(error)
        }
    }

    /// DN da entrada de subschema anunciada pelo Root DSE.
    var subschemaDN: String? { rootDSE?.first("subschemaSubentry") }
    /// Servidor com configuração dinâmica (OpenLDAP cn=config)?
    var configContext: String? { rootDSE?.first("configContext") }

    /// Recarrega o schema (após gravar alterações).
    func reloadSchema() async { await loadSchema() }

    /// Aplica um plano de alteração de schema, registra no log e recarrega o schema.
    @discardableResult
    func applySchema(_ plan: SchemaChangePlan) async -> Bool {
        do {
            try await connection.apply(plan)
            addLog(.modification, "# Alteração de schema\n" + plan.ldif)
            await loadSchema()
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func loadSchema() async {
        guard let sub = rootDSE?.first("subschemaSubentry") ?? rootDSE?.first("schemaNamingContext") else { return }
        do {
            if let e = try await connection.entry(sub, attributes: ["objectClasses", "attributeTypes", "ldapSyntaxes", "matchingRules"]) {
                schema = LDAPSchema(entry: e)
            }
        } catch {
            addLog(.error, "Não foi possível ler o schema: \(error.localizedDescription)")
        }
    }

    private static func hasSubordinates(_ e: LDAPEntry?) -> Bool? {
        guard let e else { return nil }
        if let h = e.first("hasSubordinates") { return h.uppercased() == "TRUE" }
        if let n = e.first("numSubordinates") ?? e.first("subordinateCount") { return (Int(n) ?? 1) > 0 }
        return nil
    }

    // MARK: - Árvore

    func loadChildren(_ node: TreeNode, force: Bool = false) async {
        guard !node.isRootDSE, !node.isLoading, node.children == nil || force else { return }
        node.isLoading = true
        node.loadError = nil
        defer { node.isLoading = false }
        do {
            let r = try await connection.children(of: node.dn)
            var kids = r.entries.map { e in
                TreeNode(dn: e.dn, objectClasses: e.objectClasses, hasChildren: Self.hasSubordinates(e))
            }
            if config.referralHandling != .ignore {
                // Continuações (ex.: ldap://outro/ou=x,dc=y??base): entradas que estão em outro servidor.
                var byDN: [String: [String]] = [:], order: [String] = []
                for ref in r.referrals {
                    guard let u = LDAPURL(ref) else { continue }
                    let dn = u.dn ?? ref
                    if byDN[dn.lowercased()] == nil { order.append(dn) }
                    byDN[dn.lowercased(), default: []].append(ref)
                }
                for dn in order where !kids.contains(where: { $0.dn.lowercased() == dn.lowercased() }) {
                    let urls = byDN[dn.lowercased()]!
                    let target = LDAPURL(urls[0]).map { "\($0.host):\($0.port)" } ?? ""
                    kids.append(TreeNode(dn: dn, label: "\(DN.rdn(dn)) → \(target)", hasChildren: false, referralURLs: urls))
                }
            }
            kids.sort { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
            // Preserva nós já expandidos ao atualizar.
            let old = Dictionary((node.children ?? []).map { ($0.dn.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
            node.children = kids.map { k in
                if let o = old[k.dn.lowercased()] {
                    o.objectClasses = k.objectClasses
                    o.hasChildren = k.hasChildren
                    return o
                }
                index[k.dn.lowercased()] = k
                return k
            }
            node.hasChildren = !kids.isEmpty
            node.truncated = r.truncated
            if r.truncated { addLog(.info, "Lista de filhos de \(node.dn) truncada em \(kids.count) entradas (limite).") }
        } catch let e as LDAPError where [32, 50].contains(e.code) {
            // noSuchObject / insufficientAccessRights: comum quando a ACL esconde a base.
            node.children = []
            node.loadError = e.code == 50 ? "Sem permissão para listar" : "Não visível para este usuário (ACL) ou inexistente"
            addLog(.error, "Listar \(node.dn): \(e.localizedDescription)")
        } catch {
            node.children = []
            report(error)
        }
    }

    func node(for dn: String) -> TreeNode? { index[dn.lowercased()] }

    func refreshNode(_ dn: String) async {
        if let n = node(for: dn) {
            await loadChildren(n, force: true)
        }
    }

    /// Expande a árvore até o DN e o seleciona.
    func reveal(_ dn: String) async {
        detailMode = .entry
        guard let root = roots.first(where: { !$0.isRootDSE && (DN.isDescendant(dn, of: $0.dn) || $0.dn.lowercased() == dn.lowercased()) }) else {
            selectedDN = dn
            return
        }
        let comps = DN.components(dn)
        let rootCount = DN.components(root.dn).count
        var current = root
        for depth in stride(from: comps.count - rootCount - 1, through: 0, by: -1) {
            current.isExpanded = true
            await loadChildren(current)
            let target = comps[depth...].joined(separator: ",").lowercased()
            guard let next = current.children?.first(where: { $0.dn.lowercased() == target }) else { break }
            current = next
        }
        selectedDN = dn
    }

    // MARK: - Entrada

    func loadSelectedEntry() async {
        guard let dn = selectedDN else { currentEntry = nil; return }
        entryLoading = true
        defer { entryLoading = false }
        do {
            let r = try await connection.search(base: dn, scope: .base, filter: "(objectClass=*)", attributes: ["*", "+"],
                                                sizeLimit: 1, paged: false)
            guard selectedDN == dn else { return }
            currentReferral = config.referralHandling == .ignore ? [] : r.referral
            currentEntryOrigin = nil
            currentEntry = r.entries.first
            if currentEntry == nil, !r.referral.isEmpty, config.referralHandling == .follow {
                await followCurrentReferral()
            }
        } catch let e as LDAPError where e.code == 32 {   // noSuchObject
            currentEntry = nil
            currentReferral = []
        } catch {
            currentEntry = nil
            currentReferral = []
            report(error)
        }
    }

    /// Lê a entrada selecionada no servidor indicado pelo referral (mostrada só para leitura).
    func followCurrentReferral() async {
        guard let dn = selectedDN, !currentReferral.isEmpty else { return }
        entryLoading = true
        defer { entryLoading = false }
        let f = await Referrals.follow(currentReferral, base: dn, scope: .base, filter: "(objectClass=*)",
                                       attributes: ["*", "+"], sizeLimit: 1, from: config, password: password)
        guard selectedDN == dn else { return }
        if let hit = f.first(where: { !$0.entries.isEmpty }) {
            currentEntry = hit.entries[0]
            currentEntryOrigin = hit.server
            addLog(.info, "Referral seguido: \(dn) lida de \(hit.server)")
        } else if let err = f.first(where: { $0.error != nil })?.error {
            report(LDAPError(code: 10, message: "Não foi possível seguir o referral", diagnostic: err))
        }
    }

    func refreshEntry() async { await loadSelectedEntry() }

    @discardableResult
    func modify(_ dn: String, _ mods: [LDAPModification]) async -> Bool {
        do {
            try await connection.modify(dn: dn, modifications: mods)
            addLog(.modification, LDIF.changeRecord(dn: dn, modifications: mods))
            if dn == selectedDN { await loadSelectedEntry() }
            if mods.contains(where: { $0.attribute.lowercased() == "objectclass" }) {
                node(for: dn)?.objectClasses = currentEntry?.objectClasses ?? []
            }
            return true
        } catch {
            report(error)
            return false
        }
    }

    @discardableResult
    func addEntry(dn: String, attributes: [LDAPAttribute]) async -> Bool {
        do {
            try await connection.add(dn: dn, attributes: attributes)
            addLog(.modification, LDIF.addRecord(LDAPEntry(dn: dn, attributes: attributes)))
            let parent = DN.parent(dn)
            if let p = node(for: parent) {
                p.isExpanded = true
                await loadChildren(p, force: true)
            }
            selectedDN = dn
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// A conexão passa a usar outra senha (ex.: depois de o usuário trocar a própria).
    func replaceBindPassword(_ newPassword: String) {
        password = newPassword
        connection.updateBindPassword(newPassword)
    }

    func countChildren(_ dn: String) async -> Int {
        (try? await connection.search(base: dn, scope: .oneLevel, attributes: ["1.1"], sizeLimit: 1, paged: false).entries.count) ?? 0
    }

    func deleteEntry(_ dn: String, recursive: Bool) async {
        do {
            if recursive, adInfo?.supportsTreeDelete == true {
                // AD: uma única operação com o controle Tree Delete (também remove objetos protegidos do cliente).
                try await connection.treeDelete(dn: dn)
                addLog(.modification, "dn: \(dn)\ncontrol: \(ActiveDirectory.treeDeleteControl) true\nchangetype: delete")
            } else if recursive {
                let n = try await connection.deleteRecursive(dn: dn)
                addLog(.modification, "dn: \(dn)\nchangetype: delete\n# exclusão recursiva: \(n) entradas")
            } else {
                try await connection.delete(dn: dn)
                addLog(.modification, "dn: \(dn)\nchangetype: delete")
            }
            if selectedDN?.lowercased() == dn.lowercased() { selectedDN = DN.parent(dn) }
            index[dn.lowercased()] = nil
            await refreshNode(DN.parent(dn))
        } catch {
            report(error)
            await refreshNode(DN.parent(dn))
        }
    }

    func rename(_ dn: String, newRDN: String, newParent: String?, deleteOldRDN: Bool) async {
        let parent = DN.parent(dn)
        let target = (newParent?.isEmpty == false ? newParent! : parent)
        do {
            try await connection.rename(dn: dn, newRDN: newRDN, newParent: target == parent ? nil : target,
                                        deleteOldRDN: deleteOldRDN)
            var text = "dn: \(dn)\nchangetype: modrdn\nnewrdn: \(newRDN)\ndeleteoldrdn: \(deleteOldRDN ? 1 : 0)"
            if target != parent { text += "\nnewsuperior: \(target)" }
            addLog(.modification, text)
            let newDN = "\(newRDN),\(target)"
            updateLibrary { $0.entryMoved(from: dn, to: newDN) }
            index[dn.lowercased()] = nil
            await refreshNode(parent)
            if target != parent { await refreshNode(target) }
            await reveal("\(newRDN),\(target)")
        } catch {
            report(error)
        }
    }

    // MARK: - Busca

    /// Opções com as regras de ordenação deduzidas do schema (atributos sem ORDERING, como cn no OpenLDAP).
    func effectiveOptions(_ o: SearchOptions) -> SearchOptions {
        var o = o
        o.sortKeys = o.sortKeys.filter { !$0.attribute.trimmingCharacters(in: .whitespaces).isEmpty }.map { k in
            var k = k
            k.attribute = k.attribute.trimmingCharacters(in: .whitespaces)
            if (k.orderingRule ?? "").isEmpty { k.orderingRule = schema.orderingRule(for: k.attribute) }
            return k
        }
        if o.vlvPageSize > 0 && o.sortKeys.isEmpty {
            // VLV exige ordenação: usa o primeiro atributo pedido, ou cn.
            let attr = searchParams.attributeList.first { $0 != "*" && $0 != "+" && $0 != "1.1" } ?? "cn"
            o.sortKeys = [SortKey(attr, orderingRule: schema.orderingRule(for: attr))]
        }
        return o
    }

    /// Página VLV a partir da posição `offset` (1 = primeira).
    func runSearch(vlvOffset: Int) async {
        searchVLVOffset = max(1, vlvOffset)
        await runSearch(keepVLVPosition: true)
    }

    func runSearch(keepVLVPosition: Bool = false) async {
        let p = searchParams
        searchRunning = true
        defer { searchRunning = false }
        let attrs = p.attributes.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
        let options = effectiveOptions(p.options)
        if !keepVLVPosition { searchVLVOffset = 1 }
        let vlv = options.vlvPageSize > 0
            ? VLVRequest(offset: searchVLVOffset, count: options.vlvPageSize, contextID: keepVLVPosition ? searchVLV?.contextID : nil)
            : nil
        let start = Date()
        do {
            let r = try await connection.search(base: p.base, scope: p.scope, filter: p.filter,
                                                attributes: attrs.isEmpty ? ["*"] : attrs, sizeLimit: p.sizeLimit,
                                                options: options, vlv: vlv)
            searchResults = r.entries
            searchTruncated = r.truncated
            searchSortedLocally = r.sortedLocally
            searchSort = r.sort
            searchVLV = r.vlv
            searchTimeLimitExceeded = r.timeLimitExceeded
            searchReferrals = config.referralHandling == .ignore ? [] : r.referrals + r.referral
            searchFollowed = []
            if config.referralHandling == .follow && !searchReferrals.isEmpty {
                await followSearchReferrals(searchReferrals)
            }
            searchDuration = Date().timeIntervalSince(start)
            updateLibrary { lib in
                lib.recordHistory(p)
                if let id = self.activeSavedSearchID, lib.searches.first(where: { $0.id == id })?.spec == p { lib.markRun(id) }
            }
            addLog(.search, "base: \(p.base)\nescopo: \(p.scope.label)\nfiltro: \(p.filter)\natributos: \(p.attributes)\n# \(r.entries.count) resultado(s)\(r.truncated ? " (truncado)" : "") em \(String(format: "%.2f", searchDuration))s")
        } catch let e as LDAPError where e.code == 12 && vlv != nil {
            // unavailableCriticalExtension: o servidor não tem VLV (ou não ordena por esse atributo).
            searchResults = []
            searchVLV = nil
            report(LDAPError(code: e.code, message: e.message,
                             diagnostic: [e.diagnostic, "O servidor não oferece navegação VLV para esta busca (no OpenLDAP é o overlay sssvlv). Desligue \"Paginar no servidor (VLV)\"."]
                                .compactMap { $0 }.joined(separator: " — ")))
        } catch {
            searchResults = []
            searchReferrals = []
            searchFollowed = []
            searchVLV = nil
            report(error)
        }
    }

    /// Segue referrals da última busca (com os mesmos parâmetros) e junta os resultados.
    func followSearchReferrals(_ urls: [String]) async {
        let p = searchParams
        let attrs = p.attributes.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
        let pending = urls.filter { u in !searchFollowed.contains { $0.url == u } }
        guard !pending.isEmpty else { return }
        let f = await Referrals.follow(pending, base: p.base, scope: p.scope, filter: p.filter,
                                       attributes: attrs.isEmpty ? ["*"] : attrs, sizeLimit: p.sizeLimit,
                                       from: config, password: password)
        searchFollowed += f
        for x in f {
            addLog(x.error == nil ? .search : .error,
                   "Referral \(x.url): " + (x.error ?? "\(x.entries.count) resultado(s) em \(x.server)"))
        }
    }

    func prepareSearch(base: String) {
        searchParams.base = base
        activeSavedSearchID = nil
        detailMode = .search
    }

    // MARK: - Favoritos e buscas salvas

    /// Aplica a alteração na biblioteca e grava o arquivo.
    func updateLibrary(_ change: @escaping (inout ConnectionLibrary) -> Void) {
        change(&library)
        guard let file = libraryFile else { return }
        let id = config.id
        let snapshot = library
        do {
            try file.update(id) { $0 = snapshot }
        } catch {
            addLog(.error, "Não foi possível gravar favoritos/buscas: \(error.localizedDescription)")
        }
    }

    func isBookmarked(_ dn: String) -> Bool { library.isBookmarked(dn) }

    func toggleBookmark(_ dn: String) {
        if let b = library.bookmark(for: dn) {
            updateLibrary { $0.removeBookmark(b.id) }
        } else {
            updateLibrary { $0.addBookmark(dn: dn) }
        }
    }

    func openBookmark(_ b: Bookmark) async {
        if (try? await connection.entry(b.dn, attributes: ["1.1"])) == nil {
            errorMessage = "O favorito \"\(b.name)\" aponta para \(b.dn), que não existe mais (ou não está visível para este usuário)."
            return
        }
        await reveal(b.dn)
    }

    /// Salva o formulário atual como busca com nome (mesmo nome substitui).
    @discardableResult
    func saveCurrentSearch(name: String) -> SavedSearch? {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return nil }
        var saved: SavedSearch?
        let spec = searchParams
        updateLibrary { saved = $0.saveSearch(name: n, spec: spec) }
        activeSavedSearchID = saved?.id
        return saved
    }

    func loadSavedSearch(_ s: SavedSearch, run: Bool) async {
        searchParams = s.spec
        activeSavedSearchID = s.id
        detailMode = .search
        if run { await runSearch() }
    }

    var activeSavedSearch: SavedSearch? {
        activeSavedSearchID.flatMap { id in library.searches.first { $0.id == id } }
    }

    // MARK: - LDIF

    func exportLDIF(base: String, scope: LDAPScope) async -> String? {
        do {
            let r = try await connection.search(base: base, scope: scope, attributes: ["*"], sizeLimit: 0)
            // Pais antes dos filhos.
            let sorted = r.entries.sorted { DN.components($0.dn).count < DN.components($1.dn).count }
            return LDIF.export(sorted)
        } catch {
            report(error)
            return nil
        }
    }

    struct ImportSummary { var ok = 0; var failed: [(String, String)] = [] }

    func importLDIF(_ text: String, continueOnError: Bool = true) async -> ImportSummary {
        var summary = ImportSummary()
        let records: [LDIF.Record]
        do { records = try LDIF.parse(text) } catch {
            report(error)
            return summary
        }
        let results = await LDIFExecutor.apply(records, on: connection, continueOnError: continueOnError)
        summary.ok = results.filter(\.ok).count
        summary.failed = results.compactMap { r in r.error.map { (r.dn, $0) } }
        await afterLDIFRun(summary.ok, summary.failed, title: "Importação LDIF")
        return summary
    }

    /// Executa registros do editor LDIF e guarda os resultados com as linhas de origem.
    func runLDIF(_ located: [LDIF.LocatedRecord], continueOnError: Bool) async {
        ldifRunning = true
        defer { ldifRunning = false }
        let results = await LDIFExecutor.apply(located.map(\.record), on: connection, continueOnError: continueOnError)
        ldifResults = results.map { LDIFRunResult(result: $0, lines: located[$0.index].lines) }
        await afterLDIFRun(results.filter(\.ok).count, results.compactMap { r in r.error.map { (r.dn, $0) } },
                           title: "Editor LDIF\(ldifFileURL.map { " (\($0.lastPathComponent))" } ?? "")",
                           skipped: located.count - results.count)
    }

    private func afterLDIFRun(_ ok: Int, _ failed: [(String, String)], title: String, skipped: Int = 0) async {
        addLog(.modification, "# \(title): \(ok) aplicado(s), \(failed.count) falha(s)"
               + (skipped > 0 ? ", \(skipped) não executado(s)" : "")
               + failed.map { "\n# \($0.0): \($0.1)" }.joined())
        for r in roots where !r.isRootDSE && r.children != nil { await loadChildren(r, force: true) }
        await loadSelectedEntry()
    }

    /// Abre LDIF no editor (substitui o conteúdo ou acrescenta ao final).
    func openInLDIFEditor(_ text: String, append: Bool) {
        if append && !ldifText.isEmpty {
            ldifText += (ldifText.hasSuffix("\n\n") ? "" : ldifText.hasSuffix("\n") ? "\n" : "\n\n") + text
        } else {
            ldifText = text
            if !append { ldifFileURL = nil; ldifSavedText = "" }
        }
        ldifResults = []
        detailMode = .ldif
    }

    // MARK: - Util

    func addLog(_ kind: LogEntry.Kind, _ text: String) {
        log.append(LogEntry(kind: kind, text: text))
        if log.count > 2000 { log.removeFirst(log.count - 2000) }
    }

    func report(_ error: Error) {
        errorMessage = error.localizedDescription
        addLog(.error, error.localizedDescription)
    }
}
