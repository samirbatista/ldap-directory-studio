import Foundation
import Testing
@testable import LDAPCore

@Suite struct OpenLDAPAccessTests {
    // Regras reais do osixia/openldap (olcDatabase={1}mdb).
    let real = [
        "{0}to * by dn.exact=gidNumber=0+uidNumber=0,cn=peercred,cn=external,cn=auth manage by * break",
        "{1}to attrs=userPassword,shadowLastChange by self write by dn=\"cn=admin,dc=example,dc=org\" write by anonymous auth by * none",
        "{2}to * by self read by dn=\"cn=admin,dc=example,dc=org\" write by * none",
        "{1}to dn.exact=\"\" by * read",
        "{2}to dn.base=\"cn=Subschema\" by * read",
    ]

    @Test func parsesRealRules() throws {
        let r1 = try OpenLDAPAccess.parse(real[1])
        #expect(r1.what.attrs == ["userPassword", "shadowLastChange"])
        #expect(r1.clauses.count == 4)
        #expect(r1.clauses[0].who.first?.kind == .self)
        #expect(r1.clauses[0].access == "write")
        #expect(r1.clauses[1].who.first?.kind == .dn)
        #expect(r1.clauses[1].who.first?.value == "cn=admin,dc=example,dc=org")
        #expect(r1.clauses[2].who.first?.kind == .anonymous)
        #expect(r1.clauses[2].access == "auth")

        let r0 = try OpenLDAPAccess.parse(real[0])
        #expect(r0.what.isAnything)
        #expect(r0.clauses[1].control == .break)
        #expect(r0.clauses[1].access == "")

        let r3 = try OpenLDAPAccess.parse(real[3])
        #expect(r3.what.dnStyle == .exact)
        #expect(r3.what.dn == "")
    }

    @Test func roundTrip() throws {
        for v in real {
            let rule = try OpenLDAPAccess.parse(v)
            let again = try OpenLDAPAccess.parse(rule.text)
            #expect(again.text == rule.text)
        }
        let complex = "to dn.subtree=\"ou=People,dc=x\" filter=(objectClass=person) attrs=mail,cn by group/groupOfNames/member.exact=\"cn=admins,dc=x\" write by dn.regex=\"^uid=[^,]+,ou=People,dc=x$\" =rsc continue by users ssf=128 read by * none stop"
        let r = try OpenLDAPAccess.parse(complex)
        #expect(r.what.filter == "(objectClass=person)")
        #expect(r.clauses[0].who[0].groupObjectClass == "groupOfNames")
        #expect(r.clauses[0].who[0].groupAttribute == "member")
        #expect(r.clauses[1].access == "=rsc")
        #expect(r.clauses[1].control == .continue)
        #expect(r.clauses[2].who.map(\.kind) == [.users, .ssf])
        #expect(r.clauses[3].control == .stop)
        #expect(try OpenLDAPAccess.parse(r.text).text == r.text)
    }

    @Test func rejectsGarbage() {
        #expect(throws: OpenLDAPAccess.ParseError.self) { try OpenLDAPAccess.parse("from * by * read") }
        #expect(throws: OpenLDAPAccess.ParseError.self) { try OpenLDAPAccess.parse("to *") }
    }

    @Test func issues() throws {
        let noAuth = try OpenLDAPAccess.parse("to attrs=userPassword by self write by * none")
        #expect(OpenLDAPAccess.issues(noAuth).contains { $0.message.contains("anonymous auth") })
        let shadowed = try OpenLDAPAccess.parse("to * by * read by self write")
        #expect(OpenLDAPAccess.issues(shadowed).contains { $0.message.contains("nunca serão avaliadas") })
    }

    @Test func simulator() throws {
        let rules = try real[0...2].map { try OpenLDAPAccess.parse($0) }
        let frontend = try real[3...4].map { try OpenLDAPAccess.parse($0) }
        let user = "uid=user0001,ou=People,dc=example,dc=org"
        func eval(_ target: String, _ attr: String, _ who: String?) -> OpenLDAPAccessSimulator.Decision {
            OpenLDAPAccessSimulator.evaluate(rules, frontend: frontend, rootDN: "cn=admin,dc=example,dc=org",
                                             request: .init(targetDN: target, attribute: attr, requesterDN: who))
        }
        // Anônimo só autentica pela senha.
        let a = eval(user, "userPassword", nil)
        #expect(a.access == "auth")
        #expect(a.allows("auth") && !a.allows("read"))
        // O próprio usuário escreve a senha e lê os demais atributos.
        #expect(eval(user, "userPassword", user).access == "write")
        #expect(eval(user, "cn", user).access == "read")
        // Outro usuário não lê.
        #expect(eval(user, "cn", "uid=user0002,ou=People,dc=example,dc=org").access == "none")
        // rootdn tem tudo.
        #expect(eval(user, "cn", "cn=admin,dc=example,dc=org").rootDN)
        // Root DSE é público pela regra do frontend (o "break" da regra 0 passa adiante).
        #expect(eval("", "entry", nil).access == "none") // banco {1} capturou com "to *"
        #expect(OpenLDAPAccessSimulator.evaluate([], frontend: frontend, request: .init(targetDN: "", attribute: "entry", requesterDN: nil)).access == "read")
    }

    @Test func detectsLostAuthentication() throws {
        // Cenário encontrado no teste visual: uma regra ampla antes da regra de userPassword bloqueia o bind.
        let old = try real[0...2].map { try OpenLDAPAccess.parse($0) }
        var new = old
        new.insert(try OpenLDAPAccess.parse("to dn.subtree=\"dc=example,dc=org\" by users read by * none"), at: 1)
        let lost = OpenLDAPAccessSimulator.lostCapabilities(old: old, new: new, suffix: "dc=example,dc=org")
        #expect(lost.contains { $0.description.contains("autenticarem") })
        #expect(lost.contains { $0.description.contains("trocar a própria senha") })
        #expect(OpenLDAPAccessSimulator.lostCapabilities(old: old, new: old, suffix: "dc=example,dc=org").isEmpty)
        // Com "by anonymous auth" antes, o bind continua funcionando.
        var fixed = old
        fixed.insert(try OpenLDAPAccess.parse("to dn.subtree=\"dc=example,dc=org\" attrs=cn,sn by users read by * break"), at: 1)
        #expect(!OpenLDAPAccessSimulator.lostCapabilities(old: old, new: fixed, suffix: "dc=example,dc=org")
            .contains { $0.description.contains("autenticarem") })
    }

    @Test func breakStepIsDescribed() throws {
        let rules = try real[0...2].map { try OpenLDAPAccess.parse($0) }
        let d = OpenLDAPAccessSimulator.evaluate(rules, request: .init(targetDN: "dc=example,dc=org", attribute: "entry", requesterDN: nil))
        #expect(d.steps.contains { $0.note.contains("break") })
    }

    @Test func privileges() {
        #expect(OpenLDAPAccessSimulator.allows("=rsc", "read"))
        #expect(!OpenLDAPAccessSimulator.allows("=rsc", "write"))
        #expect(OpenLDAPAccessSimulator.allows("write", "read"))
        #expect(OpenLDAPAccessSimulator.allows("selfwrite", "search"))
        #expect(!OpenLDAPAccessSimulator.allows("auth", "search"))
    }
}

@Suite struct DSACITests {
    // ACIs reais criadas pelo 389-DS.
    let real = [
        #"(targetattr="dc || description || objectClass")(targetfilter="(objectClass=domain)")(version 3.0; acl "Enable anyone domain read"; allow (read, search, compare)(userdn="ldap:///anyone");)"#,
        #"(targetattr="member")(targetfilter="(objectClass=groupOfNames)")(version 3.0; acl "Enable group_modify to alter members"; allow (write)(groupdn="ldap:///cn=group_modify,ou=permissions,dc=example,dc=com");)"#,
        #"(targetattr="displayName || legalName || userPassword || nsSshPublicKey")(version 3.0; acl "Enable self partial modify"; allow (write)(userdn="ldap:///self");)"#,
        #"(target = "ldap:///uid=*,ou=people,dc=example,dc=com")(targetattr != "aci")(version 3.0; acl "complexa"; allow (read,search) (userdn = "ldap:///anyone") and (ssf >= "128"); deny (all) userdn="ldap:///uid=bad,ou=people,dc=example,dc=com";)"#,
    ]

    @Test func parsesReal() throws {
        let a = try DSACIParser.parse(real[0])
        #expect(a.name == "Enable anyone domain read")
        #expect(a.target(.targetattr)?.attributes == ["dc", "description", "objectClass"])
        #expect(a.target(.targetfilter)?.value == "(objectClass=domain)")
        #expect(a.permissions.first?.rights == ["read", "search", "compare"])
        #expect(a.permissions.first?.conditions.first?.keyword == .userdn)
        #expect(a.permissions.first?.conditions.first?.value == "ldap:///anyone")

        let c = try DSACIParser.parse(real[3])
        #expect(c.target(.targetattr)?.negated == true)
        #expect(c.permissions.count == 2)
        #expect(c.permissions[0].conditions.map(\.keyword) == [.userdn, .ssf])
        #expect(c.permissions[0].conditions[1].op == ">=")
        #expect(c.permissions[0].joiner == "and")
        #expect(c.permissions[1].allow == false)
        #expect(c.permissions[1].rights == ["all"])
    }

    @Test func roundTrip() throws {
        for v in real {
            let a = try DSACIParser.parse(v)
            let b = try DSACIParser.parse(a.text)
            #expect(a == b)
        }
    }

    @Test func complexBindRuleStaysRaw() throws {
        let a = try DSACIParser.parse(#"(targetattr="*")(version 3.0; acl "x"; allow (read) (userdn="ldap:///anyone" and not (ip="10.0.0.*")) or groupdn="ldap:///cn=g,dc=x";)"#)
        #expect(a.permissions[0].rawBindRule != nil)
        #expect(try DSACIParser.parse(a.text) == a)
    }

    @Test func rejectsGarbage() {
        #expect(throws: DSACIParser.ParseError.self) { try DSACIParser.parse("(targetattr=*)(version 3.0; acl \"x\"; allow (read) userdn=\"ldap:///anyone\";)") }
        #expect(throws: DSACIParser.ParseError.self) { try DSACIParser.parse("(version 3.0; acl \"x\";)") }
        #expect(throws: DSACIParser.ParseError.self) { try DSACIParser.parse("(foo=\"x\")(version 3.0; acl \"x\"; allow (read) userdn=\"ldap:///anyone\";)") }
    }

    @Test func issues() throws {
        var a = try DSACIParser.parse(real[0])
        a.targets.removeAll { $0.keyword == .targetattr }
        a.permissions[0].rights.append("write")
        let msgs = DSACIParser.issues(a).map(\.message)
        #expect(msgs.contains { $0.contains("targetattr") })
        #expect(msgs.contains { $0.contains("anônimos") })
    }
}
