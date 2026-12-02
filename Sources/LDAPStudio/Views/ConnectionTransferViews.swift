import AppKit
import LDAPKit
import SwiftUI
import UniformTypeIdentifiers

/// Conexões lidas de um arquivo, aguardando confirmação.
struct ConnectionImportRequest: Identifiable {
    let id = UUID()
    var source: String
    var items: [ConnectionTransfer.Imported]
}

@MainActor
enum ConnectionFiles {
    /// Abre o painel, lê o arquivo (JSON, XML ou .zip) e prepara a importação.
    static func chooseAndRead(model: AppModel) {
        let panel = NSOpenPanel()
        panel.title = "Importar conexões"
        panel.message = "Arquivo exportado pelo LDAP Directory Studio (.json) ou connections.xml / exportação do Apache Directory Studio"
        panel.allowedContentTypes = [.json, .xml, .zip, .data]
        panel.allowsOtherFileTypes = true
        if FileManager.default.fileExists(atPath: ConnectionTransfer.apacheDSDefaultFile.path) {
            panel.directoryURL = ConnectionTransfer.apacheDSDefaultFile.deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        read(url, model: model)
    }

    static func read(_ url: URL, model: AppModel) {
        do {
            let data = try Data(contentsOf: url)
            let items: [ConnectionTransfer.Imported]
            if ConnectionTransfer.kind(of: data) == .zip {
                items = try readZip(url)
            } else {
                items = try ConnectionTransfer.read(data)
            }
            model.connectionImport = ConnectionImportRequest(source: url.lastPathComponent, items: items)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Não foi possível importar \(url.lastPathComponent)"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    /// Exportações em .zip: procura dentro um arquivo de conexões que o app entenda.
    static func readZip(_ url: URL) throws -> [ConnectionTransfer.Imported] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", url.path, dir.path]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ConnectionTransfer.TransferError.invalidFile("não foi possível abrir o .zip") }
        let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { !$0.hasDirectoryPath }
        for f in files.sorted(by: { $0.lastPathComponent.contains("connections") && !$1.lastPathComponent.contains("connections") }) {
            if let d = try? Data(contentsOf: f), let r = try? ConnectionTransfer.read(d), !r.isEmpty { return r }
        }
        throw ConnectionTransfer.TransferError.unknownFormat
    }
}

/// Confirmação da importação.
struct ImportConnectionsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: ConnectionImportRequest

    @ViewState private var selected = Set<UUID>()
    @ViewState private var savePasswords = true
    @ViewState private var imported: Int? = nil
    /// Conexões já existentes, calculadas ao abrir (para a lista não mudar depois de importar).
    @ViewState private var duplicates: [UUID: String] = [:]

    private func duplicate(_ c: LDAPConnectionConfig) -> String? { duplicates[c.id] }

    private var hasPasswords: Bool { request.items.contains { $0.password != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Importar conexões", systemImage: "square.and.arrow.down").font(.headline)
            Text("\(request.items.count) conexão(ões) em \(request.source)").font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(request.items) { item in
                        row(item)
                        Divider()
                    }
                }
            }
            .frame(height: min(CGFloat(request.items.count) * 58 + 10, 320))
            .background(.background, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))

            if hasPasswords {
                Toggle("Salvar no Keychain as senhas que vieram no arquivo", isOn: $savePasswords)
                Text("O Apache Directory Studio pode gravar senhas em texto claro no arquivo; depois de importar, considere apagá-lo.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Senhas não vêm no arquivo: o app pede a senha na primeira conexão.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let imported {
                Label("\(imported) conexão(ões) importada(s).", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
            HStack {
                Button(selected.count == request.items.count ? "Desmarcar todas" : "Marcar todas") {
                    selected = selected.count == request.items.count ? [] : Set(request.items.map(\.id))
                }
                .disabled(imported != nil)
                Spacer()
                if imported != nil {
                    Button("Fechar") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Importar \(selected.count)") { perform() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(selected.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 580)
        .onAppear {
            for item in request.items {
                if let d = model.store.connections.first(where: { ConnectionTransfer.sameConnection($0, item.config) }) {
                    duplicates[item.id] = d.name
                }
            }
            // Já existentes começam desmarcadas.
            selected = Set(request.items.filter { duplicates[$0.id] == nil }.map(\.id))
        }
    }

    private func row(_ item: ConnectionTransfer.Imported) -> some View {
        let c = item.config
        let dup = duplicate(c)
        return HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { selected.contains(item.id) },
                                     set: { if $0 { selected.insert(item.id) } else { selected.remove(item.id) } }))
                .labelsHidden()
                .toggleStyle(.checkbox)
                .disabled(imported != nil)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(c.name).font(.body.weight(.medium))
                    if let dup {
                        Text("já existe: \(dup)").font(.caption)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.orange.opacity(0.15), in: Capsule()).foregroundStyle(.orange)
                    }
                    if item.password != nil {
                        Image(systemName: "key.fill").font(.caption).foregroundStyle(.secondary).help("O arquivo traz a senha")
                    }
                }
                Text("\(c.url) — \(c.identityDescription)").font(.caption.monospaced()).foregroundStyle(.secondary)
                ForEach(item.warnings, id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }

    private func perform() {
        var n = 0
        let existingIDs = Set(model.store.connections.map(\.id))
        for item in request.items where selected.contains(item.id) {
            var c = item.config
            if existingIDs.contains(c.id) { c.id = UUID() }   // não sobrescreve uma conexão existente
            if c.authMethod == .simple && c.bindDN.isEmpty { c.authMethod = .anonymous }
            let pw = savePasswords ? item.password : nil
            if item.password != nil && !savePasswords { c.savePassword = false }
            model.store.upsert(c, password: pw)
            n += 1
        }
        imported = n
        if let first = request.items.first(where: { selected.contains($0.id) }),
           let c = model.store.connections.last(where: { $0.name == first.config.name }) {
            model.selectedConnectionID = c.id
        }
    }
}

/// Escolha das conexões e do formato para exportar.
struct ExportConnectionsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @ViewState private var selected = Set<UUID>()
    @ViewState private var format = ConnectionTransfer.Format.native
    @ViewState private var result: (path: String, warnings: [String])? = nil
    @ViewState private var error: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Exportar conexões", systemImage: "square.and.arrow.up").font(.headline)
            Picker("Formato", selection: $format) {
                ForEach(ConnectionTransfer.Format.allCases) { Text($0.label).tag($0) }
            }
            .disabled(result != nil)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.store.connections) { c in
                        Toggle(isOn: Binding(get: { selected.contains(c.id) },
                                             set: { if $0 { selected.insert(c.id) } else { selected.remove(c.id) } })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(c.name)
                                Text("\(c.url) — \(c.identityDescription)").font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .disabled(result != nil)
                        Divider()
                    }
                }
            }
            .frame(height: min(CGFloat(model.store.connections.count) * 46 + 10, 300))
            .background(.background, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))

            Text(format == .native
                 ? "Senhas e a referência ao certificado no Keychain não são exportadas. CAs específicas, SASL, Kerberos e demais opções vão no arquivo."
                 : "Formato lido pelo Apache Directory Studio (substitua o connections.xml dele com o programa fechado, ou mescle as entradas). Senhas não são exportadas; SASL PLAIN/NTLM/GSS-SPNEGO/EXTERNAL, certificados de cliente e CAs específicas não existem nesse formato.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            if let result {
                Label("Exportado em \(result.path)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    .textSelection(.enabled)
                ForEach(result.warnings, id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }

            HStack {
                Button(selected.count == model.store.connections.count ? "Desmarcar todas" : "Marcar todas") {
                    selected = selected.count == model.store.connections.count ? [] : Set(model.store.connections.map(\.id))
                }
                .disabled(result != nil)
                Spacer()
                if result != nil {
                    Button("Fechar") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Exportar \(selected.count)…") { export() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(selected.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { selected = Set(model.store.connections.map(\.id)) }
    }

    private func export() {
        let configs = model.store.connections.filter { selected.contains($0.id) }
        let panel = NSSavePanel()
        panel.title = "Exportar conexões"
        panel.nameFieldStringValue = format == .native ? "conexoes-ldap.json" : "connections.xml"
        panel.allowedContentTypes = [format == .native ? .json : .xml]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var warnings: [String] = []
            let data: Data
            if format == .native {
                data = try ConnectionTransfer.writeNative(configs)
            } else {
                (data, warnings) = ConnectionTransfer.writeApacheDS(configs)
            }
            try data.write(to: url, options: .atomic)
            result = (url.path, warnings)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
