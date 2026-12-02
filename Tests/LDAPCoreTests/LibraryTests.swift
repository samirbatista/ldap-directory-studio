import Foundation
import Testing
@testable import LDAPCore

@Suite struct LibraryTests {
    @Test func bookmarksDeduplicateAndRename() {
        var lib = ConnectionLibrary()
        let a = lib.addBookmark(dn: "uid=user0001,ou=People,dc=example,dc=org")
        #expect(a.name == "user0001")
        let again = lib.addBookmark(dn: "UID=user0001, ou=people,DC=example,dc=org")
        #expect(again.id == a.id)
        #expect(lib.bookmarks.count == 1)
        #expect(lib.isBookmarked("uid=USER0001,ou=People,dc=example,dc=org"))
        lib.renameBookmark(a.id, to: "  Usuário de teste ")
        #expect(lib.bookmarks[0].name == "Usuário de teste")
        lib.renameBookmark(a.id, to: "   ")
        #expect(lib.bookmarks[0].name == "Usuário de teste")
        lib.removeBookmark(a.id)
        #expect(lib.bookmarks.isEmpty)
        #expect(ConnectionLibrary.defaultName(for: "") == "Root DSE")
    }

    @Test func entryMovedUpdatesBookmarksAndSearchBases() {
        var lib = ConnectionLibrary()
        lib.addBookmark(dn: "ou=People,dc=x")
        lib.addBookmark(dn: "uid=a,ou=People,dc=x", name: "Conta A")
        lib.addBookmark(dn: "ou=Groups,dc=x")
        lib.saveSearch(name: "pessoas", spec: SearchSpec(base: "ou=People,dc=x"))
        lib.entryMoved(from: "ou=People,dc=x", to: "ou=Pessoas,dc=x")
        #expect(lib.bookmarks.map(\.dn) == ["ou=Pessoas,dc=x", "uid=a,ou=Pessoas,dc=x", "ou=Groups,dc=x"])
        #expect(lib.bookmarks[0].name == "Pessoas")    // nome padrão acompanha
        #expect(lib.bookmarks[1].name == "Conta A")    // nome dado pelo usuário é mantido
        #expect(lib.searches[0].spec.base == "ou=Pessoas,dc=x")
    }

    @Test func savedSearchesAndHistory() {
        var lib = ConnectionLibrary()
        let s = lib.saveSearch(name: "Pessoas", spec: SearchSpec(base: "dc=x", filter: "(objectClass=person)"))
        let replaced = lib.saveSearch(name: "pessoas", spec: SearchSpec(base: "dc=x", filter: "(uid=*)"))
        #expect(replaced.id == s.id)
        #expect(lib.searches.count == 1)
        #expect(lib.searches[0].spec.filter == "(uid=*)")
        lib.markRun(s.id, at: Date(timeIntervalSince1970: 100))
        #expect(lib.searches[0].lastRun == Date(timeIntervalSince1970: 100))

        for i in 0..<25 { lib.recordHistory(SearchSpec(filter: "(uid=\(i))")) }
        #expect(lib.history.count == ConnectionLibrary.historyLimit)
        #expect(lib.history.first?.filter == "(uid=24)")
        lib.recordHistory(SearchSpec(filter: "(uid=10)"))
        #expect(lib.history.first?.filter == "(uid=10)")
        #expect(lib.history.filter { $0.filter == "(uid=10)" }.count == 1)
        #expect(SearchSpec(attributes: "cn, mail").attributeList == ["cn", "mail"])
        #expect(SearchSpec(attributes: " ").attributeList == ["*"])
    }

    @Test func fileRoundTripAndTolerantDecoding() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lib-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("library.json")
        let id = UUID(), other = UUID()

        let file = LibraryFile(url: url)
        try file.update(id) { lib in
            lib.addBookmark(dn: "ou=People,dc=x")
            lib.saveSearch(name: "todos", spec: SearchSpec(base: "dc=x", scope: .oneLevel))
            lib.recordHistory(SearchSpec(filter: "(cn=a)"))
        }
        try file.copy(from: id, to: other)

        let reopened = LibraryFile(url: url)
        let lib = reopened.library(for: id)
        #expect(lib.bookmarks.map(\.dn) == ["ou=People,dc=x"])
        #expect(lib.searches.first?.spec.scope == .oneLevel)
        #expect(lib.history.first?.filter == "(cn=a)")
        #expect(reopened.library(for: other) == lib)
        try reopened.remove(other)
        #expect(LibraryFile(url: url).library(for: other).bookmarks.isEmpty)

        // Arquivo com campos ausentes e conexão inválida não quebra a leitura.
        try Data(#"{"not-a-uuid": {}, "\#(id.uuidString)": {"bookmarks": []}}"#.utf8).write(to: url)
        let tolerant = LibraryFile(url: url)
        #expect(tolerant.library(for: id).searches.isEmpty)

        // Arquivo corrompido: começa vazio em vez de falhar.
        try Data("{ quebrado".utf8).write(to: url)
        #expect(LibraryFile(url: url).library(for: id).bookmarks.isEmpty)
    }
}
