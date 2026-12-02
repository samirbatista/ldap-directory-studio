import AppKit
import LDAPKit
import SwiftUI

struct DITTreeView: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: BrowserSession
    @ViewState private var newEntryParent: String? = nil
    @ViewState private var renameDN: String? = nil
    @ViewState private var deleteRequest: DeleteRequest? = nil
    @ViewState private var gotoDN = ""
    @ViewState private var renaming: LibraryRename? = nil
    @ViewState private var renameText = ""

    var body: some View {
        VStack(spacing: 0) {
            if session.state == .connected {
                List(selection: selection) {
                    if !session.library.bookmarks.isEmpty {
                        Section("Favoritos") {
                            ForEach(session.library.bookmarks) { b in
                                Label {
                                    Text(b.name).lineLimit(1)
                                } icon: {
                                    Image(systemName: "star.fill").foregroundStyle(.yellow)
                                }
                                .help(b.dn)
                                .tag(LibraryTag.bookmark(b.id).rawValue)
                            }
                        }
                    }
                    if !session.library.searches.isEmpty {
                        Section("Buscas salvas") {
                            ForEach(session.library.searches) { s in
                                Label {
                                    Text(s.name).lineLimit(1)
                                } icon: {
                                    Image(systemName: "magnifyingglass.circle").foregroundStyle(.tint)
                                }
                                .help(s.spec.summary)
                                .tag(LibraryTag.search(s.id).rawValue)
                            }
                        }
                    }
                    Section("Diretório") {
                        ForEach(session.roots) { node in
                            TreeNodeRow(node: node, session: session)
                        }
                    }
                }
                .listStyle(.sidebar)
                .contextMenu(forSelectionType: String.self) { ids in
                    if let id = ids.first {
                        switch LibraryTag(id) {
                        case .bookmark(let bid): bookmarkMenu(bid)
                        case .search(let sid): searchMenu(sid)
                        case nil: contextMenu(id)
                        }
                    }
                } primaryAction: { ids in
                    guard let id = ids.first else { return }
                    switch LibraryTag(id) {
                    case .search(let sid):
                        if let s = session.library.searches.first(where: { $0.id == sid }) {
                            Task { await session.loadSavedSearch(s, run: true) }
                        }
                    case .bookmark: break
                    case nil:
                        if let n = session.node(for: id), n.hasChildren != false { n.isExpanded.toggle() }
                    }
                }
            } else {
                Spacer()
                switch session.state {
                case .connecting: ProgressView()
                case .failed: Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary)
                default: EmptyView()
                }
                Spacer()
            }
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary)
                TextField("Ir para DN…", text: $gotoDN)
                    .textFieldStyle(.plain)
                    .onSubmit {
                        let dn = gotoDN.trimmingCharacters(in: .whitespaces)
                        guard !dn.isEmpty else { return }
                        Task { await session.reveal(dn) }
                    }
            }
            .padding(8)
        }
        .toolbar {
            ToolbarItemGroup {
                Button {
                    newEntryParent = session.selectedDN ?? session.roots.dropFirst().first?.dn
                } label: { Label("Nova entrada", systemImage: "plus.rectangle.on.folder") }
                    .help("Nova entrada abaixo da selecionada")
                    .disabled(session.state != .connected)
                Button {
                    Task {
                        if let dn = session.selectedDN { await session.refreshNode(dn) }
                        await session.refreshEntry()
                    }
                } label: { Label("Atualizar", systemImage: "arrow.clockwise") }
                    .help("Atualizar (⌘R)")
                    .disabled(session.state != .connected)
            }
        }
        .sheet(item: Binding(get: { newEntryParent.map(IdentifiedString.init) }, set: { newEntryParent = $0?.value })) { p in
            NewEntrySheet(session: session, parentDN: p.value)
        }
        .sheet(item: Binding(get: { renameDN.map(IdentifiedString.init) }, set: { renameDN = $0?.value })) { p in
            RenameSheet(session: session, dn: p.value)
        }
        .alert(renaming?.title ?? "", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nome", text: $renameText)
            Button("Renomear") {
                switch renaming {
                case .bookmark(let id): session.updateLibrary { $0.renameBookmark(id, to: renameText) }
                case .search(let id): session.updateLibrary { $0.renameSearch(id, to: renameText) }
                case nil: break
                }
            }
            Button("Cancelar", role: .cancel) {}
        }
        .confirmationDialog(deleteRequest?.title ?? "", isPresented: Binding(get: { deleteRequest != nil },
                                                                           set: { if !$0 { deleteRequest = nil } }),
                            titleVisibility: .visible) {
            if let r = deleteRequest {
                if r.hasChildren {
                    Button("Excluir entrada e toda a subárvore", role: .destructive) {
                        Task { await session.deleteEntry(r.dn, recursive: true) }
                    }
                } else {
                    Button("Excluir", role: .destructive) {
                        Task { await session.deleteEntry(r.dn, recursive: false) }
                    }
                }
            }
        } message: {
            Text(deleteRequest?.message ?? "")
        }
    }

    @ViewBuilder
    private func contextMenu(_ dn: String) -> some View {
        if let node = session.node(for: dn), node.isReferral {
            ForEach(node.referralURLs, id: \.self) { url in
                Button("Abrir no servidor de destino: \(LDAPURL(url)?.serverURL ?? url)") { model.openReferral(url, from: session) }
            }
            Button("Copiar URL do referral") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(node.referralURLs.joined(separator: "\n"), forType: .string)
            }
            Divider()
        }
        let isDSE = dn.isEmpty
        Button("Nova entrada filha…") { newEntryParent = dn }.disabled(isDSE)
        Button("Atualizar") {
            Task {
                await session.refreshNode(dn)
                if session.selectedDN == dn { await session.refreshEntry() }
            }
        }
        Divider()
        Button(session.isBookmarked(dn) ? "Remover dos favoritos" : "Adicionar aos favoritos") { session.toggleBookmark(dn) }
        CompareMenuItems(session: session, dn: dn)
        TransferMenuItems(session: session, dn: dn)
        Button("Buscar a partir daqui…") { session.prepareSearch(base: dn) }
        Button("Copiar DN") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(dn, forType: .string)
        }
        Button("Copiar como LDIF") {
            Task {
                if let text = await session.exportLDIF(base: dn, scope: .base) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
        }
        Menu("Abrir no editor LDIF") {
            Button("Somente esta entrada") {
                Task { if let t = await session.exportLDIF(base: dn, scope: .base) { session.openInLDIFEditor(t, append: true) } }
            }
            Button("Subárvore inteira") {
                Task { if let t = await session.exportLDIF(base: dn, scope: .subtree) { session.openInLDIFEditor(t, append: true) } }
            }
        }
        .disabled(isDSE)
        Menu("Exportar LDIF") {
            Button("Somente esta entrada…") { LDIFActions.exportFile(from: session, base: dn, scope: .base) }
            Button("Um nível…") { LDIFActions.exportFile(from: session, base: dn, scope: .oneLevel) }
            Button("Subárvore inteira…") { LDIFActions.exportFile(from: session, base: dn, scope: .subtree) }
        }
        .disabled(isDSE)
        Button("Importar LDIF…") { LDIFActions.importFile(into: session) }
        Divider()
        Button("Renomear / mover…") { renameDN = dn }.disabled(isDSE)
        Button("Excluir…", role: .destructive) {
            Task {
                let kids = await session.countChildren(dn)
                deleteRequest = DeleteRequest(dn: dn, hasChildren: kids > 0)
            }
        }
        .disabled(isDSE)
    }
}

/// Linhas de favoritos/buscas na mesma lista da árvore (seleção por String).
enum LibraryTag {
    case bookmark(UUID), search(UUID)

    init?(_ raw: String) {
        if raw.hasPrefix("\u{1}bookmark:"), let id = UUID(uuidString: String(raw.dropFirst(10))) { self = .bookmark(id); return }
        if raw.hasPrefix("\u{1}search:"), let id = UUID(uuidString: String(raw.dropFirst(8))) { self = .search(id); return }
        return nil
    }

    var rawValue: String {
        switch self {
        case .bookmark(let id): return "\u{1}bookmark:" + id.uuidString
        case .search(let id): return "\u{1}search:" + id.uuidString
        }
    }
}

enum LibraryRename {
    case bookmark(UUID), search(UUID)
    var title: String {
        switch self {
        case .bookmark: return "Renomear favorito"
        case .search: return "Renomear busca salva"
        }
    }
}

extension DITTreeView {
    /// Seleção da lista: DNs vão para o editor; favoritos e buscas são ações.
    var selection: Binding<String?> {
        Binding(get: { session.selectedDN }, set: { value in
            guard let value else { session.selectedDN = nil; return }
            switch LibraryTag(value) {
            case .bookmark(let id):
                if let b = session.library.bookmarks.first(where: { $0.id == id }) { Task { await session.openBookmark(b) } }
            case .search(let id):
                if let s = session.library.searches.first(where: { $0.id == id }) { Task { await session.loadSavedSearch(s, run: false) } }
            case nil:
                session.selectedDN = value
            }
        })
    }

    @ViewBuilder
    func bookmarkMenu(_ id: UUID) -> some View {
        if let b = session.library.bookmarks.first(where: { $0.id == id }) {
            Button("Abrir") { Task { await session.openBookmark(b) } }
            Button("Buscar a partir daqui…") { session.prepareSearch(base: b.dn) }
            CompareMenuItems(session: session, dn: b.dn)
            Button("Copiar DN") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(b.dn, forType: .string)
            }
            Divider()
            Button("Renomear…") { renameText = b.name; renaming = .bookmark(id) }
            Button("Remover dos favoritos", role: .destructive) { session.updateLibrary { $0.removeBookmark(id) } }
        }
    }

    @ViewBuilder
    func searchMenu(_ id: UUID) -> some View {
        if let s = session.library.searches.first(where: { $0.id == id }) {
            Button("Executar") { Task { await session.loadSavedSearch(s, run: true) } }
            Button("Abrir no formulário") { Task { await session.loadSavedSearch(s, run: false) } }
            Divider()
            Button("Renomear…") { renameText = s.name; renaming = .search(id) }
            Button("Remover busca salva", role: .destructive) { session.updateLibrary { $0.removeSearch(id) } }
        }
    }
}

struct DeleteRequest {
    let dn: String
    let hasChildren: Bool
    var title: String { "Excluir \(DN.rdn(dn))?" }
    var message: String {
        hasChildren
            ? "\(dn)\n\nEsta entrada possui filhos. Toda a subárvore será excluída permanentemente."
            : "\(dn)\n\nEsta operação não pode ser desfeita."
    }
}

struct IdentifiedString: Identifiable {
    let value: String
    var id: String { value }
}

struct TreeNodeRow: View {
    @Bindable var node: TreeNode
    let session: BrowserSession

    var body: some View {
        if node.hasChildren == false {
            DraggableNodeLabel(node: node, session: session).tag(node.dn)
        } else {
            DisclosureGroup(isExpanded: $node.isExpanded) {
                if let kids = node.children {
                    ForEach(kids) { child in
                        TreeNodeRow(node: child, session: session)
                    }
                    if let err = node.loadError {
                        Label(err, systemImage: "lock")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if node.truncated {
                        Text("… mais entradas (limite atingido — use a Busca)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    HStack { ProgressView().controlSize(.small); Text("Carregando…").foregroundStyle(.secondary) }
                }
            } label: {
                DraggableNodeLabel(node: node, session: session)
            }
            .tag(node.dn)
            .onChange(of: node.isExpanded) { _, expanded in
                if expanded && node.children == nil {
                    Task { await session.loadChildren(node) }
                }
            }
        }
    }
}

/// Rótulo do nó com arrastar (a entrada) e soltar (como novo pai).
struct DraggableNodeLabel: View {
    @Environment(AppModel.self) private var model
    let node: TreeNode
    let session: BrowserSession
    @ViewState private var isTargeted = false

    var body: some View {
        NodeLabel(node: node)
            .padding(.horizontal, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(isTargeted ? Color.accentColor.opacity(0.25) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(isTargeted ? Color.accentColor : .clear, lineWidth: 1.5))
            // O onDrag captura o clique do mouse sobre o rótulo, e a List deixa de mudar a seleção e de
            // tratar o duplo clique (issue #1). Por isso o toque faz as duas coisas aqui. O arrastar continua
            // no rótulo porque o itemProvider da List arrasta a linha selecionada, não a que está sob o mouse.
            .onTapGesture {
                session.selectedDN = node.dn
                if NSApp.currentEvent?.clickCount == 2, node.hasChildren != false { node.isExpanded.toggle() }
            }
            .onDrag {
                guard !node.isRootDSE else { return NSItemProvider() }
                model.dragging = EntryRef(connectionID: session.id, dn: node.dn)
                // Fora do app, soltar a entrada entrega o DN como texto.
                return NSItemProvider(object: node.dn as NSString)
            }
            .onDrop(of: [.plainText, .text, .utf8PlainText],
                    delegate: EntryDropDelegate(model: model, session: session, target: node, isTargeted: $isTargeted))
    }
}

struct NodeLabel: View {
    let node: TreeNode

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: node.symbol)
                .foregroundStyle(node.isRootDSE ? Color.orange : Color.accentColor)
                .frame(width: 18)
            Text(node.label)
                .lineLimit(1)
                .truncationMode(.middle)
            if node.isLoading { ProgressView().controlSize(.mini) }
            if let n = node.children?.count, node.isExpanded == false, n > 0 {
                Spacer()
                Text("\(n)").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .help(node.dn)
    }
}
