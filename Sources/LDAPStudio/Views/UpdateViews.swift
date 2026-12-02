import AppKit
import LDAPKit
import SwiftUI

/// Avisos da atualização automática: instalador aberto, já na versão mais nova, erro e progresso.
struct UpdatePrompts: ViewModifier {
    @Bindable var updater: Updater

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: Binding(get: { updater.prompt != nil }, set: { if !$0 { updater.prompt = nil } }),
                   presenting: updater.prompt) { prompt in
                switch prompt {
                case .ready(let release):
                    // O alerta do macOS mostra no máximo três botões (o de cancelar entra entre eles).
                    Button("Encerrar o app para instalar") { NSApp.terminate(nil) }
                    Button("Pular esta versão") { updater.skip(release) }
                    Button("Depois", role: .cancel) {}
                case .upToDate, .failed:
                    Button("OK", role: .cancel) {}
                }
            } message: { prompt in
                switch prompt {
                case .ready(let release):
                    Text("""
                    O instalador da versão \(release.tagName) foi baixado e aberto. Encerre este app, arraste \
                    o LDAP Directory Studio para Aplicativos na janela do instalador e confirme a substituição. \
                    Depois, abra o app de novo.

                    Versão atual: \(updater.currentLabel). Novidades: \(release.htmlURL.absoluteString)
                    """)
                case .upToDate:
                    Text("Você já está na versão mais recente (\(updater.currentLabel)).")
                case .failed(let message):
                    Text(message)
                }
            }
            .sheet(isPresented: Binding(get: { updater.showsProgress && updater.isBusy }, set: { if !$0 { updater.cancel() } })) {
                UpdateProgressSheet(updater: updater)
            }
    }

    private var title: String {
        switch updater.prompt {
        case .ready: return "Nova versão disponível"
        case .upToDate: return "Nenhuma atualização"
        case .failed: return "Não foi possível verificar atualizações"
        case nil: return ""
        }
    }
}

struct UpdateProgressSheet: View {
    let updater: Updater

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text(status)
            }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { updater.cancel() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private var status: String {
        switch updater.phase {
        case .downloading(let tag): return "Baixando a versão \(tag)…"
        default: return "Procurando atualizações…"
        }
    }
}

extension View {
    func updatePrompts(_ updater: Updater) -> some View { modifier(UpdatePrompts(updater: updater)) }
}
