import Foundation
import Testing
@testable import LDAPCore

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
