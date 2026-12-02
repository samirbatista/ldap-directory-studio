import Foundation
import Testing
@testable import LDAPKit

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
