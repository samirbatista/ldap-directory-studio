import LDAPKit
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var columnVisibility = NavigationSplitViewVisibility.all

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columnVisibility) {
            ConnectionsSidebar()
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 320)
        } content: {
            Group {
                if let session = model.selectedSession {
                    DITTreeView(session: session)
                } else {
                    ContentUnavailableView("Nenhuma conexão aberta", systemImage: "network",
                                           description: Text("Selecione uma conexão e clique em Conectar."))
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 600)
        } detail: {
            if let session = model.selectedSession {
                SessionDetailView(session: session)
            } else {
                WelcomeView()
            }
        }
        .focusedSceneValue(\.session, model.selectedSession)
        .navigationTitle(model.selectedSession?.config.name ?? "LDAP Directory Studio")
        .sheet(item: $model.editing) { config in
            ConnectionEditor(config: config)
        }
        .sheet(item: $model.comparison) { req in
            CompareView(request: req)
        }
        .sheet(item: $model.connectionImport) { req in
            ImportConnectionsSheet(request: req)
        }
        .sheet(isPresented: $model.exportingConnections) {
            ExportConnectionsSheet()
        }
        .sheet(item: $model.transfer) { req in
            TransferSheet(request: req)
        }
        .sheet(item: $model.passwordPrompt) { config in
            PasswordPrompt(config: config)
        }
        .sheet(item: $model.kerberosPrompt) { config in
            KerberosTicketSheet(principal: config.kerberosPrincipal,
                                subtitle: "\(config.name) usa \(config.saslMechanism) e não há ticket válido.") { _ in
                model.connect(config, password: "")
            }
        }
    }
}

struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            // Ícone do app (Resources/AppIcon.icns); fora de um .app (swift run) cai no ícone genérico.
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
            Text("LDAP Directory Studio").font(.largeTitle.bold())
            Text("Navegador e editor de diretórios LDAP nativo para macOS.")
                .foregroundStyle(.secondary)
            Button("Nova conexão…") { model.newConnection() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SessionDetailView: View {
    @Bindable var session: BrowserSession

    var body: some View {
        Group {
            switch session.state {
            case .connecting:
                ProgressView("Conectando a \(session.config.url)…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let msg):
                ContentUnavailableView {
                    Label("Falha na conexão", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(msg).textSelection(.enabled)
                } actions: {
                    Button("Tentar novamente") { Task { await session.connect() } }
                }
            case .disconnected:
                ContentUnavailableView("Desconectado", systemImage: "bolt.horizontal.circle")
            case .connected:
                switch session.detailMode {
                case .entry: EntryEditorView(session: session)
                case .search: SearchView(session: session)
                case .ldif: LDIFEditorView(session: session)
                case .schema: SchemaBrowserView(session: session)
                case .access: AccessControlView(session: session)
                case .log: LogView(session: session)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Modo", selection: $session.detailMode) {
                    ForEach(DetailMode.allCases) { m in
                        Label(m.rawValue, systemImage: m.symbol).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelStyle(.titleAndIcon)
                .disabled(session.state != .connected)
            }
        }
        .sheet(item: $session.passwordChange) { req in
            ChangePasswordSheet(session: session, request: req)
        }
        .alert("Erro LDAP", isPresented: Binding(get: { session.errorMessage != nil },
                                                  set: { if !$0 { session.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(session.errorMessage ?? "")
        }
    }
}
