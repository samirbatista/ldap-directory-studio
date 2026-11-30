import AppKit
import LDAPKit
import SwiftUI
import UniformTypeIdentifiers

/// Carrega a identidade TLS de cliente configurada na conexão (fora da main thread).
enum ClientIdentityLoader {
    static func p12Account(_ id: UUID) -> String { id.uuidString + ".p12" }

    static func load(_ config: LDAPConnectionConfig, p12Password: String? = nil) async throws -> TLSClientIdentity? {
        guard config.usesClientCertificate else { return nil }
        switch config.clientCertSource {
        case .none:
            return nil
        case .keychain:
            guard let ref = config.clientCertRef else {
                throw LDAPError(code: -1, message: "Nenhuma identidade do Keychain selecionada para o certificado de cliente")
            }
            return try await Task.detached { try ClientCertificates.identity(persistentRef: ref) }.value
        case .pkcs12:
            let path = (config.clientCertPath as NSString).expandingTildeInPath
            guard !path.isEmpty else {
                throw LDAPError(code: -1, message: "Nenhum arquivo PKCS#12 selecionado para o certificado de cliente")
            }
            let account = p12Account(config.id)
            let password: String
            if let p12Password {
                password = p12Password
            } else {
                switch await Task.detached(operation: { Keychain.read(account: account) }).value {
                case .found(let v):
                    password = v
                case .notFound:
                    throw LDAPError(code: -1, message: "A senha do arquivo PKCS#12 não está salva",
                                    diagnostic: "Edite a conexão e informe a senha do arquivo .p12.")
                case .failed(let st):
                    throw LDAPError(code: -1, message: "O macOS não liberou a senha do arquivo PKCS#12 no Keychain",
                                    diagnostic: Keychain.describe(st))
                }
            }
            return try await Task.detached {
                try ClientCertificates.identity(pkcs12: URL(fileURLWithPath: path), password: password)
            }.value
        }
    }
}

/// Seção "Certificado de cliente" do editor de conexão.
struct ClientCertificateSection: View {
    @Binding var config: LDAPConnectionConfig
    @Binding var p12Password: String

    var body: some View {
        Picker("Certificado de cliente", selection: $config.clientCertSource) {
            ForEach(ClientCertificateSource.allCases) { Text($0.label).tag($0) }
        }
        switch config.clientCertSource {
        case .none:
            EmptyView()
        case .keychain:
            ClientIdentityPicker(selection: $config.clientCertRef, label: $config.clientCertLabel)
        case .pkcs12:
            HStack {
                TextField("Arquivo .p12", text: $config.clientCertPath, prompt: Text("~/certificados/usuario.p12"))
                Button("Escolher…") { choose() }
            }
            SecureField("Senha do arquivo", text: $p12Password)
        }
        if config.clientCertSource != .none && config.encryption == .none {
            Label("O certificado de cliente só é usado com LDAPS ou StartTLS.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .font(.callout)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "p12"), UTType(filenameExtension: "pfx"), .pkcs12]
            .compactMap { $0 }
        panel.allowsOtherFileTypes = true
        if panel.runModal() == .OK, let url = panel.url {
            config.clientCertPath = url.path
            if config.clientCertLabel.isEmpty { config.clientCertLabel = url.deletingPathExtension().lastPathComponent }
        }
    }
}

/// Lista as identidades (certificado + chave privada) do Keychain, incluindo cartões inteligentes.
struct ClientIdentityPicker: View {
    @Binding var selection: Data?
    @Binding var label: String
    @ViewState private var identities: [ClientIdentityInfo] = []
    @ViewState private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("Identidade", selection: $selection) {
                    Text(loading ? "Carregando…" : (identities.isEmpty ? "Nenhuma identidade encontrada" : "Selecione…"))
                        .tag(Data?.none)
                    ForEach(identities) { i in
                        Text(i.subject + (i.issuer.isEmpty ? "" : " — \(i.issuer)") + (i.isExpired ? " (expirado)" : ""))
                            .tag(Optional(i.persistentRef))
                    }
                    // Mantém a seleção salva visível mesmo se não estiver mais na lista.
                    if let s = selection, !identities.contains(where: { $0.persistentRef == s }) {
                        Text(label.isEmpty ? "Identidade salva (não encontrada)" : "\(label) (não encontrada)").tag(Optional(s))
                    }
                }
                Button { Task { await reload() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Recarregar identidades do Keychain")
            }
            if let s = selection, let i = identities.first(where: { $0.persistentRef == s }) {
                HStack(spacing: 6) {
                    Image(systemName: i.isExpired ? "exclamationmark.triangle.fill" : "checkmark.seal")
                        .foregroundStyle(i.isExpired ? .red : .green)
                    Text(i.notAfter.map { "Válido até \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Para usar um certificado novo, importe-o no app Acesso às Chaves ou escolha \"Arquivo PKCS#12\".")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task { await reload() }
        .onChange(of: selection) { _, new in
            if let new, let i = identities.first(where: { $0.persistentRef == new }) { label = i.subject }
        }
    }

    private func reload() async {
        loading = true
        identities = await Task.detached { ClientCertificates.keychainIdentities() }.value
        loading = false
    }
}
