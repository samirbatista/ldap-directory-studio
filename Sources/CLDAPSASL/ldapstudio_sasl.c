#include "ldapstudio_sasl.h"
#include <sasl/sasl.h>
#include <string.h>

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

gss_OID ldapstudio_gss_krb5_mechanism(void) { return GSS_KRB5_MECHANISM; }
gss_OID ldapstudio_gss_nt_user_name(void) { return GSS_C_NT_USER_NAME; }
