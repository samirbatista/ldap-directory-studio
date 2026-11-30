# LDAP Studio — cliente LDAP nativo para macOS

Navegador e editor de diretórios LDAP escrito em **Swift + SwiftUI**, inspirado no fluxo de
trabalho do [Apache Directory Studio](https://github.com/apache/directory-studio) (Java/Eclipse RCP),
mas nativo para Mac: sem JVM, inicia instantaneamente, usa o Keychain e os painéis do sistema.

![Editor de entradas](docs/screenshot-entrada.jpg)

## Funcionalidades

| Área | O que faz |
|---|---|
| **Conexões** | Várias conexões salvas; LDAP, LDAPS e StartTLS; opção de não validar certificado; bind anônimo ou simples; senha no **Keychain**; botão "Testar conexão"; descoberta de base DN pelo Root DSE |
| **Árvore (DIT)** | Carregamento sob demanda (`hasSubordinates`/`numSubordinates`), ícones por objectClass, Root DSE, "Ir para DN…", paginação RFC 2696 para diretórios grandes (AD, OpenLDAP com `sizelimit`) |
| **Editor de entrada** | Tabela atributo/valor com objectClass → RDN → MUST → MAY → operacionais; editar, adicionar e excluir valores; novo atributo com sugestões do schema; valores binários (hex dump, importar/exportar arquivo, prévia de `jpegPhoto`); editor de `userPassword` com hash SSHA/SHA/SSHA-256/SSHA-512; ver como LDIF |
| **Operações** | Nova entrada (modelos + escolha de object classes + formulário gerado a partir dos atributos obrigatórios), renomear/mover (modrdn), excluir (inclusive subárvore recursiva) |
| **Busca** | Base, filtro, escopo, atributos, limite; filtros prontos; histórico; resultados em tabela com detalhes; "Mostrar na árvore"; exportar LDIF/CSV |
| **Esquema** | Navegador de object classes, tipos de atributo, sintaxes e regras de comparação, com links entre definições, herança de MUST, subclasses e "usado por" |
| **LDIF** | Exportar entrada/um nível/subárvore; importar (content, add, modify, delete, modrdn) com resumo de erros |
| **Log** | Modificações em formato LDIF, buscas, erros; salvar como LDIF |

![Navegador de esquema](docs/screenshot-esquema.jpg)

## Arquitetura

```
Sources/
  LDAPKit/            biblioteca (sem UI), testável
    LDAPConnection    wrapper da libldap (OpenLDAP) do macOS, fila serial + async/await
    Models            config, entrada, atributo (valores como Data), modificação, erros
    DN, LDIF, Schema  parsing de DN (RFC 4514), LDIF (RFC 2849) e schema (RFC 4512)
    PasswordHash      {SHA}/{SSHA}/{SHA256}/... via CryptoKit
  LDAPStudio/         app SwiftUI (NavigationSplitView de 3 colunas)
    Model/            AppModel, ConnectionStore (JSON + Keychain), BrowserSession (estado por conexão)
    Views/            sidebar, árvore, editor, busca, esquema, log, folhas de diálogo
```

O protocolo LDAP usa a `libldap` que já vem com o macOS (`import ldap`), então não há dependências
externas. As configurações ficam em `~/Library/Application Support/LDAPStudio/connections.json`.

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

## Observações

- O SDK atual declara `@State` também como macro, e o plugin dela não vem no Command Line Tools;
  por isso o app usa o alias `@ViewState` (ver `Sources/LDAPStudio/ViewState.swift`).
- A `libldap` do sistema é marcada como *deprecated* pela Apple (gera avisos de compilação), mas
  continua presente e funcional. A camada `LDAPKit` isola esse uso caso no futuro se queira trocar
  por uma implementação própria do protocolo sobre `Network.framework`.

## Ainda não implementado (em relação ao Directory Studio)

SASL/GSSAPI/Kerberos, editor de schema (escrita), configuração do ApacheDS, editor de ACI,
favoritos/buscas salvas entre sessões, comparação de entradas, drag & drop para mover entradas,
editor LDIF com syntax highlighting e execução parcial.
