import CLDAPSASL
import Foundation
import Security
import ldap

/// Wrapper sobre a libldap (OpenLDAP) do macOS.
///
/// Todas as chamadas são síncronas na libldap, então são serializadas numa fila
/// própria e expostas como `async` para não bloquear a UI.
public final class LDAPConnection: @unchecked Sendable {
    public let config: LDAPConnectionConfig
    private let queue: DispatchQueue
    private var ld: OpaquePointer?
    private var password: String
    private let clientIdentity: TLSClientIdentity?
    /// Estado C do callback TLS; precisa viver enquanto o handle `ld` existir.
    private var tlsClient: UnsafeMutablePointer<ldapstudio_tls_client>?

    public private(set) var supportsPaging = false

    /// - Parameter clientIdentity: certificado de cliente apresentado no handshake TLS
    ///   (autenticação mútua; obrigatório para SASL EXTERNAL).
    public init(config: LDAPConnectionConfig, password: String, clientIdentity: TLSClientIdentity? = nil) {
        self.config = config
        self.password = password
        self.clientIdentity = clientIdentity
        self.queue = DispatchQueue(label: "ldap.connection.\(config.id.uuidString)")
    }

    deinit {
        if let ld { ldap_unbind_ext_s(ld, nil, nil) }
        if let tlsClient { ldapstudio_tls_client_free(tlsClient) }
    }

    // MARK: - Execução na fila

    func run<T: Sendable>(_ body: @escaping @Sendable (OpaquePointer) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [self] in
                guard let ld = self.ld else {
                    cont.resume(throwing: LDAPError.notConnected())
                    return
                }
                do { cont.resume(returning: try body(ld)) } catch { cont.resume(throwing: error) }
            }
        }
    }

    static func error(_ ld: OpaquePointer?, _ rc: Int32) -> LDAPError {
        let msg = String(cString: ldap_err2string(rc))
        var diag: String?
        if let ld {
            var p: UnsafeMutablePointer<CChar>?
            if ldap_get_option(ld, LDAP_OPT_DIAGNOSTIC_MESSAGE, &p) == LDAP_OPT_SUCCESS, let p {
                diag = String(cString: p)
                ldap_memfree(p)
            }
        }
        return LDAPError(code: rc, message: msg, diagnostic: diag)
    }

    static func check(_ ld: OpaquePointer?, _ rc: Int32) throws {
        if rc != LDAP_SUCCESS { throw error(ld, rc) }
    }

    public var isConnected: Bool { queue.sync { ld != nil } }

    /// Senha usada nas próximas reconexões (ex.: depois de o usuário trocar a própria senha).
    public func updateBindPassword(_ newPassword: String) {
        queue.sync { password = newPassword }
    }

    // MARK: - Conexão

    public func connect() async throws {
        let config = self.config
        let password = self.password
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    if let old = self.ld { ldap_unbind_ext_s(old, nil, nil); self.ld = nil }
                    if let old = self.tlsClient { ldapstudio_tls_client_free(old); self.tlsClient = nil }
                    if config.isExternal && (config.encryption == .none || self.clientIdentity == nil) {
                        throw LDAPError(code: -1, message: "SASL EXTERNAL requer LDAPS ou StartTLS e um certificado de cliente")
                    }
                    var handle: OpaquePointer?
                    try Self.check(nil, ldap_initialize(&handle, config.url))
                    guard let ld = handle else { throw LDAPError(code: -1, message: "Falha ao inicializar") }

                    var version = LDAP_VERSION3
                    ldap_set_option(ld, LDAP_OPT_PROTOCOL_VERSION, &version)
                    ldap_set_option(ld, LDAP_OPT_REFERRALS, nil) // LDAP_OPT_OFF
                    var tv = timeval(tv_sec: config.timeoutSeconds, tv_usec: 0)
                    ldap_set_option(ld, LDAP_OPT_NETWORK_TIMEOUT, &tv)
                    ldap_set_option(ld, LDAP_OPT_TIMEOUT, &tv)

                    // CA própria: a libldap aceita a cadeia (NEVER) e o app valida antes do bind.
                    var anchors: [SecCertificate]? = nil
                    if config.encryption != .none && config.serverTrustMode == .customCA {
                        guard !config.serverCAPEM.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            ldap_unbind_ext_s(ld, nil, nil)
                            throw LDAPError(code: -1, message: "Nenhuma CA definida para validar o servidor desta conexão")
                        }
                        do { anchors = try ServerTrust.certificates(fromPEM: config.serverCAPEM) } catch {
                            ldap_unbind_ext_s(ld, nil, nil)
                            throw error
                        }
                    }
                    if config.encryption != .none {
                        var req = (config.serverTrustMode == .none || anchors != nil) ? LDAP_OPT_X_TLS_NEVER : LDAP_OPT_X_TLS_DEMAND
                        ldap_set_option(ld, LDAP_OPT_X_TLS_REQUIRE_CERT, &req)
                        var newCtx: Int32 = 0
                        ldap_set_option(ld, LDAP_OPT_X_TLS_NEWCTX, &newCtx)
                        // O callback captura a sessão TLS (validação do servidor) e apresenta o
                        // certificado de cliente, se houver.
                        let client = ldapstudio_tls_client_create(self.clientIdentity.map { $0.certificates as CFArray })
                        self.tlsClient = client
                        if let client {
                            let rc = ldapstudio_tls_set_client(ld, client)
                            if rc != LDAP_OPT_SUCCESS {
                                ldap_unbind_ext_s(ld, nil, nil)
                                throw LDAPError(code: rc, message: "Não foi possível registrar o callback TLS")
                            }
                        }
                    }

                    do {
                        if config.encryption == .startTLS {
                            try Self.check(ld, ldap_start_tls_s(ld, nil, nil))
                        } else if config.encryption == .ldaps && anchors != nil {
                            // Em LDAPS a conexão (e o handshake) só acontece na primeira operação:
                            // uma leitura anônima do Root DSE estabelece o TLS antes do bind.
                            Self.establish(ld)
                        }
                        if let anchors {
                            try self.verifyServer(host: config.host, anchors: anchors, anchorsOnly: config.serverCAOnly)
                        }
                        try self.checkClientCertificate()
                        try Self.bind(ld, config: config, password: password)
                        try self.checkClientCertificate()
                    } catch {
                        // Um erro do certificado de cliente explica melhor a falha do que o erro LDAP.
                        let certFailure = Result { try self.checkClientCertificate() }.error
                        ldap_unbind_ext_s(ld, nil, nil)
                        throw certFailure ?? error
                    }
                    self.ld = ld
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
        // Detecta suporte a paginação (RFC 2696).
        if let dse = try? await rootDSE() {
            supportsPaging = dse.strings("supportedControl").contains(LDAP_CONTROL_PAGEDRESULTS)
        }
    }

    /// SecTrust da última sessão TLS (o C devolve o objeto já retido).
    static func peerTrust(_ client: UnsafeMutablePointer<ldapstudio_tls_client>) -> (OSStatus, SecTrust?) {
        var out: Unmanaged<CFTypeRef>?
        let st = OSStatus(ldapstudio_tls_copy_peer_trust(client, &out))
        guard st == errSecSuccess, let obj = out?.takeRetainedValue(), CFGetTypeID(obj) == SecTrustGetTypeID() else {
            return (st == errSecSuccess ? errSecItemNotFound : st, nil)
        }
        return (st, (obj as! SecTrust))
    }

    /// Força a conexão/handshake com uma leitura anônima do Root DSE (resultado ignorado).
    private static func establish(_ ld: OpaquePointer) {
        var res: OpaquePointer? = nil
        let attrs = CStringArray(["1.1"])
        var tv = timeval(tv_sec: 15, tv_usec: 0)
        _ = ldap_search_ext_s(ld, "", LDAP_SCOPE_BASE, "(objectClass=*)", attrs.pointer, 0, nil, nil, &tv, 1, &res)
        if res != nil { ldap_msgfree(res) }
    }

    /// Valida a cadeia apresentada pelo servidor (sessão capturada pelo callback TLS).
    private func verifyServer(host: String, anchors: [SecCertificate], anchorsOnly: Bool) throws {
        guard let client = tlsClient else { throw LDAPError(code: -1, message: "Sessão TLS indisponível para validação") }
        if client.pointee.layout_mismatch != 0 {
            throw LDAPError(code: -1, message: "Validação por CA própria não suportada por esta versão da libldap do macOS",
                            diagnostic: "a sessão TLS interna não tem o formato esperado")
        }
        let (st, trust) = Self.peerTrust(client)
        guard let trust else {
            throw LDAPError(code: -1, message: "Não foi possível obter o certificado do servidor",
                            diagnostic: "verifique host e porta (\(ClientCertificates.message(st)))")
        }
        try ServerTrust.evaluate(trust, host: host, anchors: anchors, anchorsOnly: anchorsOnly)
    }

    /// Conecta sem validar e devolve a cadeia de certificados que o servidor apresenta
    /// (para o usuário inspecionar e escolher em qual CA confiar). Não faz bind.
    public static func fetchServerCertificates(config: LDAPConnectionConfig) async throws -> [CertificateInfo] {
        guard config.encryption != .none else { throw LDAPError(code: -1, message: "A conexão não usa TLS") }
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                var handle: OpaquePointer?
                guard ldap_initialize(&handle, config.url) == LDAP_SUCCESS, let ld = handle else {
                    cont.resume(throwing: LDAPError(code: -1, message: "Falha ao inicializar")); return
                }
                defer { ldap_unbind_ext_s(ld, nil, nil) }
                var version = LDAP_VERSION3
                ldap_set_option(ld, LDAP_OPT_PROTOCOL_VERSION, &version)
                var tv = timeval(tv_sec: config.timeoutSeconds, tv_usec: 0)
                ldap_set_option(ld, LDAP_OPT_NETWORK_TIMEOUT, &tv)
                var req = LDAP_OPT_X_TLS_NEVER
                ldap_set_option(ld, LDAP_OPT_X_TLS_REQUIRE_CERT, &req)
                var newCtx: Int32 = 0
                ldap_set_option(ld, LDAP_OPT_X_TLS_NEWCTX, &newCtx)
                guard let client = ldapstudio_tls_client_create(nil) else {
                    cont.resume(throwing: LDAPError(code: -1, message: "Falha ao preparar TLS")); return
                }
                defer { ldapstudio_tls_client_free(client) }
                _ = ldapstudio_tls_set_client(ld, client)
                if config.encryption == .startTLS {
                    let rc = ldap_start_tls_s(ld, nil, nil)
                    if rc != LDAP_SUCCESS { cont.resume(throwing: error(ld, rc)); return }
                } else {
                    establish(ld)
                }
                guard let trust = peerTrust(client).1 else {
                    cont.resume(throwing: LDAPError(code: -1, message: "O servidor não apresentou certificado TLS",
                                                    diagnostic: "verifique host, porta e criptografia")); return
                }
                // Avalia (sem exigir sucesso) para o macOS completar a cadeia com intermediários conhecidos.
                _ = SecTrustEvaluateWithError(trust, nil)
                cont.resume(returning: ServerTrust.chain(trust).map(ServerTrust.info))
            }
        }
    }

    /// Lança erro se o callback TLS não conseguiu apresentar o certificado de cliente.
    private func checkClientCertificate() throws {
        guard let c = tlsClient?.pointee else { return }
        if c.layout_mismatch != 0 {
            throw LDAPError(code: -1, message: "Certificado de cliente não suportado por esta versão da libldap do macOS",
                            diagnostic: "a sessão TLS interna não tem o formato esperado")
        }
        if c.status != 0 {
            throw LDAPError(code: -1, message: "O certificado de cliente foi recusado pelo TLS",
                            diagnostic: ClientCertificates.message(OSStatus(c.status)))
        }
    }

    /// Indica se o certificado de cliente foi apresentado no handshake (após conectar).
    public var clientCertificatePresented: Bool { queue.sync { (tlsClient?.pointee.applied ?? 0) != 0 } }

    /// Cadeia apresentada pelo servidor nesta conexão (após conectar com TLS).
    public var serverCertificates: [CertificateInfo] {
        queue.sync {
            guard let client = tlsClient, let trust = Self.peerTrust(client).1 else { return [] }
            return ServerTrust.chain(trust).map(ServerTrust.info)
        }
    }

    private static func bind(_ ld: OpaquePointer, config: LDAPConnectionConfig, password: String) throws {
        if config.authMethod == .sasl {
            try saslBind(ld, config: config, password: password)
            return
        }
        let dn = config.authMethod == .anonymous ? "" : config.bindDN
        let pw = config.authMethod == .anonymous ? "" : password
        var bytes = Array(pw.utf8CString.dropLast()) // sem o NUL final
        let rc: Int32 = bytes.withUnsafeMutableBufferPointer { buf in
            var cred = berval(bv_len: ber_len_t(buf.count), bv_val: buf.baseAddress)
            return ldap_sasl_bind_s(ld, dn, nil /* LDAP_SASL_SIMPLE */, &cred, nil, nil, nil)
        }
        try check(ld, rc)
    }

    private static func saslBind(_ ld: OpaquePointer, config: LDAPConnectionConfig, password: String) throws {
        let mech = config.saslMechanism.trimmingCharacters(in: .whitespaces).uppercased()
        guard !mech.isEmpty else { throw LDAPError(code: -1, message: "Mecanismo SASL não informado") }

        if config.saslNoCanonicalize {
            ldap_set_option(ld, LDAP_OPT_X_SASL_NOCANON, UnsafeRawPointer(bitPattern: 1)) // LDAP_OPT_ON
        }
        let secprops = config.saslSecProps.trimmingCharacters(in: .whitespaces)
        if !secprops.isEmpty {
            let rc = secprops.withCString { ldap_set_option(ld, LDAP_OPT_X_SASL_SECPROPS, $0) }
            if rc != LDAP_OPT_SUCCESS {
                throw LDAPError(code: rc, message: "Propriedades de segurança SASL inválidas", diagnostic: secprops)
            }
        }

        let known = SASLMechanism(rawValue: mech)
        let usesKerberos = known?.usesKerberos ?? false
        let isExternal = known == .external
        if isExternal {
            try externalBind(ld, authzid: config.saslAuthzID)
            return
        }
        // Strings C válidas durante todo o bind.
        let authcid = strdup(usesKerberos || isExternal ? "" : config.saslUser)
        let passwd = strdup(usesKerberos || isExternal ? "" : password)
        let realm = strdup(config.saslRealm)
        let authzid = strdup(config.saslAuthzID)
        defer {
            if let passwd { memset_s(passwd, strlen(passwd), 0, strlen(passwd)) }
            free(authcid); free(passwd); free(realm); free(authzid)
        }
        var defaults = ldapstudio_sasl_defaults(authcid: authcid, passwd: passwd, realm: realm, authzid: authzid)
        let rc = ldapstudio_sasl_bind(ld, mech, &defaults)
        if rc != LDAP_SUCCESS {
            var e = error(ld, rc)
            if usesKerberos && (rc == LDAP_LOCAL_ERROR || rc == LDAP_INVALID_CREDENTIALS) {
                let hint = Kerberos.credentials().isEmpty
                    ? "Nenhum ticket Kerberos encontrado: obtenha um com \"Obter ticket\" ou `kinit`."
                    : "Verifique se o ticket é do realm do servidor e se o principal ldap/\(config.host) existe (ou desative a canonicalização do host)."
                e = LDAPError(code: e.code, message: e.message,
                              diagnostic: [e.diagnostic, hint].compactMap { $0 }.joined(separator: " — "))
            }
            throw e
        }
    }

    /// SASL EXTERNAL (RFC 4422, apêndice A) direto, sem Cyrus SASL: a credencial é só o authzid
    /// opcional; o servidor usa a identidade estabelecida pelo certificado de cliente TLS.
    /// (O Cyrus recusaria EXTERNAL porque a libldap/SecureTransport da Apple não repassa a
    /// identidade do certificado para o SASL.)
    private static func externalBind(_ ld: OpaquePointer, authzid: String) throws {
        // Credencial sempre presente: vazia quando não há authzid. Credencial *ausente* faz o
        // servidor responder saslBindInProgress, esperando a resposta inicial (RFC 4513 §5.2.1.2).
        var bytes = Array(authzid.utf8CString)  // inclui NUL: o ponteiro é válido mesmo vazio
        let rc: Int32 = bytes.withUnsafeMutableBufferPointer { buf in
            var cred = berval(bv_len: ber_len_t(buf.count - 1), bv_val: buf.baseAddress)
            return ldap_sasl_bind_s(ld, "", "EXTERNAL", &cred, nil, nil, nil)
        }
        if rc != LDAP_SUCCESS {
            var e = error(ld, rc)
            if rc == LDAP_INAPPROPRIATE_AUTH || rc == LDAP_INVALID_CREDENTIALS || rc == LDAP_AUTH_METHOD_NOT_SUPPORTED {
                e = LDAPError(code: e.code, message: e.message, diagnostic: [e.diagnostic,
                    "O servidor não aceitou o certificado: verifique se ele exige/aceita certificados de cliente (TLSVerifyClient) e se há olcAuthzRegexp mapeando o subject para uma entrada."]
                    .compactMap { $0 }.joined(separator: " — "))
            }
            throw e
        }
    }

    /// Identidade autenticada segundo o servidor (extended operation "Who am I?", RFC 4532).
    public func whoAmI() async -> String? {
        try? await run { ld -> String? in
            var authz: UnsafeMutablePointer<berval>? = nil
            guard ldap_whoami_s(ld, &authz, nil, nil) == LDAP_SUCCESS, let authz else { return nil }
            defer { ber_bvfree(authz) }
            guard let v = authz.pointee.bv_val, authz.pointee.bv_len > 0 else { return "" }
            return String(decoding: UnsafeRawBufferPointer(start: v, count: Int(authz.pointee.bv_len)), as: UTF8.self)
        } ?? nil
    }

    public func disconnect() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if let ld = self.ld { ldap_unbind_ext_s(ld, nil, nil) }
                self.ld = nil
                cont.resume()
            }
        }
    }

    // MARK: - Busca

    public func search(
        base: String, scope: LDAPScope = .subtree, filter: String = "(objectClass=*)",
        attributes: [String] = ["*"], sizeLimit: Int? = nil, paged: Bool = true,
        controls: [RequestControl] = [], options: SearchOptions = SearchOptions(), vlv: VLVRequest? = nil
    ) async throws -> LDAPSearchResult {
        var controls = controls + operationControls
        if !options.sortKeys.isEmpty {
            // Não crítico: se o servidor não ordenar, o app ordena (ver abaixo).
            controls.append(RequestControl(oid: SearchControls.sortRequest, value: SearchControls.sortValue(options.sortKeys)))
        }
        if let vlv {
            // Crítico: sem VLV o servidor devolveria tudo de uma vez.
            controls.append(RequestControl(oid: SearchControls.vlvRequest, value: SearchControls.vlvValue(vlv), critical: true))
        }
        let limit = vlv == nil ? (sizeLimit ?? config.sizeLimit) : 0
        let pageSize = (vlv == nil && paged && supportsPaging && config.pageSize > 0) ? config.pageSize : 0
        let timeout = config.timeoutSeconds
        let deref = options.derefAliases.rawValue, timeLimit = options.timeLimit, typesOnly = options.typesOnly
        let sortKeys = options.sortKeys
        let allControls = controls
        // busy/unavailable (RFC 4511) são transitórios: o OpenLDAP, por exemplo, devolve busy para
        // buscas paginadas em andamento enquanto aplica uma alteração no cn=config.
        var attempt = 0
        while true {
            do {
                return try await run { ld in
                    var d = Int32(deref)
                    ldap_set_option(ld, LDAP_OPT_DEREF, &d)
                    defer { var never = Int32(LDAP_DEREF_NEVER); ldap_set_option(ld, LDAP_OPT_DEREF, &never) }
                    var r = try Self.doSearch(ld, base: base, scope: scope, filter: filter, attributes: attributes,
                                              sizeLimit: limit, pageSize: pageSize, timeout: timeout, controls: allControls,
                                              timeLimit: timeLimit, typesOnly: typesOnly)
                    if !typesOnly { r.entries = try Self.completeRanges(ld, r.entries, timeout: timeout) }
                    if !sortKeys.isEmpty && r.sort?.ok != true && r.vlv == nil {
                        r.entries = SearchControls.sortLocally(r.entries, by: sortKeys)
                        r.sortedLocally = true
                    }
                    return r
                }
            } catch let e as LDAPError where (e.code == LDAP_BUSY || e.code == LDAP_UNAVAILABLE) && attempt < 3 {
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(attempt) * 200_000_000)
            } catch let e as LDAPError where vlv == nil && !sortKeys.isEmpty
                        && [LDAP_INAPPROPRIATE_MATCHING, LDAP_UNAVAILABLE_CRITICAL_EXTENSION, LDAP_UNWILLING_TO_PERFORM].contains(e.code) {
                // Alguns servidores (ex.: OpenLDAP sem regra de ordenação para o atributo) recusam a busca
                // inteira mesmo com o controle não crítico: repete sem ordenação e ordena no app.
                var plain = options
                plain.sortKeys = []
                var r = try await search(base: base, scope: scope, filter: filter, attributes: attributes, sizeLimit: sizeLimit,
                                         paged: paged, controls: controls.filter { $0.oid != SearchControls.sortRequest
                                             && !operationControls.contains($0) },
                                         options: plain)
                r.entries = SearchControls.sortLocally(r.entries, by: sortKeys)
                r.sortedLocally = true
                r.sort = SortResponse(result: Int(e.code), attribute: nil)
                return r
            }
        }
    }

    private static func doSearch(
        _ ld: OpaquePointer, base: String, scope: LDAPScope, filter: String, attributes: [String],
        sizeLimit: Int, pageSize: Int, timeout: Int, controls: [RequestControl] = [],
        timeLimit: Int = 0, typesOnly: Bool = false
    ) throws -> LDAPSearchResult {
        var sortResponse: SortResponse?
        var vlvResponse: VLVResponse?
        var timeLimitExceeded = false
        // Controles extras da requisição (ex.: Get Effective Rights), repetidos em cada página.
        let extraCtrls = try makeControls(ld, controls)
        defer { extraCtrls.forEach { ldap_control_free($0) } }
        let attrs = CStringArray(attributes)
        var entries: [LDAPEntry] = []
        var referrals: [String] = []
        var referral: [String] = []
        var truncated = false
        var cookie: UnsafeMutablePointer<berval>? = nil
        defer { if cookie != nil { ber_bvfree(cookie) } }

        repeat {
            var pageCtrl: UnsafeMutablePointer<LDAPControl>? = nil
            if pageSize > 0 {
                try check(ld, ldap_create_page_control(ld, ber_int_t(pageSize), cookie, 0, &pageCtrl))
            }
            defer { if pageCtrl != nil { ldap_control_free(pageCtrl) } }

            var serverCtrls: [UnsafeMutablePointer<LDAPControl>?] = extraCtrls + (pageCtrl.map { [$0] } ?? []) + [nil]
            var res: OpaquePointer? = nil
            // O timeout também vai ao servidor como limite de tempo da busca.
            var tv = timeval(tv_sec: timeLimit > 0 ? timeLimit : timeout * 4, tv_usec: 0)
            // Com paginação os parâmetros precisam ser idênticos em todas as páginas (RFC 2696),
            // então o limite é aplicado no cliente; sem paginação, o servidor aplica o limite.
            let serverLimit = pageCtrl == nil ? sizeLimit : 0
            let rc = serverCtrls.withUnsafeMutableBufferPointer { ctrls in
                ldap_search_ext_s(ld, base, scope.rawValue, filter, attrs.pointer, typesOnly ? 1 : 0,
                                  ctrls.count == 1 ? nil : ctrls.baseAddress, nil, &tv,
                                  Int32(serverLimit), &res)
            }
            defer { if res != nil { ldap_msgfree(res) } }

            if rc != LDAP_SUCCESS && rc != LDAP_SIZELIMIT_EXCEEDED && rc != LDAP_PARTIAL_RESULTS
                && rc != LDAP_REFERRAL && rc != LDAP_TIMELIMIT_EXCEEDED {
                throw error(ld, rc)
            }
            if rc == LDAP_SIZELIMIT_EXCEEDED { truncated = true }
            if rc == LDAP_TIMELIMIT_EXCEEDED { truncated = true; timeLimitExceeded = true }
            guard let res else { break }
            if rc == LDAP_REFERRAL {
                // A base está em outro servidor: as URLs vêm no resultado.
                var code: Int32 = 0
                var refs: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>? = nil
                if ldap_parse_result(ld, res, &code, nil, nil, &refs, nil, 0) == LDAP_SUCCESS, let refs {
                    var i = 0
                    while let r = refs[i] { referral.append(String(cString: r)); i += 1 }
                    ber_memvfree(UnsafeMutablePointer<UnsafeMutableRawPointer?>(OpaquePointer(refs)))
                }
                break
            }

            entries.append(contentsOf: parseEntries(ld, res))
            referrals.append(contentsOf: parseReferences(ld, res))

            if cookie != nil { ber_bvfree(cookie); cookie = nil }
            var errcode: Int32 = 0
            var retCtrls: UnsafeMutablePointer<UnsafeMutablePointer<LDAPControl>?>? = nil
            ldap_parse_result(ld, res, &errcode, nil, nil, nil, &retCtrls, 0)
            defer { if retCtrls != nil { ldap_controls_free(retCtrls) } }
            if let retCtrls {
                func value(_ oid: String) -> Data? {
                    guard let c = ldap_control_find(oid, retCtrls, nil), let v = c.pointee.ldctl_value.bv_val else { return nil }
                    return Data(bytes: v, count: Int(c.pointee.ldctl_value.bv_len))
                }
                if let v = value(SearchControls.sortResponse) { sortResponse = SearchControls.parseSortResponse(v) }
                if let v = value(SearchControls.vlvResponse) { vlvResponse = SearchControls.parseVLVResponse(v) }
            }
            if pageSize > 0 && !truncated {
                if let retCtrls {
                    if let pc = ldap_control_find(LDAP_CONTROL_PAGEDRESULTS, retCtrls, nil) {
                        var count: ber_int_t = 0
                        var newCookie = berval(bv_len: 0, bv_val: nil)
                        if ldap_parse_pageresponse_control(ld, pc, &count, &newCookie) == LDAP_SUCCESS,
                           newCookie.bv_len > 0 {
                            cookie = ber_bvdup(&newCookie)
                        }
                        if newCookie.bv_val != nil { ber_memfree(newCookie.bv_val) }
                    }
                }
            }
            if sizeLimit > 0 && entries.count >= sizeLimit && (cookie != nil || entries.count > sizeLimit) {
                truncated = true
                entries = Array(entries.prefix(sizeLimit))
                if let c = cookie {
                    // Cancela a busca paginada no servidor (página de tamanho 0).
                    var cancel: UnsafeMutablePointer<LDAPControl>? = nil
                    if ldap_create_page_control(ld, 0, c, 0, &cancel) == LDAP_SUCCESS {
                        var ctrls: [UnsafeMutablePointer<LDAPControl>?] = [cancel, nil]
                        var r2: OpaquePointer? = nil
                        _ = ctrls.withUnsafeMutableBufferPointer {
                            ldap_search_ext_s(ld, base, scope.rawValue, filter, attrs.pointer, 0, $0.baseAddress, nil, nil, 0, &r2)
                        }
                        if r2 != nil { ldap_msgfree(r2) }
                        ldap_control_free(cancel)
                    }
                }
                break
            }
        } while cookie != nil

        var result = LDAPSearchResult(entries: entries, truncated: truncated, referrals: referrals, referral: referral)
        result.sort = sortResponse
        result.vlv = vlvResponse
        result.timeLimitExceeded = timeLimitExceeded
        return result
    }

    /// Cria os controles LDAP (o chamador libera com ldap_control_free).
    static func makeControls(_ ld: OpaquePointer, _ controls: [RequestControl]) throws -> [UnsafeMutablePointer<LDAPControl>?] {
        var out: [UnsafeMutablePointer<LDAPControl>?] = []
        do {
            for c in controls {
                var ctrl: UnsafeMutablePointer<LDAPControl>? = nil
                let rc: Int32
                if let value = c.value {
                    var bytes = Array(value) + [0]  // ponteiro válido mesmo com valor vazio
                    rc = bytes.withUnsafeMutableBufferPointer { buf -> Int32 in
                        buf.withMemoryRebound(to: CChar.self) { cbuf in
                            var bv = berval(bv_len: ber_len_t(value.count), bv_val: cbuf.baseAddress)
                            return ldap_control_create(c.oid, c.critical ? 1 : 0, &bv, 1, &ctrl)  // dupval=1: copia
                        }
                    }
                } else {
                    rc = ldap_control_create(c.oid, c.critical ? 1 : 0, nil, 1, &ctrl)
                }
                try check(ld, rc)
                out.append(ctrl)
            }
        } catch {
            out.forEach { ldap_control_free($0) }
            throw error
        }
        return out
    }

    /// Range retrieval (AD): atributos multivalorados grandes chegam como `member;range=0-1499`.
    /// Busca as faixas seguintes até `*` e junta tudo no atributo sem a opção de faixa.
    static func completeRanges(_ ld: OpaquePointer, _ entries: [LDAPEntry], timeout: Int) throws -> [LDAPEntry] {
        guard entries.contains(where: { $0.attributes.contains { RangeOption.parse($0.name) != nil } }) else { return entries }
        return try entries.map { e in
            var out = e
            for (i, a) in e.attributes.enumerated() {
                guard var r = RangeOption.parse(a.name) else { continue }
                var values = a.values
                var guardCount = 0
                while let next = r.next, guardCount < 10_000 {
                    guardCount += 1
                    let want = "\(r.base);range=\(next)-*"
                    let attrs = CStringArray([want])
                    var res: OpaquePointer? = nil
                    var tv = timeval(tv_sec: timeout * 4, tv_usec: 0)
                    let rc = ldap_search_ext_s(ld, e.dn, LDAPScope.base.rawValue, "(objectClass=*)", attrs.pointer, 0,
                                               nil, nil, &tv, 0, &res)
                    defer { if res != nil { ldap_msgfree(res) } }
                    if rc != LDAP_SUCCESS { throw error(ld, rc) }
                    guard let res, let got = parseEntries(ld, res).first,
                          let ga = got.attributes.first(where: { RangeOption.parse($0.name)?.base.lowercased() == r.base.lowercased() }),
                          let gr = RangeOption.parse(ga.name) else { break }
                    values += ga.values
                    r = gr
                }
                out.attributes[i] = LDAPAttribute(name: r.base, values: values)
            }
            return out
        }
    }

    private static func parseEntries(_ ld: OpaquePointer, _ res: OpaquePointer) -> [LDAPEntry] {
        var out: [LDAPEntry] = []
        var msg = ldap_first_entry(ld, res)
        while let e = msg {
            var dn = ""
            if let c = ldap_get_dn(ld, e) { dn = String(cString: c); ldap_memfree(c) }
            var attrs: [LDAPAttribute] = []
            var ber: OpaquePointer? = nil
            var a = ldap_first_attribute(ld, e, &ber)
            while let name = a {
                var values: [Data] = []
                if let vals = ldap_get_values_len(ld, e, name) {
                    let n = Int(ldap_count_values_len(vals))
                    for i in 0..<n {
                        if let bv = vals[i]?.pointee {
                            if let p = bv.bv_val, bv.bv_len > 0 {
                                values.append(Data(bytes: p, count: Int(bv.bv_len)))
                            } else {
                                values.append(Data())
                            }
                        }
                    }
                    ldap_value_free_len(vals)
                }
                attrs.append(LDAPAttribute(name: String(cString: name), values: values))
                ldap_memfree(name)
                a = ldap_next_attribute(ld, e, ber)
            }
            if ber != nil { ber_free(ber, 0) }
            out.append(LDAPEntry(dn: dn, attributes: attrs))
            msg = ldap_next_entry(ld, e)
        }
        return out
    }

    private static func parseReferences(_ ld: OpaquePointer, _ res: OpaquePointer) -> [String] {
        var out: [String] = []
        var msg = ldap_first_reference(ld, res)
        while let r = msg {
            var refs: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>? = nil
            if ldap_parse_reference(ld, r, &refs, nil, 0) == LDAP_SUCCESS, let refs {
                var i = 0
                while let s = refs[i] { out.append(String(cString: s)); i += 1 }
                ber_memvfree(UnsafeMutablePointer<UnsafeMutableRawPointer?>(OpaquePointer(refs)))
            }
            msg = ldap_next_reference(ld, r)
        }
        return out
    }

    // MARK: - Leitura auxiliar

    public func rootDSE() async throws -> LDAPEntry {
        let r = try await search(base: "", scope: .base, filter: "(objectClass=*)",
                                 attributes: ["*", "+"], sizeLimit: 1, paged: false)
        return r.entries.first ?? LDAPEntry(dn: "", attributes: [])
    }

    public func entry(_ dn: String, attributes: [String] = ["*", "+"]) async throws -> LDAPEntry? {
        do {
            return try await search(base: dn, scope: .base, filter: "(objectClass=*)", attributes: attributes,
                                    sizeLimit: 1, paged: false).entries.first
        } catch let e as LDAPError where e.code == LDAP_NO_SUCH_OBJECT {
            return nil
        }
    }

    public func children(of dn: String, attributes: [String] = ["objectClass", "hasSubordinates", "numSubordinates"])
        async throws -> LDAPSearchResult {
        try await search(base: dn, scope: .oneLevel, filter: "(objectClass=*)", attributes: attributes)
    }

    // MARK: - Escrita

    /// Controles enviados em toda operação (ex.: ManageDsaIT quando configurado).
    var operationControls: [RequestControl] {
        config.manageDsaIT ? [RequestControl(oid: Referrals.manageDsaITControl)] : []
    }

    /// Cria a lista `LDAPControl **` (ou nil, se vazia) para a chamada e libera depois.
    static func withControls<T>(_ ld: OpaquePointer, _ controls: [RequestControl],
                                _ body: (UnsafeMutablePointer<UnsafeMutablePointer<LDAPControl>?>?) throws -> T) throws -> T {
        if controls.isEmpty { return try body(nil) }
        let ctrls = try makeControls(ld, controls)
        defer { ctrls.forEach { ldap_control_free($0) } }
        var list = ctrls + [nil]
        return try list.withUnsafeMutableBufferPointer { try body($0.baseAddress) }
    }

    public func add(dn: String, attributes: [LDAPAttribute]) async throws {
        let mods = attributes.map { LDAPModification(.add, $0.name, $0.values) }
        let ops = operationControls
        try await run { ld in
            let m = CModArray(mods)
            try Self.withControls(ld, ops) { try Self.check(ld, ldap_add_ext_s(ld, dn, m.pointer, $0, nil)) }
        }
    }

    public func modify(dn: String, modifications: [LDAPModification]) async throws {
        guard !modifications.isEmpty else { return }
        let ops = operationControls
        try await run { ld in
            let m = CModArray(modifications)
            try Self.withControls(ld, ops) { try Self.check(ld, ldap_modify_ext_s(ld, dn, m.pointer, $0, nil)) }
        }
    }

    public func delete(dn: String, controls: [RequestControl] = []) async throws {
        let controls = controls + operationControls
        try await run { ld in
            let ctrls = try Self.makeControls(ld, controls)
            defer { ctrls.forEach { ldap_control_free($0) } }
            var list = ctrls + [nil]
            let rc = list.withUnsafeMutableBufferPointer { ldap_delete_ext_s(ld, dn, ctrls.isEmpty ? nil : $0.baseAddress, nil) }
            try Self.check(ld, rc)
        }
    }

    /// Exclui a entrada e toda a subárvore abaixo dela. Retorna quantas entradas foram removidas.
    @discardableResult
    public func deleteRecursive(dn: String) async throws -> Int {
        var count = 0
        let kids = try await search(base: dn, scope: .oneLevel, filter: "(objectClass=*)",
                                    attributes: ["1.1"], sizeLimit: 0)
        for child in kids.entries {
            count += try await deleteRecursive(dn: child.dn)
        }
        try await delete(dn: dn)
        return count + 1
    }

    public func rename(dn: String, newRDN: String, newParent: String?, deleteOldRDN: Bool) async throws {
        let ops = operationControls
        try await run { ld in
            try Self.withControls(ld, ops) { try Self.check(ld, ldap_rename_s(ld, dn, newRDN, newParent, deleteOldRDN ? 1 : 0, $0, nil)) }
        }
    }
}

// MARK: - Helpers de memória C

/// `char **` terminado em NULL, liberado no deinit.
final class CStringArray {
    let pointer: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
    private let count: Int

    init(_ strings: [String]) {
        count = strings.count
        pointer = .allocate(capacity: strings.count + 1)
        for (i, s) in strings.enumerated() { pointer[i] = strdup(s) }
        pointer[strings.count] = nil
    }

    deinit {
        for i in 0..<count { free(pointer[i]) }
        pointer.deallocate()
    }
}

/// `LDAPMod **` terminado em NULL, com valores binários (LDAP_MOD_BVALUES).
final class CModArray {
    let pointer: UnsafeMutablePointer<UnsafeMutablePointer<LDAPMod>?>
    private var allocations: [UnsafeMutableRawPointer] = []
    private var mods: [UnsafeMutablePointer<LDAPMod>] = []
    private var bervals: [UnsafeMutablePointer<berval>] = []
    private var bvArrays: [UnsafeMutablePointer<UnsafeMutablePointer<berval>?>] = []
    private var names: [UnsafeMutablePointer<CChar>] = []

    init(_ modifications: [LDAPModification]) {
        pointer = .allocate(capacity: modifications.count + 1)
        for (i, m) in modifications.enumerated() {
            let mod = UnsafeMutablePointer<LDAPMod>.allocate(capacity: 1)
            mod.initialize(to: LDAPMod())
            let op: Int32
            switch m.operation {
            case .add: op = LDAP_MOD_ADD
            case .delete: op = LDAP_MOD_DELETE
            case .replace: op = LDAP_MOD_REPLACE
            }
            mod.pointee.mod_op = op | LDAP_MOD_BVALUES
            let name = strdup(m.attribute)!
            names.append(name)
            mod.pointee.mod_type = name

            if m.values.isEmpty && m.operation != .add {
                mod.pointee.mod_vals.modv_bvals = nil
            } else {
                let arr = UnsafeMutablePointer<UnsafeMutablePointer<berval>?>.allocate(capacity: m.values.count + 1)
                for (j, v) in m.values.enumerated() {
                    let bv = UnsafeMutablePointer<berval>.allocate(capacity: 1)
                    let raw = UnsafeMutableRawPointer.allocate(byteCount: max(v.count, 1), alignment: 1)
                    v.copyBytes(to: raw.assumingMemoryBound(to: UInt8.self), count: v.count)
                    allocations.append(raw)
                    bv.initialize(to: berval(bv_len: ber_len_t(v.count),
                                             bv_val: raw.assumingMemoryBound(to: CChar.self)))
                    bervals.append(bv)
                    arr[j] = bv
                }
                arr[m.values.count] = nil
                bvArrays.append(arr)
                mod.pointee.mod_vals.modv_bvals = arr
            }
            mods.append(mod)
            pointer[i] = mod
        }
        pointer[modifications.count] = nil
    }

    deinit {
        allocations.forEach { $0.deallocate() }
        bervals.forEach { $0.deallocate() }
        bvArrays.forEach { $0.deallocate() }
        names.forEach { free($0) }
        mods.forEach { $0.deallocate() }
        pointer.deallocate()
    }
}
