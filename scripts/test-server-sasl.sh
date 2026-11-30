#!/bin/zsh
# Sobe um OpenLDAP de teste com SASL (DIGEST-MD5, CRAM-MD5, PLAIN) e Kerberos/GSSAPI
# (KDC MIT no mesmo container, realm EXAMPLE.ORG). Somente para testes locais.
#
#   LDAP:     ldap://127.0.0.1:3390   (cn=admin,dc=example,dc=org / admin)
#   SPN:      ldap/$SASL_HOST@EXAMPLE.ORG — para GSSAPI conecte em $SASL_HOST (IP da rede local,
#             detectado em en0) SEM canonicalizar o host. Não use localhost/127.0.0.1: o macOS
#             trata endereços de loopback como o KDC local (realm "LOCAL").
#   KDC:      tcp/127.0.0.1:8888      realm EXAMPLE.ORG
#   Usuário:  uid=joao,ou=People,dc=example,dc=org
#             senha LDAP/SASL: senha-teste   principal Kerberos: joao@EXAMPLE.ORG (senha-teste)
#
# No Mac, aponte o Kerberos para este KDC com:
#   export KRB5_CONFIG="$PWD/build/krb5-test.conf"
#
# TLS / SASL EXTERNAL (certificado de cliente):
#   LDAPS:    ldaps://$SASL_HOST:6637  e StartTLS em :3390, CA de teste em build/pki/ca.crt
#   Cliente:  build/pki/joao.p12 (senha do arquivo: senha-teste), subject CN=joao,OU=People,O=Example
#             também importado em build/keychain/test.keychain-db (senha: senha-teste), fora da lista de busca
#             → mapeado para uid=joao,ou=People,dc=example,dc=org
set -euo pipefail
cd "$(dirname "$0")/.."

NAME=${NAME:-ldap-sasl}
SASL_HOST=${SASL_HOST:-$(ipconfig getifaddr en0 || ipconfig getifaddr en1 || echo 127.0.0.1)}
# ---------- PKI de teste (CA, servidor, cliente) ----------
PKI="$PWD/build/pki"
rm -rf "$PKI"; mkdir -p "$PKI"
(
  cd "$PKI"
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -keyout ca.key -out ca.crt \
    -subj "/O=Example/CN=Example Test CA" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
  openssl req -newkey rsa:2048 -nodes -keyout server.key -out server.csr -subj "/O=Example/CN=$SASL_HOST" 2>/dev/null
  printf "subjectAltName=IP:%s,IP:127.0.0.1,DNS:localhost\nextendedKeyUsage=serverAuth\nkeyUsage=critical,digitalSignature,keyEncipherment\n" "$SASL_HOST" > server.ext
  openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 30 -out server.crt -extfile server.ext 2>/dev/null
  openssl req -newkey rsa:2048 -nodes -keyout joao.key -out joao.csr -subj "/O=Example/OU=People/CN=joao" 2>/dev/null
  printf "extendedKeyUsage=clientAuth\nkeyUsage=critical,digitalSignature,keyEncipherment\n" > joao.ext
  openssl x509 -req -in joao.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 30 -out joao.crt -extfile joao.ext 2>/dev/null
  # Gerado aqui (rápido); senão o container gera no primeiro boot e demora minutos.
  openssl genpkey -genparam -algorithm DH -pkeyopt group:ffdhe2048 -out dhparam.pem 2>/dev/null
  # PKCS#12 com algoritmos aceitos pelo Security.framework.
  openssl pkcs12 -export -in joao.crt -inkey joao.key -certfile ca.crt -name "joao (teste)" \
    -passout pass:senha-teste -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -out joao.p12 2>/dev/null \
  || openssl pkcs12 -export -legacy -in joao.crt -inkey joao.key -certfile ca.crt -name "joao (teste)" \
    -passout pass:senha-teste -out joao.p12
)

# Keychain separado só para testes (não toca no login keychain nem na lista de busca do usuário).
# (fora de build/pki: o container precisa de chown nessa pasta e o keychain cria arquivos de lock)
KC_DIR="$PWD/build/keychain"; KC="$KC_DIR/test.keychain-db"
mkdir -p "$KC_DIR"
security delete-keychain "$KC" >/dev/null 2>&1 || rm -f "$KC"
security create-keychain -p senha-teste "$KC"
security set-keychain-settings "$KC"   # sem bloqueio automático
security import "$PKI/joao.p12" -k "$KC" -P senha-teste -A >/dev/null

docker rm -f "$NAME" >/dev/null 2>&1 || true
docker run -d --name "$NAME" --hostname localhost \
  -p 3390:389 -p 6637:636 -p 8888:88 -p 8888:88/udp \
  -v "$PKI:/container/service/slapd/assets/certs" \
  -e LDAP_TLS_CRT_FILENAME=server.crt -e LDAP_TLS_KEY_FILENAME=server.key -e LDAP_TLS_CA_CRT_FILENAME=ca.crt \
  -e LDAP_TLS_VERIFY_CLIENT=try -e LDAP_TLS_ENFORCE=false \
  -e LDAP_ORGANISATION=Example -e LDAP_DOMAIN=example.org -e LDAP_ADMIN_PASSWORD=admin \
  osixia/openldap:1.5.0 >/dev/null

echo "Aguardando slapd…"
for i in {1..90}; do
  docker exec "$NAME" ldapsearch -x -H ldap://localhost -b dc=example,dc=org -s base >/dev/null 2>&1 && break
  sleep 1
done

docker exec -i -e SASL_HOST="$SASL_HOST" "$NAME" bash -s <<'EOS'
set -e
# ---------- Kerberos (KDC MIT) ----------
# A imagem traz o krb5-kdc, mas não o kadmin.local (krb5-admin-server) nem o saslpasswd2 (sasl2-bin).
if ! command -v kadmin.local >/dev/null || ! command -v saslpasswd2 >/dev/null; then
  echo "deb http://archive.debian.org/debian buster main" > /etc/apt/sources.list
  rm -f /etc/apt/sources.list.d/*
  apt-get -o Acquire::Check-Valid-Until=false update -qq >/dev/null 2>&1
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends krb5-admin-server sasl2-bin >/dev/null 2>&1
fi
cat > /etc/krb5.conf <<'KRB'
[libdefaults]
  default_realm = EXAMPLE.ORG
  dns_lookup_kdc = false
  rdns = false
[realms]
  EXAMPLE.ORG = {
    kdc = localhost
    admin_server = localhost
  }
KRB
mkdir -p /etc/krb5kdc
cat > /etc/krb5kdc/kdc.conf <<'KDC'
[kdcdefaults]
  kdc_ports = 88
  kdc_tcp_ports = 88
[realms]
  EXAMPLE.ORG = {
    database_name = /var/lib/krb5kdc/principal
    key_stash_file = /etc/krb5kdc/stash
    max_life = 10h
    max_renewable_life = 7d
    supported_enctypes = aes256-cts-hmac-sha1-96:normal aes128-cts-hmac-sha1-96:normal
  }
KDC
kdb5_util create -s -r EXAMPLE.ORG -P master-teste >/dev/null
kadmin.local -q "addprinc -pw senha-teste joao@EXAMPLE.ORG" >/dev/null
kadmin.local -q "addprinc -randkey ldap/$SASL_HOST@EXAMPLE.ORG" >/dev/null
rm -f /etc/krb5.keytab
kadmin.local -q "ktadd -k /etc/krb5.keytab ldap/$SASL_HOST@EXAMPLE.ORG" >/dev/null
chown openldap /etc/krb5.keytab
krb5kdc

# ---------- slapd: SASL ----------
ldapmodify -Y EXTERNAL -H ldapi:/// >/dev/null 2>&1 <<LDIF
dn: cn=config
changetype: modify
replace: olcSaslHost
olcSaslHost: $SASL_HOST
-
replace: olcSaslRealm
olcSaslRealm: EXAMPLE.ORG
-
replace: olcSaslSecProps
olcSaslSecProps: noanonymous
-
replace: olcSaslAuxprops
olcSaslAuxprops: sasldb
-
replace: olcAuthzRegexp
olcAuthzRegexp: {0}uid=([^,@]*)(@[^,]*)?(,cn=[^,]*)?,cn=[^,]*,cn=auth uid=\$1,ou=People,dc=example,dc=org
olcAuthzRegexp: {1}cn=([^,]*),ou=people,o=example uid=\$1,ou=People,dc=example,dc=org
LDIF

# Segredo SASL (DIGEST-MD5/CRAM-MD5/PLAIN) no sasldb, legível pelo slapd.
echo -n senha-teste | saslpasswd2 -p -c -u EXAMPLE.ORG -f /etc/sasldb2 joao
chown openldap /etc/sasldb2

# Usuário de teste no diretório
ldapadd -x -H ldap://localhost -D cn=admin,dc=example,dc=org -w admin >/dev/null <<'LDIF'
dn: ou=People,dc=example,dc=org
objectClass: organizationalUnit
ou: People

dn: uid=joao,ou=People,dc=example,dc=org
objectClass: inetOrgPerson
uid: joao
cn: João Teste
sn: Teste
userPassword: senha-teste
LDIF

# Usuários autenticados podem ler o diretório (a ACL padrão da imagem só permite "self").
ldapmodify -Y EXTERNAL -H ldapi:/// >/dev/null 2>&1 <<'LDIF'
dn: olcDatabase={1}mdb,cn=config
changetype: modify
add: olcAccess
olcAccess: {1}to * by self read by users read by * none
LDIF
EOS

# olcSaslAuxprops/olcSaslSecProps só são lidos na inicialização do slapd.
# (olcSaslSecProps sem "noplain" permite testar PLAIN sem TLS — apenas neste servidor de teste.)
docker restart "$NAME" >/dev/null
for i in {1..90}; do
  docker exec "$NAME" ldapsearch -x -H ldap://localhost -b dc=example,dc=org -s base >/dev/null 2>&1 && break
  sleep 1
done
docker exec "$NAME" krb5kdc

mkdir -p build
cat > build/krb5-test.conf <<KRB
[libdefaults]
  default_realm = EXAMPLE.ORG
  dns_canonicalize_hostname = false
  name_canon_rules = as-is:realm=EXAMPLE.ORG
  dns_lookup_kdc = false
  dns_lookup_realm = false
  rdns = false
[realms]
  EXAMPLE.ORG = {
    kdc = tcp/127.0.0.1:8888
  }
[domain_realm]
  $SASL_HOST = EXAMPLE.ORG
KRB

echo "OK: $NAME pronto (LDAP em $SASL_HOST:3390, LDAPS em :6637, KDC em 127.0.0.1:8888, SPN ldap/$SASL_HOST)."
echo "    export KRB5_CONFIG=\"$PWD/build/krb5-test.conf\""
