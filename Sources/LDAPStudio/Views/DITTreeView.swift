import AppKit
import LDAPKit
import SwiftUI

struct DITTreeView: View {
    @Bindable var session: BrowserSession
    @ViewState private var newEntryParent: String? = nil
    @ViewState private var renameDN: String? = nil
    @ViewState private var deleteRequest: DeleteRequest? = nil
    @ViewState private var gotoDN = ""

    var body: some View {
        VStack(spacing: 0) {
            if session.state == .connected {
                List(selection: $session.selectedDN) {
                    ForEach(session.roots) { node in
                        TreeNodeRow(node: node, session: session)
                    }
                }
                .listStyle(.sidebar)
                .contextMenu(forSelectionType: String.self) { dns in
                    if let dn = dns.first { contextMenu(dn) }
                } primaryAction: { dns in
                    if let dn = dns.first, let n = session.node(for: dn), n.hasChildren != false {
                        n.isExpanded.toggle()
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
        let isDSE = dn.isEmpty
        Button("Nova entrada filha…") { newEntryParent = dn }.disabled(isDSE)
        Button("Atualizar") {
            Task {
                await session.refreshNode(dn)
                if session.selectedDN == dn { await session.refreshEntry() }
            }
        }
        Divider()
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
            NodeLabel(node: node).tag(node.dn)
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
                NodeLabel(node: node)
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
