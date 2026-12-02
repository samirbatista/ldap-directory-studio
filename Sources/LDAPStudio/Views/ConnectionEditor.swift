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
    @ViewState private var serverMechanisms: [String] = []
    @ViewState private var showTicketSheet = false
    @ViewState private var p12Password = ""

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
                        ServerTrustSection(config: $config)
                    }
                    if config.encryption != .none || config.clientCertSource != .none {
                        ClientCertificateSection(config: $config, p12Password: $p12Password)
                    }
                    Stepper("Timeout: \(config.timeoutSeconds) s", value: $config.timeoutSeconds, in: 1...300)
                }
                Section("Autenticação") {
                    Picker("Método", selection: $config.authMethod) {
                        ForEach(LDAPAuthMethod.allCases) { Text($0.label).tag($0) }
                    }
                    if config.authMethod == .simple {
                        TextField("Bind DN", text: $config.bindDN, prompt: Text("cn=admin,dc=exemplo,dc=com · AD: usuario@dominio ou DOMINIO\\usuario"))
                        SecureField("Senha", text: $password)
                        Toggle("Salvar senha no Keychain", isOn: $config.savePassword)
                    }
                    if config.authMethod == .sasl {
                        HStack {
                            TextField("Mecanismo", text: $config.saslMechanism)
                            Menu {
                                ForEach(SASLMechanism.allCases) { m in
                                    Button(m.label + (serverMechanisms.contains(m.rawValue) ? "  ✓ servidor" : "")) {
                                        config.saslMechanism = m.rawValue
                                    }
                                }
                                let others = serverMechanisms.filter { SASLMechanism(rawValue: $0) == nil }
                                if !others.isEmpty {
                                    Section("Outros anunciados pelo servidor") {
                                        ForEach(others, id: \.self) { m in Button(m) { config.saslMechanism = m } }
                                    }
                                }
                            } label: { Image(systemName: "chevron.down") }
                                .menuIndicator(.hidden)
                                .fixedSize()
                        }
                        if config.isExternal {
                            Label("Autentica pelo certificado de cliente TLS (seção Rede). Use LDAPS ou StartTLS.",
                                  systemImage: "person.text.rectangle")
                                .font(.callout)
                                .foregroundStyle(config.clientCertSource == .none || config.encryption == .none ? .orange : .secondary)
                        } else if config.usesKerberos {
                            TextField("Principal Kerberos", text: $config.kerberosPrincipal, prompt: Text("joao@EXEMPLO.COM (opcional)"))
                            KerberosTicketsRow(principal: config.kerberosPrincipal) { showTicketSheet = true }
                        } else {
                            TextField("Usuário (authcid)", text: $config.saslUser, prompt: Text("joao"))
                            SecureField("Senha", text: $password)
                            Toggle("Salvar senha no Keychain", isOn: $config.savePassword)
                            if config.mechanism?.usesRealm ?? true {
                                TextField("Realm / domínio", text: $config.saslRealm, prompt: Text("EXEMPLO.COM (opcional)"))
                            }
                        }
                        DisclosureGroup("Opções SASL avançadas") {
                            TextField("Identidade de autorização (authzid)", text: $config.saslAuthzID,
                                      prompt: Text("dn:uid=outro,… (opcional)"))
                            TextField("Propriedades de segurança", text: $config.saslSecProps,
                                      prompt: Text("ex.: minssf=56 ou none"))
                            Toggle("Não canonicalizar o host (usar o nome digitado no SPN)", isOn: $config.saslNoCanonicalize)
                        }
                        if config.mechanism == .plain && config.encryption == .none {
                            Label("PLAIN envia a senha em texto claro: use LDAPS ou StartTLS.", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                                .font(.callout)
                        }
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
                Section("Referrals") {
                    Picker("Ao encontrar referrals", selection: $config.referralHandling) {
                        ForEach(ReferralHandling.allCases) { Text($0.label).tag($0) }
                    }
                    if config.referralHandling == .follow {
                        Text("As buscas continuam nos servidores indicados, com as mesmas credenciais desta conexão (até 3 saltos). Use só com servidores confiáveis.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Toggle("Mostrar objetos de referral como entradas (ManageDsaIT)", isOn: $config.manageDsaIT)
                    if config.manageDsaIT {
                        Text("Os objetos de referral aparecem na árvore como entradas comuns, para ver e editar o atributo ref; o servidor não desvia mais as operações.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)

            if let r = testResult {
                Divider()
                ScrollView {
                    Label(r.message, systemImage: r.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(r.ok ? .green : .red)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 64)
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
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
                    model.store.setPKCS12Password(config.clientCertSource == .pkcs12 && !p12Password.isEmpty ? p12Password : nil,
                                                  for: config.id, keep: config.clientCertSource == .pkcs12)
                    model.selectedConnectionID = config.id
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(config.name.isEmpty || config.host.isEmpty)
            }
            .padding()
        }
        .frame(width: 560, height: 560)
        .sheet(isPresented: $showTicketSheet) {
            KerberosTicketSheet(principal: config.kerberosPrincipal) { p in
                if config.kerberosPrincipal.isEmpty { config.kerberosPrincipal = p }
            }
        }
        .task {
            if config.needsPassword, let saved = await model.store.savedPasswordAsync(for: config.id) {
                if password.isEmpty { password = saved }
            }
            if config.clientCertSource == .pkcs12 {
                let account = ClientIdentityLoader.p12Account(config.id)
                if let saved = await Task.detached(operation: { Keychain.get(account: account) }).value, p12Password.isEmpty {
                    p12Password = saved
                }
            }
        }
    }

    private func makeConnection() async throws -> LDAPConnection {
        let identity = try await ClientIdentityLoader.load(config, p12Password: p12Password.isEmpty ? nil : p12Password)
        return LDAPConnection(config: config, password: password, clientIdentity: identity)
    }

    private func test() async {
        testing = true
        defer { testing = false }
        do {
            let c = try await makeConnection()
            try await c.connect()
            let dse = try await c.rootDSE()
            namingContexts = ActiveDirectory.orderedBases(dse)
            serverMechanisms = dse.strings("supportedSASLMechanisms")
            var vendor = dse.first("vendorName").map { " — \($0) \(dse.first("vendorVersion") ?? "")" } ?? ""
            if ActiveDirectory.isActiveDirectory(dse) {
                let i = ActiveDirectory.info(dse)
                vendor = " — Active Directory" + (i.dnsHostName.map { " (\($0))" } ?? "")
                    + (i.domainFunctionality.map { ", nível do domínio \($0)" } ?? "")
            }
            let who = await c.whoAmI().map { $0.isEmpty ? "\nAutenticado como: anônimo" : "\nAutenticado como: \($0)" } ?? ""
            let cert = c.clientCertificatePresented ? "\nCertificado de cliente apresentado no TLS" : ""
            testResult = (true, "Conexão e autenticação bem-sucedidas\(vendor)\(who)\(cert)")
            await c.disconnect()
        } catch {
            testResult = (false, error.localizedDescription)
            // Mesmo com falha no bind, tenta listar os mecanismos SASL anonimamente.
            var anon = config
            anon.authMethod = .anonymous
            let probe = LDAPConnection(config: anon, password: "")
            if (try? await probe.connect()) != nil, let dse = try? await probe.rootDSE() {
                serverMechanisms = dse.strings("supportedSASLMechanisms")
                await probe.disconnect()
            }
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
            Text(config.identityDescription).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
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
