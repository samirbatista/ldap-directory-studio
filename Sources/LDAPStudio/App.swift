import AppKit
import LDAPKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Necessário quando executado via `swift run` (fora de um .app).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Modelo do app (definido quando a janela aparece); arquivos abertos antes disso esperam.
    @MainActor var model: AppModel? {
        didSet {
            guard let model else { return }
            pending.forEach { ConnectionFiles.read($0, model: model) }
            pending = []
            model.updater.checkOnLaunch()
        }
    }
    @MainActor private var pending: [URL] = []

    /// Arquivo de conexões aberto pelo Finder ("Abrir com") ou solto no ícone do Dock.
    /// Tratado aqui (e não com onOpenURL) para não abrir uma janela nova a cada arquivo.
    @MainActor func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL {
            if let model { ConnectionFiles.read(url, model: model) } else { pending.append(url) }
        }
    }
}

@main
struct LDAPStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @ViewState private var model = AppModel()

    var body: some Scene {
        WindowGroup("LDAP Directory Studio", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1000, minHeight: 600)
                .updatePrompts(model.updater)
                .onAppear { delegate.model = model }
        }
        .defaultSize(width: 1360, height: 840)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
        }
    }
}

struct AppCommands: Commands {
    let model: AppModel
    @FocusedValue(\.session) var session: BrowserSession?

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Verificar atualizações…") { model.updater.checkNow() }
                .disabled(model.updater.isBusy && model.updater.showsProgress)
        }
        CommandGroup(replacing: .newItem) {
            Button("Nova conexão…") { model.newConnection() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Importar conexões…") { ConnectionFiles.chooseAndRead(model: model) }
            Button("Importar do Apache Directory Studio") {
                ConnectionFiles.read(ConnectionTransfer.apacheDSDefaultFile, model: model)
            }
            .disabled(!FileManager.default.fileExists(atPath: ConnectionTransfer.apacheDSDefaultFile.path))
            Button("Exportar conexões…") { model.exportingConnections = true }
                .disabled(model.store.connections.isEmpty)
        }
        CommandMenu("LDAP") {
            Button("Atualizar entrada") {
                guard let s = session else { return }
                Task {
                    await s.refreshEntry()
                    if let dn = s.selectedDN { await s.refreshNode(dn) }
                }
            }
            .keyboardShortcut("r")
            .disabled(session == nil)

            Button("Adicionar/remover dos favoritos") {
                if let s = session, let dn = s.selectedDN { s.toggleBookmark(dn) }
            }
            .keyboardShortcut("d")
            .disabled(session?.selectedDN == nil)

            Button("Recortar entrada") {
                if let s = session, let dn = s.selectedDN, !dn.isEmpty {
                    model.entryClipboard = EntryClipboard(ref: EntryRef(connectionID: s.id, dn: dn), mode: .move)
                }
            }
            .keyboardShortcut("x", modifiers: [.command, .option])
            .disabled(session?.selectedDN?.isEmpty != false)

            Button("Copiar entrada") {
                if let s = session, let dn = s.selectedDN, !dn.isEmpty {
                    model.entryClipboard = EntryClipboard(ref: EntryRef(connectionID: s.id, dn: dn), mode: .copy)
                }
            }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(session?.selectedDN?.isEmpty != false)

            Button("Colar entrada aqui") {
                if let s = session, let dn = s.selectedDN { model.paste(into: s, parent: dn) }
            }
            .keyboardShortcut("v", modifiers: [.command, .option])
            .disabled(session?.selectedDN?.isEmpty != false || model.entryClipboard == nil)

            Divider()

            Button("Marcar como A para comparação") {
                if let s = session, let dn = s.selectedDN { model.compareA = EntryRef(connectionID: s.id, dn: dn) }
            }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            .disabled(session?.selectedDN == nil)

            Button("Comparar com A") {
                if let s = session, let dn = s.selectedDN, let a = model.compareA {
                    model.comparison = ComparisonRequest(a: a, b: EntryRef(connectionID: s.id, dn: dn))
                }
            }
            .keyboardShortcut("k")
            .disabled(session?.selectedDN == nil || model.compareA == nil)

            Button("Trocar senha da entrada…") { session?.requestPasswordChange(for: session?.currentEntry?.dn) }
                .disabled(session.map { s in
                    guard let e = s.currentEntry, !e.dn.isEmpty else { return true }
                    return !(s.supportsPasswordModify || (s.isActiveDirectory && ActiveDirectory.isAccount(e)))
                } ?? true)
            Button("Trocar minha senha…") { session?.requestPasswordChange(for: nil) }
                .disabled(session?.canChangeOwnPassword != true)
            if let s = session, s.isActiveDirectory {
                Menu("Conta do Active Directory") {
                    if let e = s.currentEntry, ActiveDirectory.isAccount(e) {
                        ADAccountMenuItems(session: s, entry: e)
                    } else {
                        Text("Selecione um usuário ou computador")
                    }
                }
            }

            Divider()

            Button("Buscar…") { session?.prepareSearch(base: session?.selectedDN ?? session?.roots.dropFirst().first?.dn ?? "") }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(session == nil)

            Divider()
            Button("Importar LDIF…") { if let s = session { LDIFActions.importFile(into: s) } }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(session == nil)
            Button("Exportar subárvore em LDIF…") {
                if let s = session, let dn = s.selectedDN { LDIFActions.exportFile(from: s, base: dn, scope: .subtree) }
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(session?.selectedDN == nil)

            Divider()
            ForEach(DetailMode.allCases) { mode in
                Button(mode.rawValue) { session?.detailMode = mode }
                    .keyboardShortcut(KeyEquivalent(Character("\(DetailMode.allCases.firstIndex(of: mode)! + 1)")))
                    .disabled(session == nil)
            }
        }
    }
}

struct SessionKey: FocusedValueKey { typealias Value = BrowserSession }

extension FocusedValues {
    var session: BrowserSession? {
        get { self[SessionKey.self] }
        set { self[SessionKey.self] = newValue }
    }
}

struct SettingsView: View {
    @AppStorage("defaultPasswordHash") private var defaultHash = PasswordHash.ssha.rawValue
    @AppStorage("showOperationalByDefault") private var showOperational = false
    @AppStorage(Updater.autoCheckKey) private var checkUpdates = true

    var body: some View {
        Form {
            Picker("Hash padrão para senhas", selection: $defaultHash) {
                ForEach(PasswordHash.allCases) { Text($0.rawValue).tag($0.rawValue) }
            }
            Toggle("Mostrar atributos operacionais por padrão", isOn: $showOperational)
            Toggle("Verificar atualizações ao abrir o app", isOn: $checkUpdates)
                .help("Procura uma versão nova nas releases do GitHub, baixa o instalador e o abre para você atualizar.")
        }
        .padding(20)
        .frame(width: 520)
    }
}
