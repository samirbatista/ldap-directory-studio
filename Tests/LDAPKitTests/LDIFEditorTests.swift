import Foundation
import Testing
@testable import LDAPKit

@Suite struct LDIFDocumentTests {
    let text = """
    version: 1

    # pessoa nova
    dn: uid=x,dc=ex
    changetype: add
    objectClass: inetOrgPerson
    cn: X
    sn: Y
    description: uma linha longa que
     continua aqui

    dn: uid=x,dc=ex
    changetype: modify
    replace: mail
    mail: x@ex
    -

    dn: uid=bad,dc=ex
    changetype: modify
    replace: mail
    cn: errado
    -

    semdn: valor

    dn: uid=x,dc=ex
    changetype: delete
    """

    @Test func linesAndTolerance() {
        let doc = LDIF.parseDocument(text)
        #expect(doc.records.count == 3)
        #expect(doc.errors.count == 2)
        #expect(doc.records[0].lines == 4...10)                   // inclui a linha de continuação
        #expect(doc.records[1].lines == 12...16)
        #expect(doc.records[2].lines == 26...27)
        #expect(doc.errors.map(\.line) == [21, 24])
        #expect(doc.errors[0].message.contains("falta \"-\""))
        #expect(doc.errors[1].message.contains("dn:"))
        if case .add(let e) = doc.records[0].record {
            #expect(e.first("description") == "uma linha longa quecontinua aqui")
        } else { Issue.record("esperado add") }
        #expect(doc.record(atLine: 14)?.lines == 12...16)
        #expect(doc.record(atLine: 11) == nil)
        #expect(doc.records(inLines: 9...13).count == 2)
        #expect(doc.blocks.count == 6) // version, 3 registros válidos, 2 inválidos
        // A API antiga continua lançando o primeiro erro.
        #expect(throws: LDIF.ParseError.self) { try LDIF.parse(text) }
    }

    @Test func validations() {
        func err(_ t: String) -> String? { LDIF.parseDocument(t).errors.first?.message }
        #expect(err("version: 2\n\ndn: a=b\na: b") != nil)
        #expect(err("dn: a=b\nchangetype: add")?.contains("sem atributos") == true)
        #expect(err("dn: a=b\nchangetype: delete\ncn: x")?.contains("não aceita") == true)
        #expect(err("dn: a=b\nchangetype: modify")?.contains("sem operações") == true)
        #expect(err("dn: a=b\nchangetype: modrdn\nnewrdn: c=d\ndeleteoldrdn: 2")?.contains("0 ou 1") == true)
        #expect(err("dn: a=b\nchangetype: bogus")?.contains("desconhecido") == true)
        #expect(err("dn: a=b")?.contains("sem atributos") == true)
        #expect(err("dn: a=b\nmail:: !!!")?.contains("base64") == true)
        #expect(err("dn: a=b\nchangetype: modify\nreplace: mail;lang-pt\nmail;lang-pt: x\n-") == nil)
        #expect(LDIF.parseDocument("").records.isEmpty)
        #expect(LDIF.parseDocument("# só comentário\n # continuação do comentário\n").errors.isEmpty)
    }
}

@Suite struct LDIFSyntaxTests {
    func kinds(_ l: String) -> [LDIFSyntax.Kind] { LDIFSyntax.tokens(line: l).map(\.kind) }

    @Test func tokens() {
        #expect(kinds("# comentário") == [.comment])
        #expect(kinds("dn: uid=x,dc=ex") == [.keyword, .separator, .dnValue])
        #expect(kinds("changetype: modify") == [.keyword, .separator, .keyword])
        #expect(kinds("replace: mail") == [.keyword, .separator, .attribute])
        #expect(kinds("cn: Ana") == [.attribute, .separator, .value])
        #expect(kinds("jpegPhoto:: /9j/4AAQ") == [.attribute, .separator, .base64Value])
        #expect(kinds("jpegPhoto:< file:///tmp/a.jpg") == [.attribute, .separator, .urlValue])
        #expect(kinds(" continuação") == [.continuation])
        #expect(kinds("-") == [.separator])
        #expect(kinds("sem dois pontos") == [.error])
        #expect(kinds("") == [])
        // Faixas em UTF-16.
        let t = LDIFSyntax.tokens(line: "cn: João 😀")
        #expect(t.last?.range == NSRange(location: 3, length: ("cn: João 😀" as NSString).length - 3))
        #expect(t[1].range == NSRange(location: 2, length: 1))
        #expect(LDIFSyntax.tokens(line: "cn::  dGVzdGU=")[1].range.length == 2)
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_IT"] == "1"), .serialized)
struct LDIFExecutorIntegrationTests {
    @Test func sequenceAndErrorModes() async throws {
        let c = LDAPConnection(config: LDAPConnectionConfig(host: "127.0.0.1", port: 3389, bindDN: "cn=admin,dc=example,dc=org"),
                               password: "admin")
        try await c.connect()
        let base = "ou=People,dc=example,dc=org"
        _ = try? await c.delete(dn: "uid=ldiftest,\(base)")
        _ = try? await c.delete(dn: "uid=ldiftest2,\(base)")

        let script = """
        dn: uid=ldiftest,\(base)
        changetype: add
        objectClass: inetOrgPerson
        cn: LDIF Teste
        sn: Teste

        dn: uid=ldiftest,\(base)
        changetype: modify
        replace: sn
        sn: Alterado
        -
        add: mail
        mail: ldif@example.org
        -

        dn: uid=ldiftest,\(base)
        changetype: modrdn
        newrdn: uid=ldiftest2
        deleteoldrdn: 1

        dn: uid=naoexiste,\(base)
        changetype: delete

        dn: uid=ldiftest2,\(base)
        changetype: delete
        """
        let records = try LDIF.parse(script)

        // Parando no erro: os 3 primeiros aplicam, o 4º falha e o 5º não é tentado.
        let stop = await LDIFExecutor.apply(records, on: c, continueOnError: false)
        #expect(stop.map(\.ok) == [true, true, true, false])
        #expect(stop[3].operation == "delete")
        let renamed = try #require(try await c.entry("uid=ldiftest2,\(base)"))
        #expect(renamed.first("sn") == "Alterado")
        #expect(renamed.first("mail") == "ldif@example.org")

        // Continuando: só o último (delete) é útil agora; o 4º falha de novo.
        let rest = await LDIFExecutor.apply(Array(records[3...]), on: c, continueOnError: true)
        #expect(rest.map(\.ok) == [false, true])
        #expect(try await c.entry("uid=ldiftest2,\(base)") == nil)
    }
}
