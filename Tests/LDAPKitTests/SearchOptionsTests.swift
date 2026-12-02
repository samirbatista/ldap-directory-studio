import Foundation
import Testing
@testable import LDAPKit

@Suite struct SearchOptionsUnitTests {
    @Test func encodesSortControl() {
        // SEQUENCE { SEQUENCE { "cn" } }
        #expect([UInt8](SearchControls.sortValue([SortKey("cn")])) == [0x30, 0x06, 0x30, 0x04, 0x04, 0x02, 0x63, 0x6E])
        // regra [0] e reverse [1] TRUE
        let v = [UInt8](SearchControls.sortValue([SortKey("sn", orderingRule: "x", reverse: true)]))
        #expect(v == [0x30, 0x0C, 0x30, 0x0A, 0x04, 0x02, 0x73, 0x6E, 0x80, 0x01, 0x78, 0x81, 0x01, 0xFF])
        #expect(SearchControls.sortValue([SortKey("a"), SortKey("b")]).count == 2 + 2 * 5)
    }

    @Test func encodesVLVRequestAndIntegers() {
        // before 0, after 9, byOffset { 21, 0 }
        let v = [UInt8](SearchControls.vlvValue(VLVRequest(offset: 21, count: 10)))
        #expect(v == [0x30, 0x0E, 0x02, 0x01, 0x00, 0x02, 0x01, 0x09, 0xA0, 0x06, 0x02, 0x01, 0x15, 0x02, 0x01, 0x00])
        #expect(SearchControls.integer(128) == [0x02, 0x02, 0x00, 0x80])
        #expect(SearchControls.integer(-1) == [0x02, 0x01, 0xFF])
        #expect(SearchControls.integer(70_000) == [0x02, 0x03, 0x01, 0x11, 0x70])
        #expect(SearchControls.length(300) == [0x82, 0x01, 0x2C])
        let ctx = [UInt8](SearchControls.vlvValue(VLVRequest(offset: 1, count: 1, contextID: Data([0xAB]))))
        #expect(ctx.suffix(3) == [0x04, 0x01, 0xAB])
    }

    @Test func parsesResponses() {
        #expect(SearchControls.parseSortResponse(Data([0x30, 0x03, 0x0A, 0x01, 0x00])) == SortResponse(result: 0, attribute: nil))
        #expect(SearchControls.parseSortResponse(Data([0x30, 0x07, 0x0A, 0x01, 0x12, 0x80, 0x02, 0x63, 0x6E]))
                == SortResponse(result: 18, attribute: "cn"))
        #expect(SearchControls.parseSortResponse(Data([0x04, 0x00])) == nil)
        let vlv = SearchControls.parseVLVResponse(Data([0x30, 0x0C, 0x02, 0x01, 0x15, 0x02, 0x02, 0x03, 0xE8, 0x0A, 0x01, 0x00,
                                                        0x04, 0x01, 0x07]))
        #expect(vlv == VLVResponse(targetPosition: 21, contentCount: 1000, result: 0, contextID: Data([0x07])))
        #expect(SearchControls.parseVLVResponse(Data([0x30, 0x03, 0x02, 0x01, 0x01])) == nil)
    }

    @Test func sortsLocally() {
        func e(_ dn: String, _ cn: String?, _ n: String? = nil) -> LDAPEntry {
            LDAPEntry(dn: dn, attributes: (cn.map { [LDAPAttribute(name: "cn", strings: [$0])] } ?? [])
                      + (n.map { [LDAPAttribute(name: "uidNumber", strings: [$0])] } ?? []))
        }
        let list = [e("1", "beta", "10"), e("2", "Alfa", "9"), e("3", nil, "100"), e("4", "gama")]
        #expect(SearchControls.sortLocally(list, by: [SortKey("cn")]).map(\.dn) == ["2", "1", "4", "3"])
        #expect(SearchControls.sortLocally(list, by: [SortKey("cn", reverse: true)]).map(\.dn) == ["4", "1", "2", "3"])
        #expect(SearchControls.sortLocally(list, by: [SortKey("uidNumber")]).map(\.dn) == ["2", "1", "3", "4"])
    }

    @Test func orderingRuleFromSchema() {
        let schema = LDAPSchema(entry: LDAPEntry(dn: "cn=Subschema", attributes: [LDAPAttribute(name: "attributeTypes", strings: [
            "( 2.5.4.41 NAME 'name' EQUALITY caseIgnoreMatch SUBSTR caseIgnoreSubstringsMatch SYNTAX 1.3.6.1.4.1.1466.115.121.1.15{32768} )",
            "( 2.5.4.3 NAME ( 'cn' 'commonName' ) SUP name )",
            "( 1.3.6.1.1.1.1.0 NAME 'uidNumber' EQUALITY integerMatch ORDERING integerOrderingMatch SYNTAX 1.3.6.1.4.1.1466.115.121.1.27 SINGLE-VALUE )",
            "( 2.5.18.1 NAME 'createTimestamp' EQUALITY generalizedTimeMatch ORDERING generalizedTimeOrderingMatch SYNTAX 1.3.6.1.4.1.1466.115.121.1.24 )",
        ])]))
        #expect(schema.orderingRule(for: "cn") == "caseIgnoreOrderingMatch")   // herdado de name
        #expect(schema.orderingRule(for: "uidNumber") == nil)                  // já tem ORDERING
        #expect(schema.orderingRule(for: "createTimestamp") == nil)
        #expect(schema.orderingRule(for: "desconhecido") == nil)
    }

    @Test func specDecodingIsTolerant() throws {
        let old = #"{"base":"dc=x","filter":"(uid=*)","scope":2,"attributes":"*","sizeLimit":10}"#
        let s = try JSONDecoder().decode(SearchSpec.self, from: Data(old.utf8))
        #expect(s.options.isDefault && s.base == "dc=x")
        var withOpts = s
        withOpts.options.sortKeys = [SortKey("cn", reverse: true)]
        withOpts.options.derefAliases = .always
        let back = try JSONDecoder().decode(SearchSpec.self, from: JSONEncoder().encode(withOpts))
        #expect(back == withOpts && back != s)
    }
}

/// OpenLDAP de teste (3389): liga o overlay sssvlv (ordenação e VLV no servidor) pelo cn=config.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_IT"] == "1"), .serialized)
struct SearchOptionsIntegrationTests {
    func connect(_ dn: String = "cn=admin,dc=example,dc=org", _ pw: String = "admin", pageSize: Int = 200) async throws -> LDAPConnection {
        let c = LDAPConnection(config: LDAPConnectionConfig(host: "127.0.0.1", port: 3389, bindDN: dn, sizeLimit: 0, pageSize: pageSize),
                               password: pw)
        try await c.connect()
        return c
    }

    func enableSSSVLV() async throws {
        let cfg = try await connect("cn=admin,cn=config", "config")
        let module = try await cfg.entry("cn=module{0},cn=config", attributes: ["olcModuleLoad"])
        if module?.strings("olcModuleLoad").contains(where: { $0.lowercased().contains("sssvlv") }) != true {
            try await cfg.modify(dn: "cn=module{0},cn=config", modifications: [LDAPModification(.add, "olcModuleLoad", strings: ["sssvlv"])])
        }
        let overlays = try await cfg.search(base: "olcDatabase={1}mdb,cn=config", scope: .oneLevel,
                                            filter: "(olcOverlay=*)", attributes: ["olcOverlay"]).entries
        if !overlays.contains(where: { $0.first("olcOverlay")?.lowercased().contains("sssvlv") == true }) {
            try await cfg.add(dn: "olcOverlay=sssvlv,olcDatabase={1}mdb,cn=config", attributes: [
                LDAPAttribute(name: "objectClass", strings: ["olcOverlayConfig", "olcSssVlvConfig"]),
                LDAPAttribute(name: "olcOverlay", strings: ["sssvlv"]),
            ])
        }
        await cfg.disconnect()
    }

    @Test func serverSortAndVLV() async throws {
        try await enableSSSVLV()
        let c = try await connect()
        // OU própria: outras suítes alteram ou=People em paralelo.
        let base = "ou=ordenacao,dc=example,dc=org"
        _ = try? await c.deleteRecursive(dn: base)
        try await c.add(dn: base, attributes: [LDAPAttribute(name: "objectClass", strings: ["organizationalUnit"]),
                                               LDAPAttribute(name: "ou", strings: ["ordenacao"])])
        for i in [7, 3, 20, 1, 15, 9, 12, 2, 18, 5, 11, 14, 4, 16, 8, 6, 19, 10, 13, 17] {
            let uid = String(format: "user%04d", i)
            try await c.add(dn: "uid=\(uid),\(base)", attributes: [
                LDAPAttribute(name: "objectClass", strings: ["inetOrgPerson"]), LDAPAttribute(name: "uid", strings: [uid]),
                LDAPAttribute(name: "cn", strings: ["Pessoa \(i)"]), LDAPAttribute(name: "sn", strings: ["P"])])
        }
        let keys = [SortKey("uid", orderingRule: "caseIgnoreOrderingMatch", reverse: true)]
        var o = SearchOptions(); o.sortKeys = keys

        // Ordenação no servidor (com paginação RFC 2696 junto).
        let r = try await c.search(base: base, scope: .oneLevel, filter: "(uid=user000*)", attributes: ["uid"], options: o)
        #expect(r.sort?.ok == true && !r.sortedLocally)
        #expect(r.entries.map { $0.first("uid") ?? "" } == (1...9).reversed().map { String(format: "user%04d", $0) })

        // Sem regra de ordenação, uid não tem ORDERING: o servidor recusa e o app ordena.
        var noRule = SearchOptions(); noRule.sortKeys = [SortKey("uid")]
        let local = try await c.search(base: base, scope: .oneLevel, filter: "(uid=user000*)", attributes: ["uid"], options: noRule)
        #expect(local.sortedLocally && local.sort?.ok == false)
        #expect(local.entries.first?.first("uid") == "user0001")

        // VLV: página de 5 a partir da posição 11, com o total.
        var v = SearchOptions(); v.sortKeys = [SortKey("uid", orderingRule: "caseIgnoreOrderingMatch")]
        let page = try await c.search(base: base, scope: .oneLevel, filter: "(objectClass=inetOrgPerson)", attributes: ["uid"],
                                      options: v, vlv: VLVRequest(offset: 11, count: 5))
        let vlv = try #require(page.vlv)
        #expect(vlv.result == 0 && vlv.targetPosition == 11 && vlv.contentCount == 20)
        #expect(page.entries.map { $0.first("uid") ?? "" } == (11...15).map { String(format: "user%04d", $0) })

        // Última página pela posição.
        let lastPage = try await c.search(base: base, scope: .oneLevel, filter: "(objectClass=inetOrgPerson)", attributes: ["uid"],
                                          options: v, vlv: VLVRequest(offset: vlv.contentCount - 1, count: 5, contextID: vlv.contextID))
        #expect(lastPage.entries.count == 2)

        // Só nomes de atributos.
        var types = SearchOptions(); types.typesOnly = true
        let t = try await c.search(base: "uid=user0001,\(base)", scope: .base, attributes: ["cn", "uid"], options: types)
        #expect(t.entries.first?.attribute("cn") != nil && t.entries.first?.attribute("cn")?.values.isEmpty == true)
        _ = try await c.deleteRecursive(dn: base)
    }

    @Test func aliasDereferencing() async throws {
        let c = try await connect()
        let alias = "ou=atalho,dc=example,dc=org"
        _ = try? await c.delete(dn: alias)
        try await c.add(dn: alias, attributes: [
            LDAPAttribute(name: "objectClass", strings: ["alias", "extensibleObject"]),
            LDAPAttribute(name: "ou", strings: ["atalho"]),
            LDAPAttribute(name: "aliasedObjectName", strings: ["ou=People,dc=example,dc=org"]),
        ])
        var never = SearchOptions(); never.derefAliases = .never
        let a = try await c.search(base: alias, scope: .base, attributes: ["objectClass"], options: never)
        #expect(a.entries.first?.objectClasses.contains("alias") == true)

        var finding = SearchOptions(); finding.derefAliases = .finding
        let b = try await c.search(base: alias, scope: .base, attributes: ["ou"], options: finding)
        #expect(b.entries.first?.dn.lowercased() == "ou=people,dc=example,dc=org")
        #expect(try await c.search(base: alias, scope: .oneLevel, filter: "(uid=user0001)", attributes: ["uid"],
                                   options: finding).entries.count == 1)

        // A opção não fica valendo para a busca seguinte.
        let after = try await c.search(base: alias, scope: .base, attributes: ["objectClass"])
        #expect(after.entries.first?.objectClasses.contains("alias") == true)
        try await c.delete(dn: alias)
    }
}
