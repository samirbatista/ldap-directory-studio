import Foundation
import Testing
@testable import LDAPCore

@Suite struct AppUpdateTests {
    private func v(_ s: String) -> ReleaseVersion { ReleaseVersion(s)! }

    @Test func parsesTags() {
        #expect(v("v0.1.2-beta").numbers == [0, 1, 2] && v("v0.1.2-beta").prerelease == ["beta"])
        #expect(v("0.2").numbers == [0, 2] && !v("0.2").isPrerelease)
        #expect(v("v1.0.0-rc.2").prerelease == ["rc", "2"])
        #expect(v("v0.1.2-beta").description == "0.1.2-beta")
        for bad in ["", "v", "beta", "v1..2", "v1.x", "v1.0-", "v1.0-rc..1", "v-1.0"] {
            #expect(ReleaseVersion(bad) == nil, "\(bad)")
        }
    }

    @Test func ordersVersions() {
        #expect(v("v0.1-beta") < v("v0.1.1-beta"))
        #expect(v("v0.1.1-beta") < v("v0.1.2-beta"))
        #expect(v("v0.1.2-beta") < v("v0.1.2"))
        #expect(v("v0.1.2") < v("v0.2-beta"))
        #expect(v("v0.1") == v("v0.1.0"))
        #expect(v("v1.0-alpha") < v("v1.0-beta"))
        #expect(v("v1.0-beta.2") < v("v1.0-beta.10"))
        #expect(v("v1.0-beta") < v("v1.0-beta.1"))
        #expect(v("v1.0-1") < v("v1.0-alpha"))
        #expect(!(v("v0.1.2") < v("v0.1.2-beta")))
    }

    private let json = """
    [
      {"tag_name": "v0.3-beta", "name": "rascunho", "draft": true, "prerelease": true,
       "html_url": "https://github.com/o/r/releases/tag/v0.3-beta",
       "assets": [{"name": "A-v0.3-beta-macOS.dmg", "browser_download_url": "https://x/a.dmg", "size": 10}]},
      {"tag_name": "v0.2.1-beta", "name": null, "draft": false, "prerelease": true,
       "html_url": "https://github.com/o/r/releases/tag/v0.2.1-beta",
       "assets": [{"name": "A-v0.2.1-beta-macOS.zip", "browser_download_url": "https://x/a.zip", "size": 5}]},
      {"tag_name": "v0.2-beta", "name": "v0.2-beta", "draft": false, "prerelease": true,
       "html_url": "https://github.com/o/r/releases/tag/v0.2-beta",
       "assets": [{"name": "A-v0.2-beta-macOS.dmg", "browser_download_url": "https://x/b.dmg", "size": 20},
                  {"name": "A-v0.2-beta-macOS.dmg.sha256", "browser_download_url": "https://x/b.dmg.sha256", "size": 1}]},
      {"tag_name": "v0.1.5", "name": "v0.1.5", "draft": false, "prerelease": false,
       "html_url": "https://github.com/o/r/releases/tag/v0.1.5",
       "assets": [{"name": "A-v0.1.5-macOS.dmg", "browser_download_url": "https://x/c.dmg", "size": 30}]},
      {"tag_name": "v0.1-beta", "name": "v0.1-beta", "draft": false, "prerelease": true,
       "html_url": "https://github.com/o/r/releases/tag/v0.1-beta",
       "assets": [{"name": "A-v0.1-beta-macOS.dmg", "browser_download_url": "https://x/d.dmg", "size": 40}]}
    ]
    """

    @Test func picksNewestRelease() throws {
        let releases = try JSONDecoder().decode([GitHubRelease].self, from: Data(json.utf8))
        // Em pré-release: ignora o rascunho (v0.3-beta) e a release sem DMG (v0.2.1-beta).
        let fromBeta = try #require(AppUpdate.newest(in: releases, newerThan: v("v0.1.2-beta")))
        #expect(fromBeta.tagName == "v0.2-beta")
        #expect(fromBeta.dmg?.browserDownloadURL.absoluteString == "https://x/b.dmg")
        #expect(fromBeta.dmgChecksum?.name == "A-v0.2-beta-macOS.dmg.sha256")
        // Em versão final: só versões finais.
        #expect(AppUpdate.newest(in: releases, newerThan: v("v0.1.2"))?.tagName == "v0.1.5")
        #expect(AppUpdate.newest(in: releases, newerThan: v("v0.1.5")) == nil)
        #expect(AppUpdate.newest(in: releases, newerThan: v("v0.1.5"), includePrereleases: true)?.tagName == "v0.2-beta")
        // Já na mais nova.
        #expect(AppUpdate.newest(in: releases, newerThan: v("v0.2-beta")) == nil)
    }

    @Test func findsTagsMissingFromReleaseList() throws {
        let releases = try JSONDecoder().decode([GitHubRelease].self, from: Data(json.utf8))
        let tags = ["v0.4-beta", "v0.2.5", "v0.2-beta", "v0.1.9-beta", "nao-versao", "v0.3-beta", "v0.5"]
        // Acima da melhor da lista (v0.2-beta), fora da lista, da mais nova para a mais antiga.
        #expect(AppUpdate.unlistedTags(tags, releases: releases, newerThan: v("v0.1.2-beta"), includePrereleases: true)
                == ["v0.5", "v0.4-beta", "v0.2.5"])
        // v0.3-beta está na lista (como rascunho) e não é consultada de novo.
        #expect(AppUpdate.unlistedTags(tags, releases: releases, newerThan: v("v0.1.5"), includePrereleases: false)
                == ["v0.5", "v0.2.5"])
        #expect(AppUpdate.unlistedTags(tags, releases: [], newerThan: v("v0.5"), includePrereleases: true).isEmpty)
    }

    @Test func readsChecksumFile() {
        let h = String(repeating: "aB", count: 32)
        #expect(AppUpdate.sha256(fromChecksumFile: "\(h)  LDAP-Directory-Studio-v0.1.2-beta-macOS.dmg\n") == h.lowercased())
        #expect(AppUpdate.sha256(fromChecksumFile: "") == nil)
        #expect(AppUpdate.sha256(fromChecksumFile: "xyz  arquivo") == nil)
    }
}
