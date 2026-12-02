import AppKit
import LDAPKit
import SwiftUI
import UniformTypeIdentifiers

struct AttrRow: Identifiable, Hashable {
    enum Kind: Int, Comparable {
        case objectClass, rdn, must, may, operational
        static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }
    let attribute: String
    let index: Int
    let value: Data
    let kind: Kind
    let binary: Bool
    var decoded: String? = nil   // valor interpretado (ex.: GUID, SID, data FILETIME, flags do AD)
    var id: String { "\(attribute.lowercased())#\(index)" }
    var display: String { decoded ?? raw }
    var raw: String { binary ? LDAPValue.displayString(value) : (String(data: value, encoding: .utf8) ?? LDAPValue.displayString(value)) }
    /// Valores mascarados na tabela (userPassword e os hashes de senha do Samba).
    var isPasswordAttribute: Bool {
        attribute.lowercased() == "userpassword" || NTHash.isNTAttribute(attribute) || NTHash.isLMAttribute(attribute)
    }
}

struct ValueEditRequest: Identifiable {
    let id = UUID()
    let attribute: String
    let original: Data?   // nil = novo valor
}

struct EntryEditorView: View {
    @Bindable var session: BrowserSession
    @Environment(AppModel.self) private var model
    @ViewState private var selection = Set<AttrRow.ID>()
    @ViewState private var editRequest: ValueEditRequest? = nil
    @ViewState private var addingAttribute = false
    @ViewState private var filter = ""
    @ViewState private var showLDIF = false

    /// Entrada lida de outro servidor (referral): não dá para editar por esta conexão.
    private var readOnly: Bool { session.currentEntryOrigin != nil }

    var body: some View {
        if let entry = session.currentEntry {
            VStack(spacing: 0) {
                header(entry)
                Divider()
                table(entry)
            }
            .toolbar { toolbar(entry) }
            .sheet(item: $editRequest) { req in
                ValueEditorSheet(session: session, dn: entry.dn, request: req,
                                 binary: session.schema.isBinary(req.attribute) || req.original.map { !LDAPValue.isText($0) } == true,
                                 entry: entry)
            }
            .sheet(isPresented: $addingAttribute) {
                AddAttributeSheet(session: session, entry: entry)
            }
            .sheet(isPresented: $showLDIF) {
                LDIFPreviewSheet(title: entry.dn, text: LDIF.export([entry], includeVersion: false))
            }
            .sheet(item: Binding(get: { session.adPasswordDN.map(IdentifiedDN.init) },
                                 set: { session.adPasswordDN = $0?.id })) { req in
                ADPasswordSheet(session: session, dn: req.id)
            }
        } else if session.entryLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !session.currentReferral.isEmpty {
            ReferralEntryView(session: session)
        } else if session.selectedDN != nil {
            ContentUnavailableView("Entrada não encontrada", systemImage: "questionmark.folder")
        } else {
            ContentUnavailableView("Selecione uma entrada", systemImage: "sidebar.left",
                                   description: Text("Escolha um item na árvore do diretório para ver e editar seus atributos."))
        }
    }

    private func header(_ entry: LDAPEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: EntryIcon.symbol(for: entry.objectClasses, isRootDSE: entry.dn.isEmpty))
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.dn.isEmpty ? "Root DSE" : DN.rdn(entry.dn)).font(.headline)
                    Text(entry.dn.isEmpty ? "(DN vazio)" : entry.dn)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if session.entryLoading { ProgressView().controlSize(.small) }
            }
            if session.isActiveDirectory { ADAccountBadges(entry: entry) }
            if let origin = session.currentEntryOrigin { RemoteEntryBanner(session: session, server: origin) }
            HStack {
                TextField("Filtrar atributos", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                Toggle("Atributos operacionais", isOn: $session.showOperational)
                    .toggleStyle(.checkbox)
                    .help("Mostrar atributos operacionais (createTimestamp, entryUUID, …)")
                Spacer(minLength: 0)
                Text(summary(entry)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func summary(_ entry: LDAPEntry) -> String {
        let n = entry.attributes.reduce(0) { $0 + $1.values.count }
        return "\(entry.attributes.count) atributos · \(n) valores"
    }

    private func rows(_ entry: LDAPEntry) -> [AttrRow] {
        let schema = session.schema
        let oc = entry.objectClasses
        let must = Set(schema.mustAttributes(for: oc).map { $0.lowercased() })
        let rdnAttrs = Set(DN.rdn(entry.dn).split(separator: "+").compactMap { DN.splitRDN(String($0))?.attribute.lowercased() })
        var out: [AttrRow] = []
        for a in entry.attributes {
            let l = a.name.lowercased()
            let def = schema.attributeType(a.name)
            let kind: AttrRow.Kind
            if l == "objectclass" { kind = .objectClass }
            else if def?.isOperational == true || (def == nil && Self.knownOperational.contains(l)) { kind = .operational }
            else if rdnAttrs.contains(l) { kind = .rdn }
            else if must.contains(l) || def.map({ d in d.names.contains { must.contains($0.lowercased()) } }) == true { kind = .must }
            else { kind = .may }
            if kind == .operational && !session.showOperational && !entry.dn.isEmpty { continue }
            let binary = schema.isBinary(a.name)
            let ad = session.isActiveDirectory
            for (i, v) in a.values.enumerated() {
                out.append(AttrRow(attribute: a.name, index: i, value: v, kind: kind, binary: binary || !LDAPValue.isText(v),
                                   decoded: ad ? ActiveDirectory.describe(attribute: a.name, value: v) : nil))
            }
        }
        let f = filter.lowercased()
        if !f.isEmpty {
            out = out.filter { $0.attribute.lowercased().contains(f) || $0.display.lowercased().contains(f) }
        }
        return out.sorted {
            if $0.kind != $1.kind { return $0.kind < $1.kind }
            if $0.attribute.lowercased() != $1.attribute.lowercased() {
                return $0.attribute.localizedCaseInsensitiveCompare($1.attribute) == .orderedAscending
            }
            return $0.index < $1.index
        }
    }

    static let knownOperational: Set<String> = [
        "createtimestamp", "modifytimestamp", "creatorsname", "modifiersname", "entryuuid", "entrycsn",
        "entrydn", "hassubordinates", "numsubordinates", "subschemasubentry", "structuralobjectclass",
        "contextcsn", "pwdchangedtime", "memberof",
    ]

    private func table(_ entry: LDAPEntry) -> some View {
        let data = rows(entry)
        return Table(data, selection: $selection) {
            TableColumn("Atributo") { (r: AttrRow) in
                HStack(spacing: 4) {
                    Text(r.attribute)
                        .fontWeight(r.kind == .must || r.kind == .rdn || r.kind == .objectClass ? .semibold : .regular)
                        .foregroundStyle(r.kind == .operational ? Color.secondary : Color.primary)
                    if r.kind == .rdn { Image(systemName: "key.fill").font(.caption2).foregroundStyle(.orange).help("Atributo do RDN") }
                }
                .opacity(r.index == 0 ? 1 : 0.0)
            }
            .width(min: 120, ideal: 180, max: 320)
            TableColumn("Valor") { (r: AttrRow) in
                ValueCell(row: r)
            }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: AttrRow.ID.self) { ids in
            menu(entry, data.filter { ids.contains($0.id) })
        } primaryAction: { ids in
            if !readOnly, let r = data.first(where: { ids.contains($0.id) }), r.kind != .operational {
                editRequest = ValueEditRequest(attribute: r.attribute, original: r.value)
            }
        }
        .onDeleteCommand {
            guard !readOnly else { return }
            Task { await deleteValues(entry, data.filter { selection.contains($0.id) }) }
        }
        .onChange(of: entry.dn) { _, _ in selection = [] }
    }

    @ViewBuilder
    private func menu(_ entry: LDAPEntry, _ rows: [AttrRow]) -> some View {
        if let r = rows.first {
            Button("Editar valor…") { editRequest = ValueEditRequest(attribute: r.attribute, original: r.value) }
                .disabled(readOnly || rows.count != 1 || r.kind == .operational)
            Button("Novo valor para \(r.attribute)…") { editRequest = ValueEditRequest(attribute: r.attribute, original: nil) }
                .disabled(readOnly || r.kind == .operational || session.schema.attributeType(r.attribute)?.isSingleValue == true)
            Divider()
            Button("Copiar valor") { copy(rows.map(\.display).joined(separator: "\n")) }
            Button("Copiar como LDIF") {
                copy(rows.map { LDIF.line($0.attribute, $0.value) }.joined())
            }
            Divider()
            Button("Excluir \(rows.count == 1 ? "valor" : "\(rows.count) valores")", role: .destructive) {
                Task { await deleteValues(entry, rows) }
            }
            .disabled(readOnly || rows.contains { $0.kind == .operational })
        }
        Divider()
        Button("Novo atributo…") { addingAttribute = true }.disabled(readOnly)
    }

    @ToolbarContentBuilder
    private func toolbar(_ entry: LDAPEntry) -> some ToolbarContent {
        ToolbarItemGroup {
            Button { session.toggleBookmark(entry.dn) } label: {
                Label(session.isBookmarked(entry.dn) ? "Remover dos favoritos" : "Adicionar aos favoritos",
                      systemImage: session.isBookmarked(entry.dn) ? "star.fill" : "star")
            }
            .help(session.isBookmarked(entry.dn) ? "Remover dos favoritos (⌘D)" : "Adicionar aos favoritos (⌘D)")
            Menu {
                CompareMenuItems(session: session, dn: entry.dn)
                if model.compareA != nil {
                    Divider()
                    Button("Esquecer A") { model.compareA = nil }
                }
            } label: {
                Label("Comparar", systemImage: "arrow.left.arrow.right")
            }
            .help(model.compareA.map { "A: \(model.label(for: $0))" } ?? "Marque esta entrada como A e compare com outra")
            if session.isActiveDirectory && ActiveDirectory.isAccount(entry) {
                ADAccountMenu(session: session, entry: entry)
            } else if session.supportsPasswordModify && BrowserSession.looksLikeAccount(entry) {
                Button { session.requestPasswordChange(for: entry.dn) } label: {
                    Label("Trocar senha…", systemImage: "key.horizontal")
                }
                .help("Trocar a senha pela operação Password Modify do servidor")
            }
            if NTHash.isSambaAccount(entry) {
                Button {
                    editRequest = ValueEditRequest(attribute: entry.attribute(NTHash.attribute)?.name ?? NTHash.attribute,
                                                   original: entry.attribute(NTHash.attribute)?.values.first)
                } label: {
                    Label("Senha Samba…", systemImage: "key.horizontal.fill")
                }
                .help("Trocar a senha Samba (sambaNTPassword, hash NT)")
                .disabled(readOnly)
            }
            Button { addingAttribute = true } label: { Label("Novo atributo", systemImage: "plus") }
                .help("Adicionar atributo")
                .disabled(entry.dn.isEmpty || readOnly)
            Button {
                if let id = selection.first, let r = rows(entry).first(where: { $0.id == id }) {
                    editRequest = ValueEditRequest(attribute: r.attribute, original: r.value)
                }
            } label: { Label("Editar", systemImage: "pencil") }
                .help("Editar valor selecionado")
                .disabled(selection.count != 1 || readOnly)
            Button {
                Task { await deleteValues(entry, rows(entry).filter { selection.contains($0.id) }) }
            } label: { Label("Excluir valor", systemImage: "minus") }
                .help("Excluir valores selecionados (⌫)")
                .disabled(selection.isEmpty || readOnly)
            Button { showLDIF = true } label: { Label("LDIF", systemImage: "doc.plaintext") }
                .help("Ver a entrada em LDIF")
        }
    }

    private func deleteValues(_ entry: LDAPEntry, _ rows: [AttrRow]) async {
        guard !rows.isEmpty, !rows.contains(where: { $0.kind == .operational }) else { return }
        var grouped: [String: (String, [Data])] = [:]
        for r in rows {
            grouped[r.attribute.lowercased(), default: (r.attribute, [])].1.append(r.value)
        }
        let mods = grouped.values.map { LDAPModification(.delete, $0.0, $0.1) }
        if await session.modify(entry.dn, mods) { selection = [] }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

struct ValueCell: View {
    let row: AttrRow

    var body: some View {
        HStack(spacing: 6) {
            if row.binary {
                if let img = NSImage(data: row.value), row.value.count < 5_000_000 {
                    Image(nsImage: img).resizable().scaledToFit().frame(height: 18)
                } else {
                    Image(systemName: "01.square").foregroundStyle(.secondary)
                }
            } else if row.isPasswordAttribute {
                Image(systemName: "key").foregroundStyle(.secondary)
            }
            if row.decoded != nil && row.binary {
                // GUID/SID: o texto decodificado substitui o hexadecimal
            } else if row.decoded != nil {
                Image(systemName: "wand.and.stars").foregroundStyle(.secondary).help("Valor interpretado (Active Directory)")
            }
            Text(row.isPasswordAttribute ? maskPassword(row) : row.display)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(row.kind == .operational ? .secondary : .primary)
                .font(row.binary || row.decoded != nil ? .callout.monospaced() : .body)
        }
        .help(row.decoded != nil ? "Valor bruto: \(row.raw)" : row.binary ? "\(row.value.count) bytes" : row.display)
    }

    private func maskPassword(_ row: AttrRow) -> String {
        let s = row.display
        if NTHash.isNTAttribute(row.attribute) { return NTHash.isValid(s) ? "NTLM ••••••••" : "•••••••• (valor inválido)" }
        if NTHash.isLMAttribute(row.attribute) { return "LM ••••••••" }
        if s.hasPrefix("{"), let end = s.firstIndex(of: "}") { return String(s[...end]) + " ••••••••" }
        return "•••••••• (texto puro)"
    }
}

// MARK: - Editor de valor

struct ValueEditorSheet: View {
    let session: BrowserSession
    let dn: String
    let request: ValueEditRequest
    let binary: Bool
    let entry: LDAPEntry

    @Environment(\.dismiss) private var dismiss
    @AppStorage("defaultPasswordHash") private var defaultHash = PasswordHash.ssha.rawValue
    @ViewState private var text = ""
    @ViewState private var data = Data()
    @ViewState private var hash: PasswordHash = .ssha
    @ViewState private var password = ""
    @ViewState private var verifyPassword = ""
    @ViewState private var saving = false
    /// sambaNTPassword: atualizar sambaPwdLastSet, remover o hash LM antigo e gravar também userPassword.
    @ViewState private var updatePwdLastSet = true
    @ViewState private var removeLM = true
    @ViewState private var alsoUserPassword = false
    /// userPassword numa conta Samba: gravar também sambaNTPassword.
    @ViewState private var alsoSamba = true

    private var isUserPassword: Bool { request.attribute.lowercased() == "userpassword" }
    private var isNT: Bool { NTHash.isNTAttribute(request.attribute) }
    private var isPassword: Bool { isUserPassword || isNT }
    private var isSamba: Bool { NTHash.isSambaAccount(entry) }
    private var hasLM: Bool { entry.attribute(NTHash.lmAttribute)?.values.isEmpty == false }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.original == nil ? "Novo valor — \(request.attribute)" : "Editar \(request.attribute)")
                .font(.headline)
            Text(dn).font(.caption.monospaced()).foregroundStyle(.secondary)

            if isPassword {
                passwordEditor
            } else if binary {
                binaryEditor
            } else {
                TextEditor(text: $text)
                    .font(.body.monospaced())
                    .frame(minHeight: 120)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
                if let def = session.schema.attributeType(request.attribute) {
                    Text([def.desc, def.syntax.map { "Sintaxe: \($0)" }, def.isSingleValue ? "Valor único" : nil]
                            .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Salvar") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || !canSave)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            hash = PasswordHash(rawValue: defaultHash) ?? .ssha
            if let o = request.original {
                data = o
                text = String(data: o, encoding: .utf8) ?? ""
            }
        }
    }

    private var canSave: Bool {
        if isPassword { return !password.isEmpty && password == verifyPassword }
        if binary { return !data.isEmpty }
        return !text.isEmpty
    }

    private var passwordEditor: some View {
        Form {
            if let o = request.original, let s = String(data: o, encoding: .utf8) {
                LabeledContent("Atual", value: currentDescription(s))
            }
            SecureField("Nova senha", text: $password)
            SecureField("Confirmar", text: $verifyPassword)
            if isNT {
                LabeledContent("Hash", value: "NT (MD4 da senha em UTF-16LE, hexadecimal maiúsculo)")
                Toggle("Atualizar sambaPwdLastSet", isOn: $updatePwdLastSet)
                    .help("Grava a data da troca, como o smbpasswd faz; o Samba usa esse valor para a expiração da senha.")
                if hasLM {
                    Toggle("Remover sambaLMPassword (hash LM antigo)", isOn: $removeLM)
                        .help("O hash LM é fraco e deixaria de corresponder à nova senha.")
                }
                Toggle("Gravar também em userPassword", isOn: $alsoUserPassword)
                if alsoUserPassword { hashPicker(label: "Hash do userPassword") }
            } else {
                hashPicker(label: "Hash")
                if isSamba {
                    Toggle("Atualizar também sambaNTPassword", isOn: $alsoSamba)
                        .help("A entrada é uma conta Samba (sambaSamAccount): grava o hash NT da mesma senha e atualiza sambaPwdLastSet.")
                }
            }
            if !verifyPassword.isEmpty && password != verifyPassword {
                Text("As senhas não conferem").foregroundStyle(.red).font(.caption)
            }
        }
        .formStyle(.grouped)
        .frame(height: isNT ? (hasLM ? 300 : 270) + (alsoUserPassword ? 30 : 0) : (isSamba ? 250 : 220))
    }

    private func hashPicker(label: String) -> some View {
        Picker(label, selection: $hash) {
            ForEach(PasswordHash.allCases) { Text($0.rawValue).tag($0) }
        }
    }

    private func currentDescription(_ s: String) -> String {
        if isNT { return NTHash.isValid(s) ? "hash NT" : "valor inválido (não são 32 dígitos hexadecimais)" }
        return s.hasPrefix("{") ? String(s.prefix(while: { $0 != "}" })) + "}…" : "texto puro"
    }

    private var binaryEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                if let img = NSImage(data: data) {
                    Image(nsImage: img).resizable().scaledToFit().frame(maxWidth: 160, maxHeight: 160)
                }
                ScrollView {
                    Text(hexDump(data))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 160)
                .background(.background.secondary)
            }
            HStack {
                Text("\(data.count) bytes").foregroundStyle(.secondary)
                Spacer()
                Button("Importar de arquivo…") {
                    let p = NSOpenPanel()
                    if p.runModal() == .OK, let url = p.url, let d = try? Data(contentsOf: url) { data = d }
                }
                Button("Exportar para arquivo…") {
                    let p = NSSavePanel()
                    p.nameFieldStringValue = request.attribute + ".bin"
                    if p.runModal() == .OK, let url = p.url { try? data.write(to: url) }
                }
                .disabled(data.isEmpty)
            }
        }
    }

    private func hexDump(_ d: Data) -> String {
        let bytes = Array(d.prefix(4096))
        var lines: [String] = []
        for off in stride(from: 0, to: bytes.count, by: 16) {
            let chunk = bytes[off..<min(off + 16, bytes.count)]
            let hex = chunk.map { String(format: "%02x", $0) }.joined(separator: " ")
            let ascii = String(chunk.map { (0x20...0x7e).contains($0) ? Character(UnicodeScalar($0)) : "." })
            lines.append(String(format: "%08x  ", off) + hex.padding(toLength: 48, withPad: " ", startingAt: 0) + " " + ascii)
        }
        if d.count > 4096 { lines.append("… (\(d.count - 4096) bytes restantes)") }
        return lines.joined(separator: "\n")
    }

    private func save() async {
        saving = true
        defer { saving = false }
        if isNT {
            var mods = NTHash.modifications(for: password, entry: entry, updatePwdLastSet: updatePwdLastSet,
                                            removeLM: hasLM && removeLM)
            if alsoUserPassword { mods.append(LDAPModification(.replace, "userPassword", strings: [hash.hash(password)])) }
            if await session.modify(dn, mods) { dismiss() }
            return
        }
        let newValue: Data
        if isPassword { newValue = Data(hash.hash(password).utf8) }
        else if binary { newValue = data }
        else { newValue = Data(text.utf8) }

        var mods: [LDAPModification] = []
        let existing = entry.attribute(request.attribute)?.values ?? []
        if let original = request.original {
            if original == newValue { dismiss(); return }
            if existing.count <= 1 {
                mods = [LDAPModification(.replace, request.attribute, [newValue])]
            } else {
                mods = [LDAPModification(.delete, request.attribute, [original]),
                        LDAPModification(.add, request.attribute, [newValue])]
            }
        } else {
            mods = [LDAPModification(.add, request.attribute, [newValue])]
        }
        if isUserPassword && isSamba && alsoSamba {
            mods += NTHash.modifications(for: password, entry: entry, updatePwdLastSet: true, removeLM: false)
        }
        if await session.modify(dn, mods) { dismiss() }
    }
}

// MARK: - Novo atributo

struct AddAttributeSheet: View {
    let session: BrowserSession
    let entry: LDAPEntry
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name = ""
    @ViewState private var value = ""
    @ViewState private var showAll = false

    private var suggestions: [String] {
        let schema = session.schema
        let oc = entry.objectClasses
        var list = schema.mustAttributes(for: oc) + schema.mayAttributes(for: oc)
        if showAll { list = schema.attributeTypes.filter { !$0.isOperational }.map(\.name) }
        let present = Set(entry.attributes.map { $0.name.lowercased() })
        let q = name.lowercased()
        return list.filter { (!present.contains($0.lowercased()) || name.lowercased() == "objectclass")
            && (q.isEmpty || $0.lowercased().contains(q)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Novo atributo").font(.headline)
            TextField("Nome do atributo", text: $name)
                .textFieldStyle(.roundedBorder)
            Toggle("Mostrar todos os atributos do schema (não só os permitidos pelas object classes)", isOn: $showAll)
                .font(.caption)
            List(suggestions, id: \.self) { s in
                Button {
                    name = s
                } label: {
                    HStack {
                        Text(s)
                        Spacer()
                        if let d = session.schema.attributeType(s)?.desc {
                            Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(height: 200)
            if session.schema.isBinary(name) {
                Text("Atributo binário: após criar com um valor provisório, edite-o para importar um arquivo.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if NTHash.isNTAttribute(name) {
                SecureField("Senha", text: $value)
                    .textFieldStyle(.roundedBorder)
                Text("Será gravado o hash NT da senha (32 dígitos hexadecimais em maiúsculas).")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                TextField("Valor", text: $value, axis: .vertical)
                    .lineLimit(1...6)
                    .textFieldStyle(.roundedBorder)
            }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Adicionar") {
                    Task {
                        let v = name.lowercased() == "userpassword"
                            ? (PasswordHash(rawValue: UserDefaults.standard.string(forKey: "defaultPasswordHash") ?? "") ?? .ssha).hash(value)
                            : NTHash.isNTAttribute(name) ? NTHash.hash(value) : value
                        if await session.modify(entry.dn, [LDAPModification(.add, name, strings: [v])]) { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty || value.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

struct LDIFPreviewSheet: View {
    let title: String
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading) {
            Text(title).font(.headline).lineLimit(1)
            ScrollView {
                Text(text)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(.background.secondary)
            HStack {
                Button("Copiar") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Spacer()
                Button("Fechar") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640, height: 480)
    }
}
