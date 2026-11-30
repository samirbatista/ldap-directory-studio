import AppKit
import LDAPKit
import SwiftUI
import UniformTypeIdentifiers

struct LogView: View {
    @Bindable var session: BrowserSession
    @ViewState private var filter = ""

    private var items: [LogEntry] {
        session.log.reversed().filter { filter.isEmpty || $0.kind.rawValue == filter }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Tipo", selection: $filter) {
                    Text("Todos").tag("")
                    ForEach([LogEntry.Kind.modification, .search, .error, .info], id: \.self) { k in
                        Text(k.rawValue).tag(k.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button { save() } label: { Image(systemName: "square.and.arrow.down") }
                    .help("Salvar modificações como LDIF…")
                    .disabled(session.log.isEmpty)
                Button { session.log.removeAll() } label: { Image(systemName: "trash") }
                    .help("Limpar log")
                    .disabled(session.log.isEmpty)
            }
            .padding(10)
            Divider()
            if items.isEmpty {
                ContentUnavailableView("Log vazio", systemImage: "clock")
            } else {
                List(items) { e in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(e.kind.rawValue)
                                .font(.caption.bold())
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Capsule().fill(color(e.kind).opacity(0.2)))
                                .foregroundStyle(color(e.kind))
                            Text(e.date.formatted(date: .omitted, time: .standard)).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(e.text).font(.callout.monospaced()).textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
    }

    private func color(_ k: LogEntry.Kind) -> Color {
        switch k {
        case .modification: return .blue
        case .search: return .purple
        case .error: return .red
        case .info: return .gray
        }
    }

    private func save() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "modificacoes.ldif"
        guard p.runModal() == .OK, let url = p.url else { return }
        let text = "version: 1\n\n" + session.log.filter { $0.kind == .modification }.map {
            "# \($0.date.ISO8601Format())\n\($0.text)\n"
        }.joined(separator: "\n")
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// Ações de importação/exportação com painéis do sistema.
@MainActor
enum LDIFActions {
    static func exportFile(from session: BrowserSession, base: String, scope: LDAPScope) {
        let panel = NSSavePanel()
        let rdn = DN.splitRDN(DN.rdn(base))?.value ?? "export"
        panel.nameFieldStringValue = "\(rdn).ldif"
        panel.allowedContentTypes = [UTType(filenameExtension: "ldif") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            guard let text = await session.exportLDIF(base: base, scope: scope) else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                session.addLog(.info, "Exportado \(scope.label.lowercased()) de \(base) para \(url.path)")
            } catch {
                session.report(error)
            }
        }
    }

    static func importFile(into session: BrowserSession) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ldif") ?? .plainText, .plainText]
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            session.errorMessage = "Não foi possível ler \(url.lastPathComponent) como UTF-8."
            return
        }
        let count = (try? LDIF.parse(text).count) ?? 0
        let alert = NSAlert()
        alert.messageText = "Importar \(count) registro(s) de \(url.lastPathComponent)?"
        alert.informativeText = "As alterações serão aplicadas diretamente em \(session.config.name) (\(session.config.url))."
        alert.addButton(withTitle: "Importar")
        alert.addButton(withTitle: "Cancelar")
        let cont = NSButton(checkboxWithTitle: "Continuar em caso de erro", target: nil, action: nil)
        cont.state = .on
        alert.accessoryView = cont
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            let s = await session.importLDIF(text, continueOnError: cont.state == .on)
            let done = NSAlert()
            done.messageText = "Importação concluída"
            done.informativeText = "\(s.ok) registro(s) aplicados, \(s.failed.count) falha(s)."
                + s.failed.prefix(10).map { "\n• \($0.0): \($0.1)" }.joined()
            done.runModal()
        }
    }
}
