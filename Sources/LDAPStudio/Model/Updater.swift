import AppKit
import CryptoKit
import Foundation
import LDAPKit
import Observation

/// Atualização automática pelas releases do GitHub: ao abrir o app, procura uma versão mais nova,
/// baixa o DMG, confere o SHA-256 publicado junto e abre o instalador para o usuário arrastar o app
/// para Aplicativos.
@Observable @MainActor
final class Updater {
    static let repository = "samirbatista/ldap-directory-studio"
    static let autoCheckKey = "checkForUpdatesOnLaunch"
    static let skippedKey = "skippedUpdateTag"

    enum Phase: Equatable {
        case idle, checking, downloading(String), ready(String)
    }

    enum Prompt: Identifiable {
        case ready(GitHubRelease), upToDate, failed(String)
        var id: String {
            switch self {
            case .ready(let r): return "ready-\(r.tagName)"
            case .upToDate: return "upToDate"
            case .failed(let m): return "failed-\(m)"
            }
        }
    }

    private(set) var phase: Phase = .idle
    /// Aviso a mostrar (instalador aberto, já atualizado ou erro).
    var prompt: Prompt?
    /// Progresso visível só quando o usuário pediu a verificação pelo menu.
    private(set) var showsProgress = false
    private var task: Task<Void, Never>?
    private var checkedOnLaunch = false

    /// Tag da release gravada no Info.plist pelo script de release (vazia em builds de desenvolvimento).
    let releaseTag = Bundle.main.object(forInfoDictionaryKey: "LDAPStudioReleaseTag") as? String ?? ""
    let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    var currentVersion: ReleaseVersion? { ReleaseVersion(releaseTag.isEmpty ? shortVersion : releaseTag) }
    var currentLabel: String { releaseTag.isEmpty ? "\(shortVersion) (desenvolvimento)" : releaseTag }
    var isBusy: Bool { phase == .checking || { if case .downloading = phase { return true }; return false }() }

    /// Verificação ao abrir o app: só em versões publicadas e se o ajuste estiver ligado.
    func checkOnLaunch() {
        guard !checkedOnLaunch else { return }
        checkedOnLaunch = true
        UserDefaults.standard.register(defaults: [Self.autoCheckKey: true])
        guard !releaseTag.isEmpty, UserDefaults.standard.bool(forKey: Self.autoCheckKey) else { return }
        start(userInitiated: false)
    }

    /// "Verificar atualizações…" no menu do app.
    func checkNow() { start(userInitiated: true) }

    func cancel() {
        task?.cancel()
        task = nil
        phase = .idle
        showsProgress = false
    }

    func skip(_ release: GitHubRelease) { UserDefaults.standard.set(release.tagName, forKey: Self.skippedKey) }

    private func start(userInitiated: Bool) {
        guard !isBusy else { showsProgress = showsProgress || userInitiated; return }
        showsProgress = userInitiated
        task = Task { await run(userInitiated: userInitiated) }
    }

    private func run(userInitiated: Bool) async {
        defer { if !Task.isCancelled { showsProgress = false; if phase == .checking { phase = .idle } } }
        guard let current = currentVersion else {
            if userInitiated { prompt = .failed("Não foi possível ler a versão deste app (\(currentLabel)).") }
            return
        }
        phase = .checking
        do {
            // Builds de desenvolvimento são tratados como pré-release: veem as betas publicadas.
            let pre = current.isPrerelease || releaseTag.isEmpty
            let releases = try await fetchReleases(newerThan: current, includePrereleases: pre)
            try Task.checkCancellation()
            guard let release = AppUpdate.newest(in: releases, newerThan: current, includePrereleases: pre) else {
                phase = .idle
                if userInitiated { prompt = .upToDate }
                return
            }
            if !userInitiated, UserDefaults.standard.string(forKey: Self.skippedKey) == release.tagName {
                phase = .idle
                return
            }
            phase = .downloading(release.tagName)
            let dmg = try await download(release)
            try Task.checkCancellation()
            phase = .ready(release.tagName)
            NSWorkspace.shared.open(dmg)
            prompt = .ready(release)
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            phase = .idle
            let message = (error as? UpdateError)?.message ?? error.localizedDescription
            if userInitiated { prompt = .failed(message) } else { NSLog("Atualização: %@", message) }
        }
    }

    // MARK: - Rede

    private var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.httpAdditionalHeaders = ["User-Agent": "LDAP-Directory-Studio-Updater"]
        return URLSession(configuration: config)
    }

    private struct Tag: Decodable { let name: String }

    /// Releases publicadas. A lista da API pode demorar a incluir uma release recém-publicada; por isso
    /// as tags mais novas que ainda não aparecem nela são consultadas diretamente.
    private func fetchReleases(newerThan current: ReleaseVersion, includePrereleases: Bool) async throws -> [GitHubRelease] {
        var releases: [GitHubRelease] = try await api("releases?per_page=30")
        let tags: [Tag] = (try? await api("tags?per_page=30")) ?? []
        for tag in AppUpdate.unlistedTags(tags.map(\.name), releases: releases, newerThan: current,
                                          includePrereleases: includePrereleases).prefix(3) {
            if let r: GitHubRelease = try? await api("releases/tags/\(tag)"), r.dmg != nil {
                releases.append(r)
                break
            }
        }
        return releases
    }

    private func api<T: Decodable>(_ path: String) async throws -> T {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repository)/\(path)")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdateError("O GitHub respondeu com o código \((response as? HTTPURLResponse)?.statusCode ?? 0) ao listar as versões.")
        }
        do { return try JSONDecoder().decode(T.self, from: data) } catch {
            throw UpdateError("Resposta inesperada do GitHub ao listar as versões.")
        }
    }

    /// Baixa o DMG (ou reaproveita um já baixado) e confere o SHA-256 publicado na release.
    private func download(_ release: GitHubRelease) async throws -> URL {
        guard let asset = release.dmg else { throw UpdateError("A versão \(release.tagName) não tem DMG.") }
        guard let checksumAsset = release.dmgChecksum else {
            throw UpdateError("A versão \(release.tagName) não publica o SHA-256 do DMG; a atualização não foi baixada.")
        }
        let (sumData, sumResponse) = try await session.data(from: checksumAsset.browserDownloadURL)
        guard (sumResponse as? HTTPURLResponse)?.statusCode == 200,
              let expected = AppUpdate.sha256(fromChecksumFile: String(decoding: sumData, as: UTF8.self)) else {
            throw UpdateError("Não foi possível ler o SHA-256 da versão \(release.tagName).")
        }

        let dir = try Self.downloadsDirectory()
        let dest = dir.appendingPathComponent(asset.name)
        let fm = FileManager.default
        // Remove instaladores de versões anteriores.
        for old in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where old != dest {
            try? fm.removeItem(at: old)
        }
        if fm.fileExists(atPath: dest.path), (try? Self.sha256(of: dest)) == expected { return dest }

        let (tmp, response) = try await session.download(from: asset.browserDownloadURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? fm.removeItem(at: tmp)
            throw UpdateError("O download da versão \(release.tagName) falhou (código \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: tmp, to: dest)
        guard try Self.sha256(of: dest) == expected else {
            try? fm.removeItem(at: dest)
            throw UpdateError("O DMG baixado não confere com o SHA-256 publicado na versão \(release.tagName); o arquivo foi apagado.")
        }
        return dest
    }

    static func downloadsDirectory() throws -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.ldapstudio.app")
            .appendingPathComponent("Updates")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func sha256(of url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct UpdateError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
