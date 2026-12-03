<p align="center"><img src="docs/icon.png" width="128" alt="Ícone do LDAP Directory Studio"></p>

# LDAP Directory Studio — cliente LDAP nativo para macOS e Windows

[![CI](https://github.com/samirbatista/ldap-directory-studio/actions/workflows/ci.yml/badge.svg)](https://github.com/samirbatista/ldap-directory-studio/actions/workflows/ci.yml)

Navegador e editor de diretórios LDAP escrito em **Swift**, inspirado no fluxo de trabalho do
[Apache Directory Studio](https://github.com/apache/directory-studio) (Java/Eclipse RCP), mas
**nativo em cada sistema**: sem JVM, inicia instantaneamente e usa os recursos do próprio sistema
(no Mac, Keychain, Kerberos e painéis do macOS). A lógica de LDAP é uma só, compartilhada entre os
sistemas; cada um tem a sua interface e a sua integração com o sistema operacional.

| Sistema | Situação |
|---|---|
| **macOS** 14+ (Apple Silicon e Intel) | ✅ App disponível, SwiftUI |
| **Windows** (x64) | 🚧 Em desenvolvimento: a lógica compartilhada (`LDAPCore`) já compila e passa nos testes no Windows; faltam a conexão (`wldap32`) e a interface. Veja o [roteiro](#roteiro-multiplataforma). |
| **Linux** | Sem app; a biblioteca (`LDAPKit`) compila e é testada no CI |

![Editor de entradas](docs/screenshot-entrada.jpg)

## Baixar

**[⬇ Baixar a versão mais recente](https://github.com/samirbatista/ldap-directory-studio/releases)** —
na página da versão, em *Assets*, baixe o arquivo do seu sistema. Hoje há só o do macOS
(**`…-macOS.dmg`**); quando houver app para Windows, ele virá na mesma release (**`…-Windows-x64.msi`**).

### macOS

1. Abra o `.dmg` e arraste **LDAP Directory Studio** para **Aplicativos**.
2. Na primeira abertura o macOS bloqueia o app, porque ele ainda não é assinado com um Developer ID
   da Apple. Abra-o uma vez e depois vá em **Ajustes do Sistema ▸ Privacidade e Segurança ▸ Abrir
   Mesmo Assim** (ou rode `xattr -dr com.apple.quarantine "/Applications/LDAP Directory Studio.app"`).

Requisitos: macOS 14 (Sonoma) ou mais recente, Apple Silicon ou Intel. Para compilar a partir do
código, veja [Compilar e testar](#compilar-e-testar).

### Atualizações

A partir da v0.1.3-beta, o app procura uma versão nova nas releases deste repositório sempre que é
aberto. Quando encontra, baixa o `.dmg`, confere o SHA-256 publicado junto e abre o instalador: é só
encerrar o app, arrastar o novo para **Aplicativos** e confirmar a substituição. O aviso oferece
**Pular esta versão** (ela não volta a aparecer ao abrir) e **Depois**. Também dá para verificar em
**LDAP Directory Studio ▸ Verificar atualizações…** e desligar a verificação automática em
**Ajustes**. Quem está numa pré-release (beta) recebe as pré-releases; quem está numa versão final, só
as versões finais. Builds de desenvolvimento não verificam ao abrir.

![Janela do DMG](docs/screenshot-dmg.jpg)

## Funcionalidades

O que está abaixo é o app do macOS. O app do Windows vai usar a mesma lógica (`LDAPCore`), então as
funções de LDAP serão as mesmas; o que muda é a integração com o sistema: credenciais (Credential
Manager em vez do Keychain), certificados (repositório do Windows) e Kerberos (SSPI em vez do GSS).

| Área | O que faz |
|---|---|
| **Conexões** | Várias conexões salvas; LDAP, LDAPS e StartTLS; validação do servidor pela confiança do macOS, por **CA específica da conexão** (PEM/DER ou obtida do servidor) ou desligada; bind anônimo, simples ou **SASL**; senha no **Keychain**; botão "Testar conexão" (mostra a identidade autenticada via "Who am I?"); descoberta de base DN pelo Root DSE |
| **Certificado de cliente** | TLS mútuo com identidade do Keychain (inclui cartões inteligentes) ou arquivo PKCS#12 (.p12, lido só em memória no macOS 15+); serve para **SASL EXTERNAL** e também junto com bind simples/SASL |
| **SASL / Kerberos** | GSSAPI e GSS-SPNEGO (Kerberos), DIGEST-MD5, CRAM-MD5, PLAIN, NTLM ou qualquer mecanismo do Cyrus SASL; realm, authzid (proxy), propriedades de segurança e opção de não canonicalizar o host; lista os tickets Kerberos atuais e obtém um ticket com principal + senha (como `kinit`), pedindo-o automaticamente ao conectar sem ticket válido |
| **Árvore (DIT)** | Carregamento sob demanda (`hasSubordinates`/`numSubordinates`), ícones por objectClass, Root DSE, "Ir para DN…", paginação RFC 2696 para diretórios grandes (AD, OpenLDAP com `sizelimit`) |
| **Editor de entrada** | Tabela atributo/valor com objectClass → RDN → MUST → MAY → operacionais; editar, adicionar e excluir valores; novo atributo com sugestões do schema; valores binários (hex dump, importar/exportar arquivo, prévia de `jpegPhoto`); editor de `userPassword` com hash SSHA/SHA/SSHA-256/SSHA-512; ver como LDIF |
| **Operações** | Nova entrada (modelos + escolha de object classes + formulário gerado a partir dos atributos obrigatórios), renomear/mover (modrdn), excluir (inclusive subárvore recursiva), **arrastar e soltar** para mover ou copiar (também entre conexões) e recortar/copiar/colar entradas |
| **Busca** | Base, filtro, escopo, atributos, limite; filtros prontos; histórico (guardado entre sessões); **buscas salvas** com nome; resultados em tabela com detalhes; "Mostrar na árvore"; exportar LDIF/CSV |
| **Referrals** | Continuações de busca e respostas Referral mostradas na árvore, na entrada e na busca; seguir manual ou automaticamente (mesmas credenciais, até 3 saltos), abrir o servidor de destino; ManageDsaIT para ver e editar objetos de referral |
| **Importar e exportar conexões** | Arquivo próprio (.json, sem senhas) e o `connections.xml` do Apache Directory Studio, nos dois sentidos; importação com prévia, aviso do que não se converte e detecção de conexões já existentes |
| **Troca de senha** | Operação Password Modify (RFC 3062) com o controle de política de senha: trocar a própria senha (com a senha atual, atualizando a conexão e o Keychain), redefinir a de outra conta ou deixar o servidor gerar uma; recusas da política explicadas (curta, repetida, fraca…) |
| **Operações em lote** | Sobre os resultados de uma busca (todos ou os selecionados): substituir, adicionar ou remover valores com marcadores por entrada (`{uid}`, `{rdn}`, `{dn}`), com prévia em LDIF, ou excluir as entradas (opcionalmente com as subárvores); progresso, interrupção e relatório de erros |
| **Busca avançada** | Desreferenciação de aliases, limite de tempo, só nomes de atributos, ordenação no servidor (Server Side Sort, com ordenação no app quando o servidor não suporta) e navegação por páginas no servidor (VLV) com o total de entradas; opções guardadas no histórico e nas buscas salvas |
| **Comparar entradas** | Marque uma entrada como A e compare com outra, inclusive de outra conexão; diferenças por atributo e valor, filtros (só diferenças, ignorar maiúsculas, operacionais) e cópia de atributos A→B ou B→A com prévia em LDIF |
| **Favoritos** | Marque entradas com a estrela (⌘D) ou pelo menu da árvore; ficam no topo da árvore, por conexão, e acompanham renomeações/movimentações feitas no app |
| **Esquema** | Navegador de object classes, tipos de atributo, sintaxes e regras de comparação, com links entre definições, herança de MUST, subclasses e "usado por" |
| **Editor de ACI** | OpenLDAP: regras `olcAccess` de cada banco do cn=config (alvo, cláusulas `by`, nível/privilégios, controle), reordenação e **simulador de acesso**; 389-DS/Red Hat DS/Oracle DSEE: ACIs do atributo `aci` (alvos, allow/deny, direitos, bind rules) com **direitos efetivos** calculados pelo servidor |
| **Editor de esquema** | Criar, editar e duplicar tipos de atributo e object classes com validação (OID, nomes, SUP, sintaxe, regras, MUST/MAY, coerência estrutural/auxiliar), prévia RFC 4512 e OID 2.25 gerado; grava no `cn=config` do OpenLDAP (entrada nova ou existente) ou no subschema (RFC 4512); exporta LDIF e `.schema` |
| **LDIF** | Exportar entrada/um nível/subárvore; importar (content, add, modify, delete, modrdn) com resumo de erros; **editor de LDIF** com realce de sintaxe, números de linha, validação enquanto digita e execução de tudo, do registro atual (⌘↩) ou da seleção |
| **Active Directory** | Detecção pelo Root DSE, bind com `usuario@dominio` ou `DOMINIO\usuario`, domínio padrão como primeira base; GUID, SID, datas FILETIME e flags (`userAccountControl`, `groupType`, `sAMAccountType`) legíveis; *range retrieval* de grupos grandes; redefinir senha, habilitar/desabilitar, desbloquear, exigir troca de senha; exclusão de subárvore com Tree Delete |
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

## Certificado de cliente e SASL EXTERNAL

Na seção **Rede** do editor (com LDAPS ou StartTLS), escolha o **Certificado de cliente**:

- **Identidade do Keychain:** lista as identidades (certificado + chave privada) dos seus keychains,
  inclusive cartões inteligentes/YubiKey PIV. Para um certificado novo, importe-o no Acesso às Chaves.
- **Arquivo PKCS#12 (.p12/.pfx):** o arquivo é lido a cada conexão; a senha do arquivo fica no
  Keychain. No macOS 15+ a importação é só em memória (nada é gravado no Keychain).

Com o mecanismo SASL **EXTERNAL**, o servidor autentica pela identidade do certificado (no OpenLDAP,
`olcTLSVerifyClient` + `olcAuthzRegexp` mapeando o subject para uma entrada). O certificado também
pode ser usado com bind simples ou outros mecanismos, quando o servidor exige TLS mútuo.

Como funciona: a `libldap` do macOS usa SecureTransport e, nativamente, só procura identidades de
cliente no **System keychain** (`LDAP_OPT_X_TLS_IDENTITY`) e não aceita arquivos PEM. O app registra
`LDAP_OPT_X_TLS_CONNECT_CB` e chama `SSLSetCertificate` na sessão antes do handshake
(`Sources/CLDAPSASL/ldapstudio_darwin.c`, usado por `Platform/Darwin/PlatformTLS+SecureTransport.swift`),
o que permite qualquer identidade. Esse callback depende do layout interno da
sessão TLS da Apple (o `SSLContextRef` é o primeiro campo); o tipo é validado antes do uso e, se
uma versão futura do macOS mudar isso, a conexão falha com uma mensagem clara em vez de travar.
O bind EXTERNAL é feito direto (`ldap_sasl_bind_s`, RFC 4422), sem o Cyrus SASL — que recusaria o
mecanismo porque a libldap da Apple não repassa a identidade do certificado para o SASL.

## Validação do certificado do servidor

Na seção **Rede** do editor de conexão, **Validação do servidor** oferece:

- **Confiança do macOS** (padrão): a CA precisa ser confiável no Acesso às Chaves e o certificado
  precisa conter o nome do host.
- **CA específica desta conexão**: para CAs internas sem mexer na confiança do sistema. Importe
  arquivos PEM/DER (`.pem`, `.crt`, `.cer`) ou use **Obter do servidor…**, que mostra a cadeia
  apresentada com validade e impressão digital SHA-256 para você conferir e escolher em qual
  certificado confiar (normalmente a CA raiz). Opcionalmente, **confie apenas nessas CAs**,
  ignorando as do macOS. O nome do host continua sendo verificado.
- **Não validar** (inseguro), só para testes.

Como a `libldap` do macOS não aceita arquivo de CA (SecureTransport), o app valida a cadeia ele
mesmo com `SecTrust`: a libldap aceita o handshake, o callback TLS captura a sessão e, **antes do
bind**, o app avalia a cadeia contra as CAs configuradas. Se não for confiável, a conexão é
encerrada sem enviar a senha (os testes conferem isso no log do servidor de teste). Em LDAPS, uma
leitura anônima do Root DSE estabelece o TLS antes da autenticação.

![CA específica da conexão](docs/screenshot-ca.jpg)

![Certificado de cliente](docs/screenshot-certificado.jpg)

## Editor de esquema

Na aba **Esquema**, use **+** (novo tipo de atributo / nova object class), **Editar** (ou duplo
clique) e **Duplicar**. O editor mostra a definição RFC 4512 enquanto você edita e valida:
OID numérico e único, nomes válidos e sem conflito, superior/sintaxe/regras existentes no servidor,
MUST/MAY conhecidos, herança estrutural/auxiliar/abstrata e as restrições de `USAGE`,
`COLLECTIVE` e `NO-USER-MODIFICATION`. O botão **Gerar** cria um OID único no arco `2.25`
(UUID, ITU-T X.667); em produção prefira o arco da sua organização (IANA PEN).

Destinos de gravação:

- **cn=config — nova entrada:** cria `cn=<nome>,cn=schema,cn=config` (OpenLDAP com configuração
  dinâmica). Atributos são gravados antes das classes.
- **cn=config — entrada existente:** acrescenta à entrada escolhida; ao editar, o app localiza
  sozinho a entrada onde o elemento está definido e substitui o valor (delete + add do valor). O
  OpenLDAP 2.4.57 de teste aceita; servidores que recusam mostram a dica de criar outro OID.
- **Subschema (RFC 4512):** modifica `attributeTypes`/`objectClasses` na entrada de subschema
  (389-DS, OpenDJ e similares). O OpenLDAP recusa esse caminho — use o cn=config.

Para gravar no `cn=config` conecte-se com um usuário que o administre (ex.: `cn=admin,cn=config`,
base DN `cn=config`). **Exportar** copia a definição, gera o LDIF da alteração ou um arquivo
`.schema` (formato `attributetype`/`objectclass` do OpenLDAP) para aplicar por outros meios.

![Editor de esquema](docs/screenshot-editor-schema.jpg)

## Editor de ACI

A aba **Acesso** se adapta ao servidor:

- **OpenLDAP (`olcAccess`)** — conecte ao cn=config (ex.: `cn=admin,cn=config`, base `cn=config`).
  Escolha o banco (frontend, cn=config ou cada `olcDatabase` com seu sufixo) e edite as regras
  `to <alvo> by <quem> <acesso> [controle]`: DN com estilo (base/one/subtree/children/regex),
  filtro, atributos, várias condições por cláusula (`*`, anonymous, users, self, dn, group,
  dnattr, set, ssf…), níveis `none…manage` ou privilégios (`=rsc`), e `stop/continue/break`.
  As regras podem ser reordenadas (a primeira que corresponde vence). O **simulador** mostra, para
  uma entrada/atributo/usuário, qual regra e qual `by` decidem e o acesso resultante — sem gravar
  nada. Ele segue `slapd.access(5)` (rootDN, frontend depois do banco, `by * none` implícito) e
  avisa quando a decisão depende de algo que só o servidor avalia (filtro, grupo, set, ssf).
  Antes de gravar, o app compara as regras antigas e novas no simulador e avisa se a mudança
  impede usuários de autenticar (anônimo sem `auth` em `userPassword`), de ler a própria entrada ou
  de trocar a própria senha, e se tira o seu próprio acesso — em especial no banco `cn=config`. Os testes conferem o simulador contra o comportamento real do slapd.
- **389-DS / Red Hat DS / Oracle DSEE (`aci`)** — escolha a entrada e edite suas ACIs: alvos
  (`target`, `targetattr`, `targetfilter`, `targetscope`…, com `=`/`!=`), permissões
  `allow`/`deny` com os direitos e bind rules (`userdn`, `groupdn`, `roledn`, `userattr`, `ip`,
  `dns`, `authmethod`, `ssf`, dia/horário) unidas por `and`/`or`; expressões mais complexas são
  editadas como texto. **Direitos efetivos** usa o controle Get Effective Rights para mostrar o
  que um usuário (ou anônimo) pode fazer na entrada e em cada atributo, calculado pelo servidor.

![Editor de ACI do OpenLDAP com aviso de bloqueio de bind](docs/screenshot-aci-openldap.jpg)

![Editor de ACI do 389-DS com direitos efetivos](docs/screenshot-aci-389.jpg)

Regras/ACIs que o editor não reconhece bloqueiam a gravação daquela entrada (para não serem
perdidas) e continuam editáveis pelo LDIF. O formato `ACIItem` do ApacheDS não é suportado.

## Favoritos e buscas salvas

- **Favoritos:** a estrela na barra do editor (ou ⌘D, ou "Adicionar aos favoritos" no menu da
  árvore) guarda a entrada. Os favoritos aparecem no topo da árvore; um clique abre a entrada e
  expande a árvore até ela. Pelo menu de contexto dá para renomear, copiar o DN, buscar a partir
  dali ou remover. Se a entrada deixar de existir, o app avisa em vez de abrir uma tela vazia.
- **Buscas salvas:** na aba Busca, o botão de estrela salva o formulário com um nome (um nome já
  existente é substituído). Elas aparecem na árvore — clique carrega o formulário, duplo clique
  executa — e no menu de filtros. Ao alterar uma busca carregada, "Salvar alterações" atualiza.
- **Histórico:** as últimas 20 buscas executadas, por conexão, ficam no menu de filtros e
  sobrevivem ao fechar o app ("Limpar histórico" apaga).
- Tudo fica em `~/Library/Application Support/LDAPStudio/library.json`, separado por conexão.
  Duplicar uma conexão copia seus favoritos e buscas; removê-la apaga. Renomear ou mover uma
  entrada pelo app atualiza os favoritos e as bases de busca da subárvore.

![Favoritos e buscas salvas](docs/screenshot-favoritos.jpg)

## Referrals

Quando parte da árvore fica em outro servidor, o servidor responde com *referrals* (URLs LDAP).
Em cada conexão, **Referrals** define o que o app faz: *Mostrar e seguir manualmente* (padrão),
*Seguir automaticamente* ou *Ignorar*.

- **Árvore:** a continuação aparece como um nó próprio (ex.: `ou=remoto → 127.0.0.1:3390`). Ao
  selecioná-lo, ou qualquer DN abaixo dele, o editor mostra que a entrada está em outro servidor,
  com a URL e os botões **Abrir no servidor de destino** e **Ler a entrada de lá** (somente
  leitura, com uma faixa indicando a origem). O menu de contexto do nó também abre o destino.
- **Busca:** o total ganha um botão **N referral(s)**. Na lista dá para seguir todos ali mesmo (a
  busca é repetida em cada servidor, com a base, o escopo e o filtro da URL) ou abrir cada um. Os
  resultados de outros servidores entram na tabela marcados com o servidor; um duplo clique abre a
  entrada lá. No modo automático isso acontece a cada busca.
- **Abrir no servidor de destino:** usa uma conexão salva para o mesmo host e porta (e mostra a
  entrada assim que conectar) ou prepara uma nova conexão, copiada da atual, para você revisar e
  informar a senha antes de salvar.
- **Seguir** usa as credenciais desta conexão nos servidores indicados, até 3 saltos, sem repetir
  URLs. Use o modo automático só com servidores confiáveis.
- **ManageDsaIT:** com a opção ligada, o app envia o controle ManageDsaIT em todas as operações e
  os objetos de referral aparecem como entradas comuns (`objectClass: referral`), para ver e editar
  o atributo `ref`.

![Referral na árvore](docs/screenshot-referral.jpg)

![Resultados seguindo um referral](docs/screenshot-referral-busca.jpg)

## Importar e exportar conexões

Menu **Arquivo**:

- **Exportar conexões…** escolhe as conexões e o formato:
  - **LDAP Directory Studio (.json):** tudo da conexão, inclusive SASL, Kerberos e CA específica.
    Senhas nunca vão no arquivo, nem a referência ao certificado de cliente no Keychain (que só
    vale neste Mac).
  - **Apache Directory Studio (connections.xml):** servidor, criptografia, bind simples, SASL
    DIGEST-MD5/CRAM-MD5/GSSAPI, base DN, limite e paginação, no formato que o Directory Studio
    lê. O que não existe lá (outros mecanismos SASL, certificado de cliente, CA específica) é
    avisado.
- **Importar conexões…** aceita o .json do app (ou o próprio `connections.json`), o
  `connections.xml` do Apache Directory Studio e exportações em .zip (o app procura o arquivo de
  conexões dentro). **Importar do Apache Directory Studio** lê direto o arquivo de uma instalação
  existente (`~/.ApacheDirectoryStudio/…/connections.xml`). Também dá para abrir um desses
  arquivos com o app pelo Finder ("Abrir com") ou soltando-o no ícone do Dock.
- Antes de importar, o app lista as conexões com avisos do que muda (ex.: configuração Kerberos
  própria do Directory Studio, conexão somente leitura) e desmarca as que **já existem** (mesmo
  servidor, porta, criptografia e identidade). Senhas que o Directory Studio gravou no arquivo
  podem ir para o Keychain. Uma conexão importada nunca sobrescreve outra.

![Importar conexões](docs/screenshot-importar-conexoes.jpg)

## Troca de senha (Password Modify)

Em servidores que anunciam a operação estendida **Password Modify (RFC 3062)** no Root DSE
(OpenLDAP, 389-DS e outros), o app troca senhas pelo próprio servidor em vez de gravar o
`userPassword` direto. Assim o servidor aplica o hash configurado e a **política de senha**
(ppolicy).

- **Trocar senha da entrada…** (botão com a chave no editor de contas ou menu LDAP): um
  administrador redefine a senha de outra conta, sem precisar da senha atual.
- **Trocar minha senha…** (menu LDAP): troca a senha da identidade conectada, pedindo a senha atual.
  Depois disso a conexão passa a usar a nova senha e, se a conexão guarda a senha, o Keychain
  também é atualizado (opção ligada por padrão).
- **Senha gerada pelo servidor:** deixe a nova senha em branco com "Deixar o servidor gerar a nova
  senha"; o app mostra a senha gerada (oculta até clicar em Mostrar) com botão para copiar.
- **Política de senha:** o app envia o controle de política de senha (1.3.6.1.4.1.42.2.27.8.5.1) e
  traduz a resposta: senha curta demais, já usada recentemente, sem qualidade suficiente, trocada há
  pouco tempo, senha atual obrigatória, conta bloqueada… Também mostra avisos de expiração e de
  logins de cortesia restantes. Senha atual errada e falta de permissão vêm explicadas.
- A folha avisa quando a conexão não é cifrada (a senha iria em texto claro).
- No Active Directory, que não implementa a RFC 3062, "Trocar senha da entrada" abre a redefinição
  própria do AD (`unicodePwd`).

![Trocar minha senha](docs/screenshot-senha.jpg)

## Senha Samba (sambaNTPassword)

Em diretórios com o schema do Samba (`sambaSamAccount`), o atributo **`sambaNTPassword`** guarda o
**hash NT** da senha: MD4 da senha em UTF-16LE, em 32 dígitos hexadecimais maiúsculos. O app gera esse
hash e não grava a senha em si.

- **Senha Samba…** (botão com a chave cheia no editor de contas Samba), ou editar o valor de
  `sambaNTPassword`: pede a nova senha e a confirmação e grava o hash NT. Opções:
  - **Atualizar sambaPwdLastSet** (ligada): grava a data da troca, como o `smbpasswd` faz.
  - **Remover sambaLMPassword** (ligada, só aparece se a entrada tiver): o hash LM é fraco e deixaria
    de corresponder à nova senha.
  - **Gravar também em userPassword**, com o hash escolhido, para trocar as duas senhas de uma vez.
- Ao editar o **`userPassword`** de uma conta Samba, **Atualizar também sambaNTPassword** (ligada)
  mantém as duas senhas iguais.
- Em **Novo atributo**, `sambaNTPassword` pede a senha e grava o hash.
- Na tabela, `sambaNTPassword` e `sambaLMPassword` aparecem mascarados ("NTLM ••••••••").

## Operações em lote

Na aba **Busca**, o botão de lote (ao lado de exportar) ou o menu de contexto dos resultados abre a
operação em lote sobre **todos os resultados** ou só os **selecionados** (a tabela aceita seleção
múltipla).

- **Modificar atributos:** uma ou mais alterações, cada uma *substituir*, *adicionar* ou *remover*
  um atributo, com um valor por linha. Os valores aceitam marcadores com dados de cada entrada:
  `{atributo}` (primeiro valor), `{rdn}` e `{dn}` — por exemplo `mail` = `{uid}@exemplo.com`.
  *Remover* sem valores apaga o atributo inteiro; *substituir* sem valores também.
- **Pular o que não mudaria nada** (ligado por padrão): cada entrada é relida antes e o app deixa
  de fora valores que já existem, valores a remover que não estão lá e substituições pelos mesmos
  valores. Assim um lote pode ser repetido sem erros de "valor já existe", e o relatório separa
  entradas alteradas das que ficaram iguais.
- **Prévia:** mostra o LDIF que seria aplicado às primeiras entradas, já com os marcadores trocados
  e os avisos (ex.: entrada sem o atributo usado no marcador).
- **Excluir entradas:** das mais profundas para as mais rasas, com opção de incluir as subárvores
  (no Active Directory usa o Tree Delete) e confirmação antes.
- **Execução:** barra de progresso, botão para interromper, opção de continuar ou parar no primeiro
  erro e, no fim, o total de alteradas / sem alteração / com erro, com a mensagem de cada falha. O
  que foi aplicado vai para o Log em LDIF, e resultados, árvore e entrada aberta são atualizados.

![Operação em lote](docs/screenshot-lote.jpg)

## Opções de busca avançadas

Na aba **Busca**, **Opções avançadas** (ao lado do limite) abre:

- **Aliases:** nunca, ao buscar (abaixo da base), ao localizar a base ou sempre (desreferenciação
  de entradas `alias`/`aliasedObjectName`).
- **Tempo (s):** limite de tempo no servidor; quando ele é atingido, os resultados parciais
  aparecem com o aviso "limite de tempo".
- **Só nomes de atributos:** o servidor devolve só os nomes, sem valores (*typesOnly*).
- **Ordenar:** atributo e ordem decrescente, pelo controle **Server Side Sort** (RFC 2891). Quando
  o atributo não tem regra ORDERING no schema (ex.: `cn` e `uid` no OpenLDAP), o app pede a regra
  certa, deduzida da regra de igualdade (`caseIgnoreOrderingMatch`…). Se o servidor não ordenar ou
  recusar, o app repete a busca sem o controle e ordena os resultados, e o total indica "ordenado no
  servidor" ou "ordenado no app".
- **Páginas no servidor (VLV):** com *Virtual List View* o servidor entrega uma página de cada vez
  dos resultados ordenados (100 por padrão), com o total; a barra abaixo da tabela navega para a
  primeira, anterior, próxima e última página ("Entradas 101–200 de 1.201"). Útil em diretórios
  grandes, onde buscar tudo seria lento. O servidor precisa oferecer VLV (no OpenLDAP, o overlay
  `sssvlv`; o AD e o 389-DS já oferecem).

As opções ficam no histórico e nas buscas salvas; o ponto em "Opções avançadas •" indica que há
alguma diferente do padrão.

![Busca ordenada com VLV](docs/screenshot-busca-avancada.jpg)

## Comparar entradas

1. Na entrada de referência, use **Marcar como A para comparação** (menu LDAP ⇧⌘K, botão
   "Comparar" da barra do editor, ou o menu de contexto da árvore, dos resultados de busca e dos
   favoritos).
2. Na outra entrada — da mesma conexão ou de outra conexão aberta —, use **Comparar com A** (⌘K).

A janela mostra cada atributo como diferente, só em A, só em B ou igual, destacando os valores que
não existem do outro lado. É possível trocar a conexão e o DN de cada lado, inverter A↔B, ignorar
maiúsculas, incluir atributos operacionais e ver só as diferenças. Senhas (`userPassword`) nunca
aparecem em claro — só o esquema de hash.

Selecione atributos e use **Copiar A → B** ou **Copiar B → A** para igualar o outro lado: o app
mostra o LDIF da alteração antes de aplicar. A cópia é feita valor a valor (adiciona os que faltam,
remove os que sobram), mantém o valor do RDN do destino, adiciona object classes antes dos
atributos que dependem delas e não toca em atributos operacionais.

![Comparar entradas](docs/screenshot-comparar.jpg)

## Editor de LDIF

A aba **LDIF** é um editor para scripts de alteração (e LDIF de conteúdo):

- **Realce de sintaxe** (comentários, `dn`, palavras-chave, atributos, valores base64/URL),
  números de linha e nenhuma substituição automática de aspas ou traços.
- **Validação enquanto digita**: o painel lateral lista os registros (com tipo e linha) e os erros
  com a linha — por exemplo, um valor de outro atributo dentro de `replace: mail` (falta o `-`),
  `modify` sem operações, `deleteoldrdn` diferente de 0/1, base64 inválido. Linhas com erro ficam
  marcadas em vermelho; clicar num registro, erro ou resultado leva até ele.
- **Executar tudo**, **o registro atual** (⌘↩, onde está o cursor) ou **a seleção**, sempre com
  confirmação que resume as operações (exclusões destacadas). Com erros de sintaxe, "tudo" é
  bloqueado; registro atual e seleção continuam possíveis. Por padrão a execução para no primeiro
  erro; "Continuar após erro" segue em frente. O resultado de cada registro aparece no painel e no Log.
- **Inserir** modelos (add, modify, modrdn, delete) e o LDIF da entrada ou subárvore selecionada ou
  dos resultados da busca; também pelo menu da árvore ("Abrir no editor LDIF") e da busca.
- **Abrir/Salvar** arquivos `.ldif`; o texto fica na sessão ao trocar de aba.

![Editor de LDIF](docs/screenshot-ldif.jpg)

## Mover e copiar entradas

- **Arrastar e soltar na árvore:** solte uma entrada sobre outra para torná-la filha dela. Na mesma
  conexão, **move** (modrdn com novo superior); com **⌥ (Option)** pressionado, **copia**. Soltar
  numa entrada de outra conexão sempre copia. O destino válido fica destacado; o app impede soltar
  sobre a própria entrada, dentro da própria subárvore ou no Root DSE. Arrastar para fora do app
  entrega o DN como texto.
- **Sem mouse:** "Recortar entrada" / "Copiar entrada" / "Colar entrada aqui" no menu LDAP
  (⌥⌘X, ⌥⌘C, ⌥⌘V — não conflitam com ⌘X/⌘C/⌘V dos campos de texto) e no menu de contexto.
- **Confirmação:** mostra origem e DN de destino, permite trocar o RDN no destino e, na cópia,
  incluir ou não a subárvore (com o número de entradas). Mover uma entrada com filhos move a
  subárvore inteira quando o servidor suporta; se ele recusar, o app oferece "copiar e excluir o
  original". A cópia cria os pais antes dos filhos, não leva atributos operacionais, ajusta o
  atributo do RDN quando ele muda e, se algo falhar no meio, remove o que já tinha criado.
  Favoritos e bases de buscas salvas acompanham a entrada movida.

![Mover entrada](docs/screenshot-mover.jpg)

## Active Directory

O app reconhece um controlador de domínio (Active Directory ou Samba AD) pelo
`supportedCapabilities` do Root DSE e então:

- **Bind:** além do DN, aceita `usuario@dominio` (UPN) e `DOMINIO\usuario` no campo Bind DN. O
  "Testar conexão" mostra o nome do DC e o nível funcional do domínio. Como o AD não responde
  "Who am I?" com um DN, o app procura a entrada do usuário conectado para mostrá-la na árvore.
- **Bases:** o `defaultNamingContext` vem primeiro e já aberto; Configuration, Schema e as zonas DNS
  continuam disponíveis.
- **Valores legíveis:** `objectGUID` (GUID no formato do Windows), `objectSid` (`S-1-5-21-…`),
  datas FILETIME (`pwdLastSet`, `lastLogon`, `lastLogonTimestamp`, `accountExpires`, `lockoutTime`,
  `badPasswordTime`…, com "nunca"/"nunca expira"), `userAccountControl` com os nomes das flags,
  `groupType` (segurança/distribuição e escopo) e `sAMAccountType`. O valor bruto continua na dica
  e na edição.
- **Grupos grandes:** o AD devolve atributos multivalorados grandes em faixas (`member;range=0-1499`);
  o app busca as faixas seguintes sozinho e mostra todos os valores como `member`, em qualquer
  busca ou entrada.
- **Contas:** em usuários e computadores, o cabeçalho mostra se a conta está habilitada, bloqueada,
  com troca de senha pendente ou com senha que não expira, e o botão **Conta** (também em
  LDAP ▸ Conta do Active Directory) redefine a senha (`unicodePwd`, com opção de exigir troca no
  próximo logon e desbloquear), habilita/desabilita, desbloqueia e liga/desliga "senha nunca expira".
  O AD só aceita troca de senha em conexão cifrada: a folha avisa quando a conexão não usa LDAPS ou
  StartTLS, e erros de política de senha ou de permissão vêm explicados.
- **Excluir subárvore:** usa o controle *Tree Delete* (1.2.840.113556.1.4.805) numa única
  operação, em vez de apagar entrada por entrada.

Gravar o schema do AD não é suportado: mudanças de schema no AD são permanentes, valem para a
floresta inteira e exigem o grupo Schema Admins.

![Active Directory](docs/screenshot-active-directory.jpg)

## Arquitetura

```
Sources/
  LDAPCore/           lógica pura, sem libldap nem APIs da Apple — compila em macOS, Linux e Windows
    Models            config, entrada, atributo (valores como Data), modificação, erros
    DN, LDIF, Schema  parsing de DN (RFC 4514), LDIF (RFC 2849) e schema (RFC 4512)
    SchemaEditing     rascunhos, escrita RFC 4512, validação, OID 2.25, planos para cn=config/subschema
    Library           favoritos, buscas salvas e histórico por conexão (library.json)
    EntryComparison   diferenças entre entradas e plano de sincronização de atributos
    LDIFTools         realce de sintaxe, executor de registros e modelos (parser tolerante em LDIF.swift)
    EntryTransfer     validação de mover/copiar, plano de cópia de subárvore
    DSACI, OpenLDAPAccess, ActiveDirectory, BatchOperation, Referrals, SearchOptions …
    ServerTrust       modos de validação, PEM ↔ DER e impressão digital
    PasswordHash      {SHA}/{SSHA}/{SHA256}/... via CryptoKit (swift-crypto fora da Apple)
    Platform          tipos comuns da camada de plataforma (credencial Kerberos, identidade…)
  LDAPKit/            LDAPCore (reexportado) + conexão; quem importa LDAPKit vê os dois
    LDAPConnection    wrapper da libldap (OpenLDAP), fila serial + async/await
    Operations/       o que usa a conexão: ACIs, cn=config, AD, lote, cópia, referrals, LDIF
    Platform/         o que depende do sistema operacional
      Darwin/         macOS: Kerberos (GSS.framework), certificados de cliente (Keychain),
                      validação do servidor (SecTrust) e TLS da libldap (SecureTransport)
      Unsupported/    outros sistemas: compila e recusa com erro claro o que ainda não existe
  CLDAPSASL/          shim em C: callback do Cyrus SASL e limpeza de senha (portável);
                      OIDs do GSS-API e callback TLS (só macOS, ldapstudio_darwin.c)
  LDAPStudio/         app SwiftUI (NavigationSplitView de 3 colunas)
    Model/            AppModel, ConnectionStore (JSON + Keychain), BrowserSession (estado por conexão)
    Views/            sidebar, árvore, editor, busca, esquema, log, folhas de diálogo
```

| Camada | macOS | Linux | Windows |
|---|---|---|---|
| `LDAPCore` | ✅ | ✅ | ✅ (testado no CI) |
| Conexão LDAP | `libldap` do sistema | OpenLDAP (`libldap-dev`) | 🚧 `wldap32` do sistema |
| SASL | Cyrus SASL do sistema | Cyrus SASL (`libsasl2-dev`) | 🚧 SSPI / a definir |
| Kerberos | `GSS.framework` | — | 🚧 SSPI (Negotiate) |
| Certificados e validação TLS | Keychain, `SecTrust` | — | 🚧 repositório do Windows (CryptoAPI/CNG) |
| Senhas salvas | Keychain | — | 🚧 Credential Manager |
| Interface | SwiftUI (`LDAPStudio`) | — | 🚧 a definir |

No Windows não há OpenLDAP para o Swift (que usa o ABI do MSVC: o port `openldap` do vcpkg exclui o
Windows), por isso a conexão lá vai usar a `wldap32`, que já vem com o sistema. No macOS não há
dependências externas no binário: o pacote `swift-crypto` é declarado só para Linux e Windows (o
SwiftPM o baixa ao resolver o pacote, mas ele não é compilado nem ligado no Mac).

As configurações do app do macOS ficam em `~/Library/Application Support/LDAPStudio/connections.json`.

### Onde colocar código novo

- **Lógica de LDAP que não fala com o servidor** (parsing, validação, planos de alteração, formatos)
  → `Sources/LDAPCore`, com testes em `Tests/LDAPCoreTests`. Sem `import` de APIs da Apple nem da
  libldap: o CI compila e testa esse módulo também no Windows.
- **Operações que usam a conexão** → `Sources/LDAPKit/Operations`, como extensão de `LDAPConnection`
  ou do tipo do `LDAPCore`; testes de integração em `Tests/LDAPKitTests`.
- **O que depende do sistema operacional** → `Sources/LDAPKit/Platform/<sistema>/`, mantendo a mesma
  API em todos (sistemas sem implementação ficam em `Unsupported/` e devem falhar com erro claro,
  nunca aceitar sem validar).
- **Interface** → no app de cada sistema. Regras de negócio não ficam na interface: se a mesma regra
  vai valer no Windows, ela pertence ao `LDAPCore`.

## Roteiro multiplataforma

Um só repositório e uma só versão para todos os sistemas: cada release traz um anexo por sistema.

- [x] Camada de plataforma: o que depende do macOS isolado em `LDAPKit/Platform/Darwin`
- [x] `LDAPCore`: lógica pura separada da conexão, compilando em macOS, Linux e Windows
- [x] CI em macOS, Linux e Windows ([`ci.yml`](.github/workflows/ci.yml))
- [x] Release gerada pelo GitHub Actions e criada como rascunho ([`release.yml`](.github/workflows/release.yml))
- [ ] Conexão LDAP no Windows sobre a `wldap32` (mesma API do `LDAPConnection`)
- [ ] Integração com o Windows: Credential Manager, certificados, SSPI/Kerberos
- [ ] Interface do Windows (tecnologia a definir)
- [ ] Instalador `.msi` com o runtime do Swift, no mesmo `release.yml`
- [ ] Atualizador escolhendo o anexo do próprio sistema (`-macOS.dmg` / `-Windows-x64.msi`)
- [ ] Assinatura de código (Developer ID no macOS, certificado de código no Windows)

## Compilar e testar

O pacote declara módulos diferentes em cada sistema: no macOS, tudo (app incluído); no Linux, o
`LDAPKit` e o `LDAPCore`; no Windows, por enquanto, só o `LDAPCore`. Os testes estão em dois alvos:
`LDAPCoreTests` (lógica pura, roda em todos os sistemas) e `LDAPKitTests` (conexão, plataforma e
integração).

### macOS

Requer macOS 14+ e Swift 6 (basta o Command Line Tools; Xcode é opcional).

```bash
./scripts/build-app.sh          # gera "build/LDAP Directory Studio.app" (release, assinatura ad-hoc)
open "build/LDAP Directory Studio.app"
```

Para desenvolvimento: `swift run LDAPStudio`.

```bash
./scripts/test.sh               # testes unitários dos dois alvos
```

`scripts/test.sh` compila os testes e roda `swift test --skip-build`, repetindo a compilação quando
ocorre um bug intermitente do build system padrão com o Command Line Tools (*"plugin for module
'TestingMacros' not found"*: às vezes o plugin fica de fora da lista de plugins resolvidos). Com o
Xcode instalado, `swift test` direto funciona.

### Linux

Swift 6.2+ e os pacotes de desenvolvimento do OpenLDAP e do Cyrus SASL (Debian/Ubuntu):

```bash
sudo apt-get install libldap-dev libsasl2-dev
swift build && swift test
```

Ou, sem instalar nada além do Docker, com a mesma imagem do CI (o `--scratch-path` mantém o build do
Linux fora do `.build` do Mac):

```bash
docker run --rm -v "$PWD":/src -w /src swift:6.2-noble bash -c \
  'apt-get update -qq && apt-get install -y -qq libldap-dev libsasl2-dev && swift test --scratch-path /tmp/build'
```

### Windows

[Swift 6.2 para Windows](https://www.swift.org/install/windows/) com o Visual Studio 2022 (MSVC). O
Visual Studio 18 ainda não serve: a biblioteca C++ dele exige um Clang mais novo do que o do Swift 6.2.

```powershell
swift build
swift test
```

### Integração contínua

O [`ci.yml`](.github/workflows/ci.yml) roda build e testes em cada push na `main` e em cada pull
request: macOS (pacote inteiro), Linux (container `swift:6.2-noble`) e Windows (`windows-2022`, só
`LDAPCore`). Os testes de integração abaixo não rodam no CI: precisam dos servidores de teste.

### Testes de integração

Testes de integração contra um OpenLDAP em Docker:

```bash
docker run -d --name ldap-teste -p 3389:389 -e LDAP_DOMAIN=example.org -e LDAP_ADMIN_PASSWORD=admin osixia/openldap:1.5.0
LDAP_IT=1 ./scripts/test.sh
```

O teste de opções de busca liga o overlay `sssvlv` (ordenação e VLV no servidor) da mesma forma.
O teste de troca de senha liga o overlay `ppolicy` nesse servidor (pelo `cn=admin,cn=config`, sem
política padrão: só a conta de teste, que aponta para a política criada pelo teste, é afetada).

Testes SASL/Kerberos (OpenLDAP + KDC MIT, realm `EXAMPLE.ORG`, num container):

```bash
./scripts/test-server-sasl.sh
export KRB5_CONFIG="$PWD/build/krb5-test.conf"
LDAP_SASL_IT=1 LDAP_SASL_HOST=$(ipconfig getifaddr en0) ./scripts/test.sh --filter "SASL|ClientCertificate"
```

O mesmo script cria uma PKI de teste em `build/pki` (CA, certificado do servidor e `joao.p12`),
habilita LDAPS (porta 6637) e StartTLS com verificação opcional de certificado de cliente, e um
keychain separado em `build/keychain/test.keychain-db` (fora da sua lista de busca) para testar
identidades vindas do Keychain.

Testes de ACI no 389-DS (imagem amd64, roda emulada no Apple Silicon):

```bash
docker run -d --platform linux/amd64 --name ds389-teste -p 3391:3389 \
  -e DS_DM_PASSWORD=admin-teste -e DS_SUFFIX_NAME=dc=example,dc=com 389ds/dirsrv:latest
docker exec ds389-teste dsconf localhost backend create --suffix dc=example,dc=com \
  --be-name userRoot --create-suffix --create-entries
LDAP_389_IT=1 ./scripts/test.sh --filter DSACI
```

Testes de Active Directory (Samba AD DC num container, domínio `AD.EXAMPLE.TEST`, com um grupo de
1600 membros para o *range retrieval*):

```bash
./scripts/test-server-ad.sh
LDAP_AD_IT=1 ./scripts/test.sh --filter ActiveDirectory
```

Testes de referrals (precisam dos dois OpenLDAP, o de 3389 e o do script SASL em 3390):

```bash
LDAP_REF_IT=1 ./scripts/test.sh --filter Referral
```

Para GSSAPI o teste usa o IP da rede local, e não `localhost`/`127.0.0.1`: o macOS trata endereços
de loopback como o KDC local (realm `LOCAL`). Para usar o app contra esse servidor, abra-o com
`open --env KRB5_CONFIG="$PWD/build/krb5-test.conf" "build/LDAP Directory Studio.app"`.

## Observações

Sobre o app do macOS:

- O SDK atual declara `@State` também como macro, e o plugin dela não vem no Command Line Tools;
  por isso o app usa o alias `@ViewState` (ver `Sources/LDAPStudio/ViewState.swift`).
- Para assinar com uma identidade estável: `CODESIGN_IDENTITY="<nome>" ./scripts/build-app.sh`.
- Builds de desenvolvimento têm assinatura ad-hoc, que muda a cada compilação: o macOS volta a
  pedir autorização (diálogo do sistema) para o app ler senhas do Keychain, e uma recusa aparece
  no app como "O macOS não liberou a senha…" com o código do erro. Com uma assinatura estável (Developer ID),
  "Sempre permitir" passa a valer. A leitura do Keychain é feita fora da main thread.
- A `libldap` do sistema é marcada como *deprecated* pela Apple (gera avisos de compilação), mas
  continua presente e funcional. Ela fica só atrás do `LDAPConnection`, então dá para trocá-la no
  futuro sem mexer no `LDAPCore` nem nas operações.

## Ainda não implementado (em relação ao Directory Studio)

configuração do ApacheDS, gravação de schema no formato do ApacheDS (`ou=schema`) e do Active Directory, ACIs do ApacheDS (ACIItem), editor de permissões do AD (`nTSecurityDescriptor`).

## Publicar uma nova versão

As versões seguem `vMAIOR.MENOR.CORREÇÃO`, com sufixo para pré-releases (`v0.2.0-beta`, `v1.0.0-rc.1`).

1. Commit e push de tudo na `main`.
2. Opcional: escreva as notas em `docs/releases/<tag>.md` (sem esse arquivo, as notas são os
   commits desde a tag anterior).
3. Rode:

```bash
./scripts/release.sh v0.2.0
```

O script confere se a `main` está limpa e igual à do GitHub, roda os testes, cria a **tag
anotada** e a envia. O envio da tag dispara o workflow [`release.yml`](.github/workflows/release.yml),
que no GitHub Actions:

1. roda os testes e gera o app **universal** (Apple Silicon + Intel) com a versão e a tag no
   `Info.plist` (a tag é o que a atualização automática compara com as releases);
2. empacota como **`.dmg`** (para instalar arrastando para Aplicativos) e `.zip`, cada um com
   `.sha256` (`scripts/package.sh`);
3. cria a **release como rascunho**, com os arquivos anexados e as notas. Tags com sufixo
   (`-beta`, `-rc.1`) viram pré-release.
4. **Você** revisa o rascunho em *Releases* no GitHub e clica em **Publish release**. Rascunhos não
   aparecem para o atualizador do app: a versão só chega aos usuários depois de publicada.

Se o workflow falhar, corrija na `main` e rode-o de novo pela aba *Actions* (a reexecução só
substitui os anexos enquanto a release ainda for rascunho); se for preciso refazer a tag, apague a
release em rascunho e a tag (`git push origin :refs/tags/v0.2.0 && git tag -d v0.2.0`).

Para testar o empacotamento sem publicar: `UNIVERSAL=1 ./scripts/build-app.sh && ./scripts/package.sh teste`.
Pull requests que mexem no empacotamento rodam o job do macOS do `release.yml` sem criar release, e
deixam os pacotes como artefatos da execução.

Quando houver app para Windows, ele entra no mesmo workflow e na mesma release, com o seu próprio
anexo (`.msi`).

Precisa do [GitHub CLI](https://cli.github.com) autenticado (`gh auth login`).

O ícone (`Resources/AppIcon.icns`) e o fundo do DMG (`Resources/dmg-background.tiff`) são desenhados
por código em `scripts/art/` (`icon.swift` e `dmg-background.swift`); o layout da janela do DMG é
gravado por `scripts/dmg-dsstore.py`, sem automatizar o Finder.

## Licença

Distribuído sob a [Apache License 2.0](LICENSE). Veja também o arquivo [NOTICE](NOTICE).

Este projeto é independente e apenas inspirado no Apache Directory Studio; não é afiliado à Apache
Software Foundation. As senhas que aparecem nos testes e em `scripts/` são de servidores de teste
descartáveis criados localmente com Docker.
