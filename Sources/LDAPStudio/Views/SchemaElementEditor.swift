import AppKit
import LDAPKit
import SwiftUI
import UniformTypeIdentifiers

/// Editor de tipo de atributo / object class, com validação, prévia e gravação no servidor.
struct SchemaElementEditor: View {
    let session: BrowserSession
    let request: SchemaEditorRequest
    let onSaved: (SchemaDraft) -> Void

    @Environment(\.dismiss) private var dismiss
    @ViewState private var attribute = AttributeTypeDraft()
    @ViewState private var objectClass = ObjectClassDraft()

    enum TargetChoice: String, CaseIterable, Identifiable {
        case configNew = "cn=config — nova entrada de schema"
        case configExisting = "cn=config — entrada existente"
        case subschema = "Subschema (RFC 4512)"
        var id: String { rawValue }
    }
    @ViewState private var target: TargetChoice = .configNew
    @ViewState private var newEntryName = ""
    @ViewState private var configEntries: [ConfigSchemaEntry] = []
    @ViewState private var configEntryDN = ""
    @ViewState private var configError: String? = nil
    @ViewState private var saving = false
    @ViewState private var showLDIF = false

    private var schema: LDAPSchema { session.schema }
    private var isEditing: Bool { request.original != nil && !request.duplicate }
    private var kind: SchemaElementKind { request.kind }

    private var draft: SchemaDraft {
        kind == .attributeType ? .attributeType(attribute) : .objectClass(objectClass)
    }
    private var issues: [SchemaIssue] {
        SchemaValidator.validate(draft, in: schema, original: isEditing ? request.original?.oid : nil)
    }
    private var hasErrors: Bool { issues.contains { $0.severity == .error } }

    /// Valor bruto atual (para substituir) quando editando.
    private var replacingValue: String? {
        guard isEditing, let original = request.original else { return nil }
        switch target {
        case .subschema: return original.raw
        case .configExisting: return selectedConfigEntry?.rawValue(forOID: original.oid, kind: kind)
        case .configNew: return nil
        }
    }

    private var selectedConfigEntry: ConfigSchemaEntry? { configEntries.first { $0.dn == configEntryDN } }

    private var writeTarget: SchemaWriteTarget? {
        switch target {
        case .configNew:
            let n = newEntryName.trimmingCharacters(in: .whitespaces)
            return n.isEmpty ? nil : .configNewEntry(name: n)
        case .configExisting:
            return selectedConfigEntry.map { .configEntry($0) }
        case .subschema:
            return session.subschemaDN.map { .subschema(dn: $0) }
        }
    }

    private var plan: SchemaChangePlan? {
        writeTarget.map { SchemaChangePlan.make([SchemaChange(draft: draft, replacing: replacingValue)], target: $0) }
    }

    private var targetProblem: String? {
        switch target {
        case .configNew:
            if isEditing { return "Para alterar um elemento existente, grave na entrada onde ele está definido." }
            let n = newEntryName.trimmingCharacters(in: .whitespaces)
            if n.isEmpty { return "Informe o nome da nova entrada de schema." }
            if configEntries.contains(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) {
                return "Já existe uma entrada de schema \"\(n)\"."
            }
        case .configExisting:
            if let configError { return configError }
            if selectedConfigEntry == nil { return "Escolha a entrada de schema." }
            if isEditing && replacingValue == nil { return "O elemento não está definido nesta entrada." }
        case .subschema:
            if session.subschemaDN == nil { return "O servidor não anuncia subschemaSubentry." }
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.title3.bold())
                Spacer()
                if session.configContext != nil {
                    Label("OpenLDAP cn=config", systemImage: "gearshape.2").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding([.horizontal, .top], 16)
            .padding(.bottom, 8)

            HSplitView {
                Form {
                    if kind == .attributeType { attributeForm } else { objectClassForm }
                }
                .formStyle(.grouped)
                .frame(minWidth: 420, idealWidth: 480)

                sidePanel
                    .frame(minWidth: 280, idealWidth: 320)
            }

            Divider()
            footer.padding(12)
        }
        .frame(width: 880, height: 560)
        .onAppear(perform: setup)
        .task { await loadConfigEntries() }
        .sheet(isPresented: $showLDIF) {
            LDIFPreviewSheet(title: "Alteração de schema", text: plan?.ldif ?? "")
        }
    }

    private var title: String {
        if isEditing { return "Editar \(kind.label.lowercased()): \(request.original?.name ?? "")" }
        if request.duplicate { return "Novo \(kind.label.lowercased()) (cópia de \(request.original?.name ?? ""))" }
        return kind == .attributeType ? "Novo tipo de atributo" : "Nova object class"
    }

    // MARK: Formulários

    private var identitySection: some View {
        Section("Identificação") {
            HStack {
                TextField("OID", text: oidBinding, prompt: Text("1.3.6.1.4.1.<seu-arco>.1.1"))
                    .font(.body.monospaced())
                    .disabled(isEditing)
                if !isEditing {
                    Button("Gerar") { oidBinding.wrappedValue = SchemaOID.uuidOID() }
                        .help("Gera um OID único no arco 2.25 (derivado de UUID, ITU-T X.667). Prefira o arco da sua organização (IANA PEN) em produção.")
                }
            }
            TextField("Nomes", text: namesBinding, prompt: Text("nomePrincipal, apelido (separados por vírgula)"))
            TextField("Descrição", text: descBinding, axis: .vertical)
                .lineLimit(1...3)
            Toggle("Obsoleto (OBSOLETE)", isOn: obsoleteBinding)
        }
    }

    @ViewBuilder
    private var attributeForm: some View {
        identitySection
        Section("Tipo") {
            SuggestField(title: "Superior (SUP)", text: $attribute.sup, prompt: "ex.: name",
                         suggestions: schema.attributeTypes.filter { !$0.names.isEmpty }.map(\.name))
            SuggestField(title: "Sintaxe (SYNTAX)", text: $attribute.syntax, prompt: "OID da sintaxe",
                         suggestions: schema.syntaxes.map(\.oid),
                         label: { oid in
                             let d = schema.syntaxes.first { $0.oid == oid }?.desc ?? ""
                             return d.isEmpty ? oid : "\(d) — \(oid)"
                         })
            if let desc = schema.syntaxes.first(where: { $0.oid == attribute.syntax })?.desc {
                Text(desc).font(.caption).foregroundStyle(.secondary)
            }
            TextField("Tamanho máximo sugerido", value: $attribute.syntaxLength, format: .number.grouping(.never),
                      prompt: Text("opcional, ex.: 256"))
            Toggle("Valor único (SINGLE-VALUE)", isOn: $attribute.singleValue)
        }
        Section("Regras de comparação") {
            SuggestField(title: "Igualdade (EQUALITY)", text: $attribute.equality, prompt: "ex.: caseIgnoreMatch",
                         suggestions: rules { !$0.contains("ordering") && !$0.contains("substring") })
            SuggestField(title: "Ordenação (ORDERING)", text: $attribute.ordering, prompt: "ex.: integerOrderingMatch",
                         suggestions: rules { $0.contains("ordering") })
            SuggestField(title: "Substring (SUBSTR)", text: $attribute.substr, prompt: "ex.: caseIgnoreSubstringsMatch",
                         suggestions: rules { $0.contains("substring") })
        }
        Section("Uso") {
            Picker("USAGE", selection: $attribute.usage) {
                ForEach(AttributeUsage.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("Coletivo (COLLECTIVE)", isOn: $attribute.collective)
            Toggle("Somente o servidor altera (NO-USER-MODIFICATION)", isOn: $attribute.noUserModification)
        }
    }

    @ViewBuilder
    private var objectClassForm: some View {
        identitySection
        Section("Hierarquia") {
            Picker("Tipo", selection: $objectClass.kind) {
                Text("Estrutural (STRUCTURAL)").tag(ObjectClassKind.structural)
                Text("Auxiliar (AUXILIARY)").tag(ObjectClassKind.auxiliary)
                Text("Abstrata (ABSTRACT)").tag(ObjectClassKind.abstract)
            }
            NameListEditor(title: "Superiores (SUP)", items: $objectClass.sup,
                           candidates: schema.objectClasses.filter { !$0.names.isEmpty }.map(\.name))
        }
        Section("Atributos") {
            NameListEditor(title: "Obrigatórios (MUST)", items: $objectClass.must, candidates: attributeNames)
            NameListEditor(title: "Opcionais (MAY)", items: $objectClass.may, candidates: attributeNames)
            let inherited = schema.mustAttributes(for: objectClass.sup)
            if !inherited.isEmpty {
                Text("Herdados obrigatórios: \(inherited.joined(separator: ", "))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var attributeNames: [String] {
        schema.attributeTypes.filter { !$0.names.isEmpty && !$0.isOperational }.map(\.name)
    }

    private func rules(_ include: (String) -> Bool) -> [String] {
        schema.matchingRules.compactMap { $0.names.first }.filter { include($0.lowercased()) }
    }

    // MARK: Painel lateral

    private var sidePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Definição").font(.headline)
            ScrollView {
                Text(draft.definition)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(minHeight: 90, maxHeight: 160)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))

            Text("Validação").font(.headline)
            if issues.isEmpty {
                Label("Nenhum problema encontrado", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(issues) { i in
                            Label(i.message, systemImage: i.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(i.severity == .error ? .red : .orange)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Text("Destino").font(.headline)
            Picker("", selection: $target) {
                ForEach(availableTargets) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            switch target {
            case .configNew:
                TextField("Nome da entrada (ex.: empresa)", text: $newEntryName)
                    .textFieldStyle(.roundedBorder)
                Text("Cria cn=\(newEntryName.isEmpty ? "<nome>" : newEntryName),cn=schema,cn=config")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            case .configExisting:
                Picker("Entrada", selection: $configEntryDN) {
                    Text("Selecione…").tag("")
                    ForEach(configEntries) { e in Text(e.name).tag(e.dn) }
                }
            case .subschema:
                Text(session.subschemaDN ?? "—").font(.caption.monospaced()).foregroundStyle(.secondary)
                Text("Para 389-DS, OpenDJ e outros servidores que aceitam alterar o subschema.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let p = targetProblem {
                Text(p).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private var availableTargets: [TargetChoice] {
        session.configContext != nil ? TargetChoice.allCases : [.subschema]
    }

    // MARK: Rodapé

    private var footer: some View {
        HStack {
            Menu {
                Button("Copiar definição") { copy(draft.definition) }
                Button("Copiar no formato .schema") { copy(SchemaExport.openLDAPSchemaFile([draft])) }
                Divider()
                Button("Ver LDIF da alteração…") { showLDIF = true }.disabled(plan == nil)
                Button("Exportar LDIF…") { export(plan?.ldif ?? "", name: "\(draft.name).ldif") }.disabled(plan == nil)
                Button("Exportar arquivo .schema…") {
                    export(SchemaExport.openLDAPSchemaFile([draft], header: "Gerado pelo LDAP Directory Studio"), name: "\(draft.name).schema")
                }
            } label: { Label("Exportar", systemImage: "square.and.arrow.up") }
                .fixedSize()
            Spacer()
            if saving { ProgressView().controlSize(.small) }
            Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button(isEditing ? "Gravar alteração" : "Criar no servidor") { Task { await save() } }
                .keyboardShortcut(.defaultAction)
                .disabled(hasErrors || targetProblem != nil || plan == nil || saving)
        }
    }

    // MARK: Ações

    private func setup() {
        if let original = request.original {
            if kind == .attributeType { attribute = AttributeTypeDraft(original) } else { objectClass = ObjectClassDraft(original) }
            if request.duplicate {
                oidBinding.wrappedValue = ""
                namesBinding.wrappedValue = ""
            }
        }
        if session.configContext == nil { target = .subschema }
        else if isEditing { target = .configExisting }
    }

    private func loadConfigEntries() async {
        guard session.configContext != nil else { return }
        do {
            configEntries = try await session.connection.configSchemaEntries()
            configError = nil
            if let original = request.original, isEditing,
               let home = configEntries.first(where: { $0.rawValue(forOID: original.oid, kind: kind) != nil }) {
                configEntryDN = home.dn
            } else if configEntryDN.isEmpty, let last = configEntries.last {
                configEntryDN = last.dn
            }
        } catch {
            configEntries = []
            configError = "Não foi possível ler cn=schema,cn=config (\(error.localizedDescription)). Conecte-se com um usuário que administre o cn=config, ex.: cn=admin,cn=config."
            if target != .subschema && !isEditing { target = .configNew }
        }
    }

    private func save() async {
        guard let plan else { return }
        saving = true
        defer { saving = false }
        if await session.applySchema(plan) {
            onSaved(draft)
            dismiss()
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    private func export(_ text: String, name: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { session.report(error) }
    }

    // MARK: Bindings comuns aos dois tipos

    private var oidBinding: Binding<String> {
        Binding(get: { kind == .attributeType ? attribute.oid : objectClass.oid },
                set: { if kind == .attributeType { attribute.oid = $0 } else { objectClass.oid = $0 } })
    }
    private var namesBinding: Binding<String> {
        Binding(get: { (kind == .attributeType ? attribute.names : objectClass.names).joined(separator: ", ") },
                set: { v in
                    let list = v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    if kind == .attributeType { attribute.names = list } else { objectClass.names = list }
                })
    }
    private var descBinding: Binding<String> {
        Binding(get: { kind == .attributeType ? attribute.desc : objectClass.desc },
                set: { if kind == .attributeType { attribute.desc = $0 } else { objectClass.desc = $0 } })
    }
    private var obsoleteBinding: Binding<Bool> {
        Binding(get: { kind == .attributeType ? attribute.obsolete : objectClass.obsolete },
                set: { if kind == .attributeType { attribute.obsolete = $0 } else { objectClass.obsolete = $0 } })
    }
}

/// Campo de texto com menu de sugestões filtradas pelo que foi digitado.
struct SuggestField: View {
    let title: String
    @Binding var text: String
    var prompt = ""
    let suggestions: [String]
    var label: (String) -> String = { $0 }

    var body: some View {
        HStack {
            TextField(title, text: $text, prompt: Text(prompt))
            Menu {
                let q = text.lowercased()
                let matches = suggestions.filter { q.isEmpty || label($0).lowercased().contains(q) }.prefix(60)
                if matches.isEmpty { Text("Nenhuma sugestão") }
                ForEach(Array(matches), id: \.self) { s in Button(label(s)) { text = s } }
                if !text.isEmpty {
                    Divider()
                    Button("Limpar") { text = "" }
                }
            } label: { Image(systemName: "chevron.down") }
                .menuIndicator(.hidden)
                .fixedSize()
        }
    }
}

/// Lista de nomes (MUST/MAY/SUP) com remoção e busca para adicionar.
struct NameListEditor: View {
    let title: String
    @Binding var items: [String]
    let candidates: [String]
    @ViewState private var adding = false
    @ViewState private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Button { adding = true } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help("Adicionar")
                    .popover(isPresented: $adding, arrowEdge: .trailing) { picker }
            }
            if items.isEmpty {
                Text("Nenhum").font(.caption).foregroundStyle(.secondary)
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(items, id: \.self) { n in
                        HStack(spacing: 3) {
                            Text(n)
                            Button { items.removeAll { $0 == n } } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                    }
                }
            }
        }
    }

    private var picker: some View {
        VStack(spacing: 6) {
            TextField("Buscar ou digitar e Enter", text: $query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { add(query) }
            List {
                ForEach(filtered, id: \.self) { c in
                    Button(c) { add(c) }.buttonStyle(.plain)
                }
            }
            .frame(height: 220)
        }
        .padding(10)
        .frame(width: 280)
    }

    private var filtered: [String] {
        let present = Set(items.map { $0.lowercased() })
        return candidates.filter { !present.contains($0.lowercased()) && (query.isEmpty || $0.localizedCaseInsensitiveContains(query)) }
            .prefix(200).map { $0 }
    }

    private func add(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !items.contains(where: { $0.caseInsensitiveCompare(n) == .orderedSame }) else { return }
        items.append(n)
        query = ""
    }
}
