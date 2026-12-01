import AppKit
import LDAPKit
import SwiftUI

/// Referência a uma entrada numa conexão aberta.
struct EntryRef: Hashable, Identifiable {
    var connectionID: UUID
    var dn: String
    var id: String { connectionID.uuidString + "|" + dn }
}

struct ComparisonRequest: Identifiable {
    let id = UUID()
    var a: EntryRef
    var b: EntryRef
}

/// Ações de comparação reutilizadas pela árvore, editor, busca e favoritos.
struct CompareMenuItems: View {
    @Environment(AppModel.self) private var model
    let session: BrowserSession
    let dn: String

    var body: some View {
        if let a = model.compareA, !(a.connectionID == session.id && a.dn.caseInsensitiveCompare(dn) == .orderedSame) {
            Button("Comparar com A (\(model.label(for: a)))") {
                model.comparison = ComparisonRequest(a: a, b: EntryRef(connectionID: session.id, dn: dn))
            }
        }
        Button("Marcar como A para comparação") { model.compareA = EntryRef(connectionID: session.id, dn: dn) }
    }
}

struct CompareView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @ViewState var a: EntryRef
    @ViewState var b: EntryRef
    @ViewState private var dnA = ""
    @ViewState private var dnB = ""
    @ViewState private var entryA: LDAPEntry? = nil
    @ViewState private var entryB: LDAPEntry? = nil
    @ViewState private var errorA: String? = nil
    @ViewState private var errorB: String? = nil
    @ViewState private var ignoreCase = false
    @ViewState private var showOperational = false
    @ViewState private var onlyDifferences = true
    @ViewState private var selection = Set<AttributeDiff.ID>()
    @ViewState private var pending: PendingSync? = nil
    @ViewState private var loading = false

    struct PendingSync: Identifiable {
        let id = UUID()
        let toB: Bool
        let plan: EntryComparison.SyncPlan
        let target: EntryRef
    }

    init(request: ComparisonRequest) {
        _a = State(initialValue: request.a)
        _b = State(initialValue: request.b)
        _dnA = State(initialValue: request.a.dn)
        _dnB = State(initialValue: request.b.dn)
    }

    private var connected: [BrowserSession] {
        model.sessions.values.filter { $0.state == .connected }.sorted { $0.config.name < $1.config.name }
    }

    private func operational(_ entry: LDAPEntry?, _ ref: EntryRef) -> Set<String> {
        guard let entry else { return [] }
        let schema = model.sessions[ref.connectionID]?.schema ?? LDAPSchema()
        return Set(entry.attributes.map { $0.name.lowercased() }.filter { n in
            schema.attributeType(n)?.isOperational == true || (schema.attributeType(n) == nil && EntryEditorView.knownOperational.contains(n))
        })
    }

    private var hidden: Set<String> {
        showOperational ? [] : operational(entryA, a).union(operational(entryB, b))
    }

    private var diffs: [AttributeDiff] {
        guard let entryA, let entryB else { return [] }
        let all = EntryComparison.compare(entryA, entryB, ignoreCase: ignoreCase, exclude: hidden)
        return onlyDifferences ? all.filter { $0.status != .same } : all
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Comparar entradas").font(.title3.bold())
                Spacer()
                Toggle("Ignorar maiúsculas", isOn: $ignoreCase).toggleStyle(.checkbox)
                Toggle("Operacionais", isOn: $showOperational).toggleStyle(.checkbox)
                    .onChange(of: showOperational) { _, _ in Task { await loadBoth() } }
                Toggle("Só diferenças", isOn: $onlyDifferences).toggleStyle(.checkbox)
            }
            .padding([.horizontal, .top], 14)
            .padding(.bottom, 8)

            VStack(spacing: 6) {
                side("A", ref: $a, dn: $dnA, error: errorA)
                HStack {
                    Spacer()
                    Button { swap() } label: { Label("Trocar A ↔ B", systemImage: "arrow.up.arrow.down") }
                        .buttonStyle(.borderless).font(.caption)
                    Spacer()
                }
                side("B", ref: $b, dn: $dnB, error: errorB)
            }
            .padding(.horizontal, 14)

            summary.padding(.horizontal, 14).padding(.vertical, 6)
            Divider()
            table
            Divider()
            footer.padding(12)
        }
        .frame(width: 900, height: 560)
        .task { await loadBoth() }
        .sheet(item: $pending) { p in
            SyncConfirmSheet(pending: p, label: model.label(for: p.target)) {
                Task { await apply(p) }
            }
        }
    }

    // MARK: Partes

    private func side(_ title: String, ref: Binding<EntryRef>, dn: Binding<String>, error: String?) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.headline.monospaced()).frame(width: 18)
            Picker("", selection: ref.connectionID) {
                ForEach(connected) { s in Text(s.config.name).tag(s.id) }
            }
            .labelsHidden()
            .frame(width: 210)
            .onChange(of: ref.wrappedValue.connectionID) { _, _ in Task { await loadBoth() } }
            TextField("DN", text: dn)
                .textFieldStyle(.roundedBorder).font(.callout.monospaced())
                .onSubmit { ref.wrappedValue.dn = dn.wrappedValue; Task { await loadBoth() } }
            Button("Carregar") { ref.wrappedValue.dn = dn.wrappedValue; Task { await loadBoth() } }.fixedSize()
            if let error {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).help(error)
            }
        }
    }

    private var summary: some View {
        let all = (entryA != nil && entryB != nil)
            ? EntryComparison.compare(entryA!, entryB!, ignoreCase: ignoreCase, exclude: hidden) : []
        let counts = Dictionary(grouping: all, by: \.status).mapValues(\.count)
        return HStack(spacing: 14) {
            if loading { ProgressView().controlSize(.small) }
            if let e = errorA ?? errorB {
                Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout).lineLimit(2)
            } else if !all.isEmpty {
                badge(counts[.different] ?? 0, "diferentes", .orange)
                badge(counts[.onlyA] ?? 0, "só em A", .blue)
                badge(counts[.onlyB] ?? 0, "só em B", .purple)
                badge(counts[.same] ?? 0, "iguais", .secondary)
                if (counts[.different] ?? 0) + (counts[.onlyA] ?? 0) + (counts[.onlyB] ?? 0) == 0 {
                    Label("As entradas são iguais\(showOperational ? "" : " (sem contar operacionais)")", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green).font(.callout)
                }
            }
            Spacer()
        }
    }

    private func badge(_ n: Int, _ text: String, _ color: Color) -> some View {
        Text("\(n) \(text)").font(.callout).foregroundStyle(n == 0 ? .secondary : color)
    }

    private var table: some View {
        Table(diffs, selection: $selection) {
            TableColumn("Status") { (d: AttributeDiff) in
                Label(d.status.label, systemImage: icon(d.status))
                    .labelStyle(.iconOnly)
                    .foregroundStyle(color(d.status))
                    .help(d.status.label)
            }
            .width(min: 44, ideal: 44, max: 44)
            TableColumn("Atributo") { (d: AttributeDiff) in Text(d.name).fontWeight(d.status == .same ? .regular : .semibold) }
                .width(min: 110, ideal: 150, max: 240)
            TableColumn("A") { (d: AttributeDiff) in values(d.name, common: d.common, unique: d.onlyA, color: .blue) }
            TableColumn("B") { (d: AttributeDiff) in values(d.name, common: d.common, unique: d.onlyB, color: .purple) }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .overlay {
            if entryA != nil && entryB != nil && diffs.isEmpty {
                ContentUnavailableView("Nenhuma diferença", systemImage: "equal.circle",
                                       description: Text(onlyDifferences ? "Desmarque \"Só diferenças\" para ver todos os atributos." : ""))
            }
        }
    }

    /// Senhas nunca aparecem em claro: mostra só o esquema de hash.
    static func display(_ attribute: String, _ v: Data) -> String {
        guard attribute.lowercased() == "userpassword" || attribute.lowercased().hasPrefix("userpassword;") else {
            return LDAPValue.displayString(v)
        }
        let s = String(data: v, encoding: .utf8) ?? ""
        if s.hasPrefix("{"), let end = s.firstIndex(of: "}") { return String(s[...end]) + " ••••••••" }
        return "•••••••• (texto puro)"
    }

    private func values(_ attribute: String, common: [Data], unique: [Data], color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(common.enumerated()), id: \.offset) { _, v in
                Text(Self.display(attribute, v)).lineLimit(2).foregroundStyle(.secondary)
            }
            ForEach(Array(unique.enumerated()), id: \.offset) { _, v in
                Text(Self.display(attribute, v)).lineLimit(2)
                    .padding(.horizontal, 3)
                    .background(RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.15)))
            }
            if common.isEmpty && unique.isEmpty { Text("—").foregroundStyle(.tertiary) }
        }
        .textSelection(.enabled)
    }

    private var footer: some View {
        HStack {
            Text(selection.isEmpty ? "Selecione atributos para copiar entre as entradas." : "\(selection.count) atributo(s) selecionado(s)")
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Copiar A → B…") { prepare(toB: true) }.disabled(selection.isEmpty || entryA == nil || entryB == nil)
            Button("Copiar B → A…") { prepare(toB: false) }.disabled(selection.isEmpty || entryA == nil || entryB == nil)
            Button("Fechar") { dismiss() }.keyboardShortcut(.cancelAction)
        }
    }

    private func icon(_ s: AttributeDiff.Status) -> String {
        switch s {
        case .different: return "notequal.circle.fill"
        case .onlyA: return "a.circle.fill"
        case .onlyB: return "b.circle.fill"
        case .same: return "equal.circle"
        }
    }

    private func color(_ s: AttributeDiff.Status) -> Color {
        switch s {
        case .different: return .orange
        case .onlyA: return .blue
        case .onlyB: return .purple
        case .same: return .secondary
        }
    }

    // MARK: Ações

    private func swap() {
        (a, b) = (b, a)
        (dnA, dnB) = (dnB, dnA)
        (entryA, entryB) = (entryB, entryA)
        (errorA, errorB) = (errorB, errorA)
    }

    private func load(_ ref: EntryRef) async -> (LDAPEntry?, String?) {
        guard let s = model.sessions[ref.connectionID], s.state == .connected else {
            return (nil, "Conexão não está aberta.")
        }
        do {
            guard let e = try await s.connection.entry(ref.dn, attributes: showOperational ? ["*", "+"] : ["*"]) else {
                return (nil, "Entrada não encontrada: \(ref.dn)")
            }
            return (e, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    private func loadBoth() async {
        loading = true
        defer { loading = false }
        async let ra = load(a)
        async let rb = load(b)
        let (x, y) = await (ra, rb)
        (entryA, errorA) = x
        (entryB, errorB) = y
        selection = selection.filter { id in diffs.contains { $0.id == id } }
    }

    private func prepare(toB: Bool) {
        guard let entryA, let entryB else { return }
        let names = diffs.filter { selection.contains($0.id) }.map(\.name)
        let (source, target, ref) = toB ? (entryA, entryB, b) : (entryB, entryA, a)
        let readOnly = operational(target, ref)
        pending = PendingSync(toB: toB,
                              plan: EntryComparison.syncPlan(from: source, to: target, attributes: names, readOnly: readOnly),
                              target: ref)
    }

    private func apply(_ p: PendingSync) async {
        guard let s = model.sessions[p.target.connectionID], !p.plan.isEmpty else { return }
        if await s.modify(p.target.dn, p.plan.modifications) {
            await loadBoth()
        }
    }
}

struct SyncConfirmSheet: View {
    let pending: CompareView.PendingSync
    let label: String
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    /// Prévia sem expor senhas (o LDIF copiado/aplicado é o real).
    private var maskedLDIF: String {
        let masked = pending.plan.modifications.map { m -> LDAPModification in
            guard m.attribute.lowercased().hasPrefix("userpassword") else { return m }
            return LDAPModification(m.operation, m.attribute, strings: m.values.map { CompareView.display(m.attribute, $0) })
        }
        return LDIF.changeRecord(dn: pending.target.dn, modifications: masked)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(pending.toB ? "Copiar A → B" : "Copiar B → A").font(.headline)
            Text("As alterações abaixo serão aplicadas em \(label).").font(.callout)
            if pending.plan.isEmpty {
                Label("Nada a alterar: os atributos selecionados já são iguais.", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    Text(maskedLDIF)
                        .font(.callout.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(height: 220)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
            }
            ForEach(pending.plan.skipped, id: \.self) { s in
                Label(s, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Copiar LDIF") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(LDIF.changeRecord(dn: pending.target.dn, modifications: pending.plan.modifications), forType: .string)
                }
                .disabled(pending.plan.isEmpty)
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Aplicar") { confirm(); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(pending.plan.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}
