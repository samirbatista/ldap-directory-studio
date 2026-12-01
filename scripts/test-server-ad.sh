#!/bin/zsh
# Sobe um controlador de domínio Samba (compatível com Active Directory) para testes locais.
#
#   Domínio:  AD.EXAMPLE.TEST (NetBIOS: ADEXAMPLE), base DC=ad,DC=example,DC=test
#   LDAP:     ldap://127.0.0.1:3392  — LDAPS: ldaps://127.0.0.1:6638 (certificado autoassinado do Samba)
#   Admin:    Administrator@ad.example.test  /  Senha-Teste-1   (também ADEXAMPLE\Administrator)
#   Usuários: ana.silva (Senha-Teste-1), grupo "Grupo Grande" com 1600 membros (range retrieval)
set -euo pipefail
NAME=${NAME:-samba-ad}
PASS='Senha-Teste-1'

docker rm -f "$NAME" >/dev/null 2>&1 || true
docker volume rm "${NAME}-data" >/dev/null 2>&1 || true
docker run -d --name "$NAME" --hostname dc1 --cap-add SYS_ADMIN \
  -p 3392:389 -p 6638:636 -p 3268:3268 \
  -v "${NAME}-data:/var/lib/samba" \
  debian:bookworm sleep infinity >/dev/null

docker exec -i -e PASS="$PASS" "$NAME" bash -s <<'EOS'
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null
apt-get install -y -qq --no-install-recommends samba samba-ad-dc samba-ad-provision winbind ldb-tools krb5-user python3-ldb >/dev/null 2>&1
rm -f /etc/samba/smb.conf
samba-tool domain provision --realm=AD.EXAMPLE.TEST --domain=ADEXAMPLE --server-role=dc \
  --dns-backend=SAMBA_INTERNAL --adminpass="$PASS" --use-rfc2307 >/dev/null 2>&1
# Permite bind simples sem TLS (só para testes; o AD real normalmente exige assinatura/TLS).
sed -i '/^\[global\]/a \\tldap server require strong auth = no' /etc/samba/smb.conf
# Permite senhas de teste simples e sem expiração.
samba-tool domain passwordsettings set --complexity=off --min-pwd-length=4 --history-length=0 \
  --min-pwd-age=0 --max-pwd-age=0 >/dev/null
samba -D
for i in $(seq 1 60); do ldbsearch -H ldap://127.0.0.1 -s base -b "" defaultNamingContext >/dev/null 2>&1 && break; sleep 1; done
samba-tool user create ana.silva "$PASS" --given-name=Ana --surname=Silva --mail-address=ana@ad.example.test >/dev/null
samba-tool group add "Grupo Grande" >/dev/null
# 1600 usuários para exercitar range retrieval (o AD devolve member em faixas de 1500).
for i in $(seq -w 1 1600); do echo "u$i"; done > /tmp/users
python3 - <<'PY'
import ldb, samba.param, samba.auth
from samba.samdb import SamDB
lp = samba.param.LoadParm(); lp.load_default()
db = SamDB(url="/var/lib/samba/private/sam.ldb", session_info=samba.auth.system_session(), lp=lp)
base = db.domain_dn()
members = []
for u in open("/tmp/users").read().split():
    dn = f"CN={u},CN=Users,{base}"
    db.add({"dn": dn, "objectClass": "user", "sAMAccountName": u, "userAccountControl": "514"})
    members.append(dn)
g = f"CN=Grupo Grande,CN=Users,{base}"
m = ldb.Message(); m.dn = ldb.Dn(db, g)
m["member"] = ldb.MessageElement(members, ldb.FLAG_MOD_ADD, "member")
db.modify(m)
PY
EOS
echo "OK: $NAME (LDAP 127.0.0.1:3392, LDAPS :6638, GC :3268)"
