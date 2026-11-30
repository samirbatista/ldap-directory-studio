#ifndef LDAPSTUDIO_SASL_H
#define LDAPSTUDIO_SASL_H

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

#endif

#include <GSS/gssapi.h>

/// OIDs do GSS-API expostos como funções (as macros do C não são importadas pelo Swift).
gss_OID ldapstudio_gss_krb5_mechanism(void);
gss_OID ldapstudio_gss_nt_user_name(void);
