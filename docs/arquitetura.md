# Arquitetura

## Pilha

| Camada | Escolha |
|---|---|
| Linguagem | Swift |
| Projeto | um Swift Package |
| Linha de comando | `swift-argument-parser`, única dependência externa |
| Interface | SwiftUI, com a barra de menus em `MenuBarExtra` |
| Regras | JSON editável |
| Estado e histórico | JSON, sem banco |
| Privilégio | nenhum: sem root e sem helper |

## Camadas

```
CLI               App SwiftUI                    Servidor MCP (opcional)
     └──────────────────────┬──────────────────────────┘
                        FaxinaCore
      Regras → Scanners → Medidor → Plano → Guarda → Ações → Log
```

**Regra central: scan só lê e gera um plano; só o `apply` mexe no disco, e só no que está no plano.**

| Pasta de `FaxinaCore` | Responsabilidade | Situação |
|---|---|---|
| `Model/` | regra, item candidato, plano | pronto |
| `Scan/` | percorrer pastas e decidir se um projeto está parado | pronto para desenvolvimento, arquivos pessoais e mapa do disco |
| `Measure/` | tamanho real no APFS | pronto |
| `Safety/` | proteções de caminho, de Git e de arquivos em uso | pronto |
| `Store/` | configuração, planos e histórico | pronto |
| `Monitor/` | memória, CPU, energia, bateria e rede de agora | pronto |
| `Act/` | apagar, Lixeira, clonar | apagar e Lixeira prontos |
| `Archive/` | copiar para um HD externo, conferir e só então tirar o original | pronto |

## O app

| Módulo | O que tem |
|---|---|
| `Sources/FaxinaUI` | modelos de estado, tema e telas |
| `Sources/FaxinaApp` | só a entrada do app |

O app **não tem caminho próprio de remoção**: na limpeza de projetos, entrega ao `Applier` o plano reduzido ao que foi marcado, mostra o que ele devolve e só então manda aplicar. A confirmação é um botão que não responde ao Enter. Se a configuração mudar entre a conferência e a confirmação, nada é removido; durante a limpeza, os ajustes não mudam pelo app (uma edição feita por fora só vale na próxima).

O app grava `roots`, `fileRoots`, `protectedPaths` e `idleDays` em `~/.faxina/config.json`: troca só o que mudou, guarda uma cópia anterior em `config.json.bak`, não sobrescreve arquivo quebrado, link ou alteração feita por fora, e tirar uma pasta protegida pede confirmação.

**Planos antigos.** Cada varredura salva um plano em `~/.faxina/plans`. Depois de salvar, o app e o `faxina scan` removem os que têm mais de 30 dias, e sempre deixam os 20 mais novos. É a única remoção que a Faxina faz sem perguntar. Só alcança, nessa pasta, arquivo comum da própria pessoa, sem link, com um nome no formato que a Faxina dá aos planos e com mais de 30 dias tanto no nome quanto nas datas do disco. O plano sugerido por um assistente fica até ser revisto ou dispensado. Se a pasta `.faxina` ou `plans` for um link, nada é removido. O servidor para assistentes não remove nenhum.

`scripts/build-app.sh` monta `dist/Faxina.app` para Apple Silicon e Intel e assina localmente, sem notarização. Com a assinatura ad hoc, o macOS pode pedir de novo as permissões de pasta a cada build.

## Segurança na hora de agir

O plano é um arquivo que qualquer um pode editar, então o `apply` só o usa para **restringir**: age numa pasta quando o plano a lista **e** um scan feito na hora, com a configuração em uso, também a propõe. Item por item:

1. Está dentro de uma raiz permitida e fora da lista protegida. O que `~/.faxina/config.json` protege vale mesmo com `--config`.
2. Não é link simbólico, nem nenhuma pasta no caminho.
3. Mesmo volume, sem disco montado dentro, e nada mudou desde o scan.
4. Git: nada rastreado dentro, e a pasta continua ignorada.
5. Nenhum processo com arquivo aberto na pasta ou trabalhando no projeto.
6. Apagar de vez só o que tem como recriar. O resto vai para a Lixeira.

Depois da confirmação, todos os itens são refeitos, e só se age no que continua sendo a mesma pasta. Os itens 3 a 5 são conferidos ainda uma vez, logo antes de cada remoção. A remoção é feita a partir de pastas já abertas, sem seguir links, para que uma troca no meio não a desvie. Cada tentativa é gravada no histórico antes de começar; sem histórico, nada é removido.

### Arquivos pessoais

Não dá para recriar um arquivo pessoal, então ele segue um caminho separado, `FileScanner` e `FileTrasher`, que **só sabe mover para a Lixeira**. Nada vem marcado.

- Só procura nas pastas de `fileRoots`, vazias por padrão, dentro da pasta pessoal ou num disco externo. Discos de rede ficam de fora: o mesmo arquivo pode aparecer duas vezes, e pode não haver Lixeira.
- A tela Downloads usa o mesmo caminho, só com `~/Downloads`, e só lê a pasta quando a pessoa pede. Essa pasta não entra em `fileRoots`.
- Não lê pastas protegidas, `~/Library`, pastas ocultas, pacotes (biblioteca do Fotos, apps, projetos de vídeo), repositórios Git nem pastas de dependências. Ignora o que só está no iCloud, para não baixar nada.
- Logo antes de mover cada arquivo, confere de novo: pastas permitidas e protegidas, nenhum link no caminho, mesmo arquivo, tamanho e data da varredura, e nenhum processo com ele aberto. O arquivo é conferido mais uma vez depois de gravar o histórico. A Lixeira do sistema só aceita um caminho, então resta um intervalo mínimo em que outro programa pode trocá-lo; se isso acontecer, o resultado avisa.
- Duplicados (`DuplicateFinder`): mesmo tamanho, depois o começo e o fim, depois o conteúdo inteiro. Arquivo que não dá para ler, muda durante a leitura ou guarda conteúdo fora dos dados (resource fork) fica de fora.
- Uma cópia só é movida junto com a indicação de qual fica. Logo antes, o motor confere se a que fica continua no lugar, fora das pastas excluídas e fora da lista do que vai, e compara as duas byte a byte. Assim um grupo nunca some inteiro. A conferência de uso por outro programa vem depois da comparação, que pode demorar.
- Só uma tela remove por vez. O que saiu por uma deixa de aparecer na outra, e a confirmação avisa quando não sobraria nenhuma das cópias que a tela Duplicados comparou. Esse aviso vale até o app ser fechado e não reconhece um arquivo renomeado depois da comparação.
- A comparação é só do conteúdo: etiquetas e comentários do Finder não contam.
- Clones e hard links da cópia que fica não são movidos: já dividem o mesmo espaço.
- "Sem abrir há" vem do Spotlight. Sem esse dado, ou se o arquivo foi alterado depois, a tela diz "alterado há".

A Lixeira não libera espaço até ser esvaziada, e o app precisa dizer isso. A tela Lixeiras (`TrashScanner`) só mede a da pasta pessoal e as dos discos externos: quem esvazia é a pessoa, no Finder. Sem o Acesso Total ao Disco, o macOS não deixa medir, e a tela avisa.

## Mapa do disco

O `DiskScanner` mede a pasta pessoal e `/Applications`, só quando a pessoa pede. Ele só lê, e nada do que encontra é oferecido para remoção: o mapa não tem esse caminho.

- Lê nomes e tamanhos, não o conteúdo. Não segue links, não abre pastas onde há outro volume montado e não baixa o que só está no iCloud.
- Pasta protegida não é lida e aparece assim no mapa.
- Sem o Acesso Total ao Disco, nem tenta abrir `~/Library` e as bibliotecas de fotos, música e TV: o macOS faria um pedido para cada tipo de dado. Para saber se tem o acesso, tenta abrir a Lixeira e a pasta de permissões do sistema, o que não gera pedido.
- Cada espaço dividido entre arquivos conta uma vez, na primeira pasta em que aparece.
- **macOS e não medido** é o que está em uso no disco menos o que foi medido: sistema, outros usuários, snapshots e o que não deu para ler.
- Categorias: repositórios Git e as pastas de projetos dos Ajustes são **Projetos**; `~/Library`, pastas ocultas e o que não tem categoria são **Caches e outros**; o resto é decidido pelo tipo do arquivo ou do pacote.

## Tamanho real

O APFS compartilha blocos entre clones, e somar arquivos conta em dobro. O medidor usa o identificador de clone e o tamanho privado de cada arquivo, trata hard links por volume e inode e consulta a posição dos blocos só nos casos que precisam. O resultado é um teto.

## Caches de apps

`CacheScanner` só lê e só olha `~/Library/Caches`. `CacheCleaner` remove, com o mesmo desenho do `Applier`: confere, pede confirmação e confere de novo.

- **O lugar é fixo no código.** Uma regra não sai de `~/Library/Caches`, e a configuração só pode tirar pastas (as protegidas).
- **Apagar de vez** só com uma regra em `caches.json`: caches que o próprio programa cria de novo. Hoje, só navegadores.
- **Para a Lixeira**, desmarcadas, as pastas cujo nome é o identificador de um app instalado, como a Apple orienta. O que o app guarda ali não é conhecido.
- **De fora:** o macOS, os apps da Apple, as pastas que não dá para ligar a um app, links, outros discos e o que tem cara de perfil de navegador (senhas, histórico, favoritos). O que seria apagado de vez é olhado por inteiro; o resto, até três níveis.
- **App aberto:** nada é removido. A Faxina pergunta antes da conferência, antes de agir e logo antes de remover, e também recusa se algum processo tem arquivo aberto ali. "Encerrar" pede ao app para fechar, sem forçar.
- **Nova regra:** precisa de documentação do programa, ou de teste, dizendo que ele cria o cache de novo, e de todos os identificadores que escrevem na pasta.

## Logs e instaladores antigos

`LogScanner` e `InstallerScanner` só leem. Quem move é o `FileTrasher`, que não sabe apagar de vez.

- **Logs:** só em `~/Library/Logs`, só com nome de log ou de relatório de falha (`.log`, `.ips`, `.crash` e os nomes de rotação, como `.log.1.gz`) e sem mudanças há mais de 30 dias. Um nome só de números, como `000003.log`, fica de fora: é assim que alguns bancos de dados guardam o que ainda não salvaram.
- **Instaladores:** só `.dmg` e `.pkg` em Downloads, que chegaram e foram mexidos pela última vez há mais de 30 dias. "Parece ser de um app instalado" compara só os nomes, então é um palpite, e a tela diz isso.
- Nada vem marcado, porque nada disso se cria de novo.
- Cada arquivo é conferido de novo antes de ser movido. Como os logs podem ser centenas, a lista de arquivos abertos vale por até 2 segundos entre um log e outro; nos outros arquivos ela é pedida toda vez.

## Caches de ferramentas e Git LFS

A Faxina não apaga nada aqui: quem apaga é o comando de cada ferramenta. `ToolScanner` pergunta e simula; `ToolCleaner` executa o que foi confirmado.

| Ferramenta | Comando | O que sai |
|---|---|---|
| Homebrew | `brew cleanup` | downloads e versões antigas; a versão em uso fica |
| npm | `npm cache clean --force` | todo o cache |
| pnpm | `pnpm store prune` | pacotes que nenhum projeto usa |
| uv | `uv cache prune` | o que o uv não usa mais |
| Git LFS | `git-lfs prune --verify-remote --verify-unreachable --when-unverified=halt` | versões antigas que o servidor também guarda |

- **A lista de comandos é fixa no código.** Sem shell, com caminho absoluto, tempo limite e um ambiente montado do zero: o que está configurado no terminal da pessoa não vale.
- **O programa precisa ser confiável:** estar numa das pastas onde os instaladores o colocam, e nem ele, nem os links até ele, nem as pastas no caminho podem ser alterados por outra pessoa do Mac que não seja administradora. As listas de acesso (ACL) contam, e o `node` e o `git` da mesma pasta também são conferidos.
- **Antes de executar** tudo é perguntado e simulado de novo. O comando não roda se a pasta for outra, se a simulação listar algo que não foi confirmado, se houver pasta protegida ou link no caminho, ou se algum processo tiver arquivo aberto ali.
- **Homebrew:** roda com `HOMEBREW_NO_AUTOREMOVE`, porque o `cleanup` também desinstala programas que nenhum outro usa. Uma linha da simulação que a Faxina não entende deixa o Homebrew de fora.
- **O que a simulação do Homebrew não conta:** ele também apaga os downloads para os quais nenhum link do cache aponta, então a Faxina procura esses arquivos e os mostra. Some ainda com arquivos pequenos que recria (banco de dados do cache, travas, `.DS_Store`). Por isso qualquer pasta protegida dentro do Homebrew, do cache ou dos logs dele deixa tudo de fora.
- **npm e pnpm apagam mais do que o cache mostrado:** o npm apaga os próprios logs e o pnpm, os metadados em `~/Library/Caches/pnpm`. Os dois comandos rodam com essas pastas apontadas para `/var/empty`, que é vazia e só o sistema altera.
- **Configurações só do terminal não valem:** um `HOMEBREW_NO_CLEANUP_FORMULAE` no `.zshrc` é ignorado, e a tela avisa. As do arquivo `brew.env` continuam valendo.
- **npm e pnpm** criam a própria pasta só de serem perguntados sobre ela, então só são perguntados quando ela já existe.
- **pnpm e uv** não têm simulação: a tela mostra o tamanho da pasta e avisa que só parte sai.
- **Rede:** só a limpeza do Git LFS usa, e a confirmação diz qual servidor será consultado. Nos outros comandos, qualquer tentativa de baixar algo é desviada para um endereço que não responde.
- **Git LFS:** procura só nas pastas de projetos. Ficam de fora os repositórios que dividem o armazenamento com outros, os que não têm servidor HTTP ou SSH e os que mudam a conferência. Com uma pasta no lugar do servidor, o Git LFS responde que conferiu sem ter conferido, e apagaria a única cópia.
- **A lista precisa estar completa:** fora de um terminal, o Git LFS mostra só um dos arquivos que vai apagar. A Faxina pede a lista inteira e compara com a quantidade que ele anuncia; se não bater, o repositório fica de fora.
- **Um repositório pode vir de qualquer lugar**, e a configuração dele pode mandar o Git executar um programa ou usar outro servidor. Só entram os repositórios em que toda a configuração local está numa lista de itens conhecidos. O filtro do Git LFS, que o Git chamaria até na simulação, é desligado enquanto a Faxina pergunta e limpa. Os que têm submódulos ou outras cópias de trabalho (`git worktree`) ficam de fora, porque a simulação entra nelas e cada uma tem configuração própria.
- **O que a busca muda num repositório:** nenhum arquivo. O Git LFS cria e apaga um arquivo temporário na própria pasta `.git/lfs/tmp`. Se já houver restos ali, ele os apagaria só de simular, então o repositório fica de fora.
- Cada comando entra no histórico antes de rodar, com o espaço medido antes e depois. O que ele apaga não passa pela Lixeira.

## Desinstalar

`AppScanner` lista os apps de `/Applications` e `~/Applications`, com um nível de subpasta, e procura o que cada um deixou em `~/Library`. Só lê. `AppUninstaller` confere, e depois da confirmação move para a Lixeira. Nada é apagado de vez.

**O que conta como sobra.** Os lugares são fixos no código: dados, caches, preferências, contêineres, dados de internet, janelas salvas, logs, scripts e agentes.

| Sinal | Como vem |
|---|---|
| Identificador exato do app, ou de uma extensão dentro dele cujo identificador começa com o do app | marcado |
| Agente em `~/Library/LaunchAgents` cujo programa fica dentro do app, com um nome que nenhum outro usa | marcado |
| Grupo compartilhado que o app declara: existe para ser dividido, e quem divide pode não estar à vista | desmarcado |
| Pasta em que só o nome do app confere | desmarcado |
| Usado por outro app instalado, inclusive por um componente dentro dele, ou por outra cópia do mesmo app | fica, e a tela diz por quê |
| Agente que fala do app, mas abre um programa de fora dele | fica, e a tela diz por quê |
| Link simbólico, pasta protegida ou com uma protegida dentro | fica |

O que vem do app (identificador, nome, direitos da assinatura) é tratado como dado não confiável: só vira parte de um caminho se tiver letras, números, ponto, hífen e sublinhado (identificador) ou não tiver barra nem dois-pontos (nome). Nomes de pastas do macOS e dos apps dele são recusados. A assinatura não é validada: um app mal-intencionado pode dizer que é outro que o macOS não conhece, e aí a proteção é a lista da confirmação.

**Quem não sai:** apps da Apple e a própria Faxina nem aparecem; apps que trazem extensões ou serviços do sistema, ou que têm um agente, serviço ou ferramenta em `/Library`, mandam para o desinstalador do fabricante. Um app que exige senha de administrador sai pelo Finder, e a Faxina oferece as sobras depois.

**A ordem:**

1. Depois da confirmação, o app é procurado de novo. Se mudou, se está aberto ou se agora tem partes no sistema, nada acontece.
2. Os agentes marcados param, com `launchctl bootout`, e só se o que está rodando com aquele nome veio daquele arquivo. O que eles gravam ao parar em caches, preferências e logs é levado em conta. Uma mudança nos dados do app não: pode ser trabalho seu, salvo com a pergunta na tela, então eles ficam e podem ser conferidos de novo.
3. O app vai para a Lixeira. Se ele não sair, as sobras ficam e os agentes que estavam rodando voltam.
4. As sobras vão uma a uma. Antes de cada uma, a Faxina confere se o app continua fora, se ela ainda é proposta, se é a mesma que foi mostrada e se nada a usa. Se uma atualização puser o app de volta, o resto fica.

O histórico é gravado antes e depois de cada item. O que não saiu pode ser tentado de novo na mesma tela.

Quando um app some enquanto a tela está aberta, as sobras dele aparecem, mas desmarcadas: uma atualização também tira o app do lugar por um momento.

Sem o Acesso Total ao Disco, `Containers` e `Group Containers` não são nem consultados, porque o macOS perguntaria a cada app. A tela avisa.

## Itens de início

`LaunchItemScanner` lê os arquivos de `~/Library/LaunchAgents`, `/Library/LaunchAgents` e `/Library/LaunchDaemons` e pergunta ao `launchctl` o que está ligado e rodando. Só lê. O que os apps registram direto no macOS não tem como ser listado; a tela leva aos Ajustes do Sistema.

`LaunchItemSwitch` liga e desliga só os agentes da pasta da pessoa, com `launchctl disable` e `enable`. O macOS guarda a escolha, inclusive depois de reiniciar, e nenhum arquivo é alterado ou apagado. Desligar pede confirmação, porque também para o que está rodando (`bootout`).

Antes de mudar, o arquivo é lido de novo: se não for o mesmo que a tela mostrou, nada acontece. Também não, se o que está carregado com aquele nome veio de outro lugar, como de dentro de um app. Ficam só para leitura:

- os de `/Library`, que valem para todos os usuários;
- os que usam o mesmo nome de outro item, porque desligar um desligaria os dois. Contam também os arquivos protegidos e os que são links, lidos só para saber o nome; se algum não puder ser lido, a Faxina não mexe em nenhum;
- os que usam um nome do sistema, porque o pedido valeria para o item verdadeiro;
- os desligados nos Ajustes do Sistema, que só a pessoa liga, por lá.

Um agente é avisado como órfão quando o programa que ele abre não existe mais. Num disco desconectado, não. Cada mudança é gravada no histórico antes e depois; sem histórico, nada muda.

## Atualizações

É a única parte da Faxina que usa a internet, e só quando a pessoa clica em Procurar. A tela diz antes quem será consultado e o que cada um fica sabendo. A verificação agendada não consulta nada, e o resultado não é gravado.

| Origem | Como a Faxina sabe | Quem é consultado |
|---|---|---|
| App Store | o app tem o recibo da loja | a Apple, com os identificadores desses apps e o país |
| Feed do app | o endereço está no `Info.plist` | o mesmo servidor que o app consulta |
| Homebrew | há um registro em `Caskroom` | o Homebrew baixa a lista de versões; quem compara é o Mac |
| Nenhuma | | ninguém: aparece só a versão instalada |

`UpdateFetcher` é o único componente de rede. Só aceita `https`, na porta padrão, e recusa endereços numéricos e nomes de rede local. O nome não é resolvido antes, então um nome público que aponte para dentro da rede passa pela regra; sem um certificado válido, a conexão não se completa. Redirecionamentos seguem a mesma regra e, na consulta à Apple, só vão para `apple.com`. Não envia cookies, senhas, idioma nem o nome da Faxina, e limita tempo e tamanho.

`UpdateAnswers` lê as respostas como dado: aceita só versões curtas, com letras, números e poucos sinais, e recusa XML com entidades internas; as externas nunca são lidas. Nenhum endereço que venha numa resposta é aberto. Nada é baixado nem instalado: os botões abrem a App Store ou o app, ou copiam o comando do Homebrew.

O Homebrew roda com `HOMEBREW_NO_AUTO_UPDATE` e `HOMEBREW_FORCE_API_AUTO_UPDATE`: renova a lista de versões, sem atualizar a si mesmo. Raramente, o próprio Homebrew pode baixar uma ferramenta de que precisa para funcionar.

**"Em dia" só com prova.** Se o app não diz a própria versão, se a lista tem algo que a Faxina não entende, se só cita versões antigas ou se o Homebrew usou uma lista guardada por falta de rede, a tela diz que não verificou. Quando o Homebrew só não cita um app, é isso que aparece.

Se aparecer alguém novo para consultar desde o aviso, como um app recém-instalado, a tela mostra a lista outra vez e espera outro clique.

## Arquivar em HD externo

`Archiver` copia um arquivo ou uma pasta para um disco externo e confere o que foi gravado. Não tem como remover o original: isso é do `ArchiveRemover`, com outra confirmação.

1. **Checar** (`ArchiveCheck`, só lê). Recusa a pasta pessoal e as pastas padrão inteiras, `~/Library`, apps, bibliotecas de apps (Fotos, Música), itens ocultos, o que é protegido e o que está em uso. Bibliotecas de apps e pastas protegidas também são recusadas quando estão dentro do que foi escolhido. No destino, recusa o disco do Mac, imagem de disco, rede, só leitura, falta de espaço e formatos em que a cópia não foi testada.
2. **Copiar** (`ArchiveCopier`) para `<nome>.copiando`, uma pasta criada só para isso. Cada arquivo é aberto sem seguir links, e o SHA-256 é calculado enquanto ele é lido. Links são copiados como links.
3. **Ler de volta.** Depois de pedir ao disco para gravar tudo, cada arquivo é lido do HD, sem usar o que está na memória, e comparado.
4. **Olhar o original de novo.** Se algo entrou, saiu ou mudou, a cópia não vale. Um arquivo só deixa de ser relido se for o mesmo (disco, inode e data de mudança) num formato que registra toda mudança.
5. **Gravar o manifesto** e só então dar o nome final aos dois, sem nunca ficar no lugar de algo que já existe.

Se qualquer passo falhar, o que foi copiado continua no HD em `<nome>.copiando`. A Faxina não apaga nada lá.

**Continuar uma cópia.** A pasta `.copiando` leva um atributo com o identificador da cópia. Só uma pasta com ele pode ser retomada, depois da mesma checagem e da mesma pergunta.

- O que já está lá é comparado com o original, byte a byte. O que for igual fica, e um arquivo pela metade é completado a partir do ponto em que parou.
- Um trecho só é regravado se, dali até o fim, só houver zeros: espaço que o disco reservou e não chegou a gravar. Qualquer outro conteúdo diferente interrompe a cópia, sem regravar nada.
- Um item que não está no original impede a retomada, para não ser entregue como se fosse dele. No fim, em toda cópia, os nomes no HD têm de ser exatamente os do original, sem nenhum a mais ou a menos: um disco que não diferencia maiúsculas pode ter juntado dois itens.
- Os passos 3, 4 e 5 valem para tudo, inclusive para o que já estava lá.

O **manifesto** (`<nome>.faxina.json`) lista caminhos relativos, tamanhos, datas e SHA-256. Não cita o Mac, o usuário nem para onde os links apontam, só o SHA-256 desse destino.

`ArchiveRemover` leva o original para a Lixeira, e não confia em nada do momento da cópia:

1. O disco tem de ser o mesmo, e o manifesto, o que foi gravado com a cópia.
2. O HD é lido de novo, inteiro, e comparado com o manifesto.
3. O original é comparado com o manifesto: nada a mais, nada a menos, nada diferente.
4. A leitura demora, e algo pode mudar depois de lido. Por isso a Faxina anota como cada item estava (tamanho, datas, inode) ao lê-lo, nos dois lados, e olha todos de novo logo antes de mover.
5. Se algo estiver protegido, em uso, ou tiver mudado, o original fica. O mesmo vale para uma cópia incompleta, para o histórico que não pôde ser gravado e para quem pede para parar, até o último instante.
6. A mudança para a Lixeira passa pelo mesmo `Remover` do resto do app.

**Já arquivados.** `ArchiveStore` guarda a lista em `~/.faxina/archives.json`: de onde veio (caminho e identificador do disco), o nome, o HD (nome e identificador), a pasta, o tamanho e as datas. O registro é gravado antes do primeiro byte, para a lista conhecer também uma cópia que o app não viu terminar. Se o arquivo não for o que a Faxina gravou, ela não o altera e a cópia segue sem a lista.

`ArchiveShelf` acha o disco pelo identificador, confere o manifesto pelo SHA-256 guardado e lê tudo de novo. Só diz que a cópia está diferente depois de comparar:

- Disco desligado, cópia movida ou renomeada, ou manifesto ausente não contam como defeito.
- Um erro de leitura com o disco ligado fica anotado como erro do HD.
- O `.DS_Store` não conta. Em exFAT e FAT32, os arquivos `._nome` também não, porque o macOS os regrava sozinho.

Remover o original mais tarde passa pelo mesmo `ArchiveRemover`, que relê também o original inteiro. Dois discos podem ter o mesmo nome e trocar de lugar, então o original tem de estar no disco de onde a cópia saiu, e nunca no disco da cópia.

Se o app fechar, ou o disco sumir, logo depois de a cópia receber o nome final, a lista a mostra como não terminada. **Continuar a cópia** percebe isso, lê tudo de novo e corrige a lista.

O que cada formato não guarda:

| Formato | Limite | O que a Faxina faz |
|---|---|---|
| APFS, Mac OS Expandido | nenhum conhecido para arquivos comuns | copia tudo |
| exFAT, FAT32 | a parte extra de arquivos antigos do Mac (*resource fork*) | lista os arquivos antes; a cópia fica marcada como incompleta |
| exFAT, FAT32 | um arquivo com o mesmo conteúdo que eles usam para guardar links | recusa antes de copiar |
| FAT32 | arquivos de 4 GB ou mais | recusa antes de copiar |
| todos, menos APFS | datas arredondadas (até 2 s no FAT32) | a data exata fica no manifesto |

Etiquetas, comentários, ícones e datas vão junto, mas não são comparados na leitura de volta. A trava do Finder e as listas de permissões não vão. O `.DS_Store`, que guarda a janela do Finder, é copiado, mas não conta como mudança do original nem da cópia. Em exFAT e FAT32, um programa que altere um arquivo já conferido, sem mudar o tamanho, e depois ponha a data de volta não é percebido: esses formatos não registram a mudança. Um HD com defeito pode responder da própria memória em vez do disco: isso está fora do alcance de qualquer programa.

`scripts/testar-discos.sh` roda os testes em discos de verdade, um de cada formato, criados como imagens numa pasta temporária. O CI usa só a parte que não precisa montar discos.

## Verificação inteligente

O `SmartScanModel` não tem motor próprio: pede às outras telas que procurem, uma de cada vez, e lê o que elas têm agora. Por isso o resumo acompanha o que é limpo ou movido depois, e não existe uma segunda lista para ficar velha. A medida das Lixeiras não dá para corrigir assim: depois de uma remoção, o cartão pede para verificar de novo.

- **Só lê.** Não marca nem remove nada. "Limpar" abre a confirmação de Lixo e caches, que confere tudo de novo.
- **O total soma projetos parados e lixo e caches.** Um instalador dentro de uma pasta já contada não entra duas vezes. Arquivos grandes, duplicados e Lixeiras ficam fora da soma.
- **O que não foi lido é dito.** O motor marca em `Skipped.unread` o que ficou de fora por não ter sido lido. "Nada" só aparece quando não há nenhuma marca dessas; uma pasta protegida dentro do lugar da busca é escolha sua e não conta, mas um lugar inteiro protegido, como a pasta Downloads, conta. Uma busca que falha não para as outras.
- **O que você está fazendo em outra tela fica como está.** Se há uma busca rodando, algo que você marcou ou uma pergunta aberta, aquela busca não é refeita, e o cartão e o total dizem que o resultado é anterior.
- **Cancelar** interrompe a busca em andamento. A de projetos lança erro em vez de devolver um plano pela metade. O que as buscas anteriores acharam continua nas telas delas.

## Monitor

`SystemSampler`, `ProcessSampler`, `BatteryReader` e `NetworkSampler` só leem, e nada é enviado. Só o histórico da bateria e do disco, descrito abaixo, é gravado. A única ação é pedir a um app para fechar.

- **Só lê enquanto alguém olha.** Com a janela fechada, minimizada ou coberta, o `MonitorModel` para. À vista, lê a cada 2 segundos; o espaço livre, uma vez por minuto.
- **Memória usada** é a dos apps, mais a reservada pelo sistema, mais a comprimida, como no Monitor de Atividade. A pressão é a que o macOS informa. Memória usa unidades de 1024 (16 GB), e disco, de 1000.
- **Por processo**, `proc_pid_rusage` só responde sobre os da própria pessoa. Os de outros usuários, e os que o macOS roda fora da conta dela, entram só nos totais, e a tela diz isso.
- **Um app soma os processos que estão dentro dele.** Um app aberto que mora dentro de outro conta à parte. Programas sem app são somados pelo nome.
- **CPU e energia são a diferença entre duas leituras.** Um número de processo reaproveitado é reconhecido pela hora de início, e um processo antigo que só apareceu agora não conta o que fez antes.
- **Energia** é a parte de cada app no que esses processos gastaram. Não é o índice do Monitor de Atividade, cuja fórmula não é pública. A coluna some onde o Mac não informa.
- **Bateria:** a carga vem do IOKit. A capacidade, a condição e os ciclos vêm de `system_profiler SPPowerDataType -json`, que leva mais de um segundo, então só é chamado ao abrir a tela, no máximo uma vez a cada dez minutos, e para o registro do dia. A temperatura fica de fora: o macOS não a informa em todos os Macs.
- **Histórico:** `~/.faxina/monitor.jsonl` ganha uma linha por dia em que a Faxina está aberta, com capacidade, ciclos e espaço livre e total. Nenhum nome de app entra. Tem as mesmas proteções do histórico de remoções: não segue links e só a própria pessoa lê.
- **Rede, total:** soma dos contadores das interfaces `en*`, desde que o Mac ligou. O que passa por uma VPN ou máquina virtual sai por uma delas, e contaria duas vezes. Cada interface é perguntada à parte (`IFMIB_IFDATA`): na lista de todas (`NET_RT_IFLIST2`), o macOS corta o contador em 4 GB para programas que não são da Apple.
- **Rede por app:** `/usr/bin/nettop`, sem shell, com argumentos fixos e tempo limite, uma pergunta de 5 segundos por vez e só com a Rede à vista, na tela ou no painel. A pergunta em andamento ao fechar termina sozinha, em até 5 segundos. Vai sempre com `-n`: sem isso, ele consultaria na internet o nome de cada servidor. Pede só o total de bytes por processo, sem conexões nem endereços, e deixa de fora o tráfego que não sai do Mac. A entrada dele fica aberta e sem nada: vazia, ele a releria sem parar e gastaria boa parte de um núcleo. Se o formato mudar, a tela diz que não está disponível.
- **Barra de menus:** com tudo fechado, uma volta por minuto lê a pressão da memória e, a cada cinco minutos ou depois de uma remoção, o espaço livre, para o ícone e para os alertas. Uma vez por dia faz o registro e mede a Lixeira. O painel segue a mesma regra das telas: cada aba lê só o que mostra, e só enquanto está aberta. A escolha de mostrar o ícone fica nas preferências do app, e não em `config.json`, porque a linha de comando não a usa. Sem o ícone e sem janela, a Faxina encerra, menos durante uma remoção.
- **O que o macOS não informa** aparece como não disponível, nunca como zero.
- **Encerrar** é um pedido, como Command-Q, feito uma vez. Só existe para apps com janela, menos o Finder e a própria Faxina. Logo antes do pedido, confere se o processo ainda é o da pergunta, pelo número, pela hora de início e pelo caminho.

### Quanto a própria Faxina gasta

Tempo de CPU de um build de release em relação a um núcleo, com o `nettop` incluído, num Mac com Apple Silicon e centenas de processos abertos. Medido por 20 segundos, depois dos primeiros 20, com uma janela de teste sempre tratada como visível.

| Situação | CPU |
|---|---|
| Tudo fechado, só o ícone | 0,01% |
| Painel, Visão geral | 0,4% |
| Painel, Memória | 0,9% |
| Painel, Energia | 1,0% |
| Painel, Rede | 1,1% |
| Tela Bateria | 1,4% |
| Tela Rede | 1,8% |
| Tela Ao vivo | 2,0% |

Metas: até 0,1% com tudo fechado e até 2% com uma tela aberta. Nos primeiros 20 segundos o gasto é maior, até 3,4%, por causa da abertura do app e do desenho inicial.

## Alertas

`AlertRules` recebe as leituras, os limites, o que já estava aberto e a hora, e devolve o que fica aberto. Não lê o relógio nem o disco, e por isso toda a repetição é testada com dados falsos. Nada aqui apaga ou encerra: cada alerta só abre uma tela.

| Alerta | Aparece | Passa | Tela |
|---|---|---|---|
| Disco | livre abaixo de 10% do disco, no máximo 50 GB, ou do limite escolhido | 10% acima do limite | Verificação inteligente |
| Memória | 5 minutos seguidos de pressão alta ou crítica | 5 minutos seguidos de pressão normal | Ao vivo |
| Bateria | capacidade abaixo de 80% | a partir de 83% | Bateria |
| Lixeira | acima de 5 GB, ou do limite escolhido | 10% abaixo do limite | Lixeiras |

- **Sem repetição:** há no máximo um de cada tipo. Dispensado, continua registrado até o problema passar, e por isso não volta. A exceção é o disco, que volta se o espaço livre cair a menos da metade do que era ao dispensar.
- **O que não se sabe não muda nada:** uma leitura que falta não cria nem encerra um alerta. Uma Lixeira lida em parte pode criar, mas não encerra. Mais de 3 minutos entre duas leituras da memória, como quando o Mac dorme, zeram a contagem.
- **Quando lê:** a memória, uma vez por minuto, e o disco, a cada cinco, com a Faxina aberta. A Lixeira da pasta pessoal é medida ao abrir o app e uma vez por dia; com o alerta dela aberto, ou se não deu para medir, de hora em hora e ao entrar na tela. As dos discos externos ficam de fora, para não acordar um disco.
- **O que grava:** `~/.faxina/alerts.json`, com tipo, datas (inclusive a do último aviso) e o espaço livre ao dispensar. Nenhum nome. Se o arquivo não for o que a Faxina gravou, ou for um link, ela não o altera e segue só na memória.

### Avisos do macOS

`Notifier` é a única parte que fala com o `UserNotifications`, e nos testes é trocada. A permissão só é pedida quando a pessoa liga os avisos.

- **Só disco, memória e a verificação agendada que achou o que limpar.** Bateria e Lixeira esperam na tela. Cada alerta gera um aviso, e cada tipo, no máximo um a cada 24 horas, mesmo que passe e volte. Se `alerts.json` não puder ser gravado, isso só vale até a Faxina ser reaberta. O que surge ao mesmo tempo vira um aviso só, que leva à tela Alertas.
- **Silêncio** pela hora local, das 22h às 8h por padrão. O que surgir nesse período é avisado no fim, se ainda valer.
- **O texto é fixo**, sem nomes nem medidas, porque pode aparecer na tela bloqueada.
- **Clicar só abre a tela.** Não há botão no aviso. Dispensar o alerta, ou ele passar, retira o aviso da Central de Notificações. O mesmo acontece ao desligar os avisos.
- **Com a janela em primeiro plano** o aviso vai só para a Central de Notificações, porque o alerta já está no menu lateral.
- **Assinatura:** o macOS só aceita avisos de um `.app` assinado. A assinatura local muda a cada build, e ele pode esquecer a permissão: Ajustes mostra isso e pede de novo. Um certificado em `FAXINA_SIGN_IDENTITY` evita isso.

### Verificação agendada

É a verificação inteligente, começada pelo relógio. `ScanSchedule`, no motor, decide se está na hora; `ScheduleModel` confere uma vez por minuto se pode começar.

- **Só lê, e não grava o plano.** Sem argumento, `faxina apply` usa o plano mais recente, que não pode ser um que ninguém pediu. O resultado fica na memória, na tela da Verificação inteligente, até o app ser encerrado.
- **Só roda depois de uma verificação manual completa e sem falhas**, para os pedidos de permissão do macOS não surgirem com a pessoa longe. Se as pastas mudarem, ou a assinatura do app, o que faz o macOS esquecer as permissões, ela espera por outra e avisa em Alertas. As Lixeiras dos outros discos ficam de fora pelo mesmo motivo.
- **Não começa** durante uma remoção ou outra verificação, fora da tomada (se for essa a escolha) ou com a Faxina em uso nos últimos 5 minutos. Nesses casos espera, e começa assim que puder.
- **Uma vez só**, por mais horários que tenham passado com o Mac dormindo. Uma busca que falha ou é cancelada fica para a próxima data. Se o app for encerrado no meio, ela é tentada mais uma vez.
- **Telas com algo marcado ficam como estão**, como na verificação manual. Também ficam o relatório de uma limpeza com pendências e, com a Faxina em uso, o que já estava na tela.
- **Duplicados ficam de fora**, porque comparar arquivos exige ler o conteúdo deles.
- **Guarda só** a escolha, quando rodou e um resumo criptográfico das pastas e da assinatura, nas preferências do app.

### Abrir com o Mac

`SMAppService` registra o app nos itens de início da pessoa, sem administrador. Ajustes mostra o que o macOS responde, e não o que foi pedido, e leva a Itens de Início quando ele recusa ou bloqueia. Aberta assim, a Faxina reconhece o evento de início de sessão e fica só na barra de menus.

## Assistentes

`faxina mcp` é um servidor do [Model Context Protocol](https://modelcontextprotocol.io) por entrada e saída: o assistente abre o programa e conversa com ele, sem rede do lado da Faxina. O módulo `FaxinaMCP` é separado e não usa nada do que remove, move ou acessa a rede; um teste lê o código dele para garantir. Fala a revisão 2026-07-28 do protocolo e as anteriores que começam com `initialize`. Não usa biblioteca, porque a oficial exige um macOS mais novo que o mínimo da Faxina.

| Ferramenta | O que faz | Limite |
|---|---|---|
| `espaco_em_disco` | total e livre | só números |
| `procurar_projetos_parados` | a mesma varredura do `scan`, salva num plano | só dentro de `roots`; mais dias parado, nunca menos. Uma pasta pedida filtra o resultado, sem mudar a varredura |
| `ver_plano` | itens de um plano, em páginas | só pelo identificador, nunca um caminho |
| `montar_plano` | um plano novo com parte dos itens de outro | só tira itens |

- **Desligado até a pessoa ligar**, em Ajustes, Assistentes, ao lado da lista do que sai do Mac, ou com `faxina mcp --enable`, que explica o mesmo e pede confirmação num terminal. A escolha fica em `~/.faxina/assistants.json` e é lida no começo de cada pedido e de novo antes de salvar e de responder. Se houver outra coisa no lugar do arquivo, conta como desligado.
- **Um plano só restringe.** O `apply` refaz a varredura e pede confirmação, como em qualquer plano. O que o assistente montou leva `origin: "assistant"` e a data da varredura original, para que uma pasta mudada depois dela seja recusada.
- **A configuração de agora vale para um plano de antes.** O que passou a ser protegido, saiu das raízes, não existe mais ou não bate com o próprio identificador não é mostrado nem entra em outro plano.

**No app.** Projetos parados avisa que há um plano esperando, só com a quantidade e o tamanho: nenhum texto do assistente aparece. O servidor grava em `~/.faxina/suggestion.json` só o identificador do último plano. **Rever** faz uma varredura nova e marca o que está no plano e foi encontrado agora, a mesma pasta e pela mesma regra; o resto da lista vem desmarcado, e o que não vale mais é contado. Daí em diante é a limpeza de sempre. Com o acesso desligado, o aviso some.

O `Faxina.app` traz a linha de comando em `Contents/Helpers/faxina`, para o assistente abrir. Não fica em `MacOS` porque a maioria dos discos não distingue `faxina` de `Faxina`.

**O que o assistente recebe.** Ele pode rodar na internet, então isto é o que sai do Mac: o caminho de cada pasta, com `~` no lugar da pasta pessoal, o tipo, o tamanho, há quantos dias está parada, como recriar e se seria apagada ou iria para a Lixeira; quantas pastas ficaram de fora e quantas não foram lidas, sem dizer quais; o tamanho e o espaço livre do disco. `Answer` monta a resposta campo a campo: os motivos e os erros do motor citam caminhos completos e nunca são repassados. Os nomes das pastas vão como são: se você pôs o seu nome numa delas, como `site-ana`, ele aparece.

**Nomes de pastas são texto de terceiros** e podem trazer uma ordem disfarçada. Vão dentro de JSON, sem caracteres invisíveis e com tamanho limitado, e as instruções do servidor dizem que são dados. No pior caso, o assistente monta um plano ruim, que a pessoa vê antes de confirmar.

**O que a Faxina não tem como impedir:** um assistente com acesso ao Terminal pode rodar `faxina apply` e confirmar sozinho. Não aprove esse comando no assistente. As permissões de pasta do macOS são as do programa que abriu o servidor.

## O que o macOS permite (sem administrador)

| Dado | Como | Observação |
|---|---|---|
| Memória, CPU e energia por processo | `proc_pid_rusage` | só parte dos processos responde |
| Memória geral | `host_statistics64` | |
| Rede total | contadores das interfaces | |
| Rede por app | ferramenta `nettop` | não há API pública |
| Bateria | `system_profiler SPPowerDataType` | usar a porcentagem que o sistema informa; a carga e o tempo vêm do IOKit |
| Atualizações | `brew outdated`, App Store, feed do próprio app | parte dos apps não tem como verificar |

### Limites que o produto respeita
- Sem botão de "liberar RAM": a ação útil é encerrar o app pesado.
- Itens de início registrados pelos próprios apps só mudam em Ajustes do Sistema.
- Apagar um clone APFS não libera espaço.
- Acesso a algumas pastas exige Acesso Total ao Disco.
