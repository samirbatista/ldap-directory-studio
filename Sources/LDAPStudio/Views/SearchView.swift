import AppKit
import LDAPKit
import SwiftUI
import UniformTypeIdentifiers

struct SearchView: View {
    @Bindable var session: BrowserSession
    @ViewState private var askingName = false
    @ViewState private var newName = ""
    @ViewState private var selection = Set<LDAPEntry.ID>()
    @ViewState private var batch = false

    private var columns: [String] {
        session.searchParams.attributes
            .split(whereSeparator: { $0 == "," || $0 == " " })
            .map(String.init)
            .filter { $0 != "*" && $0 != "+" && $0 != "1.1" }
    }

    var body: some View {
        VSplitView {
            VStack(spacing: 0) {
                form
                Divider()
                results
            }
            .frame(minHeight: 260, maxHeight: .infinity, alignment: .top)

            if selection.count == 1, let dn = selection.first, let e = session.searchResults.first(where: { $0.dn == dn }) {
                SearchResultDetail(entry: e) { Task { await session.reveal(dn) } }
                    .frame(minHeight: 150, idealHeight: 220)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            if session.searchParams.base.isEmpty {
                session.searchParams.base = session.roots.first { !$0.isRootDSE }?.dn ?? ""
            }
        }
    }

    private func field<V: View>(_ label: String, @ViewBuilder _ content: () -> V) -> some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 62, alignment: .trailing)
            content()
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 8) {
            field("Base") {
                TextField("dc=exemplo,dc=com", text: $session.searchParams.base)
                    .textFieldStyle(.roundedBorder)
                Menu {
                    ForEach(session.roots.filter { !$0.isRootDSE }) { r in
                        Button(r.dn) { session.searchParams.base = r.dn }
                    }
                    if let s = session.selectedDN {
                        Divider()
                        Button("Selecionada: \(s)") { session.searchParams.base = s }
                    }
                } label: { Image(systemName: "list.bullet") }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Escolher base")
            }
            field("Filtro") {
                TextField("(objectClass=*)", text: $session.searchParams.filter)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .onSubmit { Task { await session.runSearch() } }
                Menu {
                    Button("Todas as pessoas") { session.searchParams.filter = "(|(objectClass=person)(objectClass=inetOrgPerson)(objectClass=user))" }
                    Button("Todos os grupos") { session.searchParams.filter = "(|(objectClass=groupOfNames)(objectClass=groupOfUniqueNames)(objectClass=posixGroup)(objectClass=group))" }
                    Button("Unidades organizacionais") { session.searchParams.filter = "(objectClass=organizationalUnit)" }
                    Button("Por e-mail…") { session.searchParams.filter = "(mail=*@exemplo.com)" }
                    Button("Membros de um grupo…") { session.searchParams.filter = "(memberOf=cn=GRUPO,ou=Groups,dc=exemplo,dc=com)" }
                    if !session.library.searches.isEmpty {
                        Divider()
                        Section("Buscas salvas") {
                            ForEach(session.library.searches) { saved in
                                Button(saved.name) { Task { await session.loadSavedSearch(saved, run: false) } }
                            }
                        }
                    }
                    if !session.searchHistory.isEmpty {
                        Divider()
                        Section("Histórico") {
                            ForEach(session.searchHistory, id: \.self) { p in
                                Button(p.summary) { session.searchParams = p; session.activeSavedSearchID = nil }
                            }
                        }
                        Button("Limpar histórico") { session.updateLibrary { $0.clearHistory() } }
                    }
                } label: { Label("Filtros prontos, buscas salvas e histórico", systemImage: "line.3.horizontal.decrease.circle").labelStyle(.iconOnly) }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Filtros prontos e histórico")
            }
            field("Atributos") {
                TextField("* (todos), + (operacionais) ou lista: cn, mail", text: $session.searchParams.attributes)
                    .textFieldStyle(.roundedBorder)
            }
            field("Escopo") {
                Picker("", selection: $session.searchParams.scope) {
                    ForEach(LDAPScope.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Text("Limite").foregroundStyle(.secondary)
                TextField("Limite", value: $session.searchParams.sizeLimit, format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 64)
                    .help("Limite de resultados (0 = sem limite)")
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Spacer().frame(width: 62)
                Button {
                    Task { await session.runSearch() }
                } label: {
                    Text("Buscar")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(session.searchRunning)
                if session.searchRunning { ProgressView().controlSize(.small) }
                if !session.searchResults.isEmpty || session.searchTruncated {
                    Text("\(session.searchResults.count) resultado(s)\(session.searchTruncated ? " — limite" : "") · \(String(format: "%.2f", session.searchDuration)) s")
                        .foregroundStyle(session.searchTruncated ? .orange : .secondary)
                        .font(.callout)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let active = session.activeSavedSearch {
                    let modified = active.spec != session.searchParams
                    Label(active.name + (modified ? " (alterada)" : ""), systemImage: "magnifyingglass.circle")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    if modified {
                        Button("Salvar alterações") { session.saveCurrentSearch(name: active.name) }.fixedSize()
                    }
                }
                Button {
                    newName = session.activeSavedSearch?.name ?? ""
                    askingName = true
                } label: { Label("Salvar busca…", systemImage: "star").labelStyle(.iconOnly) }
                    .help("Salvar esta busca com um nome")
                    .fixedSize()
                Button { batch = true } label: {
                    Label("Operação em lote…", systemImage: "square.stack.3d.down.forward").labelStyle(.iconOnly)
                }
                .help("Modificar ou excluir os resultados de uma vez")
                .fixedSize()
                .disabled(session.searchResults.isEmpty || session.searchRunning)
                Menu {
                    Button("Abrir no editor LDIF") { session.openInLDIFEditor(LDIF.export(session.searchResults), append: true) }
                    Divider()
                    Button("Exportar LDIF…") { export(ldif: true) }
                    Button("Exportar CSV…") { export(ldif: false) }
                } label: { Image(systemName: "square.and.arrow.up") }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Exportar resultados")
                    .disabled(session.searchResults.isEmpty)
            }
        }
        .padding(12)
        .sheet(isPresented: $batch) {
            let order = session.searchResults.map(\.dn)
            BatchOperationSheet(session: session, allDNs: order, selectedDNs: order.filter { selection.contains($0) })
        }
        .alert("Salvar busca", isPresented: $askingName) {
            TextField("Nome", text: $newName)
            Button("Salvar") { session.saveCurrentSearch(name: newName) }
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("A busca aparece em \"Buscas salvas\" na árvore. Um nome já existente é substituído.")
        }
    }

    @ViewBuilder
    private var results: some View {
        if session.searchResults.isEmpty {
            ContentUnavailableView("Sem resultados", systemImage: "magnifyingglass",
                                   description: Text("Defina base, filtro e escopo e clique em Buscar (⌘↩)."))
        } else {
            Table(session.searchResults, selection: $selection) {
                TableColumn("DN") { (e: LDAPEntry) in
                    HStack {
                        Image(systemName: EntryIcon.symbol(for: e.objectClasses)).foregroundStyle(.tint)
                        Text(e.dn).lineLimit(1).truncationMode(.middle)
                    }
                }
                .width(min: 200, ideal: 360)
                TableColumn(columns.isEmpty ? "Resumo" : columns.joined(separator: " · ")) { (e: LDAPEntry) in
                    Text(summary(e)).lineLimit(1).foregroundStyle(.secondary)
                }
            }
            .contextMenu(forSelectionType: LDAPEntry.ID.self) { ids in
                if let dn = ids.first {
                    Button("Mostrar na árvore") { Task { await session.reveal(dn) } }
                    Button("Copiar DN") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(dn, forType: .string)
                    }
                    Button("Buscar a partir daqui") { session.searchParams.base = dn }
                    Divider()
                    CompareMenuItems(session: session, dn: dn)
                }
                if !ids.isEmpty {
                    Divider()
                    Button(ids.count > 1 ? "Operação em lote nas \(ids.count) selecionadas…" : "Operação em lote…") {
                        selection = ids; batch = true
                    }
                }
            } primaryAction: { ids in
                if let dn = ids.first { Task { await session.reveal(dn) } }
            }
        }
    }

    private func summary(_ e: LDAPEntry) -> String {
        if !columns.isEmpty {
            return columns.map { c in e.attribute(c)?.stringValues.joined(separator: ", ") ?? "—" }.joined(separator: "  ·  ")
        }
        let preferred = ["cn", "uid", "mail", "description", "ou"]
        return preferred.compactMap { k in e.first(k).map { "\(k): \($0)" } }.prefix(3).joined(separator: "  ·  ")
    }

    private func export(ldif: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ldif ? "busca.ldif" : "busca.csv"
        panel.allowedContentTypes = [ldif ? UTType(filenameExtension: "ldif") ?? .plainText : .commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text: String
        if ldif {
            text = LDIF.export(session.searchResults)
        } else {
            var cols = columns
            if cols.isEmpty {
                var seen = Set<String>()
                cols = session.searchResults.flatMap { $0.attributes.map(\.name) }.filter { seen.insert($0.lowercased()).inserted }
            }
            func esc(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            var lines = [(["dn"] + cols).map(esc).joined(separator: ",")]
            for e in session.searchResults {
                let row = [e.dn] + cols.map { e.attribute($0)?.stringValues.joined(separator: "|") ?? "" }
                lines.append(row.map(esc).joined(separator: ","))
            }
            text = lines.joined(separator: "\n") + "\n"
        }
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { session.report(error) }
    }
}

struct SearchResultDetail: View {
    let entry: LDAPEntry
    let reveal: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(entry.dn).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                Button("Abrir no editor", action: reveal)
            }
            .padding(8)
            Divider()
            List {
                ForEach(entry.attributes) { a in
                    ForEach(Array(a.stringValues.enumerated()), id: \.offset) { i, v in
                        HStack(alignment: .top) {
                            Text(i == 0 ? a.name : "").frame(width: 160, alignment: .leading).fontWeight(.medium)
                            Text(v).textSelection(.enabled)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }
}
