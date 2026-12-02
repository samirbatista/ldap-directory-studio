#ifndef LDAPSTUDIO_SASL_H
#define LDAPSTUDIO_SASL_H

#include <stddef.h>
#include <ldap.h>

/// Valores usados para responder às perguntas do Cyrus SASL durante o bind interativo.
typedef struct {
    const char *authcid;  // SASL_CB_AUTHNAME (usuário)
    const char *passwd;   // SASL_CB_PASS
    const char *realm;    // SASL_CB_GETREALM
    const char *authzid;  // SASL_CB_USER (identidade de autorização, opcional)
} ldapstudio_sasl_defaults;

/// Executa ldap_sasl_interactive_bind_s com LDAP_SASL_QUIET e um callback que
/// preenche as respostas a partir de `defaults`. Retorna o código LDAP.
int ldapstudio_sasl_bind(LDAP *ld, const char *mechanism, const ldapstudio_sasl_defaults *defaults);

/// Identidade autenticada após o bind (SASL_USERNAME), ou NULL. Liberar com ldap_memfree.
char *ldapstudio_sasl_username(LDAP *ld);

/// Zera `len` bytes de `p` sem que o compilador remova a escrita (senhas em memória).
void ldapstudio_secure_zero(void *p, size_t len);

#ifdef __APPLE__
/* ---- Somente macOS: GSS.framework e SecureTransport (ldapstudio_darwin.c) ---- */

#include <GSS/gssapi.h>

/// OIDs do GSS-API expostos como funções (as macros do C não são importadas pelo Swift).
gss_OID ldapstudio_gss_krb5_mechanism(void);
gss_OID ldapstudio_gss_nt_user_name(void);

#include <CoreFoundation/CoreFoundation.h>

/// Estado do certificado de cliente TLS de uma conexão. Deve viver enquanto a conexão existir.
typedef struct {
    CFArrayRef certificates;  // [SecIdentityRef, SecCertificateRef intermediários...] (retido)
    int32_t status;           // OSStatus do último SSLSetCertificate (0 = ok)
    int32_t applied;          // 1 quando aplicado com sucesso em alguma sessão
    int32_t layout_mismatch;  // 1 se a sessão TLS da libldap não tinha o formato esperado
    CFTypeRef session;        // SSLContextRef da última sessão TLS (retido), para validar o servidor
} ldapstudio_tls_client;

/// Cria o estado retendo `certificates` (identidade + cadeia), ou NULL só para capturar a sessão.
ldapstudio_tls_client *ldapstudio_tls_client_create(CFArrayRef certificates);
void ldapstudio_tls_client_free(ldapstudio_tls_client *client);

/// Registra no handle `ld` o callback de conexão TLS que apresenta o certificado de cliente.
/// Deve ser chamado antes de ldap_start_tls_s / da conexão LDAPS.
int ldapstudio_tls_set_client(LDAP *ld, ldapstudio_tls_client *client);

/// Cadeia apresentada pelo servidor na última sessão TLS (SSLCopyPeerTrust). Retorna OSStatus;
/// `trust` deve ser liberado com CFRelease. Disponível após o handshake.
int32_t ldapstudio_tls_copy_peer_trust(ldapstudio_tls_client *client, CFTypeRef *trust);

#endif /* __APPLE__ */

#endif /* LDAPSTUDIO_SASL_H */
