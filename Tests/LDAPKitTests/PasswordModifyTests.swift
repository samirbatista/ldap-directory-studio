import Foundation
import Testing
@testable import LDAPKit

@Suite struct PasswordModifyUnitTests {
    @Test func policyResponse() {
        // Erro passwordTooShort (6): SEQUENCE { [1] 6 }
        #expect(PasswordModify.parsePolicyResponse(Data([0x30, 0x03, 0x81, 0x01, 0x06]))
                == .init(expiresIn: nil, graceLoginsRemaining: nil, violation: .passwordTooShort))
        // Aviso timeBeforeExpiration = 3600: SEQUENCE { [0] { [0] 3600 } }
        #expect(PasswordModify.parsePolicyResponse(Data([0x30, 0x06, 0xA0, 0x04, 0x80, 0x02, 0x0E, 0x10]))
                == .init(expiresIn: 3600, graceLoginsRemaining: nil, violation: nil))
        // Aviso grace = 2 e erro changeAfterReset (2)
        #expect(PasswordModify.parsePolicyResponse(Data([0x30, 0x08, 0xA0, 0x03, 0x81, 0x01, 0x02, 0x81, 0x01, 0x02]))
                == .init(expiresIn: nil, graceLoginsRemaining: 2, violation: .changeAfterReset))
        // Vazio e malformados
        #expect(PasswordModify.parsePolicyResponse(Data([0x30, 0x00])) == .init())
        #expect(PasswordModify.parsePolicyResponse(Data([0x30, 0x05, 0x81])) == nil)
        #expect(PasswordModify.parsePolicyResponse(Data([0x04, 0x00])) == nil)
        #expect(PasswordModify.parsePolicyResponse(Data()) == nil)
    }

    @Test func failureText() {
        let f = PasswordModify.Failure(code: 19, message: "Constraint violation", diagnostic: "Password fails quality checking policy",
                                       policy: .passwordTooShort)
        #expect(f.localizedDescription.contains("política de senha: a senha é curta demais"))
        #expect(PasswordModify.Failure(code: 50, message: "x").localizedDescription.contains("não pode alterar a senha"))
        #expect(PasswordModify.isSupported(LDAPEntry(dn: "", attributes: [
            LDAPAttribute(name: "supportedExtension", strings: ["1.3.6.1.4.1.4203.1.11.1"])])))
        #expect(!PasswordModify.isSupported(nil))
    }
}

/// Usa o OpenLDAP de teste (porta 3389) e liga o overlay ppolicy no cn=config (sem política padrão:
/// só a conta de teste, que aponta para a política, é afetada).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LDAP_IT"] == "1"), .serialized)
struct PasswordModifyIntegrationTests {
    static let base = "ou=senhas,dc=example,dc=org"
    static let user = "uid=troca,\(base)"
    static let policy = "cn=politica,\(base)"

    func connect(_ dn: String, _ pw: String) async throws -> LDAPConnection {
        let c = LDAPConnection(config: LDAPConnectionConfig(host: "127.0.0.1", port: 3389, bindDN: dn, sizeLimit: 0), password: pw)
        try await c.connect()
        return c
    }

    func enablePPolicy() async throws {
        let cfg = try await connect("cn=admin,cn=config", "config")
        let module = try await cfg.entry("cn=module{0},cn=config", attributes: ["olcModuleLoad"])
        if module?.strings("olcModuleLoad").contains(where: { $0.lowercased().contains("ppolicy") }) != true {
            try await cfg.modify(dn: "cn=module{0},cn=config",
                                 modifications: [LDAPModification(.add, "olcModuleLoad", strings: ["ppolicy"])])
        }
        let overlays = try await cfg.search(base: "olcDatabase={1}mdb,cn=config", scope: .oneLevel,
                                            filter: "(olcOverlay=*)", attributes: ["olcOverlay"]).entries
        if !overlays.contains(where: { $0.first("olcOverlay")?.lowercased().contains("ppolicy") == true }) {
            try await cfg.add(dn: "olcOverlay=ppolicy,olcDatabase={1}mdb,cn=config", attributes: [
                LDAPAttribute(name: "objectClass", strings: ["olcOverlayConfig", "olcPPolicyConfig"]),
                LDAPAttribute(name: "olcOverlay", strings: ["ppolicy"]),
            ])
        }
        await cfg.disconnect()
    }

    func setUp() async throws -> LDAPConnection {
        try await enablePPolicy()
        let admin = try await connect("cn=admin,dc=example,dc=org", "admin")
        _ = try? await admin.deleteRecursive(dn: Self.base)
        try await admin.add(dn: Self.base, attributes: [LDAPAttribute(name: "objectClass", strings: ["organizationalUnit"]),
                                                        LDAPAttribute(name: "ou", strings: ["senhas"])])
        try await admin.add(dn: Self.policy, attributes: [
            LDAPAttribute(name: "objectClass", strings: ["device", "pwdPolicy"]),
            LDAPAttribute(name: "cn", strings: ["politica"]),
            LDAPAttribute(name: "pwdAttribute", strings: ["userPassword"]),
            LDAPAttribute(name: "pwdMinLength", strings: ["8"]),
            LDAPAttribute(name: "pwdCheckQuality", strings: ["2"]),
            LDAPAttribute(name: "pwdInHistory", strings: ["3"]),
        ])
        try await admin.add(dn: Self.user, attributes: [
            LDAPAttribute(name: "objectClass", strings: ["inetOrgPerson"]),
            LDAPAttribute(name: "uid", strings: ["troca"]), LDAPAttribute(name: "cn", strings: ["Troca"]),
            LDAPAttribute(name: "sn", strings: ["T"]),
            LDAPAttribute(name: "userPassword", strings: ["Inicial-123"]),
            LDAPAttribute(name: "pwdPolicySubentry", strings: [Self.policy]),
        ])
        return admin
    }

    @Test func changeOwnAndAdminReset() async throws {
        let admin = try await setUp()
        #expect(PasswordModify.isSupported(try await admin.rootDSE()))

        // Usuário troca a própria senha (identidade da conexão, com a senha atual).
        let me = try await connect(Self.user, "Inicial-123")
        _ = try await me.passwordModify(user: nil, oldPassword: "Inicial-123", newPassword: "Segunda-456")
        await me.disconnect()
        // O servidor guardou um hash (não texto claro) e a nova senha funciona.
        let stored = try #require(try await admin.entry(Self.user, attributes: ["userPassword"])?.first("userPassword"))
        #expect(stored.hasPrefix("{"))
        let again = try await connect(Self.user, "Segunda-456")

        // Senha atual errada.
        await #expect(throws: PasswordModify.Failure.self) {
            _ = try await again.passwordModify(user: nil, oldPassword: "errada", newPassword: "Terceira-789")
        }

        // Política: curta demais e repetida (histórico).
        do {
            _ = try await again.passwordModify(user: nil, oldPassword: "Segunda-456", newPassword: "curta")
            Issue.record("deveria recusar senha curta")
        } catch let f as PasswordModify.Failure {
            #expect(f.policy == .passwordTooShort)
            #expect(f.localizedDescription.contains("curta demais"))
        }
        do {
            _ = try await again.passwordModify(user: nil, oldPassword: "Segunda-456", newPassword: "Inicial-123")
            Issue.record("deveria recusar senha do histórico")
        } catch let f as PasswordModify.Failure {
            #expect(f.policy == .passwordInHistory)
        }
        await again.disconnect()

        // Administrador redefine sem a senha atual; e pede uma senha gerada.
        _ = try await admin.passwordModify(user: Self.user, oldPassword: nil, newPassword: "Admin-Reset-1")
        _ = try await connect(Self.user, "Admin-Reset-1")
        let r = try await admin.passwordModify(user: Self.user, oldPassword: nil, newPassword: nil)
        let generated = try #require(r.generatedPassword)
        #expect(!generated.isEmpty)
        _ = try await connect(Self.user, generated)

        // Sem permissão: um usuário não troca a senha de outro.
        let other = try await connect(Self.user, generated)
        await #expect(throws: PasswordModify.Failure.self) {
            _ = try await other.passwordModify(user: "cn=admin,dc=example,dc=org", oldPassword: nil, newPassword: "x-y-z-123")
        }

        _ = try await admin.deleteRecursive(dn: Self.base)
    }
}
