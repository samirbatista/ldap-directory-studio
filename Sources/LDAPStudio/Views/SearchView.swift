import AppKit
import LDAPKit
import SwiftUI
import UniformTypeIdentifiers

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: BrowserSession
    @ViewState private var askingName = false
    @ViewState private var newName = ""
    @ViewState private var selection = Set<LDAPEntry.ID>()
    @ViewState private var batch = false
    @ViewState private var showAdvanced = false

    /// Linha da tabela: resultado desta conexão ou de um servidor seguido por referral.
    struct SearchRow: Identifiable {
        let entry: LDAPEntry
        let server: String?
        var id: String { server.map { "\($0)|\(entry.dn)" } ?? entry.dn }
    }

    private var remoteRows: [SearchRow] {
        session.searchFollowed.flatMap { f in f.entries.map { SearchRow(entry: $0, server: f.server) } }
    }

    private var rows: [SearchRow] { session.searchResults.map { SearchRow(entry: $0, server: nil) } + remoteRows }

    private var sortNote: String {
        if session.searchTimeLimitExceeded { return " — limite de tempo" }
        guard !session.searchParams.options.sortKeys.isEmpty, session.searchVLV == nil else { return "" }
        if session.searchSortedLocally {
            return session.searchSort == nil ? " · ordenado no app (servidor sem ordenação)" : " · ordenado no app (servidor recusou: \(session.searchSort!.result))"
        }
        return session.searchSort?.ok == true ? " · ordenado no servidor" : ""
    }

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
                if session.searchVLV != nil { Divider(); vlvBar }
            }
            .frame(minHeight: 260, maxHeight: .infinity, alignment: .top)

            if selection.count == 1, let id = selection.first, let r = rows.first(where: { $0.id == id }) {
                SearchResultDetail(entry: r.entry) {
                    if let server = r.server { model.openReferral("\(server)/\(r.entry.dn)", from: session) }
                    else { Task { await session.reveal(id) } }
                }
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

    private var sortKey: Binding<String> {
        Binding(get: { session.searchParams.options.sortKeys.first?.attribute ?? "" },
                set: { v in
                    if v.isEmpty { session.searchParams.options.sortKeys = [] }
                    else if session.searchParams.options.sortKeys.isEmpty { session.searchParams.options.sortKeys = [SortKey(v)] }
                    else { session.searchParams.options.sortKeys[0].attribute = v }
                })
    }

    private var sortReverse: Binding<Bool> {
        Binding(get: { session.searchParams.options.sortKeys.first?.reverse ?? false },
                set: { v in if !session.searchParams.options.sortKeys.isEmpty { session.searchParams.options.sortKeys[0].reverse = v } })
    }

    private var vlvOn: Binding<Bool> {
        Binding(get: { session.searchParams.options.vlvPageSize > 0 },
                set: { session.searchParams.options.vlvPageSize = $0 ? 100 : 0 })
    }

    @ViewBuilder
    private var advanced: some View {
        field("Aliases") {
            Picker("", selection: $session.searchParams.options.derefAliases) {
                ForEach(AliasDereferencing.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(maxWidth: 200)
            .help("Desreferenciar entradas alias (objectClass alias / aliasedObjectName)")
            Text("Tempo (s)").foregroundStyle(.secondary).fixedSize()
            TextField("0", value: $session.searchParams.options.timeLimit, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .frame(width: 50)
                .help("Limite de tempo no servidor (0 = sem limite)")
            Toggle("Só nomes de atributos", isOn: $session.searchParams.options.typesOnly)
                .toggleStyle(.checkbox)
                .fixedSize()
                .help("Pede ao servidor só os nomes dos atributos, sem valores (typesOnly)")
            Spacer(minLength: 0)
        }
        field("Ordenar") {
            TextField("atributo (ex.: cn, sn)", text: sortKey)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 100, maxWidth: 170)
            Toggle("Decrescente", isOn: sortReverse)
                .toggleStyle(.checkbox)
                .fixedSize()
                .disabled(session.searchParams.options.sortKeys.isEmpty)
            Toggle("Páginas no servidor (VLV)", isOn: vlvOn)
                .toggleStyle(.checkbox)
                .fixedSize()
                .help("Virtual List View: o servidor entrega só uma página dos resultados ordenados, com o total")
            if session.searchParams.options.vlvPageSize > 0 {
                TextField("100", value: $session.searchParams.options.vlvPageSize, format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 50)
                    .help("Entradas por página")
            }
            Spacer(minLength: 0)
            if !session.searchParams.options.isDefault {
                Button { session.searchParams.options = SearchOptions() } label: {
                    Label("Voltar ao padrão", systemImage: "arrow.counterclockwise").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Voltar as opções avançadas ao padrão")
            }
        }
    }

    @ViewBuilder
    private var vlvBar: some View {
        if let v = session.searchVLV, session.searchParams.options.vlvPageSize > 0 {
            let size = session.searchParams.options.vlvPageSize
            let first = session.searchResults.isEmpty ? 0 : v.targetPosition
            let last = session.searchResults.isEmpty ? 0 : v.targetPosition + session.searchResults.count - 1
            HStack(spacing: 8) {
                Button { Task { await session.runSearch(vlvOffset: 1) } } label: { Image(systemName: "backward.end.fill") }
                    .disabled(first <= 1).help("Primeira página")
                Button { Task { await session.runSearch(vlvOffset: max(1, first - size)) } } label: { Image(systemName: "chevron.left") }
                    .disabled(first <= 1).help("Página anterior")
                Text(v.contentCount > 0 ? "Entradas \(first)–\(last) de \(v.contentCount)" : "Entradas \(first)–\(last)")
                    .font(.callout.monospacedDigit())
                Button { Task { await session.runSearch(vlvOffset: last + 1) } } label: { Image(systemName: "chevron.right") }
                    .disabled(v.contentCount > 0 && last >= v.contentCount).help("Próxima página")
                Button { Task { await session.runSearch(vlvOffset: max(1, v.contentCount - size + 1)) } } label: { Image(systemName: "forward.end.fill") }
                    .disabled(v.contentCount == 0 || last >= v.contentCount).help("Última página")
                Spacer()
                Text("Ordenado no servidor por \(session.searchParams.options.sortKeys.first?.attribute ?? "cn")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .disabled(session.searchRunning)
            .padding(.horizontal, 12).padding(.vertical, 6)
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
                Button {
                    showAdvanced.toggle()
                } label: {
                    Label(session.searchParams.options.isDefault ? "Opções avançadas" : "Opções avançadas •",
                          systemImage: showAdvanced ? "chevron.down" : "chevron.right")
                }
                .buttonStyle(.borderless)
                .help("Aliases, limite de tempo, ordenação e navegação VLV")
                Spacer(minLength: 0)
            }
            if showAdvanced { advanced }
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
                if !session.searchReferrals.isEmpty {
                    SearchReferralsButton(session: session)
                }
                if !session.searchResults.isEmpty || session.searchTruncated || !remoteRows.isEmpty {
                    Text("\(session.searchResults.count) resultado(s)\(remoteRows.isEmpty ? "" : " + \(remoteRows.count) via referral")\(sortNote)\(session.searchTruncated && !session.searchTimeLimitExceeded ? " — limite" : "") · \(String(format: "%.2f", session.searchDuration)) s")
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
        if session.searchResults.isEmpty && remoteRows.isEmpty {
            ContentUnavailableView("Sem resultados", systemImage: "magnifyingglass",
                                   description: Text(session.searchReferrals.isEmpty
                                                     ? "Defina base, filtro e escopo e clique em Buscar (⌘↩)."
                                                     : "Nada neste servidor, mas a busca indicou referrals para outros servidores (botão ao lado do total)."))
        } else {
            Table(rows, selection: $selection) {
                TableColumn("DN") { (r: SearchRow) in
                    HStack {
                        Image(systemName: r.server == nil ? EntryIcon.symbol(for: r.entry.objectClasses) : "arrow.triangle.turn.up.right.diamond")
                            .foregroundStyle(.tint)
                        Text(r.entry.dn).lineLimit(1).truncationMode(.middle)
                        if let server = r.server {
                            Text(server).font(.caption).foregroundStyle(.secondary)
                                .padding(.horizontal, 5).background(.quaternary.opacity(0.6), in: Capsule())
                                .help("Resultado obtido seguindo um referral")
                        }
                    }
                }
                .width(min: 200, ideal: 360)
                TableColumn(columns.isEmpty ? "Resumo" : columns.joined(separator: " · ")) { (r: SearchRow) in
                    Text(summary(r.entry)).lineLimit(1).foregroundStyle(.secondary)
                }
            }
            .contextMenu(forSelectionType: SearchRow.ID.self) { ids in
                if let id = ids.first, let r = rows.first(where: { $0.id == id }), let server = r.server {
                    Button("Abrir no servidor de destino") { model.openReferral("\(server)/\(r.entry.dn)", from: session) }
                    Button("Copiar DN") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(r.entry.dn, forType: .string)
                    }
                } else if let dn = ids.first {
                    Button("Mostrar na árvore") { Task { await session.reveal(dn) } }
                    Button("Copiar DN") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(dn, forType: .string)
                    }
                    Button("Buscar a partir daqui") { session.searchParams.base = dn }
                    Divider()
                    CompareMenuItems(session: session, dn: dn)
                }
                let local = ids.filter { id in session.searchResults.contains { $0.dn == id } }
                if !local.isEmpty {
                    Divider()
                    Button(local.count > 1 ? "Operação em lote nas \(local.count) selecionadas…" : "Operação em lote…") {
                        selection = local; batch = true
                    }
                }
            } primaryAction: { ids in
                guard let id = ids.first, let r = rows.first(where: { $0.id == id }) else { return }
                if let server = r.server { model.openReferral("\(server)/\(r.entry.dn)", from: session) }
                else { Task { await session.reveal(id) } }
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
