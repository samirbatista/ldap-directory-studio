import LDAPKit
import SwiftUI

struct SchemaBrowserView: View {
    let schema: LDAPSchema

    enum Kind: String, CaseIterable, Identifiable {
        case objectClasses = "Object classes", attributeTypes = "Tipos de atributo"
        case syntaxes = "Sintaxes", matchingRules = "Regras de comparação"
        var id: String { rawValue }
    }

    @ViewState private var kind: Kind = .objectClasses
    @ViewState private var query = ""
    @ViewState private var selection: SchemaDefinition.ID? = nil

    private var items: [SchemaDefinition] {
        let all: [SchemaDefinition]
        switch kind {
        case .objectClasses: all = schema.objectClasses
        case .attributeTypes: all = schema.attributeTypes
        case .syntaxes: all = schema.syntaxes
        case .matchingRules: all = schema.matchingRules
        }
        guard !query.isEmpty else { return all }
        return all.filter { d in
            d.oid.contains(query) || d.names.contains { $0.localizedCaseInsensitiveContains(query) }
                || (d.desc?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        if schema.isEmpty {
            ContentUnavailableView("Schema indisponível", systemImage: "list.bullet.rectangle",
                                   description: Text("O servidor não publicou o subschemaSubentry ou o usuário não tem permissão de leitura."))
        } else {
            HSplitView {
                VStack(spacing: 8) {
                    Picker("", selection: $kind) {
                        ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    TextField("Filtrar por nome, OID ou descrição", text: $query)
                        .textFieldStyle(.roundedBorder)
                    List(items, selection: $selection) { d in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.names.isEmpty ? (d.desc ?? d.oid) : d.name)
                            Text(d.oid).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        .tag(d.id)
                    }
                    Text("\(items.count) itens").font(.caption).foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(minWidth: 240, idealWidth: 280, maxWidth: 400)

                Group {
                    if let id = selection, let d = items.first(where: { $0.id == id }) ?? find(id) {
                        SchemaDetail(def: d, kind: kind, schema: schema) { name, k in
                            kind = k
                            query = ""
                            let target = k == .objectClasses ? schema.objectClass(name) : schema.attributeType(name)
                            selection = target?.id
                        }
                    } else {
                        ContentUnavailableView("Selecione um item", systemImage: "info.circle")
                    }
                }
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            }
            .onChange(of: kind) { _, _ in selection = nil }
        }
    }

    private func find(_ id: SchemaDefinition.ID) -> SchemaDefinition? {
        (schema.objectClasses + schema.attributeTypes).first { $0.id == id }
    }
}

struct SchemaDetail: View {
    let def: SchemaDefinition
    let kind: SchemaBrowserView.Kind
    let schema: LDAPSchema
    let navigate: (String, SchemaBrowserView.Kind) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(def.name).font(.title2.bold()).textSelection(.enabled)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    row("OID", def.oid)
                    if def.names.count > 1 { row("Nomes", def.names.joined(separator: ", ")) }
                    if let d = def.desc { row("Descrição", d) }
                    if kind == .objectClasses { row("Tipo", def.kind.rawValue) }
                    if let s = def.syntax {
                        row("Sintaxe", s + (schema.syntaxes.first { $0.oid == s }?.desc.map { " (\($0))" } ?? ""))
                    }
                    ForEach(["EQUALITY", "ORDERING", "SUBSTR", "USAGE"], id: \.self) { k in
                        if let v = def.fields[k]?.first { row(k.capitalized, v) }
                    }
                    if !def.flags.isEmpty { row("Flags", def.flags.sorted().joined(separator: ", ")) }
                }
                if !def.superiors.isEmpty {
                    links("Superior", def.superiors, kind == .objectClasses ? .objectClasses : .attributeTypes)
                }
                if kind == .objectClasses {
                    links("Obrigatórios (MUST)", def.must, .attributeTypes)
                    links("Opcionais (MAY)", def.may, .attributeTypes)
                    let inheritedMust = schema.mustAttributes(for: [def.name]).filter { m in !def.must.contains { $0.lowercased() == m.lowercased() } }
                    if !inheritedMust.isEmpty { links("Obrigatórios herdados", inheritedMust, .attributeTypes) }
                    let subs = schema.objectClasses.filter { $0.superiors.contains { s in def.names.contains { $0.lowercased() == s.lowercased() } } }
                    if !subs.isEmpty { links("Subclasses", subs.map(\.name), .objectClasses) }
                }
                if kind == .attributeTypes {
                    let users = schema.objectClasses.filter { oc in
                        (oc.must + oc.may).contains { a in def.names.contains { $0.lowercased() == a.lowercased() } }
                    }
                    if !users.isEmpty { links("Usado por", users.map(\.name), .objectClasses) }
                }
                GroupBox("Definição") {
                    Text(def.raw).font(.callout.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).textSelection(.enabled)
        }
    }

    private func links(_ title: String, _ names: [String], _ target: SchemaBrowserView.Kind) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            FlowLayout(spacing: 6) {
                ForEach(names, id: \.self) { n in
                    Button(n) { navigate(n, target) }
                        .buttonStyle(.link)
                }
            }
        }
    }
}

/// Layout simples que quebra linhas.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > width, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
        return CGSize(width: width, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}
