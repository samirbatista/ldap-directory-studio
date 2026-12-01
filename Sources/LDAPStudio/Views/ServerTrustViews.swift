import AppKit
import LDAPKit
import SwiftUI
import UniformTypeIdentifiers

/// Seção "Validação do servidor" do editor de conexão.
struct ServerTrustSection: View {
    @Binding var config: LDAPConnectionConfig
    @ViewState private var fetched: [CertificateInfo]? = nil
    @ViewState private var fetching = false
    @ViewState private var error: String? = nil

    private var cas: [CertificateInfo] {
        ((try? ServerTrust.certificates(fromPEM: config.serverCAPEM)) ?? []).map(ServerTrust.info)
    }

    var body: some View {
        Picker("Validação do servidor", selection: mode) {
            ForEach(ServerTrustMode.allCases) { Text($0.label).tag($0) }
        }
        switch config.serverTrustMode {
        case .system:
            Text("O certificado precisa ser de uma CA confiável no macOS (Acesso às Chaves) e conter o nome do host.")
                .font(.caption).foregroundStyle(.secondary)
        case .none:
            Label("A identidade do servidor não é verificada: a senha pode ser interceptada.", systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange)
        case .customCA:
            if cas.isEmpty {
                Text("Nenhuma CA definida.").foregroundStyle(.secondary)
            }
            ForEach(cas) { c in
                HStack(alignment: .top) {
                    Image(systemName: c.isExpired ? "exclamationmark.triangle.fill" : "checkmark.seal")
                        .foregroundStyle(c.isExpired ? .red : .green)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.subject)
                        Text("Emitido por \(c.issuer)\(c.notAfter.map { " · válido até \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "")")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("SHA-256 \(c.sha256.prefix(23))…").font(.caption2.monospaced()).foregroundStyle(.secondary)
                            .textSelection(.enabled).help(c.sha256)
                    }
                    Spacer()
                    Button { remove(c) } label: { Label("Remover CA", systemImage: "minus.circle").labelStyle(.iconOnly).iconHitArea() }
                        .buttonStyle(.borderless)
                }
            }
            HStack {
                Button("Importar arquivo…") { importFile() }
                Button("Obter do servidor…") { Task { await fetch() } }.disabled(fetching || config.host.isEmpty)
                if fetching { ProgressView().controlSize(.small) }
            }
            .sheet(isPresented: Binding(get: { fetched != nil }, set: { if !$0 { fetched = nil } })) {
                ServerChainSheet(chain: fetched ?? []) { add([$0]) }
            }
            Toggle("Confiar apenas nesta(s) CA(s) (ignorar as do macOS)", isOn: $config.serverCAOnly)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }

    private var mode: Binding<ServerTrustMode> {
        Binding(get: { config.serverTrustMode }, set: { config.serverTrustMode = $0 })
    }

    private func add(_ infos: [CertificateInfo]) {
        let existing = Set(cas.map(\.sha256))
        let new = infos.filter { !existing.contains($0.sha256) }
        config.serverCAPEM = (cas + new).map(\.pem).joined()
        error = nil
    }

    private func remove(_ c: CertificateInfo) {
        let rest = cas.filter { $0.sha256 != c.sha256 }
        config.serverCAPEM = rest.map(\.pem).joined()
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["pem", "crt", "cer", "der"].compactMap { UTType(filenameExtension: $0) } + [.x509Certificate]
        panel.allowsOtherFileTypes = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        do {
            var infos: [CertificateInfo] = []
            for url in panel.urls {
                infos += try ServerTrust.certificates(from: Data(contentsOf: url)).map(ServerTrust.info)
            }
            add(infos)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func fetch() async {
        fetching = true
        defer { fetching = false }
        do {
            fetched = try await LDAPConnection.fetchServerCertificates(config: config)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Mostra a cadeia apresentada pelo servidor e deixa escolher em qual certificado confiar.
struct ServerChainSheet: View {
    let chain: [CertificateInfo]
    let trust: (CertificateInfo) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Certificados apresentados pelo servidor", systemImage: "lock.doc").font(.headline)
            Text("Confira a impressão digital com o administrador do servidor antes de confiar. O normal é confiar na CA raiz (último da cadeia).")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(chain.enumerated()), id: \.element.id) { i, c in
                        HStack(alignment: .top) {
                            Image(systemName: c.isSelfSigned ? "building.columns" : (i == 0 ? "server.rack" : "arrow.turn.down.right"))
                                .foregroundStyle(.tint).frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.subject).fontWeight(.medium)
                                Text((i == 0 ? "Servidor" : c.isSelfSigned ? "CA raiz" : "CA intermediária") + " · emitido por \(c.issuer)"
                                     + (c.notAfter.map { " · válido até \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""))
                                    .font(.caption).foregroundStyle(.secondary)
                                Text("SHA-256 \(c.sha256)").font(.caption2.monospaced()).textSelection(.enabled)
                            }
                            Spacer()
                            Button(c.isSelfSigned ? "Confiar nesta CA" : "Confiar") { trust(c); dismiss() }
                                .buttonStyle(.bordered)
                        }
                        .padding(10)
                        if i < chain.count - 1 { Divider() }
                    }
                }
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            .frame(height: 240)
            HStack { Spacer(); Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(20)
        .frame(width: 620)
    }
}
