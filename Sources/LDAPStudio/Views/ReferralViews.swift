import LDAPKit
import SwiftUI

/// A entrada selecionada está em outro servidor (o servidor respondeu com um referral).
struct ReferralEntryView: View {
    @Environment(AppModel.self) private var model
    let session: BrowserSession

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "arrow.triangle.turn.up.right.diamond").font(.system(size: 40)).foregroundStyle(.tint)
            Text("A entrada está em outro servidor").font(.title3.bold())
            if let dn = session.selectedDN {
                Text(dn).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text("O servidor respondeu com um referral para:").font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(session.currentReferral, id: \.self) { url in
                    HStack {
                        Text(url).font(.callout.monospaced()).textSelection(.enabled).lineLimit(2)
                        Spacer()
                        Button("Abrir no servidor de destino") { model.openReferral(url, from: session) }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: 640)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            Button("Ler a entrada de lá (somente leitura)") { Task { await session.followCurrentReferral() } }
                .help("Conecta no servidor indicado com as credenciais desta conexão e mostra a entrada aqui")
            if session.config.referralHandling == .manual {
                Text("Para seguir sempre, escolha \"Seguir automaticamente\" em Referrals nas opções da conexão.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Faixa no editor quando a entrada mostrada veio de outro servidor.
struct RemoteEntryBanner: View {
    @Environment(AppModel.self) private var model
    let session: BrowserSession
    let server: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.turn.up.right.diamond").foregroundStyle(.tint)
            Text("Lida de \(server) seguindo um referral — somente leitura aqui.").font(.callout)
            Spacer()
            if let url = session.currentReferral.first {
                Button("Abrir no servidor de destino") { model.openReferral(url, from: session) }
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Botão "N referrals" da busca, com a lista para seguir ou abrir cada um.
struct SearchReferralsButton: View {
    @Environment(AppModel.self) private var model
    let session: BrowserSession
    @ViewState private var showing = false
    @ViewState private var following = false

    var body: some View {
        Button { showing = true } label: {
            Label("\(session.searchReferrals.count) referral(s)", systemImage: "arrow.triangle.turn.up.right.diamond")
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .help("Partes do resultado estão em outros servidores")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Referrals da busca").font(.headline)
                Text("Partes da árvore pesquisada estão em outros servidores.").font(.caption).foregroundStyle(.secondary)
                ForEach(session.searchReferrals, id: \.self) { url in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(url).font(.caption.monospaced()).textSelection(.enabled).lineLimit(2)
                            Spacer()
                            Button("Abrir") { showing = false; model.openReferral(url, from: session) }.controlSize(.small)
                        }
                        if let f = session.searchFollowed.first(where: { $0.url == url }) {
                            if let e = f.error {
                                Text(e).font(.caption).foregroundStyle(.red)
                            } else {
                                Text("\(f.entries.count) resultado(s) de \(f.server)").font(.caption).foregroundStyle(.green)
                            }
                        }
                    }
                }
                let extra = session.searchFollowed.filter { f in !session.searchReferrals.contains(f.url) }
                if !extra.isEmpty {
                    Text("+ \(extra.count) referral(s) encontrados nos servidores seguidos").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    if following { ProgressView().controlSize(.small) }
                    Button("Seguir todos aqui") {
                        Task { following = true; await session.followSearchReferrals(session.searchReferrals); following = false }
                    }
                    .disabled(following || session.searchReferrals.allSatisfy { u in session.searchFollowed.contains { $0.url == u } })
                }
                Text("Seguir usa as credenciais desta conexão nos servidores indicados.").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(width: 520)
        }
    }
}
