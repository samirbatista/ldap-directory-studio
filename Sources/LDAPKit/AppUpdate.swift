import Foundation

/// Versão de uma release, a partir da tag ("v0.1.2-beta", "0.2", "v1.0.0-rc.2").
/// Ordem como no SemVer: números da esquerda para a direita (zeros finais não contam) e,
/// com os mesmos números, uma pré-release ("-beta") vem antes da versão final.
public struct ReleaseVersion: Comparable, CustomStringConvertible, Sendable {
    public let numbers: [Int]
    /// Identificadores da pré-release ("beta", "rc.2" → ["rc", "2"]); vazio na versão final.
    public let prerelease: [String]

    public init?(_ tag: String) {
        var s = tag.trimmingCharacters(in: .whitespaces)
        if s.first == "v" || s.first == "V" { s.removeFirst() }
        let parts = s.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let nums = parts[0].split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !nums.isEmpty, nums.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        numbers = nums.map { $0! }
        if parts.count == 2 {
            let ids = parts[1].split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !ids.contains(where: \.isEmpty) else { return nil }
            prerelease = ids
        } else {
            prerelease = []
        }
    }

    public var isPrerelease: Bool { !prerelease.isEmpty }

    public var description: String {
        numbers.map(String.init).joined(separator: ".") + (prerelease.isEmpty ? "" : "-" + prerelease.joined(separator: "."))
    }

    public static func == (a: Self, b: Self) -> Bool { !(a < b) && !(b < a) }

    public static func < (a: Self, b: Self) -> Bool {
        for i in 0..<max(a.numbers.count, b.numbers.count) {
            let x = i < a.numbers.count ? a.numbers[i] : 0, y = i < b.numbers.count ? b.numbers[i] : 0
            if x != y { return x < y }
        }
        if a.prerelease.isEmpty { return false }           // final nunca vem antes
        if b.prerelease.isEmpty { return true }            // pré-release vem antes da final
        for (x, y) in zip(a.prerelease, b.prerelease) where x != y {
            switch (Int(x), Int(y)) {
            case let (i?, j?): return i < j
            case (_?, nil): return true          // identificador numérico vem antes do alfanumérico
            case (nil, _?): return false
            default: return x < y
            }
        }
        return a.prerelease.count < b.prerelease.count
    }
}

/// Release do GitHub (só os campos usados pela atualização).
public struct GitHubRelease: Decodable, Sendable {
    public struct Asset: Decodable, Sendable {
        public let name: String
        public let browserDownloadURL: URL
        public let size: Int

        enum CodingKeys: String, CodingKey {
            case name, size
            case browserDownloadURL = "browser_download_url"
        }
    }

    public let tagName: String
    public let name: String?
    public let draft: Bool
    public let prerelease: Bool
    public let htmlURL: URL
    public let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case name, draft, prerelease, assets
        case tagName = "tag_name"
        case htmlURL = "html_url"
    }

    public var version: ReleaseVersion? { ReleaseVersion(tagName) }
    public var dmg: Asset? { assets.first { $0.name.lowercased().hasSuffix(".dmg") } }
    public var dmgChecksum: Asset? {
        guard let dmg else { return nil }
        return assets.first { $0.name == dmg.name + ".sha256" }
    }
}

public enum AppUpdate {
    /// A release mais nova que `current` com um DMG publicado. Rascunhos ficam de fora, e
    /// pré-releases só contam para quem já está numa pré-release (ou com `includePrereleases`).
    public static func newest(in releases: [GitHubRelease], newerThan current: ReleaseVersion,
                              includePrereleases: Bool? = nil) -> GitHubRelease? {
        let pre = includePrereleases ?? current.isPrerelease
        return releases
            .filter { !$0.draft && (pre || !$0.prerelease) && $0.dmg != nil }
            .compactMap { r in r.version.map { (r, $0) } }
            .filter { $0.1 > current }
            .max { $0.1 < $1.1 }?.0
    }

    /// Tags mais novas que `current` (e que a melhor release da lista) que ainda não aparecem na lista
    /// de releases, da mais nova para a mais antiga. A lista de releases da API do GitHub pode demorar
    /// a incluir uma release recém-publicada, e a API de tags não; essas tags são consultadas uma a uma.
    public static func unlistedTags(_ tags: [String], releases: [GitHubRelease], newerThan current: ReleaseVersion,
                                    includePrereleases: Bool) -> [String] {
        let listed = Set(releases.map(\.tagName))
        let floor = newest(in: releases, newerThan: current, includePrereleases: includePrereleases)?.version ?? current
        return tags
            .filter { !listed.contains($0) }
            .compactMap { t in ReleaseVersion(t).map { (t, $0) } }
            .filter { $0.1 > floor && (includePrereleases || !$0.1.isPrerelease) }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    /// Lê o hash de um arquivo .sha256 no formato do `shasum` ("<hash>  <arquivo>").
    public static func sha256(fromChecksumFile text: String) -> String? {
        guard let first = text.split(whereSeparator: \.isWhitespace).first else { return nil }
        let hash = first.lowercased()
        return hash.count == 64 && hash.allSatisfy(\.isHexDigit) ? hash : nil
    }
}
