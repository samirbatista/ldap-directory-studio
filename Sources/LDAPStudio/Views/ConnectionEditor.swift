import LDAPKit
import SwiftUI

struct ConnectionEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @ViewState var config: LDAPConnectionConfig
    @ViewState private var password = ""
    @ViewState private var testing = false
    @ViewState private var testResult: (ok: Bool, message: String)? = nil
    @ViewState private var namingContexts: [String] = []

    init(config: LDAPConnectionConfig) {
        _config = State(initialValue: config)
    }

    private var isNew: Bool { !model.store.connections.contains { $0.id == config.id } }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Geral") {
                    TextField("Nome", text: $config.name)
                }
                Section("Rede") {
                    TextField("Host", text: $config.host, prompt: Text("ldap.exemplo.com"))
                    TextField("Porta", value: $config.port, format: .number.grouping(.never))
                    Picker("Criptografia", selection: $config.encryption) {
                        ForEach(LDAPEncryption.allCases) { Text($0.label).tag($0) }
                    }
                    .onChange(of: config.encryption) { old, new in
                        if config.port == old.defaultPort { config.port = new.defaultPort }
                    }
                    if config.encryption != .none {
                        Toggle("Não validar certificado do servidor (inseguro)", isOn: $config.trustAllCertificates)
                    }
                    Stepper("Timeout: \(config.timeoutSeconds) s", value: $config.timeoutSeconds, in: 1...300)
                }
                Section("Autenticação") {
                    Picker("Método", selection: $config.authMethod) {
                        ForEach(LDAPAuthMethod.allCases) { Text($0.label).tag($0) }
                    }
                    if config.authMethod == .simple {
                        TextField("Bind DN", text: $config.bindDN, prompt: Text("cn=admin,dc=exemplo,dc=com"))
                        SecureField("Senha", text: $password)
                        Toggle("Salvar senha no Keychain", isOn: $config.savePassword)
                    }
                }
                Section("Navegação") {
                    HStack {
                        TextField("Base DN", text: $config.baseDN, prompt: Text("Automático (namingContexts)"))
                        if !namingContexts.isEmpty {
                            Menu("Usar") {
                                ForEach(namingContexts, id: \.self) { nc in Button(nc) { config.baseDN = nc } }
                            }
                            .fixedSize()
                        }
                        Button("Buscar DNs") { Task { await fetchBases() } }
                            .disabled(testing)
                    }
                    TextField("Limite de resultados (0 = sem limite)", value: $config.sizeLimit, format: .number.grouping(.never))
                    TextField("Tamanho da página (0 = sem paginação)", value: $config.pageSize, format: .number.grouping(.never))
                }
                if let r = testResult {
                    Section {
                        Label(r.message, systemImage: r.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(r.ok ? .green : .red)
                            .textSelection(.enabled)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Button("Testar conexão") { Task { await test() } }
                    .disabled(testing || config.host.isEmpty)
                if testing { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Adicionar" : "Salvar") {
                    model.store.upsert(config, password: password.isEmpty ? nil : password)
                    model.selectedConnectionID = config.id
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(config.name.isEmpty || config.host.isEmpty)
            }
            .padding()
        }
        .frame(width: 540, height: 640)
        .onAppear {
            if let saved = model.store.savedPassword(for: config.id) { password = saved }
        }
    }

    private func makeConnection() -> LDAPConnection {
        LDAPConnection(config: config, password: password)
    }

    private func test() async {
        testing = true
        defer { testing = false }
        let c = makeConnection()
        do {
            try await c.connect()
            let dse = try await c.rootDSE()
            namingContexts = dse.strings("namingContexts")
            let vendor = dse.first("vendorName").map { " — \($0) \(dse.first("vendorVersion") ?? "")" } ?? ""
            testResult = (true, "Conexão e autenticação bem-sucedidas\(vendor)")
            await c.disconnect()
        } catch {
            testResult = (false, error.localizedDescription)
        }
    }

    private func fetchBases() async {
        await test()
        if config.baseDN.isEmpty, namingContexts.count == 1 { config.baseDN = namingContexts[0] }
    }
}

struct PasswordPrompt: View {
    let config: LDAPConnectionConfig
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @ViewState private var password = ""
    @ViewState private var remember = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Senha para \(config.name)").font(.headline)
            Text(config.bindDN).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            SecureField("Senha", text: $password)
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
            Toggle("Salvar no Keychain", isOn: $remember)
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Conectar") {
                    if remember {
                        var c = config
                        c.savePassword = true
                        model.store.upsert(c, password: password)
                    }
                    let c = config
                    let pw = password
                    dismiss()
                    model.connect(c, password: pw)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }
}
