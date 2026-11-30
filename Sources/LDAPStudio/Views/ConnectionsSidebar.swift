import LDAPKit
import SwiftUI

struct ConnectionsSidebar: View {
    @Environment(AppModel.self) private var model
    @ViewState private var confirmDelete: LDAPConnectionConfig? = nil

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selectedConnectionID) {
            Section("Conexões") {
                ForEach(model.store.connections) { c in
                    ConnectionRow(config: c, session: model.sessions[c.id])
                        .tag(c.id)
                }
                .onMove { model.store.move(from: $0, to: $1) }
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first, let c = model.store.connections.first(where: { $0.id == id }) {
                menu(for: c)
            }
        } primaryAction: { ids in
            if let id = ids.first, let c = model.store.connections.first(where: { $0.id == id }) {
                model.connect(c)
            }
        }
        .overlay {
            if model.store.connections.isEmpty {
                VStack(spacing: 8) {
                    Text("Sem conexões").foregroundStyle(.secondary)
                    Button("Adicionar…") { model.newConnection() }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 4) {
                Button { model.newConnection() } label: { Label("Nova conexão", systemImage: "plus").labelStyle(.iconOnly).iconHitArea() }
                    .help("Nova conexão")
                Button {
                    if let id = model.selectedConnectionID, let c = model.store.connections.first(where: { $0.id == id }) {
                        confirmDelete = c
                    }
                } label: { Label("Remover conexão", systemImage: "minus").labelStyle(.iconOnly).iconHitArea() }
                    .disabled(model.selectedConnectionID == nil)
                    .help("Remover conexão")
                Button {
                    if let id = model.selectedConnectionID, let c = model.store.connections.first(where: { $0.id == id }) {
                        model.editing = c
                    }
                } label: { Label("Editar conexão", systemImage: "pencil").labelStyle(.iconOnly).iconHitArea() }
                    .disabled(model.selectedConnectionID == nil)
                    .help("Editar conexão")
                Spacer()
                if let id = model.selectedConnectionID, let c = model.store.connections.first(where: { $0.id == id }) {
                    if model.sessions[id] != nil {
                        Button("Desconectar") { model.disconnect(id) }
                    } else {
                        Button("Conectar") { model.connect(c) }
                            .keyboardShortcut(.return, modifiers: [.command])
                    }
                }
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
        .confirmationDialog("Remover a conexão \"\(confirmDelete?.name ?? "")\"?",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Remover", role: .destructive) {
                if let c = confirmDelete { model.delete(c.id) }
            }
        } message: {
            Text("A configuração e a senha salva no Keychain serão removidas. Os dados no servidor não são afetados.")
        }
    }

    @ViewBuilder
    private func menu(for c: LDAPConnectionConfig) -> some View {
        if model.sessions[c.id] != nil {
            Button("Desconectar") { model.disconnect(c.id) }
        } else {
            Button("Conectar") { model.connect(c) }
        }
        Divider()
        Button("Editar…") { model.editing = c }
        Button("Duplicar") { model.store.duplicate(c.id) }
        Divider()
        Button("Remover…", role: .destructive) { confirmDelete = c }
    }
}

struct ConnectionRow: View {
    let config: LDAPConnectionConfig
    let session: BrowserSession?

    var body: some View {
        HStack {
            Image(systemName: config.usesKerberos ? "key.horizontal" : (config.encryption == .none ? "server.rack" : "lock.shield"))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(config.name)
                Text("\(config.host):\(String(config.port))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            statusDot
        }
    }

    @ViewBuilder private var statusDot: some View {
        switch session?.state {
        case .connected: Circle().fill(.green).frame(width: 8, height: 8).help("Conectado")
        case .connecting: ProgressView().controlSize(.mini)
        case .failed: Circle().fill(.red).frame(width: 8, height: 8).help("Falha")
        default: EmptyView()
        }
    }
}
