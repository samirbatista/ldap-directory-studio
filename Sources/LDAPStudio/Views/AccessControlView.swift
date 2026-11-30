import AppKit
import LDAPKit
import SwiftUI

/// Aba "Acesso": editor de ACI conforme o servidor.
struct AccessControlView: View {
    @Bindable var session: BrowserSession

    enum Flavor { case openLDAP, ds, unsupported }

    private var flavor: Flavor {
        if session.configContext != nil { return .openLDAP }
        if session.schema.attributeType("aci") != nil { return .ds }
        let vendor = (session.rootDSE?.first("vendorName") ?? "").lowercased()
        if vendor.contains("389") || vendor.contains("sun") || vendor.contains("oracle") || vendor.contains("netscape") { return .ds }
        return .unsupported
    }

    var body: some View {
        switch flavor {
        case .openLDAP: OpenLDAPAccessEditor(session: session)
        case .ds: DSACIEditor(session: session)
        case .unsupported:
            ContentUnavailableView {
                Label("Editor de ACI indisponível para este servidor", systemImage: "lock.shield")
            } description: {
                Text("Suportados: OpenLDAP com configuração dinâmica (conecte ao cn=config) e servidores com o atributo aci (389-DS, Red Hat DS, Oracle DSEE).")
            }
        }
    }
}

// MARK: - OpenLDAP (olcAccess)

struct OpenLDAPAccessEditor: View {
    @Bindable var session: BrowserSession
    @ViewState private var databases: [AccessDatabase] = []
    @ViewState private var databaseDN = ""
    @ViewState private var rules: [AccessRule] = []
    @ViewState private var selection: AccessRule.ID? = nil
    @ViewState private var loading = false
    @ViewState private var loadError: String? = nil
    @ViewState private var confirmSave = false
    @ViewState private var showLDIF = false

    private var database: AccessDatabase? { databases.first { $0.dn == databaseDN } }
    private var dirty: Bool { rules.map(\.text) != (database?.rules.map(\.text) ?? []) }
    private var frontendRules: [AccessRule] {
        guard let db = database, !db.isFrontend else { return [] }
        return databases.first { $0.isFrontend }?.rules ?? []
    }
    private var allIssues: [SchemaIssue] { rules.flatMap { OpenLDAPAccess.issues($0) } }
    private var lost: [OpenLDAPAccessSimulator.Capability] {
        guard let db = database, dirty, !db.isConfig, !db.isFrontend else { return [] }
        return OpenLDAPAccessSimulator.lostCapabilities(old: db.rules, new: rules, frontend: frontendRules,
                                                        rootDN: db.rootDN, suffix: db.suffixes.first ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !lost.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(lost, id: \.self) { c in
                        Label("Esta alteração impede \(c.description).", systemImage: "exclamationmark.triangle.fill")
                    }
                }
                .font(.callout).foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.bottom, 6)
            }
            Divider()
            if let loadError {
                ContentUnavailableView {
                    Label("Não foi possível ler o cn=config", systemImage: "lock.trianglebadge.exclamationmark")
                } description: { Text(loadError) } actions: {
                    Button("Tentar novamente") { Task { await load() } }
                }
            } else {
                HSplitView {
                    ruleList.frame(minWidth: 220, idealWidth: 300, maxWidth: 460)
                    detail.frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task { await load() }
        .alert("Gravar regras de acesso?", isPresented: $confirmSave) {
            Button("Gravar", role: .destructive) { Task { await save() } }
            Button("Cancelar", role: .cancel) {}
        } message: { Text(saveWarning) }
        .sheet(isPresented: $showLDIF) {
            LDIFPreviewSheet(title: database?.dn ?? "", text: LDAPConnection.accessChangeLDIF(databaseDN: databaseDN, rules: rules))
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Picker("Banco", selection: $databaseDN) {
                ForEach(databases) { db in Text(db.label).tag(db.dn) }
            }
            .frame(minWidth: 160, maxWidth: 380)
            .layoutPriority(-1)
            .disabled(loading)
            .onChange(of: databaseDN) { _, _ in resetFromDatabase() }
            if loading { ProgressView().controlSize(.small) }
            if let db = database, !db.parseErrors.isEmpty {
                Label("\(db.parseErrors.count) regra(s) não reconhecida(s)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption).help(db.parseErrors.joined(separator: "\n"))
            }
            Spacer()
            if dirty {
                Image(systemName: "circle.fill").font(.caption2).foregroundStyle(.orange).help("Alterações não gravadas")
            }
            Button("Ver LDIF") { showLDIF = true }.disabled(!dirty).fixedSize()
            Button("Descartar") { resetFromDatabase() }.disabled(!dirty).fixedSize()
            Button("Gravar…") { confirmSave = true }
                .fixedSize()
                .buttonStyle(.borderedProminent)
                .disabled(!dirty || allIssues.contains { $0.severity == .error } || database?.parseErrors.isEmpty == false)
                .help(database?.parseErrors.isEmpty == false ? "Há regras que o editor não reconhece; grave pelo LDIF para não perdê-las." : "")
        }
        .padding(10)
    }

    private var ruleList: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(Array(rules.enumerated()), id: \.element.id) { i, rule in
                    HStack(alignment: .top, spacing: 6) {
                        Text("{\(i)}").font(.caption.monospaced()).foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
                        Text(rule.text).font(.caption.monospaced()).lineLimit(3)
                        Spacer(minLength: 0)
                        if OpenLDAPAccess.issues(rule).contains(where: { $0.severity == .error }) {
                            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                        } else if !OpenLDAPAccess.issues(rule).isEmpty {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    }
                    .tag(rule.id)
                }
                .onMove { rules.move(fromOffsets: $0, toOffset: $1) }
            }
            Divider()
            HStack(spacing: 4) {
                Button { addRule() } label: { Label("Nova regra", systemImage: "plus").labelStyle(.iconOnly).iconHitArea() }.help("Nova regra")
                Button { duplicate() } label: { Label("Duplicar regra", systemImage: "plus.square.on.square").labelStyle(.iconOnly).iconHitArea() }.help("Duplicar").disabled(selection == nil)
                Button { removeSelected() } label: { Label("Remover regra", systemImage: "minus").labelStyle(.iconOnly).iconHitArea() }.help("Remover").disabled(selection == nil)
                Spacer()
                Button { move(-1) } label: { Label("Subir regra", systemImage: "arrow.up").labelStyle(.iconOnly).iconHitArea() }.help("Subir (avaliada antes)").disabled(!canMove(-1))
                Button { move(1) } label: { Label("Descer regra", systemImage: "arrow.down").labelStyle(.iconOnly).iconHitArea() }.help("Descer").disabled(!canMove(1))
            }
            .buttonStyle(.borderless)
            .padding(8)
            Text("A ordem importa: o slapd usa a primeira regra cujo alvo corresponde.")
                .font(.caption2).foregroundStyle(.secondary).padding([.horizontal, .bottom], 8)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let i = rules.firstIndex(where: { $0.id == selection }) {
            VSplitView {
                AccessRuleForm(rule: $rules[i], index: i)
                    .frame(minHeight: 260)
                AccessSimulatorPanel(session: session, rules: rules, frontend: frontendRules, rootDN: database?.rootDN,
                                     defaultTarget: database?.suffixes.first ?? "")
                    .frame(minHeight: 170, idealHeight: 220)
            }
        } else {
            VStack {
                ContentUnavailableView("Selecione uma regra", systemImage: "list.number",
                                       description: Text("Ou use o simulador abaixo para testar o conjunto atual."))
                AccessSimulatorPanel(session: session, rules: rules, frontend: frontendRules, rootDN: database?.rootDN,
                                     defaultTarget: database?.suffixes.first ?? "")
                    .frame(height: 230)
            }
        }
    }

    // MARK: Lógica

    private var saveWarning: String {
        var parts = ["As \(rules.count) regras de \(database?.dn ?? "") serão substituídas e passam a valer imediatamente."]
        if !lost.isEmpty {
            parts.append("Simulação — esta alteração impede: " + lost.map(\.description).joined(separator: "; ") + ".")
        }
        if database?.isConfig == true {
            parts.append("Atenção: este é o banco cn=config. Uma regra errada pode impedir você (e o editor) de alterar a configuração; o rootDN do cn=config e o acesso local via ldapi/EXTERNAL continuam funcionando.")
        }
        if let me = session.authenticatedDN, let db = database {
            let target = db.isConfig ? "cn=config" : (db.suffixes.first ?? "")
            let d = OpenLDAPAccessSimulator.evaluate(rules, frontend: frontendRules, rootDN: db.rootDN,
                                                     request: .init(targetDN: target, attribute: "entry", requesterDN: me))
            if !d.rootDN && !d.allows(db.isConfig ? "manage" : "write") {
                parts.append("Simulação: você (\(me)) ficará com \"\(d.access)\" em \(target.isEmpty ? "(raiz)" : target).")
            }
        }
        return parts.joined(separator: "\n\n")
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            databases = try await session.connection.accessDatabases()
            loadError = nil
            if database == nil {
                databaseDN = databases.first { !$0.isFrontend && !$0.isConfig && !$0.suffixes.isEmpty }?.dn ?? databases.first?.dn ?? ""
            }
            resetFromDatabase()
        } catch {
            loadError = "\(error.localizedDescription)\n\nConecte-se com um usuário que administre o cn=config (ex.: cn=admin,cn=config) e use a base cn=config."
        }
    }

    private func resetFromDatabase() {
        rules = database?.rules ?? []
        selection = rules.first?.id
    }

    private func save() async {
        do {
            try await session.connection.replaceAccessRules(databaseDN: databaseDN, rules: rules)
            session.addLog(.modification, "# Regras de acesso\n" + LDAPConnection.accessChangeLDIF(databaseDN: databaseDN, rules: rules))
            let keep = selection.flatMap { id in rules.firstIndex { $0.id == id } }
            await load()
            if let keep, keep < rules.count { selection = rules[keep].id }
        } catch {
            session.report(error)
        }
    }

    private func addRule() {
        var r = AccessRule()
        if let s = database?.suffixes.first { r.what.dnStyle = .subtree; r.what.dn = s }
        r.clauses = [AccessByClause(who: [AccessWho(kind: .users)], access: "read"),
                     AccessByClause(who: [AccessWho(kind: .anyone)], access: "none")]
        let at = selection.flatMap { id in rules.firstIndex { $0.id == id } }.map { $0 + 1 } ?? rules.count
        rules.insert(r, at: at)
        selection = r.id
    }

    private func duplicate() {
        guard let i = rules.firstIndex(where: { $0.id == selection }) else { return }
        var copy = rules[i]
        copy.id = UUID()
        rules.insert(copy, at: i + 1)
        selection = copy.id
    }

    private func removeSelected() {
        guard let i = rules.firstIndex(where: { $0.id == selection }) else { return }
        rules.remove(at: i)
        selection = rules.isEmpty ? nil : rules[min(i, rules.count - 1)].id
    }

    private func canMove(_ d: Int) -> Bool {
        guard let i = rules.firstIndex(where: { $0.id == selection }) else { return false }
        return rules.indices.contains(i + d)
    }

    private func move(_ d: Int) {
        guard let i = rules.firstIndex(where: { $0.id == selection }), rules.indices.contains(i + d) else { return }
        rules.swapAt(i, i + d)
    }
}

/// Formulário de uma regra olcAccess.
struct AccessRuleForm: View {
    @Binding var rule: AccessRule
    let index: Int

    private static let whoStyles = ["exact", "base", "one", "subtree", "children", "regex"]
    private static let accessChoices = OpenLDAPAccess.levels + ["selfwrite", "=rsc", "=rscx", "=wrscx"]

    var body: some View {
        Form {
            Section("Regra {\(index)}") {
                Text(rule.text).font(.callout.monospaced()).textSelection(.enabled)
                let issues = OpenLDAPAccess.issues(rule)
                ForEach(issues) { i in
                    Label(i.message, systemImage: i.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(i.severity == .error ? .red : .orange).font(.callout)
                }
            }
            Section("Alvo (to)") {
                Picker("Entradas", selection: dnStyle) {
                    Text("Qualquer entrada").tag(AccessDNStyle?.none)
                    ForEach(AccessDNStyle.allCases) { s in Text(s.rawValue).tag(Optional(s)) }
                }
                if let s = rule.what.dnStyle {
                    Text(s.label).font(.caption).foregroundStyle(.secondary)
                    TextField("DN", text: $rule.what.dn, prompt: Text("ou=People,dc=exemplo,dc=com")).font(.body.monospaced())
                }
                TextField("Filtro", text: $rule.what.filter, prompt: Text("opcional, ex.: (objectClass=person)"))
                TextField("Atributos", text: attrs, prompt: Text("opcional, ex.: userPassword,mail — ou entry, children"))
            }
            Section("Quem (by) — avaliado em ordem") {
                ForEach($rule.clauses) { $clause in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("by #\((rule.clauses.firstIndex { $0.id == clause.id } ?? 0) + 1)").font(.caption.bold())
                            Spacer()
                            Button(role: .destructive) { rule.clauses.removeAll { $0.id == clause.id } } label: {
                                Image(systemName: "trash")
                            }.buttonStyle(.borderless).help("Remover cláusula")
                        }
                        ForEach($clause.who) { $who in WhoEditor(who: $who) {
                            clause.who.removeAll { $0.id == who.id }
                        } }
                        Button("+ condição (todas precisam valer)") { clause.who.append(AccessWho(kind: .users)) }
                            .buttonStyle(.link).font(.caption)
                        HStack {
                            Picker("Acesso", selection: $clause.access) {
                                Text("(nenhum)").tag("")
                                ForEach(Self.accessChoices + (Self.accessChoices.contains(clause.access) || clause.access.isEmpty ? [] : [clause.access]), id: \.self) {
                                    Text($0).tag($0)
                                }
                            }
                            Picker("Controle", selection: $clause.control) {
                                Text("padrão (stop)").tag(AccessByClause.Control?.none)
                                ForEach(AccessByClause.Control.allCases) { Text($0.rawValue).tag(Optional($0)) }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                Button("Adicionar cláusula \"by\"") {
                    rule.clauses.append(AccessByClause(who: [AccessWho(kind: .anyone)], access: "none"))
                }
            }
        }
        .formStyle(.grouped)
    }

    private var dnStyle: Binding<AccessDNStyle?> {
        Binding(get: { rule.what.dnStyle }, set: { rule.what.dnStyle = $0 })
    }
    private var attrs: Binding<String> {
        Binding(get: { rule.what.attrs.joined(separator: ",") },
                set: { rule.what.attrs = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } })
    }

    struct WhoEditor: View {
        @Binding var who: AccessWho
        let remove: () -> Void

        var body: some View {
            HStack {
                Picker("", selection: $who.kind) {
                    ForEach(AccessWho.Kind.allCases.filter { $0 != .other || who.kind == .other }) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .frame(width: 200)
                if who.kind == .other {
                    TextField("condição", text: $who.raw).font(.body.monospaced())
                } else if who.kind.takesValue {
                    if [.dn, .realdn, .group].contains(who.kind) {
                        Picker("", selection: $who.style) {
                            Text("exact").tag("")
                            ForEach(AccessRuleForm.whoStyles.filter { $0 != "exact" }, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden().frame(width: 100)
                    }
                    if who.kind == .group {
                        TextField("classe", text: $who.groupObjectClass, prompt: Text("groupOfNames")).frame(width: 110)
                        TextField("atributo", text: $who.groupAttribute, prompt: Text("member")).frame(width: 90)
                    }
                    TextField("valor", text: $who.value).font(.body.monospaced())
                }
                Button(action: remove) { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
            }
        }
    }
}

/// Simula uma requisição contra as regras em edição.
struct AccessSimulatorPanel: View {
    let session: BrowserSession
    let rules: [AccessRule]
    let frontend: [AccessRule]
    let rootDN: String?
    let defaultTarget: String
    @ViewState private var target = ""
    @ViewState private var attribute = "entry"
    @ViewState private var requester = ""
    @ViewState private var anonymous = false

    private var decision: OpenLDAPAccessSimulator.Decision {
        OpenLDAPAccessSimulator.evaluate(rules, frontend: frontend, rootDN: rootDN,
                                         request: .init(targetDN: target, attribute: attribute.isEmpty ? "entry" : attribute,
                                                        requesterDN: anonymous || requester.isEmpty ? nil : requester))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Simulador de acesso", systemImage: "play.circle").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Entrada").foregroundStyle(.secondary)
                    TextField("DN alvo", text: $target).textFieldStyle(.roundedBorder).font(.callout.monospaced())
                }
                GridRow {
                    Text("Atributo").foregroundStyle(.secondary)
                    TextField("entry, cn, userPassword…", text: $attribute).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Quem").foregroundStyle(.secondary)
                    HStack {
                        TextField("DN de quem acessa", text: $requester).textFieldStyle(.roundedBorder).font(.callout.monospaced())
                            .disabled(anonymous)
                        Toggle("Anônimo", isOn: $anonymous).toggleStyle(.checkbox)
                        if let me = session.authenticatedDN {
                            Button("Eu") { requester = me; anonymous = false }.help(me)
                        }
                    }
                }
            }
            let d = decision
            HStack(spacing: 8) {
                Text(d.rootDN ? "manage (rootDN)" : d.access)
                    .font(.title3.monospaced().bold())
                    .foregroundStyle(d.access == "none" ? .red : .green)
                Text(summary(d)).font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(d.steps.enumerated()), id: \.offset) { _, s in
                        Text(s.ruleIndex < 0 ? "• \(s.note)" : "• regra {\(s.ruleIndex)}\(s.clauseIndex.map { " by #\($0 + 1)" } ?? ""): \(s.note)")
                            .font(.caption.monospaced())
                    }
                    ForEach(d.uncertainties, id: \.self) { u in
                        Label(u, systemImage: "questionmark.circle").font(.caption).foregroundStyle(.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Regras do frontend são avaliadas depois das do banco. O simulador não consulta o servidor: grupos, filtros e ssf são indicados acima.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(12)
        .onAppear { if target.isEmpty { target = defaultTarget } }
    }

    private func summary(_ d: OpenLDAPAccessSimulator.Decision) -> String {
        if d.rootDN { return "rootDN do banco: acesso total" }
        let can = ["read", "search", "compare", "auth", "write"].filter { d.allows($0) }
        return can.isEmpty ? "nenhum acesso" : "permite: " + can.joined(separator: ", ")
    }
}

// MARK: - 389-DS / DSEE (aci)

struct DSACIEditor: View {
    @Bindable var session: BrowserSession
    @ViewState private var entryDN = ""
    @ViewState private var acis: [DSACI] = []
    @ViewState private var original: [String] = []
    @ViewState private var unparsed: [String] = []
    @ViewState private var selection: DSACI.ID? = nil
    @ViewState private var loading = false
    @ViewState private var confirmSave = false
    @ViewState private var requester = ""
    @ViewState private var rights: EffectiveRights? = nil
    @ViewState private var rightsError: String? = nil

    private var dirty: Bool { acis.map(\.text) != original }
    private var hasErrors: Bool { acis.contains { DSACIParser.issues($0).contains { $0.severity == .error } } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "doc.text.magnifyingglass").foregroundStyle(.secondary)
                TextField("Entrada com ACIs", text: $entryDN).textFieldStyle(.roundedBorder).font(.callout.monospaced())
                    .onSubmit { Task { await load() } }
                    .frame(minWidth: 160)
                    .layoutPriority(-1)
                Button("Carregar") { Task { await load() } }.fixedSize()
                if let s = session.selectedDN, s != entryDN {
                    Button("Usar selecionada") { entryDN = s; Task { await load() } }.fixedSize()
                }
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                if dirty {
                    Image(systemName: "circle.fill").font(.caption2).foregroundStyle(.orange).help("Alterações não gravadas")
                }
                Button("Descartar") { Task { await load() } }.disabled(!dirty).fixedSize()
                Button("Gravar…") { confirmSave = true }.buttonStyle(.borderedProminent).fixedSize()
                    .disabled(!dirty || hasErrors || !unparsed.isEmpty)
            }
            .padding(10)
            if !unparsed.isEmpty {
                Label("\(unparsed.count) ACI(s) desta entrada não foram reconhecidas; a gravação foi bloqueada para não perdê-las.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                    .help(unparsed.joined(separator: "\n\n"))
            }
            Divider()
            HSplitView {
                VStack(spacing: 0) {
                    List(selection: $selection) {
                        ForEach(acis) { a in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(a.name.isEmpty ? "(sem nome)" : a.name)
                                    if DSACIParser.issues(a).contains(where: { $0.severity == .error }) {
                                        Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                                    }
                                }
                                Text(a.permissions.map { "\($0.allow ? "allow" : "deny") (\($0.rights.joined(separator: ",")))" }.joined(separator: "; "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .tag(a.id)
                        }
                    }
                    Divider()
                    HStack {
                        Button { add() } label: { Label("Nova ACI", systemImage: "plus").labelStyle(.iconOnly).iconHitArea() }.help("Nova ACI")
                        Button { acis.removeAll { $0.id == selection }; selection = acis.first?.id } label: { Label("Remover ACI", systemImage: "minus").labelStyle(.iconOnly).iconHitArea() }
                            .disabled(selection == nil)
                        Spacer()
                    }
                    .buttonStyle(.borderless).padding(8)
                }
                .frame(minWidth: 200, idealWidth: 260, maxWidth: 420)

                VSplitView {
                    if let i = acis.firstIndex(where: { $0.id == selection }) {
                        DSACIForm(aci: $acis[i]).frame(minHeight: 260)
                    } else {
                        ContentUnavailableView("Selecione uma ACI", systemImage: "lock.shield").frame(minHeight: 200)
                    }
                    effectiveRights.frame(minHeight: 160, idealHeight: 220)
                }
                .frame(minWidth: 360, maxWidth: .infinity)
            }
        }
        .task {
            if entryDN.isEmpty { entryDN = session.selectedDN ?? session.roots.first { !$0.isRootDSE }?.dn ?? "" }
            await load()
        }
        .alert("Gravar ACIs?", isPresented: $confirmSave) {
            Button("Gravar", role: .destructive) { Task { await save() } }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("As ACIs de \(entryDN) serão substituídas (\(acis.count) no total) e passam a valer imediatamente. Use \"Direitos efetivos\" para conferir o resultado.")
        }
    }

    private var effectiveRights: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Direitos efetivos (calculados pelo servidor)", systemImage: "checkmark.shield").font(.headline)
            HStack {
                TextField("DN de quem acessa (vazio = anônimo)", text: $requester).textFieldStyle(.roundedBorder).font(.callout.monospaced())
                if let me = session.authenticatedDN { Button("Eu") { requester = me }.help(me) }
                Button("Calcular") { Task { await computeRights() } }
            }
            if let rightsError { Text(rightsError).foregroundStyle(.red).font(.callout) }
            if let r = rights {
                Text("Entrada: \(EffectiveRights.describeEntry(r.entry))").font(.callout)
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(r.attributes.filter { $0.rights.lowercased() != "none" }, id: \.name) { a in
                            HStack {
                                Text(a.name).font(.caption.monospaced()).frame(width: 180, alignment: .leading)
                                Text(EffectiveRights.describeAttribute(a.rights)).font(.caption)
                            }
                        }
                        let none = r.attributes.filter { $0.rights.lowercased() == "none" }.count
                        if none > 0 { Text("\(none) atributo(s) sem acesso").font(.caption).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text("Reflete as ACIs gravadas no servidor (grave antes de conferir alterações).")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(12)
    }

    private func load() async {
        guard !entryDN.isEmpty else { return }
        loading = true
        defer { loading = false }
        do {
            let values = try await session.connection.entry(entryDN, attributes: ["aci"])?.strings("aci") ?? []
            var parsed: [DSACI] = []
            var bad: [String] = []
            for v in values {
                if let a = try? DSACIParser.parse(v) { parsed.append(a) } else { bad.append(v) }
            }
            acis = parsed
            unparsed = bad
            original = parsed.map(\.text)
            selection = acis.first?.id
            rights = nil
        } catch {
            session.report(error)
        }
    }

    private func save() async {
        do {
            try await session.connection.replaceACIs(dn: entryDN, acis: acis)
            session.addLog(.modification, LDIF.changeRecord(dn: entryDN, modifications: [LDAPModification(.replace, "aci", strings: acis.map(\.text))]))
            await load()
        } catch {
            session.report(error)
        }
    }

    private func computeRights() async {
        do {
            rights = try await session.connection.effectiveRights(on: entryDN, for: requester.isEmpty ? nil : requester)
            rightsError = nil
        } catch {
            rights = nil
            rightsError = "\(error.localizedDescription) — o servidor precisa suportar o controle Get Effective Rights e o usuário precisa de permissão para usá-lo (ex.: Directory Manager)."
        }
    }

    private func add() {
        var a = DSACI()
        a.name = "Nova ACI"
        a.targets = [DSACITarget(.targetattr, "*")]
        a.permissions = [DSACIPermission(rights: ["read", "search", "compare"], conditions: [DSBindCondition(.userdn, "=", "ldap:///all")])]
        acis.append(a)
        selection = a.id
    }
}

struct DSACIForm: View {
    @Binding var aci: DSACI
    private static let ops = ["=", "!=", ">=", "<=", ">", "<"]

    var body: some View {
        Form {
            Section("ACI") {
                TextField("Nome", text: $aci.name)
                Text(aci.text).font(.caption.monospaced()).textSelection(.enabled)
                ForEach(DSACIParser.issues(aci)) { i in
                    Label(i.message, systemImage: i.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(i.severity == .error ? .red : .orange).font(.callout)
                }
            }
            Section("Alvos") {
                ForEach($aci.targets) { $t in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Picker("", selection: $t.keyword) {
                                ForEach(DSACITarget.Keyword.allCases) { Text($0.label).tag($0) }
                            }.labelsHidden().fixedSize()
                            Picker("", selection: $t.negated) { Text("=").tag(false); Text("!=").tag(true) }
                                .labelsHidden().fixedSize()
                            Spacer()
                            Button { aci.targets.removeAll { $0.id == t.id } } label: {
                                Label("Remover alvo", systemImage: "minus.circle").labelStyle(.iconOnly)
                            }.buttonStyle(.borderless)
                        }
                        TextField("", text: $t.value, prompt: Text(prompt(t.keyword)), axis: .vertical)
                            .labelsHidden().textFieldStyle(.roundedBorder).font(.callout.monospaced()).lineLimit(1...3)
                    }
                }
                Button("Adicionar alvo") { aci.targets.append(DSACITarget(.targetattr, "*")) }
            }
            Section("Permissões") {
                ForEach($aci.permissions) { $p in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Picker("", selection: $p.allow) { Text("allow").tag(true); Text("deny").tag(false) }
                                .pickerStyle(.segmented).labelsHidden().frame(width: 140)
                            Spacer()
                            Button(role: .destructive) { aci.permissions.removeAll { $0.id == p.id } } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                        }
                        FlowLayout(spacing: 8) {
                            ForEach(DSACIPermission.allRights, id: \.self) { r in
                                Toggle(r, isOn: Binding(get: { p.rights.contains(r) },
                                                        set: { on in if on { p.rights.append(r) } else { p.rights.removeAll { $0 == r } } }))
                                    .toggleStyle(.checkbox)
                            }
                        }
                        if p.rawBindRule != nil {
                            TextField("Bind rule", text: Binding(get: { p.rawBindRule ?? "" }, set: { p.rawBindRule = $0 }), axis: .vertical)
                                .font(.callout.monospaced()).lineLimit(1...4)
                            Text("Expressão complexa: editada como texto.").font(.caption).foregroundStyle(.secondary)
                        } else {
                            ForEach($p.conditions) { $c in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Picker("", selection: $c.keyword) {
                                            ForEach(DSBindCondition.Keyword.allCases) { Text($0.label).tag($0) }
                                        }.labelsHidden().fixedSize()
                                        Picker("", selection: $c.op) { ForEach(Self.ops, id: \.self) { Text($0).tag($0) } }
                                            .labelsHidden().fixedSize()
                                        Spacer()
                                        Button { p.conditions.removeAll { $0.id == c.id } } label: {
                                            Label("Remover condição", systemImage: "minus.circle").labelStyle(.iconOnly)
                                        }.buttonStyle(.borderless)
                                    }
                                    TextField("", text: $c.value, prompt: Text(bindPrompt(c.keyword)))
                                        .labelsHidden().textFieldStyle(.roundedBorder).font(.callout.monospaced())
                                }
                            }
                            HStack {
                                Button("+ condição") { p.conditions.append(DSBindCondition(.userdn, "=", "ldap:///self")) }.buttonStyle(.link)
                                if p.conditions.count > 1 {
                                    Picker("unidas por", selection: $p.joiner) { Text("or").tag("or"); Text("and").tag("and") }
                                        .pickerStyle(.segmented).frame(width: 180)
                                }
                                Spacer()
                                Button("Editar como texto") { p.rawBindRule = p.bindRule }.buttonStyle(.link).font(.caption)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                Button("Adicionar permissão") {
                    aci.permissions.append(DSACIPermission(rights: ["read"], conditions: [DSBindCondition(.userdn, "=", "ldap:///self")]))
                }
            }
        }
        .formStyle(.grouped)
    }

    private func prompt(_ k: DSACITarget.Keyword) -> String {
        switch k {
        case .target, .target_to, .target_from: return "ldap:///ou=People,dc=exemplo,dc=com"
        case .targetattr: return "cn || mail || telephoneNumber  (ou *)"
        case .targetfilter: return "(objectClass=person)"
        case .targetscope: return "base | onelevel | subtree | subordinate"
        default: return ""
        }
    }

    private func bindPrompt(_ k: DSBindCondition.Keyword) -> String {
        switch k {
        case .userdn: return "ldap:///anyone | ldap:///all | ldap:///self | ldap:///uid=…"
        case .groupdn, .roledn: return "ldap:///cn=admins,ou=groups,dc=exemplo,dc=com"
        case .userattr: return "manager#USERDN"
        case .ip: return "192.168.1.*"
        case .authmethod: return "ssl | simple | sasl EXTERNAL"
        case .ssf: return "128"
        case .dayofweek: return "mon,tue,wed,thu,fri"
        case .timeofday: return "0800"
        case .dns: return "*.exemplo.com"
        }
    }
}
