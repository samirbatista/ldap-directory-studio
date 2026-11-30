# LDAP Studio — cliente LDAP nativo para macOS

Navegador e editor de diretórios LDAP escrito em **Swift + SwiftUI**, inspirado no fluxo de
trabalho do [Apache Directory Studio](https://github.com/apache/directory-studio) (Java/Eclipse RCP),
mas nativo para Mac: sem JVM, inicia instantaneamente, usa o Keychain e os painéis do sistema.

![Editor de entradas](docs/screenshot-entrada.jpg)

## Funcionalidades

| Área | O que faz |
|---|---|
| **Conexões** | Várias conexões salvas; LDAP, LDAPS e StartTLS; opção de não validar certificado; bind anônimo, simples ou **SASL**; senha no **Keychain**; botão "Testar conexão" (mostra a identidade autenticada via "Who am I?"); descoberta de base DN pelo Root DSE |
| **SASL / Kerberos** | GSSAPI e GSS-SPNEGO (Kerberos), DIGEST-MD5, CRAM-MD5, PLAIN, NTLM ou qualquer mecanismo do Cyrus SASL; realm, authzid (proxy), propriedades de segurança e opção de não canonicalizar o host; lista os tickets Kerberos atuais e obtém um ticket com principal + senha (como `kinit`), pedindo-o automaticamente ao conectar sem ticket válido |
| **Árvore (DIT)** | Carregamento sob demanda (`hasSubordinates`/`numSubordinates`), ícones por objectClass, Root DSE, "Ir para DN…", paginação RFC 2696 para diretórios grandes (AD, OpenLDAP com `sizelimit`) |
| **Editor de entrada** | Tabela atributo/valor com objectClass → RDN → MUST → MAY → operacionais; editar, adicionar e excluir valores; novo atributo com sugestões do schema; valores binários (hex dump, importar/exportar arquivo, prévia de `jpegPhoto`); editor de `userPassword` com hash SSHA/SHA/SSHA-256/SSHA-512; ver como LDIF |
| **Operações** | Nova entrada (modelos + escolha de object classes + formulário gerado a partir dos atributos obrigatórios), renomear/mover (modrdn), excluir (inclusive subárvore recursiva) |
| **Busca** | Base, filtro, escopo, atributos, limite; filtros prontos; histórico; resultados em tabela com detalhes; "Mostrar na árvore"; exportar LDIF/CSV |
| **Esquema** | Navegador de object classes, tipos de atributo, sintaxes e regras de comparação, com links entre definições, herança de MUST, subclasses e "usado por" |
| **LDIF** | Exportar entrada/um nível/subárvore; importar (content, add, modify, delete, modrdn) com resumo de erros |
| **Log** | Modificações em formato LDIF, buscas, erros; salvar como LDIF |

![Navegador de esquema](docs/screenshot-esquema.jpg)

## SASL e Kerberos

- **Kerberos (GSSAPI / GSS-SPNEGO):** usa o ticket do cache de credenciais do macOS — o mesmo do
  `kinit`, `klist` e do Ticket Viewer. Se não houver ticket válido ao conectar, o app pede o
  principal e a senha e obtém o TGT pelo `GSS.framework` (a senha não é salva). Para Active
  Directory, use o nome DNS do controlador de domínio (o SPN é `ldap/<host>`); se o DNS reverso
  devolver outro nome, ative "Não canonicalizar o host".
- **DIGEST-MD5 / CRAM-MD5 / NTLM / PLAIN:** usuário (authcid) + senha (Keychain) e realm opcional.
  O Cyrus SASL recusa PLAIN sem criptografia; use LDAPS/StartTLS (ou, só em testes,
  propriedades de segurança `none`).
- **Mecanismos anunciados:** "Testar conexão" lê `supportedSASLMechanisms` do servidor e o menu
  do campo Mecanismo marca os suportados.

![Conexão Kerberos](docs/screenshot-kerberos.jpg)

## Arquitetura

```
Sources/
  LDAPKit/            biblioteca (sem UI), testável
    LDAPConnection    wrapper da libldap (OpenLDAP) do macOS, fila serial + async/await
    Kerberos          tickets via GSS.framework (listar, obter com senha, remover)
  CLDAPSASL/          shim em C do callback interativo do Cyrus SASL e OIDs do GSS-API
    Models            config, entrada, atributo (valores como Data), modificação, erros
    DN, LDIF, Schema  parsing de DN (RFC 4514), LDIF (RFC 2849) e schema (RFC 4512)
    PasswordHash      {SHA}/{SSHA}/{SHA256}/... via CryptoKit
  LDAPStudio/         app SwiftUI (NavigationSplitView de 3 colunas)
    Model/            AppModel, ConnectionStore (JSON + Keychain), BrowserSession (estado por conexão)
    Views/            sidebar, árvore, editor, busca, esquema, log, folhas de diálogo
```

O protocolo LDAP usa a `libldap` que já vem com o macOS (`import ldap`), e o SASL/Kerberos usa o
Cyrus SASL (`/usr/lib/sasl2`) e o `GSS.framework` do sistema, então não há dependências externas. As configurações ficam em `~/Library/Application Support/LDAPStudio/connections.json`.

## Compilar e executar

Requer macOS 14+ e Swift 6 (basta o Command Line Tools; Xcode é opcional).

```bash
./scripts/build-app.sh          # gera "build/LDAP Studio.app" (release, assinatura ad-hoc)
open "build/LDAP Studio.app"
```

Para desenvolvimento: `swift run LDAPStudio`.

## Testes

```bash
swift test                                   # testes unitários (DN, LDIF, schema, hashes)
```

Testes de integração contra um OpenLDAP em Docker:

```bash
docker run -d --name ldap-teste -p 3389:389 -e LDAP_DOMAIN=example.org -e LDAP_ADMIN_PASSWORD=admin osixia/openldap:1.5.0
LDAP_IT=1 swift test
```

Testes SASL/Kerberos (OpenLDAP + KDC MIT, realm `EXAMPLE.ORG`, num container):

```bash
./scripts/test-server-sasl.sh
export KRB5_CONFIG="$PWD/build/krb5-test.conf"
LDAP_SASL_IT=1 LDAP_SASL_HOST=$(ipconfig getifaddr en0) swift test --filter SASL
```

Para GSSAPI o teste usa o IP da rede local, e não `localhost`/`127.0.0.1`: o macOS trata endereços
de loopback como o KDC local (realm `LOCAL`). Para usar o app contra esse servidor, abra-o com
`open --env KRB5_CONFIG="$PWD/build/krb5-test.conf" "build/LDAP Studio.app"`.

Se `swift test` falhar com *"plugin for module 'TestingMacros' not found"*, apague `.build` e
rode de novo (problema intermitente do Command Line Tools).

## Observações

- O SDK atual declara `@State` também como macro, e o plugin dela não vem no Command Line Tools;
  por isso o app usa o alias `@ViewState` (ver `Sources/LDAPStudio/ViewState.swift`).
- Builds de desenvolvimento têm assinatura ad-hoc, que muda a cada compilação: o macOS volta a
  pedir autorização para o app ler a senha do Keychain. Com uma assinatura estável (Developer ID),
  "Sempre permitir" passa a valer. A leitura do Keychain é feita fora da main thread.
- A `libldap` do sistema é marcada como *deprecated* pela Apple (gera avisos de compilação), mas
  continua presente e funcional. A camada `LDAPKit` isola esse uso caso no futuro se queira trocar
  por uma implementação própria do protocolo sobre `Network.framework`.

## Ainda não implementado (em relação ao Directory Studio)

SASL EXTERNAL com certificado de cliente TLS, editor de schema (escrita), configuração do ApacheDS, editor de ACI,
favoritos/buscas salvas entre sessões, comparação de entradas, drag & drop para mover entradas,
editor LDIF com syntax highlighting e execução parcial.
