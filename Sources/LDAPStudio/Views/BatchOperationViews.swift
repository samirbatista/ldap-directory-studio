import LDAPKit
import SwiftUI

/// Operação em lote sobre resultados de busca (modificar atributos ou excluir entradas).
struct BatchOperationSheet: View {
    enum Kind: String, CaseIterable, Identifiable {
        case modify = "Modificar atributos", delete = "Excluir entradas"
        var id: String { rawValue }
    }

    struct EditableStep: Identifiable {
        let id = UUID()
        var operation: LDAPModification.Operation = .replace
        var attribute = ""
        var values = ""     // um valor por linha

        var step: BatchOperation.Step {
            BatchOperation.Step(operation, attribute.trimmingCharacters(in: .whitespaces),
                                values.split(separator: "\n", omittingEmptySubsequences: true).map(String.init), id: id)
        }
    }

    @Environment(\.dismiss) private var dismiss
    let session: BrowserSession
    let allDNs: [String]
    let selectedDNs: [String]

    @ViewState private var onlySelected = false
    @ViewState private var kind = Kind.modify
    @ViewState private var steps = [EditableStep()]
    @ViewState private var skipNoOps = true
    @ViewState private var continueOnError = true
    @ViewState private var recursive = false
    @ViewState private var preview: String? = nil
    @ViewState private var confirmingDelete = false
    @ViewState private var task: Task<Void, Never>? = nil
    @ViewState private var done = 0
    @ViewState private var summary: BatchOperation.Summary? = nil

    private var dns: [String] { onlySelected ? selectedDNs : allDNs }
    private var running: Bool { task != nil }
    private var problem: BatchOperation.Problem? { kind == .modify ? BatchOperation.validate(steps.map(\.step)) : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Operação em lote", systemImage: "square.stack.3d.down.forward").font(.headline)
            HStack {
                Picker("Entradas", selection: $onlySelected) {
                    Text("Todos os resultados (\(allDNs.count))").tag(false)
                    Text("Selecionados (\(selectedDNs.count))").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(selectedDNs.isEmpty || running || summary != nil)
                .fixedSize()
                Spacer()
                Picker("", selection: $kind) {
                    ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(running || summary != nil)
            }

            if let summary {
                results(summary)
            } else if kind == .modify {
                modifyForm
            } else {
                deleteForm
            }

            if running {
                ProgressView(value: Double(done), total: Double(max(dns.count, 1))) {
                    Text("\(done) de \(dns.count)").font(.caption)
                }
            }

            HStack {
                if summary == nil, kind == .modify {
                    Button("Prévia") { Task { await makePreview() } }
                        .disabled(problem != nil || running || dns.isEmpty)
                }
                Spacer()
                if running {
                    Button("Interromper") { task?.cancel() }
                } else if summary != nil {
                    Button("Fechar") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    if kind == .modify {
                        Button("Aplicar a \(dns.count) entrada(s)") { start() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(problem != nil || dns.isEmpty)
                    } else {
                        Button("Excluir \(dns.count) entrada(s)…", role: .destructive) { confirmingDelete = true }
                            .disabled(dns.isEmpty)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 640)
        .interactiveDismissDisabled(running)
        .onAppear { onlySelected = selectedDNs.count > 1 }
        .confirmationDialog("Excluir \(dns.count) entrada(s)\(recursive ? " e as subárvores" : "")?",
                            isPresented: $confirmingDelete) {
            Button("Excluir", role: .destructive) { start() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("A exclusão não pode ser desfeita.")
        }
    }

    // MARK: Modificar

    private var modifyForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach($steps) { $s in
                        HStack(alignment: .top, spacing: 8) {
                            Picker("", selection: $s.operation) {
                                Text("Substituir").tag(LDAPModification.Operation.replace)
                                Text("Adicionar").tag(LDAPModification.Operation.add)
                                Text("Remover").tag(LDAPModification.Operation.delete)
                            }
                            .labelsHidden()
                            .frame(width: 110)
                            TextField("atributo", text: $s.attribute)
                                .textFieldStyle(.roundedBorder)
                                .font(.body.monospaced())
                                .frame(width: 150)
                            TextField(placeholder(for: s.operation), text: $s.values, axis: .vertical)
                                .textFieldStyle(.roundedBorder)
                                .font(.body.monospaced())
                                .lineLimit(1...4)
                            Button {
                                steps.removeAll { $0.id == s.id }
                            } label: { Label("Remover alteração", systemImage: "minus.circle").labelStyle(.iconOnly) }
                                .buttonStyle(.borderless)
                                .iconHitArea()
                                .disabled(steps.count == 1)
                        }
                    }
                }
            }
            .frame(height: min(CGFloat(steps.count) * 30 + CGFloat(steps.map { $0.values.filter { $0 == "\n" }.count }.reduce(0, +)) * 16, 170))
            Button { steps.append(EditableStep()) } label: { Label("Alteração", systemImage: "plus") }
                .buttonStyle(.borderless)
            Text("Um valor por linha. Use {atributo}, {rdn} ou {dn} para usar valores de cada entrada — ex.: mail = {uid}@exemplo.com. Remover sem valores apaga o atributo inteiro.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Pular o que não mudaria nada (valor já existe, valor a remover ausente…)", isOn: $skipNoOps)
            Toggle("Continuar quando uma entrada falhar", isOn: $continueOnError)
            if let problem {
                Label(problem.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
            }
            if let preview {
                ScrollView {
                    Text(preview).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 140)
                .padding(6)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .onChange(of: steps.map(\.step)) { preview = nil }
        .onChange(of: skipNoOps) { preview = nil }
        .onChange(of: onlySelected) { preview = nil }
    }

    private func placeholder(for op: LDAPModification.Operation) -> String {
        switch op {
        case .replace: return "novo(s) valor(es) — vazio apaga"
        case .add: return "valor(es) a adicionar"
        case .delete: return "valor(es) a remover — vazio apaga tudo"
        }
    }

    // MARK: Excluir

    private var deleteForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Incluir as subárvores (excluir também os filhos de cada entrada)", isOn: $recursive)
            Toggle("Continuar quando uma entrada falhar", isOn: $continueOnError)
            Label("As entradas são excluídas das mais profundas para as mais rasas. A operação não pode ser desfeita; exporte em LDIF antes se quiser uma cópia.",
                  systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            List(dns.prefix(200), id: \.self) { Text($0).font(.caption.monospaced()) }
                .frame(height: 140)
        }
    }

    // MARK: Resultado

    private func results(_ s: BatchOperation.Summary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                Label("\(s.applied) \(kind == .modify ? "alterada(s)" : "excluída(s)")", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                if kind == .modify { Label("\(s.unchanged) sem alteração", systemImage: "equal.circle").foregroundStyle(.secondary) }
                Label("\(s.failed.count) com erro", systemImage: "xmark.octagon.fill").foregroundStyle(s.failed.isEmpty ? Color.secondary : Color.red)
            }
            if s.cancelled || s.outcomes.count < dns.count {
                Text(s.cancelled ? "Interrompida: \(dns.count - s.outcomes.count) entrada(s) não processada(s)."
                                 : "Parou no primeiro erro: \(dns.count - s.outcomes.count) entrada(s) não processada(s).")
                    .font(.callout).foregroundStyle(.orange)
            }
            if !s.failed.isEmpty {
                List(s.failed) { o in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(o.dn).font(.caption.monospaced())
                        if case .failed(let msg) = o.status { Text(msg).font(.caption).foregroundStyle(.red) }
                    }
                }
                .frame(height: 160)
            }
            Text("As alterações aplicadas estão no Log em formato LDIF.").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Ações

    private func makePreview() async {
        let steps = steps.map(\.step)
        preview = await BatchOperation.preview(steps, dns: dns, skipNoOps: skipNoOps, on: session.connection)
    }

    private func start() {
        let dns = dns, steps = steps.map(\.step), skip = skipNoOps, cont = continueOnError
        let recursive = recursive, kind = kind, session = session
        done = 0
        task = Task {
            let progress: @Sendable (Int) async -> Void = { n in await MainActor.run { done = n } }
            let s: BatchOperation.Summary
            if kind == .modify {
                s = await BatchOperation.modify(steps, dns: dns, skipNoOps: skip, continueOnError: cont,
                                                on: session.connection, progress: progress)
            } else {
                let c = session.connection
                let treeDelete = recursive && session.adInfo?.supportsTreeDelete == true
                s = await BatchOperation.delete(dns: dns, continueOnError: cont, deleteOne: { dn in
                    if treeDelete { try await c.treeDelete(dn: dn) }
                    else if recursive { _ = try await c.deleteRecursive(dn: dn) }
                    else { try await c.delete(dn: dn) }
                }, progress: progress)
            }
            await session.afterBatch(s, kind: kind == .modify ? "modificação" : (recursive ? "exclusão recursiva" : "exclusão"))
            summary = s
            task = nil
        }
    }
}

extension BrowserSession {
    /// Registra o lote no log e atualiza resultados, árvore e entrada aberta.
    func afterBatch(_ s: BatchOperation.Summary, kind: String) async {
        let header = "# Operação em lote (\(kind)): \(s.applied) aplicada(s), \(s.unchanged) sem alteração, \(s.failed.count) erro(s)"
        if s.applied > 0 { addLog(.modification, header + "\n" + s.appliedLDIF) } else { addLog(.info, header) }
        for f in s.failed { if case .failed(let m) = f.status { addLog(.error, "\(f.dn): \(m)") } }

        let deleted = Set(s.outcomes.filter { $0.status == .applied && $0.modifications.isEmpty }.map { $0.dn.lowercased() })
        if !deleted.isEmpty {
            searchResults.removeAll { deleted.contains($0.dn.lowercased()) }
            for parent in Set(deleted.map { DN.parent($0) }) { await refreshNode(parent) }
            if let sel = selectedDN?.lowercased(), deleted.contains(where: { sel == $0 || DN.isDescendant(sel, of: $0) }) {
                selectedDN = nil
            }
        } else if s.applied > 0 {
            // Recarrega os resultados alterados (os atributos mostrados podem ter mudado).
            let changed = Set(s.outcomes.filter { $0.status == .applied }.map { $0.dn.lowercased() })
            let attrs = searchParams.attributes.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
            for (i, e) in searchResults.enumerated() where changed.contains(e.dn.lowercased()) {
                if let fresh = try? await connection.entry(e.dn, attributes: attrs.isEmpty ? ["*"] : attrs) {
                    searchResults[i] = fresh
                }
            }
            if let sel = selectedDN, changed.contains(sel.lowercased()) { await loadSelectedEntry() }
        }
    }
}
