import LDAPKit
import SwiftUI

// MARK: - Nova entrada

struct EntryTemplate: Identifiable, Hashable {
    let name: String
    let classes: [String]
    let rdnAttribute: String
    var id: String { name }

    static let all: [EntryTemplate] = [
        EntryTemplate(name: "Pessoa (inetOrgPerson)", classes: ["inetOrgPerson"], rdnAttribute: "uid"),
        EntryTemplate(name: "Conta POSIX", classes: ["inetOrgPerson", "posixAccount", "shadowAccount"], rdnAttribute: "uid"),
        EntryTemplate(name: "Unidade organizacional", classes: ["organizationalUnit"], rdnAttribute: "ou"),
        EntryTemplate(name: "Grupo (groupOfNames)", classes: ["groupOfNames"], rdnAttribute: "cn"),
        EntryTemplate(name: "Grupo POSIX", classes: ["posixGroup"], rdnAttribute: "cn"),
        EntryTemplate(name: "Papel (organizationalRole)", classes: ["organizationalRole"], rdnAttribute: "cn"),
        EntryTemplate(name: "Conta de serviço", classes: ["account", "simpleSecurityObject"], rdnAttribute: "uid"),
    ]
}

struct NewEntrySheet: View {
    let session: BrowserSession
    @Environment(\.dismiss) private var dismiss

    @ViewState var parentDN: String
    @ViewState private var classes: [String] = []
    @ViewState private var classQuery = ""
    @ViewState private var rdnAttribute = "cn"
    @ViewState private var rdnValue = ""
    @ViewState private var values: [String: String] = [:]
    @ViewState private var extra: [String] = []
    @ViewState private var extraToAdd = ""
    @ViewState private var saving = false

    init(session: BrowserSession, parentDN: String) {
        self.session = session
        _parentDN = State(initialValue: parentDN)
    }

    private var schema: LDAPSchema { session.schema }
    private var must: [String] { schema.mustAttributes(for: classes).filter { $0.lowercased() != "objectclass" } }
    private var may: [String] { schema.mayAttributes(for: classes) }
    private var formAttributes: [String] {
        var seen = Set<String>()
        return (must + extra).filter { seen.insert($0.lowercased()).inserted }
    }
    private var dn: String { "\(rdnAttribute)=\(DN.escape(rdnValue))" + (parentDN.isEmpty ? "" : ",\(parentDN)") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Nova entrada").font(.title3.bold()).padding([.horizontal, .top], 20)
            HStack(alignment: .top, spacing: 16) {
                classPicker.frame(width: 260)
                attributeForm
            }
            .padding(20)
            Divider()
            HStack {
                Text(dn).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Criar") { Task { await create() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid || saving)
            }
            .padding()
        }
        .frame(width: 820, height: 600)
    }

    private var classPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Menu("Modelos") {
                ForEach(EntryTemplate.all) { t in
                    Button(t.name) {
                        classes = t.classes
                        rdnAttribute = t.rdnAttribute
                    }
                }
            }
            Text("Object classes").font(.headline)
            ScrollView(.horizontal) {
                HStack {
                    ForEach(classes, id: \.self) { c in
                        HStack(spacing: 2) {
                            Text(c)
                            Button { classes.removeAll { $0 == c } } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.2)))
                    }
                }
            }
            TextField("Procurar classe…", text: $classQuery).textFieldStyle(.roundedBorder)
            List {
                ForEach(schema.objectClasses.filter { $0.kind != .abstract && (classQuery.isEmpty || $0.name.localizedCaseInsensitiveContains(classQuery)) }) { oc in
                    Button {
                        if !classes.contains(where: { $0.lowercased() == oc.name.lowercased() }) { classes.append(oc.name) }
                    } label: {
                        HStack {
                            Text(oc.name)
                            Spacer()
                            Text(oc.kind == .auxiliary ? "aux" : "").font(.caption2).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(oc.desc ?? oc.oid)
                }
            }
            if schema.isEmpty {
                Text("Schema indisponível: digite as classes manualmente.").font(.caption).foregroundStyle(.secondary)
                TextField("objectClass (Enter para adicionar)", text: $classQuery)
                    .onSubmit { if !classQuery.isEmpty { classes.append(classQuery); classQuery = "" } }
            }
        }
    }

    private var attributeForm: some View {
        Form {
            Section("Posição") {
                TextField("DN pai", text: $parentDN)
                HStack {
                    Picker("RDN", selection: $rdnAttribute) {
                        ForEach(Array(Set(must + may + [rdnAttribute])).sorted(), id: \.self) { Text($0).tag($0) }
                    }
                    .frame(width: 200)
                    Text("=")
                    TextField("valor", text: $rdnValue)
                }
            }
            Section("Atributos obrigatórios e adicionais") {
                if classes.isEmpty {
                    Text("Escolha ao menos uma object class estrutural.").foregroundStyle(.secondary)
                }
                ForEach(formAttributes, id: \.self) { a in
                    if a.lowercased() == rdnAttribute.lowercased() {
                        LabeledContent(a, value: rdnValue.isEmpty ? "(do RDN)" : rdnValue)
                    } else {
                        let binding = Binding(get: { values[a.lowercased()] ?? "" }, set: { values[a.lowercased()] = $0 })
                        if a.lowercased() == "userpassword" {
                            SecureField(a, text: binding)
                        } else {
                            TextField(a + (must.contains(a) ? " *" : ""), text: binding)
                        }
                    }
                }
                HStack {
                    Picker("Adicionar opcional", selection: $extraToAdd) {
                        Text("—").tag("")
                        ForEach(may.filter { m in !formAttributes.contains { $0.lowercased() == m.lowercased() } }, id: \.self) {
                            Text($0).tag($0)
                        }
                    }
                    .onChange(of: extraToAdd) { _, v in
                        if !v.isEmpty { extra.append(v); extraToAdd = "" }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var isValid: Bool {
        guard !classes.isEmpty, !rdnValue.isEmpty else { return false }
        for a in must where a.lowercased() != rdnAttribute.lowercased() {
            if (values[a.lowercased()] ?? "").isEmpty { return false }
        }
        return true
    }

    private func create() async {
        saving = true
        defer { saving = false }
        var attrs = [LDAPAttribute(name: "objectClass", strings: classes)]
        attrs.append(LDAPAttribute(name: rdnAttribute, strings: [rdnValue]))
        let hash = PasswordHash(rawValue: UserDefaults.standard.string(forKey: "defaultPasswordHash") ?? "") ?? .ssha
        for a in formAttributes where a.lowercased() != rdnAttribute.lowercased() {
            guard let v = values[a.lowercased()], !v.isEmpty else { continue }
            let lines = a.lowercased() == "userpassword" ? [hash.hash(v)]
                : v.components(separatedBy: "\n").filter { !$0.isEmpty }
            attrs.append(LDAPAttribute(name: a, strings: lines))
        }
        if await session.addEntry(dn: dn, attributes: attrs) { dismiss() }
    }
}

// MARK: - Renomear / mover

struct RenameSheet: View {
    let session: BrowserSession
    let dn: String
    @Environment(\.dismiss) private var dismiss
    @ViewState private var newRDN = ""
    @ViewState private var newParent = ""
    @ViewState private var deleteOld = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Renomear / mover").font(.headline)
            Text(dn).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            Form {
                TextField("Novo RDN", text: $newRDN)
                TextField("Novo pai", text: $newParent)
                Toggle("Remover valor antigo do RDN (deleteoldrdn)", isOn: $deleteOld)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Aplicar") {
                    let r = newRDN, p = newParent, d = deleteOld
                    dismiss()
                    Task { await session.rename(dn, newRDN: r, newParent: p, deleteOldRDN: d) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(newRDN.isEmpty || (newRDN == DN.rdn(dn) && newParent == DN.parent(dn)))
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            newRDN = DN.rdn(dn)
            newParent = DN.parent(dn)
        }
    }
}
