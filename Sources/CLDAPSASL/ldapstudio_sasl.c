#define __STDC_WANT_LIB_EXT1__ 1  /* memset_s */
#include "ldapstudio_sasl.h"
#include <sasl/sasl.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#endif

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static int interact(LDAP *ld, unsigned flags, void *defaults, void *in) {
    (void)ld; (void)flags;
    const ldapstudio_sasl_defaults *d = (const ldapstudio_sasl_defaults *)defaults;
    sasl_interact_t *it = (sasl_interact_t *)in;
    for (; it && it->id != SASL_CB_LIST_END; it++) {
        const char *value = NULL;
        switch (it->id) {
        case SASL_CB_AUTHNAME: value = d ? d->authcid : NULL; break;
        case SASL_CB_PASS:     value = d ? d->passwd : NULL; break;
        case SASL_CB_GETREALM: value = d ? d->realm : NULL; break;
        case SASL_CB_USER:     value = d ? d->authzid : NULL; break;
        default: break;
        }
        if ((value == NULL || *value == '\0') && it->defresult) value = it->defresult;
        if (value == NULL) value = "";
        it->result = value;
        it->len = (unsigned)strlen(value);
    }
    return LDAP_SUCCESS;
}

int ldapstudio_sasl_bind(LDAP *ld, const char *mechanism, const ldapstudio_sasl_defaults *defaults) {
    return ldap_sasl_interactive_bind_s(ld, NULL, mechanism, NULL, NULL, LDAP_SASL_QUIET,
                                        interact, (void *)defaults);
}

char *ldapstudio_sasl_username(LDAP *ld) {
    char *user = NULL;
    if (ldap_get_option(ld, LDAP_OPT_X_SASL_USERNAME, &user) != LDAP_OPT_SUCCESS) return NULL;
    return user;
}

void ldapstudio_secure_zero(void *p, size_t len) {
    if (p == NULL || len == 0) return;
#if defined(__APPLE__)
    memset_s(p, len, 0, len);
#elif defined(_WIN32)
    SecureZeroMemory(p, len);
#elif defined(__GLIBC__) || defined(__OpenBSD__) || defined(__FreeBSD__)
    explicit_bzero(p, len);
#else
    volatile unsigned char *v = (volatile unsigned char *)p;
    while (len--) *v++ = 0;
#endif
}
