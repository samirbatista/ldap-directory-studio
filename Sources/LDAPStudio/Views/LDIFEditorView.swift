import AppKit
import LDAPKit
import SwiftUI
import UniformTypeIdentifiers

struct LDIFEditorView: View {
    @Bindable var session: BrowserSession
    @ViewState private var doc = LDIF.Document(records: [], errors: [], blocks: [])
    @ViewState private var selection = LDIFTextView.Selection(line: 1, column: 1, lines: 1...1, hasSelection: false)
    @ViewState private var goTo: LDIFTextView.GoToLine? = nil
    @ViewState private var continueOnError = false
    @ViewState private var pendingRun: PendingRun? = nil
    @ViewState private var parseTask: Task<Void, Never>? = nil

    struct PendingRun: Identifiable {
        let id = UUID()
        let scope: String
        let records: [LDIF.LocatedRecord]
    }

    private var currentRecord: LDIF.LocatedRecord? { doc.record(atLine: selection.line) }
    private var selectedRecords: [LDIF.LocatedRecord] { doc.records(inLines: selection.lines) }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HSplitView {
                LDIFTextView(text: $session.ldifText, errorLines: Set(doc.errors.map(\.line)), goTo: goTo) { selection = $0 }
                    .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                sidePanel
                    .frame(minWidth: 230, idealWidth: 280, maxWidth: 420)
            }
            Divider()
            statusBar
        }
        .onAppear { reparse(immediately: true) }
        .onChange(of: session.ldifText) { _, _ in reparse(immediately: false) }
        .alert(pendingRun.map { "Executar \($0.scope)?" } ?? "", isPresented: Binding(get: { pendingRun != nil },
                                                                                       set: { if !$0 { pendingRun = nil } })) {
            if let p = pendingRun {
                Button("Executar", role: p.records.contains { LDIFExecutor.operation($0.record) == "delete" } ? .destructive : nil) {
                    let records = p.records
                    Task { await session.runLDIF(records, continueOnError: continueOnError) }
                }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(pendingRun.map(summary) ?? "")
        }
    }

    // MARK: Barra

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button { open() } label: { Label("Abrir…", systemImage: "folder") }
            Button { save(as: session.ldifFileURL == nil) } label: { Label("Salvar", systemImage: "square.and.arrow.down") }
                .keyboardShortcut("s")
                .disabled(session.ldifText.isEmpty)
            Menu {
                Button("Salvar como…") { save(as: true) }
                Divider()
                Button("Limpar editor") { session.openInLDIFEditor("", append: false) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuIndicator(.hidden).fixedSize()
                .help("Mais opções de arquivo")
            Divider().frame(height: 18)
            Menu {
                let dn = session.selectedDN ?? session.roots.first { !$0.isRootDSE }?.dn ?? "dc=exemplo,dc=com"
                Button("Nova entrada (add)") { insert(LDIFTemplates.add(parent: dn)) }
                Button("Modificar (modify)") { insert(LDIFTemplates.modify(dn: dn)) }
                Button("Renomear (modrdn)") { insert(LDIFTemplates.modrdn(dn: dn)) }
                Button("Excluir (delete)") { insert(LDIFTemplates.delete(dn: dn)) }
                Divider()
                Button("Entrada selecionada") { Task { await insertSelected(scope: .base) } }.disabled(session.selectedDN == nil)
                Button("Subárvore selecionada") { Task { await insertSelected(scope: .subtree) } }.disabled(session.selectedDN == nil)
                Button("Resultados da busca") { insert(LDIF.export(session.searchResults, includeVersion: false)) }
                    .disabled(session.searchResults.isEmpty)
            } label: { Label("Inserir", systemImage: "text.badge.plus") }
                .fixedSize()
                .help("Modelos e entradas do diretório (inseridos no fim do texto)")
            Spacer()
            Toggle("Continuar após erro", isOn: $continueOnError).toggleStyle(.checkbox).fixedSize()
                .help("Continua executando os registros seguintes quando um falhar")
            if session.ldifRunning { ProgressView().controlSize(.small) }
            Menu {
                Button("Executar registro atual") { ask("o registro atual", currentRecord.map { [$0] } ?? []) }
                    .disabled(currentRecord == nil)
                Button("Executar seleção (\(selectedRecords.count))") { ask("a seleção", selectedRecords) }
                    .disabled(!selection.hasSelection || selectedRecords.isEmpty)
            } label: {
                Label("Executar tudo", systemImage: "play.fill")
            } primaryAction: {
                ask("todos os registros", doc.records)
            }
            .fixedSize()
            .disabled(doc.records.isEmpty || session.ldifRunning)
            .help(doc.errors.isEmpty ? "Executar no servidor (registro atual: ⌘↩)" : "Corrija os erros de sintaxe antes de executar")
            Button("") { ask("o registro atual", currentRecord.map { [$0] } ?? []) }
                .keyboardShortcut(.return, modifiers: [.command])
                .frame(width: 0).opacity(0).accessibilityHidden(true)
                .disabled(currentRecord == nil)
        }
        .labelStyle(.titleAndIcon)
        .padding(8)
    }

    // MARK: Painel lateral

    private var sidePanel: some View {
        List {
            if !doc.errors.isEmpty {
                Section("Erros (\(doc.errors.count))") {
                    ForEach(Array(doc.errors.enumerated()), id: \.offset) { _, e in
                        Button { goTo = .init(line: e.line) } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Linha \(e.line)").font(.caption.bold())
                                    Text(e.message).font(.caption).fixedSize(horizontal: false, vertical: true)
                                }
                            } icon: { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red) }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !session.ldifResults.isEmpty {
                Section("Última execução") {
                    let ok = session.ldifResults.filter(\.result.ok).count
                    Text("\(ok) ok · \(session.ldifResults.count - ok) falha(s)").font(.caption).foregroundStyle(.secondary)
                    ForEach(session.ldifResults) { r in
                        Button { goTo = .init(line: r.lines.lowerBound) } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(r.result.operation) · \(DN.rdn(r.result.dn))").font(.caption).lineLimit(1)
                                    if let e = r.result.error {
                                        Text(e).font(.caption2).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            } icon: {
                                Image(systemName: r.result.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(r.result.ok ? .green : .red)
                            }
                        }
                        .buttonStyle(.plain)
                        .help(r.result.dn)
                    }
                }
            }
            Section("Registros (\(doc.records.count))") {
                if doc.records.isEmpty {
                    Text("Escreva ou abra um LDIF. Use Inserir para modelos e entradas do diretório.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(doc.records.enumerated()), id: \.offset) { _, r in
                    Button { goTo = .init(line: r.lines.lowerBound) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: icon(r.record)).foregroundStyle(color(r.record)).frame(width: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(DN.rdn(r.record.dn).isEmpty ? "(DN vazio)" : DN.rdn(r.record.dn)).font(.caption).lineLimit(1)
                                Text("\(LDIFExecutor.operation(r.record)) · linha \(r.lines.lowerBound)")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if r.lines.contains(selection.line) {
                                Image(systemName: "text.cursor").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(r.record.dn)
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var statusBar: some View {
        HStack(spacing: 14) {
            Text(session.ldifFileURL?.lastPathComponent ?? "Sem título").font(.caption.bold())
            if session.ldifDirty { Text("editado").font(.caption).foregroundStyle(.orange) }
            Text("\(doc.records.count) registro(s)").font(.caption)
            if !doc.errors.isEmpty { Text("\(doc.errors.count) erro(s)").font(.caption).foregroundStyle(.red) }
            Spacer()
            Text("Linha \(selection.line), coluna \(selection.column)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
    }

    // MARK: Lógica

    private func reparse(immediately: Bool) {
        parseTask?.cancel()
        let text = session.ldifText
        parseTask = Task {
            if !immediately { try? await Task.sleep(nanoseconds: 250_000_000) }
            guard !Task.isCancelled else { return }
            let parsed = await Task.detached { LDIF.parseDocument(text) }.value
            guard !Task.isCancelled else { return }
            doc = parsed
        }
    }

    private func ask(_ scope: String, _ records: [LDIF.LocatedRecord]) {
        guard !records.isEmpty else { return }
        if !doc.errors.isEmpty, scope == "todos os registros" {
            session.errorMessage = "O LDIF tem \(doc.errors.count) erro(s) de sintaxe. Corrija-os ou execute só o registro atual/seleção."
            return
        }
        pendingRun = PendingRun(scope: scope, records: records)
    }

    private func summary(_ p: PendingRun) -> String {
        let counts = Dictionary(grouping: p.records, by: { LDIFExecutor.operation($0.record) }).mapValues(\.count)
        let parts = ["add", "modify", "modrdn", "delete"].compactMap { op in counts[op].map { "\($0) \(op)" } }
        var text = "\(p.records.count) registro(s) em \(session.config.name): " + parts.joined(separator: ", ") + "."
        if (counts["delete"] ?? 0) > 0 { text += "\n\nExclusões não podem ser desfeitas." }
        text += continueOnError ? "\n\nErros não interrompem a execução." : "\n\nA execução para no primeiro erro."
        return text
    }

    private func icon(_ r: LDIF.Record) -> String {
        switch r {
        case .content, .add: return "plus.circle"
        case .modify: return "pencil.circle"
        case .modrdn: return "arrow.right.circle"
        case .delete: return "trash.circle"
        }
    }

    private func color(_ r: LDIF.Record) -> Color {
        switch r {
        case .content, .add: return .green
        case .modify: return .blue
        case .modrdn: return .orange
        case .delete: return .red
        }
    }

    private func insert(_ text: String) {
        session.openInLDIFEditor(text, append: true)
        let lines = session.ldifText.components(separatedBy: "\n").count
        goTo = .init(line: max(1, lines - text.components(separatedBy: "\n").count + 1))
    }

    private func insertSelected(scope: LDAPScope) async {
        guard let dn = session.selectedDN, let text = await session.exportLDIF(base: dn, scope: scope) else { return }
        insert(text.replacingOccurrences(of: "version: 1\n\n", with: ""))
    }

    private func open() {
        if session.ldifDirty && !session.ldifText.isEmpty {
            let a = NSAlert()
            a.messageText = "Descartar as alterações do editor?"
            a.addButton(withTitle: "Descartar"); a.addButton(withTitle: "Cancelar")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ldif") ?? .plainText, .plainText]
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            session.openInLDIFEditor(text, append: false)
            session.ldifFileURL = url
            session.ldifSavedText = text
        } catch {
            session.errorMessage = "Não foi possível abrir \(url.lastPathComponent) como UTF-8: \(error.localizedDescription)"
        }
    }

    private func save(as: Bool) {
        var url = session.ldifFileURL
        if `as` || url == nil {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = session.ldifFileURL?.lastPathComponent ?? "alteracoes.ldif"
            panel.allowedContentTypes = [UTType(filenameExtension: "ldif") ?? .plainText]
            guard panel.runModal() == .OK else { return }
            url = panel.url
        }
        guard let url else { return }
        do {
            try session.ldifText.write(to: url, atomically: true, encoding: .utf8)
            session.ldifFileURL = url
            session.ldifSavedText = session.ldifText
        } catch {
            session.report(error)
        }
    }
}
