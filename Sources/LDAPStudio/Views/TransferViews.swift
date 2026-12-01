import AppKit
import LDAPKit
import SwiftUI
import UniformTypeIdentifiers

/// Pedido de mover/copiar (vindo de arrastar e soltar ou de recortar/colar).
struct TransferRequest: Identifiable {
    let id = UUID()
    var source: EntryRef
    var targetParent: EntryRef
    var mode: EntryTransfer.Mode
}

/// Área de transferência interna de entradas (recortar/copiar → colar).
struct EntryClipboard: Equatable {
    var ref: EntryRef
    var mode: EntryTransfer.Mode
}

/// Soltar uma entrada sobre um nó da árvore.
struct EntryDropDelegate: DropDelegate {
    let model: AppModel
    let session: BrowserSession
    let target: TreeNode
    @Binding var isTargeted: Bool

    private var mode: EntryTransfer.Mode {
        guard let drag = model.dragging else { return .move }
        return drag.connectionID != session.id || NSEvent.modifierFlags.contains(.option) ? .copy : .move
    }

    private var problem: EntryTransfer.Problem? {
        guard let drag = model.dragging else { return .rootDSE }
        if target.isRootDSE { return .rootDSE }
        return EntryTransfer.validate(source: drag.dn, targetParent: target.dn, mode: mode,
                                      sameConnection: drag.connectionID == session.id)
    }

    func validateDrop(info: DropInfo) -> Bool { model.dragging != nil && problem == nil }

    func dropEntered(info: DropInfo) { isTargeted = validateDrop(info: info) }
    func dropExited(info: DropInfo) { isTargeted = false }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        isTargeted = validateDrop(info: info)
        guard isTargeted else { return DropProposal(operation: .forbidden) }
        return DropProposal(operation: mode == .copy ? .copy : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard let drag = model.dragging, problem == nil else { return false }
        model.transfer = TransferRequest(source: drag, targetParent: EntryRef(connectionID: session.id, dn: target.dn), mode: mode)
        model.dragging = nil
        return true
    }
}

/// Confirmação e execução de mover/copiar.
struct TransferSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: TransferRequest

    @ViewState private var newRDN = ""
    @ViewState private var includeSubtree = true
    @ViewState private var deleteOldRDN = true
    @ViewState private var count: Int? = nil
    @ViewState private var hasChildren = false
    @ViewState private var working = false
    @ViewState private var error: String? = nil
    @ViewState private var offerCopyThenDelete = false

    private var sourceSession: BrowserSession? { model.sessions[request.source.connectionID] }
    private var targetSession: BrowserSession? { model.sessions[request.targetParent.connectionID] }
    private var sameConnection: Bool { request.source.connectionID == request.targetParent.connectionID }
    private var isMove: Bool { request.mode == .move }

    private var problem: EntryTransfer.Problem? {
        EntryTransfer.validate(source: request.source.dn, targetParent: request.targetParent.dn, mode: request.mode,
                               sameConnection: sameConnection, newRDN: newRDN)
    }

    private var destination: String {
        EntryTransfer.destinationDN(source: request.source.dn, targetParent: request.targetParent.dn, newRDN: newRDN)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(isMove ? "Mover entrada" : "Copiar entrada", systemImage: isMove ? "arrow.right.doc.on.clipboard" : "doc.on.doc")
                .font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Text("Origem").foregroundStyle(.secondary)
                    Text(model.label(for: request.source) + "\n" + request.source.dn).font(.callout.monospaced()).textSelection(.enabled)
                }
                GridRow {
                    Text("Destino").foregroundStyle(.secondary)
                    Text((sameConnection ? "" : (targetSession?.config.name ?? "?") + "\n") + destination)
                        .font(.callout.monospaced()).textSelection(.enabled)
                }
            }
            Form {
                TextField("RDN no destino", text: $newRDN).font(.body.monospaced())
                if isMove {
                    if newRDN.caseInsensitiveCompare(DN.rdn(request.source.dn)) != .orderedSame {
                        Toggle("Remover o valor antigo do RDN (deleteoldrdn)", isOn: $deleteOldRDN)
                    }
                    if hasChildren {
                        Text("A entrada tem filhos: a subárvore inteira será movida (o servidor precisa suportar mover subárvores).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Toggle("Incluir a subárvore", isOn: $includeSubtree).disabled(!hasChildren)
                    Text("Atributos operacionais (ex.: entryUUID, createTimestamp) não são copiados; senhas são copiadas como estão (hash).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .frame(height: isMove ? 120 : 150)
            if let count, !isMove {
                Text("\(includeSubtree ? count : 1) entrada(s) serão criadas.").font(.callout)
            }
            if let p = problem {
                Label(p.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
            }
            if let error {
                Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled)
            }
            HStack {
                if offerCopyThenDelete {
                    Button("Copiar e excluir o original…") { Task { await copyThenDelete() } }
                        .help("Alternativa quando o servidor não move subárvores; os atributos operacionais são recriados")
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isMove ? "Mover" : "Copiar") { Task { await perform() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil || working || sourceSession == nil || targetSession == nil)
            }
        }
        .padding(20)
        .frame(width: 560)
        .task { await prepare() }
    }

    private func prepare() async {
        newRDN = DN.rdn(request.source.dn)
        guard let s = sourceSession else { error = "A conexão de origem não está aberta."; return }
        hasChildren = await s.countChildren(request.source.dn) > 0
        includeSubtree = hasChildren
        if !isMove {
            count = (try? await EntryTransfer.read(request.source.dn, subtree: true, from: s.connection))?.count
        }
    }

    private func perform() async {
        guard let target = targetSession else { return }
        working = true
        defer { working = false }
        error = nil
        if isMove {
            let rdn = newRDN.trimmingCharacters(in: .whitespaces)
            do {
                // Chama a conexão direto para tratar o erro aqui (e oferecer a alternativa).
                try await target.connection.rename(dn: request.source.dn, newRDN: rdn,
                                                   newParent: request.targetParent.dn, deleteOldRDN: deleteOldRDN)
            } catch let e as LDAPError {
                error = e.localizedDescription
                // notAllowedOnNonLeaf (66), unwillingToPerform (53), affectsMultipleDSAs (71)
                offerCopyThenDelete = hasChildren && [66, 53, 71].contains(e.code)
                return
            } catch {
                self.error = error.localizedDescription
                return
            }
            await target.afterMove(from: request.source.dn, to: destination, newRDN: rdn, newParent: request.targetParent.dn,
                                   deleteOldRDN: deleteOldRDN)
            dismiss()
        } else {
            if await copy() { dismiss() }
        }
    }

    @discardableResult
    private func copy() async -> Bool {
        guard let source = sourceSession, let target = targetSession else { return false }
        do {
            let entries = try await EntryTransfer.read(request.source.dn, subtree: includeSubtree, from: source.connection)
            let schema = target.schema
            var exclude = Set(entries.flatMap { $0.attributes.map { $0.name.lowercased() } }.filter { n in
                schema.attributeType(n)?.isOperational == true || EntryEditorView.knownOperational.contains(n)
            })
            exclude.remove("objectclass")
            let plan = EntryTransfer.copyPlan(entries: entries, source: request.source.dn,
                                              targetParent: request.targetParent.dn, newRDN: newRDN, exclude: exclude)
            let result = await EntryTransfer.create(plan, on: target.connection)
            if let f = result.failed.first {
                await EntryTransfer.rollback(result.created, on: target.connection)
                error = "Falha ao criar \(f.dn): \(f.error)" + (result.created.isEmpty ? "" : "\nAs \(result.created.count) entrada(s) já criadas foram removidas.")
                return false
            }
            target.addLog(.modification, "# Cópia de \(request.source.dn) (\(model.label(for: request.source)))\n"
                          + plan.map { LDIF.addRecord($0) }.joined(separator: "\n"))
            await target.refreshNode(request.targetParent.dn)
            await target.reveal(destination)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func copyThenDelete() async {
        guard let source = sourceSession else { return }
        working = true
        defer { working = false }
        if await copy() {
            await source.deleteEntry(request.source.dn, recursive: true)
            dismiss()
        }
    }
}

extension BrowserSession {
    /// Atualiza árvore, favoritos e log depois de mover uma entrada.
    func afterMove(from dn: String, to newDN: String, newRDN: String, newParent: String, deleteOldRDN: Bool) async {
        var text = "dn: \(dn)\nchangetype: modrdn\nnewrdn: \(newRDN)\ndeleteoldrdn: \(deleteOldRDN ? 1 : 0)"
        if DN.parent(dn).lowercased() != newParent.lowercased() { text += "\nnewsuperior: \(newParent)" }
        addLog(.modification, text)
        updateLibrary { $0.entryMoved(from: dn, to: newDN) }
        await refreshNode(DN.parent(dn))
        await refreshNode(newParent)
        await reveal(newDN)
    }
}

/// Recortar / copiar / colar entradas (alternativa ao arrastar, acessível pelo teclado).
struct TransferMenuItems: View {
    @Environment(AppModel.self) private var model
    let session: BrowserSession
    let dn: String

    var body: some View {
        Divider()
        Button("Recortar entrada") { model.entryClipboard = EntryClipboard(ref: EntryRef(connectionID: session.id, dn: dn), mode: .move) }
            .disabled(dn.isEmpty)
        Button("Copiar entrada") { model.entryClipboard = EntryClipboard(ref: EntryRef(connectionID: session.id, dn: dn), mode: .copy) }
            .disabled(dn.isEmpty)
        if let clip = model.entryClipboard {
            Button("Colar aqui: \(clip.mode == .move ? "mover" : "copiar") \(DN.rdn(clip.ref.dn))") { model.paste(into: session, parent: dn) }
                .disabled(dn.isEmpty)
        }
    }
}
