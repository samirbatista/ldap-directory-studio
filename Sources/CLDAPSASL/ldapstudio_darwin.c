#ifdef __APPLE__
#include "ldapstudio_sasl.h"

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

gss_OID ldapstudio_gss_krb5_mechanism(void) { return GSS_KRB5_MECHANISM; }
gss_OID ldapstudio_gss_nt_user_name(void) { return GSS_C_NT_USER_NAME; }

#include <Security/Security.h>
#include <stdlib.h>

/*
 * A libldap da Apple usa SecureTransport e só procura identidades de cliente no System
 * keychain (LDAP_OPT_X_TLS_IDENTITY). Para usar uma identidade qualquer (login keychain,
 * cartão inteligente, PKCS#12 em memória), registramos LDAP_OPT_X_TLS_CONNECT_CB, chamado
 * depois de criar a sessão e antes do handshake, e chamamos SSLSetCertificate.
 *
 * O argumento `ssl` é um `tlsst_session *` cujo primeiro campo é o SSLContextRef
 * (libraries/libldap/tls_st.c). Como o layout é privado, validamos o tipo CF antes de usar.
 */
typedef void (*ldapstudio_tls_connect_cb)(LDAP *ld, void *ssl, void *ctx, void *arg);

static void ldapstudio_tls_connect(LDAP *ld, void *ssl, void *ctx, void *arg) {
    (void)ld; (void)ctx;
    ldapstudio_tls_client *client = (ldapstudio_tls_client *)arg;
    if (client == NULL || ssl == NULL) return;
    SSLContextRef sref = *(SSLContextRef *)ssl;
    if (sref == NULL || CFGetTypeID(sref) != SSLContextGetTypeID()) {
        client->layout_mismatch = 1;
        client->status = errSecParam;
        return;
    }
    if (client->session) CFRelease(client->session);
    client->session = CFRetain(sref);
    if (client->certificates == NULL) return;
    OSStatus st = SSLSetCertificate(sref, client->certificates);
    client->status = (int32_t)st;
    if (st == noErr) client->applied = 1;
}

ldapstudio_tls_client *ldapstudio_tls_client_create(CFArrayRef certificates) {
    ldapstudio_tls_client *c = calloc(1, sizeof(*c));
    if (c && certificates) c->certificates = CFRetain(certificates);
    return c;
}

void ldapstudio_tls_client_free(ldapstudio_tls_client *client) {
    if (!client) return;
    if (client->certificates) CFRelease(client->certificates);
    if (client->session) CFRelease(client->session);
    free(client);
}

int32_t ldapstudio_tls_copy_peer_trust(ldapstudio_tls_client *client, CFTypeRef *trust) {
    if (!client || !client->session || !trust) return errSecParam;
    SecTrustRef t = NULL;
    OSStatus st = SSLCopyPeerTrust((SSLContextRef)client->session, &t);
    if (st == noErr && t == NULL) return errSecItemNotFound;
    *trust = t;
    return st;
}

int ldapstudio_tls_set_client(LDAP *ld, ldapstudio_tls_client *client) {
    int rc = ldap_set_option(ld, LDAP_OPT_X_TLS_CONNECT_ARG, client);
    if (rc != LDAP_OPT_SUCCESS) return rc;
    ldapstudio_tls_connect_cb cb = ldapstudio_tls_connect;
    return ldap_set_option(ld, LDAP_OPT_X_TLS_CONNECT_CB, (void *)cb);
}

#endif /* __APPLE__ */
