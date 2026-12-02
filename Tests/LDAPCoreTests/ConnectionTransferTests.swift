import Foundation
import Testing
@testable import LDAPCore

@Suite struct ConnectionTransferTests {
    static let adsXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <connections>
      <connection id="3f2b8c3e-1d7a-4c2b-9d5e-0a1b2c3d4e5f" name="Produção &amp; RH" host="ldap.exemplo.com" port="636"
        encryptionMethod="LDAPS" authMethod="SIMPLE" bindPrincipal="cn=admin,dc=exemplo,dc=com" bindPassword="segredo"
        saslRealm="" saslQop="AUTH" saslSecStrenght="HIGH" saslMutualAuth="false" krb5CredentialsConf="USE_NATIVE"
        krb5Config="DEFAULT" krb5ConfigFile="" krb5Realm="" krb5KdcHost="" krb5KdcPort="88" readOnly="true" timeout="45000">
        <extendedProperties>
          <extendedProperty key="ldapbrowser.fetchBaseDns" value="false"/>
          <extendedProperty key="ldapbrowser.baseDn" value="dc=exemplo,dc=com"/>
          <extendedProperty key="ldapbrowser.countLimit" value="500"/>
          <extendedProperty key="ldapbrowser.pagedSearch" value="true"/>
          <extendedProperty key="ldapbrowser.pagedSearchSize" value="200"/>
        </extendedProperties>
      </connection>
      <connection id="not-a-uuid" name="Kerberos" host="kdc.exemplo.com" port="389" encryptionMethod="START_TLS"
        authMethod="SASL_GSSAPI" bindPrincipal="joao" bindPassword="" krb5Realm="EXEMPLO.COM" krb5Config="FILE" timeout="0">
        <extendedProperties/>
      </connection>
      <connection id="a" name="" host="anon.exemplo.com" port="389" encryptionMethod="NONE" authMethod="NONE" bindPrincipal="">
        <extendedProperties>
          <extendedProperty key="ldapbrowser.pagedSearch" value="false"/>
        </extendedProperties>
      </connection>
      <connection id="b" name="Digest" host="d.exemplo.com" port="389" encryptionMethod="NONE" authMethod="SASL_DIGEST_MD5"
        bindPrincipal="maria" saslRealm="EXEMPLO"><extendedProperties/></connection>
    </connections>
    """

    @Test func readsApacheDirectoryStudio() throws {
        let items = try ConnectionTransfer.read(Data(Self.adsXML.utf8))
        #expect(items.count == 4)

        let p = items[0]
        #expect(p.config.id == UUID(uuidString: "3f2b8c3e-1d7a-4c2b-9d5e-0a1b2c3d4e5f"))
        #expect(p.config.name == "Produção & RH")
        #expect(p.config.url == "ldaps://ldap.exemplo.com:636")
        #expect(p.config.authMethod == .simple && p.config.bindDN == "cn=admin,dc=exemplo,dc=com")
        #expect(p.password == "segredo")
        #expect(p.config.timeoutSeconds == 45)
        #expect(p.config.baseDN == "dc=exemplo,dc=com")
        #expect(p.config.sizeLimit == 500 && p.config.pageSize == 200)
        #expect(p.warnings.contains { $0.contains("somente leitura") })

        let k = items[1]
        #expect(k.config.encryption == .startTLS)
        #expect(k.config.authMethod == .sasl && k.config.saslMechanism == "GSSAPI")
        #expect(k.config.kerberosPrincipal == "joao@EXEMPLO.COM")
        #expect(k.config.baseDN.isEmpty)           // fetchBaseDns ausente = descobrir
        #expect(k.password == nil)
        #expect(k.warnings.contains { $0.contains("Kerberos") })

        let a = items[2]
        #expect(a.config.name == "anon.exemplo.com" && a.config.authMethod == .anonymous && a.config.pageSize == 0)

        let d = items[3]
        #expect(d.config.saslMechanism == "DIGEST-MD5" && d.config.saslUser == "maria" && d.config.saslRealm == "EXEMPLO")
    }

    @Test func writesApacheDirectoryStudioAndReadsBack() throws {
        var c = LDAPConnectionConfig(name: "A \"B\" <C>", host: "h.exemplo.com", port: 636, encryption: .ldaps,
                                     bindDN: "cn=x,dc=y", baseDN: "dc=y", timeoutSeconds: 20, sizeLimit: 300, pageSize: 100)
        c.serverCAPEM = "-----BEGIN CERTIFICATE-----"
        var plain = LDAPConnectionConfig(name: "Plain", authMethod: .sasl)
        plain.saslMechanism = "PLAIN"
        let (data, warnings) = ConnectionTransfer.writeApacheDS([c, plain])
        let xml = String(decoding: data, as: UTF8.self)
        #expect(xml.contains("encryptionMethod=\"LDAPS\""))
        #expect(xml.contains("bindPassword=\"\""))
        #expect(xml.contains("timeout=\"20000\""))
        #expect(xml.contains("saslSecStrenght=\"HIGH\""))
        #expect(warnings.contains { $0.contains("CA específica") })
        #expect(warnings.contains { $0.contains("PLAIN") })

        let back = try ConnectionTransfer.read(data)
        #expect(back[0].config.name == "A \"B\" <C>")
        #expect(back[0].config.id == c.id)
        #expect(back[0].config.baseDN == "dc=y" && back[0].config.sizeLimit == 300 && back[0].config.pageSize == 100)
        #expect(back[0].config.timeoutSeconds == 20)
        #expect(back[1].config.authMethod == .anonymous)   // PLAIN virou bind simples sem DN
    }

    @Test func nativeRoundTripWithoutSecrets() throws {
        var c = LDAPConnectionConfig(name: "Com certificado", host: "x", authMethod: .sasl)
        c.saslMechanism = "EXTERNAL"
        c.clientCertSource = .keychain
        c.clientCertRef = Data([1, 2, 3])
        c.clientCertLabel = "João"
        c.serverCAPEM = "PEM"
        c.serverTrust = .customCA
        let data = try ConnectionTransfer.writeNative([c], date: Date(timeIntervalSince1970: 0))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(ConnectionTransfer.nativeFormatID))
        #expect(!text.contains("clientCertRef"))

        let back = try ConnectionTransfer.read(data)
        #expect(back.count == 1)
        #expect(back[0].config.id == c.id && back[0].config.serverCAPEM == "PEM" && back[0].config.serverTrust == .customCA)
        #expect(back[0].config.clientCertRef == nil && back[0].config.clientCertLabel == "João")
        #expect(back[0].password == nil)
        #expect(back[0].warnings.contains { $0.contains("Keychain") })

        // O connections.json do próprio app (lista simples) também é aceito.
        let list = try JSONEncoder().encode([LDAPConnectionConfig(name: "Lista")])
        #expect(try ConnectionTransfer.read(list).first?.config.name == "Lista")
    }

    @Test func detectionAndErrors() {
        #expect(ConnectionTransfer.kind(of: Data([0x50, 0x4B, 0x03, 0x04, 0])) == .zip)
        #expect(ConnectionTransfer.kind(of: Data("\u{FEFF}  <?xml".utf8)) == .xml)
        #expect(ConnectionTransfer.kind(of: Data("hello".utf8)) == nil)
        #expect(throws: ConnectionTransfer.TransferError.unknownFormat) { try ConnectionTransfer.read(Data("hello".utf8)) }
        #expect(throws: ConnectionTransfer.TransferError.unknownFormat) { try ConnectionTransfer.read(Data("<outro/>".utf8)) }
        #expect(throws: ConnectionTransfer.TransferError.empty) { try ConnectionTransfer.read(Data("<connections/>".utf8)) }
        #expect(throws: ConnectionTransfer.TransferError.unknownFormat) {
            try ConnectionTransfer.read(Data(#"{"format":"outro","version":1,"connections":[]}"#.utf8))
        }
    }

    @Test func duplicates() {
        let a = LDAPConnectionConfig(name: "A", host: "LDAP.x", port: 389, bindDN: "CN=Admin, DC=x")
        let b = LDAPConnectionConfig(name: "B", host: "ldap.x", port: 389, bindDN: "cn=admin,dc=x")
        #expect(ConnectionTransfer.sameConnection(a, b))
        #expect(!ConnectionTransfer.sameConnection(a, LDAPConnectionConfig(host: "ldap.x", port: 636, bindDN: "cn=admin,dc=x")))
        #expect(!ConnectionTransfer.sameConnection(a, LDAPConnectionConfig(host: "ldap.x", port: 389, bindDN: "cn=outro,dc=x")))
    }
}
