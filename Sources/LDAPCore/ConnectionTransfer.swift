import Foundation
#if canImport(FoundationXML)
import FoundationXML  // XMLParser fora das plataformas Apple
#endif

/// Importar e exportar conexões: formato próprio (JSON) e o `connections.xml` do Apache Directory Studio.
public enum ConnectionTransfer {
    public enum Format: String, Sendable, CaseIterable, Identifiable {
        case native, apacheDS
        public var id: String { rawValue }
        public var label: String { self == .native ? "LDAP Directory Studio (.json)" : "Apache Directory Studio (connections.xml)" }
        public var fileExtension: String { self == .native ? "json" : "xml" }
    }

    /// Conexão lida de um arquivo.
    public struct Imported: Sendable, Identifiable {
        public var id: UUID { config.id }
        public var config: LDAPConnectionConfig
        /// Senha que veio no arquivo (o Apache Directory Studio pode gravá-la em texto claro).
        public var password: String?
        /// O que não pôde ser trazido como estava.
        public var warnings: [String] = []
    }

    public enum TransferError: Error, LocalizedError, Equatable {
        case unknownFormat, invalidFile(String), empty

        public var errorDescription: String? {
            switch self {
            case .unknownFormat: return "Formato não reconhecido: use um arquivo exportado pelo LDAP Directory Studio (.json) ou o connections.xml do Apache Directory Studio."
            case .invalidFile(let s): return "Arquivo inválido: \(s)"
            case .empty: return "O arquivo não tem conexões."
            }
        }
    }

    public static let nativeFormatID = "ldap-directory-studio.connections"

    // MARK: Detecção

    public enum Kind: Equatable { case json, xml, zip }

    public static func kind(of data: Data) -> Kind? {
        let head = data.prefix(64)
        if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return .zip }
        let text = String(decoding: head, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\u{FEFF}")))
        if text.hasPrefix("{") || text.hasPrefix("[") { return .json }
        if text.hasPrefix("<") { return .xml }
        return nil
    }

    /// Lê um arquivo JSON ou XML (o app descompacta .zip antes).
    public static func read(_ data: Data) throws -> [Imported] {
        let r: [Imported]
        switch kind(of: data) {
        case .json: r = try readNative(data)
        case .xml: r = try readApacheDS(data)
        default: throw TransferError.unknownFormat
        }
        if r.isEmpty { throw TransferError.empty }
        return r
    }

    // MARK: Formato próprio

    struct NativeFile: Codable {
        var format: String
        var version: Int
        var exported: Date?
        var connections: [LDAPConnectionConfig]
    }

    /// JSON com as conexões. Senhas nunca vão no arquivo; a referência ao certificado no Keychain
    /// (que só vale neste Mac) também não.
    public static func writeNative(_ configs: [LDAPConnectionConfig], date: Date = Date()) throws -> Data {
        let clean = configs.map { c -> LDAPConnectionConfig in
            var c = c
            c.clientCertRef = nil
            return c
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(NativeFile(format: nativeFormatID, version: 1, exported: date, connections: clean))
    }

    static func readNative(_ data: Data) throws -> [Imported] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let configs: [LDAPConnectionConfig]
        if let f = try? dec.decode(NativeFile.self, from: data) {
            guard f.format == nativeFormatID else { throw TransferError.unknownFormat }
            configs = f.connections
        } else if let list = try? dec.decode([LDAPConnectionConfig].self, from: data) {
            configs = list   // o próprio connections.json do app
        } else {
            throw TransferError.invalidFile("JSON sem a lista de conexões esperada")
        }
        return configs.map { c in
            var warnings: [String] = []
            if c.clientCertSource == .keychain {
                warnings.append("Certificado de cliente do Keychain (\(c.clientCertLabel)): escolha a identidade de novo neste Mac.")
            } else if c.clientCertSource == .pkcs12 {
                warnings.append("Certificado .p12 em \(c.clientCertPath): confira o caminho e informe a senha do arquivo.")
            }
            return Imported(config: c, password: nil, warnings: warnings)
        }
    }

    // MARK: Apache Directory Studio

    enum ADS {
        static let baseDN = "ldapbrowser.baseDn"
        static let fetchBaseDNs = "ldapbrowser.fetchBaseDns"
        static let countLimit = "ldapbrowser.countLimit"
        static let pagedSearch = "ldapbrowser.pagedSearch"
        static let pagedSearchSize = "ldapbrowser.pagedSearchSize"
    }

    /// Converte o `connections.xml` do Apache Directory Studio.
    static func readApacheDS(_ data: Data) throws -> [Imported] {
        let p = ADSParser()
        let parser = XMLParser(data: data)
        parser.delegate = p
        let ok = parser.parse()
        if p.rejected { throw TransferError.unknownFormat }
        guard ok else { throw TransferError.invalidFile(parser.parserError?.localizedDescription ?? "XML malformado") }
        guard p.sawRoot else { throw TransferError.unknownFormat }
        return p.connections.map { attrs, props in fromApacheDS(attrs, props) }
    }

    static func fromApacheDS(_ a: [String: String], _ props: [String: String]) -> Imported {
        var c = LDAPConnectionConfig()
        var warnings: [String] = []
        c.id = UUID(uuidString: a["id"] ?? "") ?? UUID()
        c.name = a["name"].flatMap { $0.isEmpty ? nil : $0 } ?? (a["host"] ?? "Conexão importada")
        c.host = a["host"] ?? "localhost"
        c.port = Int(a["port"] ?? "") ?? 389

        switch a["encryptionMethod"]?.uppercased() {
        case "LDAPS": c.encryption = .ldaps
        case "START_TLS": c.encryption = .startTLS
        default: c.encryption = .none
        }

        let principal = a["bindPrincipal"] ?? ""
        switch a["authMethod"]?.uppercased() ?? "SIMPLE" {
        case "NONE":
            c.authMethod = .anonymous
        case "SASL_DIGEST_MD5", "SASL_CRAM_MD5":
            c.authMethod = .sasl
            c.saslMechanism = a["authMethod"]!.uppercased() == "SASL_DIGEST_MD5" ? "DIGEST-MD5" : "CRAM-MD5"
            c.saslUser = principal
            c.saslRealm = a["saslRealm"] ?? ""
        case "SASL_GSSAPI":
            c.authMethod = .sasl
            c.saslMechanism = "GSSAPI"
            let realm = a["krb5Realm"] ?? ""
            if !principal.isEmpty {
                c.kerberosPrincipal = principal.contains("@") || realm.isEmpty ? principal : "\(principal)@\(realm)"
            }
            if a["krb5Config"]?.uppercased() == "FILE" || a["krb5Config"]?.uppercased() == "MANUAL" {
                warnings.append("Configuração Kerberos própria do Apache Directory Studio (\(a["krb5Config"]!)) não foi importada: o app usa a configuração Kerberos do macOS.")
            }
        case "SASL_EXTERNAL":
            c.authMethod = .sasl
            c.saslMechanism = "EXTERNAL"
            warnings.append("SASL EXTERNAL: escolha o certificado de cliente na conexão.")
        case "SIMPLE":
            c.authMethod = principal.isEmpty ? .anonymous : .simple
            c.bindDN = principal
        case let other:
            c.authMethod = .simple
            c.bindDN = principal
            warnings.append("Método de autenticação \(other) desconhecido: importado como bind simples.")
        }

        if let t = Int(a["timeout"] ?? ""), t > 0 { c.timeoutSeconds = max(1, (t + 999) / 1000) }

        let fetch = props[ADS.fetchBaseDNs].map { $0.lowercased() != "false" } ?? true
        if !fetch, let b = props[ADS.baseDN], !b.isEmpty { c.baseDN = b }
        if let n = Int(props[ADS.countLimit] ?? ""), n >= 0 { c.sizeLimit = n }
        if props[ADS.pagedSearch]?.lowercased() == "true" {
            c.pageSize = Int(props[ADS.pagedSearchSize] ?? "") ?? c.pageSize
        } else if props[ADS.pagedSearch]?.lowercased() == "false" {
            c.pageSize = 0
        }
        if a["readOnly"]?.lowercased() == "true" {
            warnings.append("A conexão era somente leitura no Apache Directory Studio; aqui ela permite alterações.")
        }
        if c.encryption != .none {
            warnings.append("O certificado do servidor é validado pela confiança do macOS; se o servidor usa uma CA própria, adicione-a na conexão.")
        }
        let pw = a["bindPassword"].flatMap { $0.isEmpty ? nil : $0 }
        c.savePassword = pw != nil || c.authMethod == .simple
        return Imported(config: c, password: pw, warnings: warnings)
    }

    final class ADSParser: NSObject, XMLParserDelegate {
        var sawRoot = false
        var rejected = false   // raiz não é <connections>
        var connections: [([String: String], [String: String])] = []
        private var current: [String: String]?
        private var props: [String: String] = [:]
        private var depth = 0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            depth += 1
            if depth == 1 { sawRoot = name == "connections"; if !sawRoot { rejected = true; parser.abortParsing() }; return }
            if depth == 2 && name == "connection" { current = attributes; props = [:] }
            if current != nil && name == "extendedProperty", let k = attributes["key"] { props[k] = attributes["value"] ?? "" }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if depth == 2 && name == "connection", let c = current { connections.append((c, props)); current = nil }
            depth -= 1
        }
    }

    /// Gera um `connections.xml` que o Apache Directory Studio entende. Senhas não são gravadas.
    public static func writeApacheDS(_ configs: [LDAPConnectionConfig]) -> (data: Data, warnings: [String]) {
        var warnings: [String] = []
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "\n", with: "&#10;")
        }
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<connections>\n"
        for c in configs {
            var auth = "SIMPLE", principal = c.bindDN, realm = "", krbRealm = ""
            switch c.authMethod {
            case .anonymous: auth = "NONE"; principal = ""
            case .simple: break
            case .sasl:
                switch c.saslMechanism.uppercased() {
                case "DIGEST-MD5": auth = "SASL_DIGEST_MD5"; principal = c.saslUser; realm = c.saslRealm
                case "CRAM-MD5": auth = "SASL_CRAM_MD5"; principal = c.saslUser
                case "GSSAPI":
                    auth = "SASL_GSSAPI"
                    let parts = c.kerberosPrincipal.split(separator: "@", maxSplits: 1).map(String.init)
                    principal = parts.first ?? ""
                    krbRealm = parts.count > 1 ? parts[1] : ""
                default:
                    auth = "SIMPLE"; principal = c.bindDN
                    warnings.append("\(c.name): SASL \(c.saslMechanism) não existe no Apache Directory Studio; exportada como bind simples.")
                }
            }
            let enc = c.encryption == .ldaps ? "LDAPS" : c.encryption == .startTLS ? "START_TLS" : "NONE"
            let attrs: [(String, String)] = [
                ("id", c.id.uuidString.lowercased()), ("name", c.name), ("host", c.host), ("port", String(c.port)),
                ("encryptionMethod", enc), ("authMethod", auth), ("bindPrincipal", principal), ("bindPassword", ""),
                ("saslRealm", realm), ("saslQop", "AUTH"), ("saslSecStrenght", "HIGH"), ("saslMutualAuth", "false"),
                ("krb5CredentialsConf", "USE_NATIVE"), ("krb5Config", "DEFAULT"), ("krb5ConfigFile", ""),
                ("krb5Realm", krbRealm), ("krb5KdcHost", ""), ("krb5KdcPort", "88"), ("readOnly", "false"),
                ("timeout", String(c.timeoutSeconds * 1000)),
            ]
            out += "  <connection " + attrs.map { "\($0.0)=\"\(esc($0.1))\"" }.joined(separator: " ") + ">\n"
            out += "    <extendedProperties>\n"
            var props: [(String, String)] = [(ADS.fetchBaseDNs, c.baseDN.isEmpty ? "true" : "false"),
                                             (ADS.countLimit, String(c.sizeLimit)),
                                             (ADS.pagedSearch, c.pageSize > 0 ? "true" : "false")]
            if !c.baseDN.isEmpty { props.append((ADS.baseDN, c.baseDN)) }
            if c.pageSize > 0 { props.append((ADS.pagedSearchSize, String(c.pageSize))) }
            for (k, v) in props { out += "      <extendedProperty key=\"\(esc(k))\" value=\"\(esc(v))\"/>\n" }
            out += "    </extendedProperties>\n  </connection>\n"
            if c.clientCertSource != .none {
                warnings.append("\(c.name): o certificado de cliente não vai para o arquivo; configure-o no Apache Directory Studio.")
            }
            if !c.serverCAPEM.isEmpty {
                warnings.append("\(c.name): a CA específica da conexão não vai para o arquivo; importe-a no Apache Directory Studio.")
            }
        }
        out += "</connections>\n"
        return (Data(out.utf8), warnings)
    }

    // MARK: Duplicadas

    /// Mesma conexão (servidor, porta, criptografia e identidade), mesmo com outro nome ou id.
    public static func sameConnection(_ a: LDAPConnectionConfig, _ b: LDAPConnectionConfig) -> Bool {
        func identity(_ c: LDAPConnectionConfig) -> String {
            switch c.authMethod {
            case .anonymous: return "anon"
            case .simple: return "simple:" + EntryTransfer.norm(c.bindDN)
            case .sasl: return "sasl:\(c.saslMechanism.uppercased()):\(c.saslUser.lowercased()):\(c.kerberosPrincipal.lowercased())"
            }
        }
        return a.host.lowercased() == b.host.lowercased() && a.port == b.port && a.encryption == b.encryption
            && identity(a) == identity(b)
    }

    /// Caminho padrão do connections.xml de uma instalação do Apache Directory Studio.
    public static var apacheDSDefaultFile: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ApacheDirectoryStudio/.metadata/.plugins/org.apache.directory.studio.connection.core/connections.xml")
    }
}
