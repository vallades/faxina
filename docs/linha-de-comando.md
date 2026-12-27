# Linha de comando

`scan`, `show` e `config` não apagam, movem nem alteram nada nas pastas varridas; a única escrita do `scan` é o plano, em `~/.faxina/plans`. Ali ele também remove os planos com mais de 30 dias, menos os 20 mais novos. As ações que aparecem no plano (`apagar`, `lixeira`) são propostas. Só o `apply` mexe no disco, com confirmação.

Se for copiar o executável para outro lugar, leve junto a pasta `Faxina_FaxinaCore.bundle`, que fica ao lado dele e guarda as regras padrão. Durante o desenvolvimento, `swift run faxina scan` também funciona.

## `faxina scan`

```sh
faxina scan [--root <pasta>]... [--idle-days <n>] [--config <arquivo>]
```

- `--root`: pasta a varrer; pode ser repetido e substitui as raízes da configuração. Não há pasta padrão: sem `--root` e sem `roots` na configuração, o `scan` pergunta qual analisar e oferece salvar a resposta.
- `--idle-days`: há quantos dias, no mínimo, o projeto precisa estar sem alterações.
- `--config`: usa outro arquivo de configuração.

O progresso sai no stderr. No fim aparece um resumo com os totais por regra, os maiores itens e o identificador do plano.

## `faxina show`

```sh
faxina show [<plano>] [--limit <n>] [--skipped]
```

- `<plano>`: identificador ou caminho de um plano. Sem ele, mostra o mais recente.
- `--limit`: mostra só os `n` maiores itens.
- `--skipped`: lista o que foi ignorado e por quê.

## `faxina apply`

```sh
faxina apply <plano> [--dry-run] [--root <pasta>]... [--config <arquivo>]
```

- `<plano>`: identificador ou caminho de um plano. É obrigatório.
- `--dry-run`: simulação. Mostra o que seria apagado, o que iria para a Lixeira e o que ficaria, sem mexer em nada.
- `--root` e `--config`: como no `scan`. As raízes gravadas no plano são ignoradas; se o plano foi feito com `--root`, repita a opção.

Antes de agir, o `apply` faz um scan novo. Só entra o que o plano lista e o scan novo também propõe, sem mudanças desde o plano. Depois mostra a lista e pede para digitar `apagar`; sem terminal interativo, ele recusa. Depois da confirmação, ele confere tudo mais uma vez, por mais que você tenha demorado a responder, e cada pasta é conferida de novo logo antes de ser removida. O que mudou nesse meio tempo fica. Se a configuração mudar entre a lista e a confirmação, ele não altera nada e pede para rodar de novo.

**Apagar de vez** só acontece com o que dá para recriar com segurança (risco baixo). Todo o resto vai para a **Lixeira**, que só libera espaço quando esvaziada. Se a Lixeira falhar, a pasta fica.

Uma pasta que o sistema não deixaria remover por inteiro (item bloqueado no Finder, projeto bloqueado ou somente leitura, permissão negada) não é apagada: o `apply` recusa antes de remover o primeiro arquivo. Remover uma pasta não faz o projeto contar como recente.

### O que ele não protege

- **Edições feitas à mão dentro das pastas removidas** (um `node_modules` corrigido no editor, por exemplo) se perdem quando o projeto está parado há mais de `idleDays` dias. Guarde essas correções no projeto, com ferramentas como o `patch-package`.
- **Ambientes Python** vão sempre para a Lixeira, porque pacotes instalados à mão não voltam sozinhos.
- **Renomear ou mover pastas do projeto enquanto o `apply` remove** não é detectado. Não mexa no projeto durante a remoção.
- A conferência de mudanças dentro da pasta usa a data do plano. Quem edita essa data à mão enfraquece essa conferência; as outras continuam valendo.

### Em uso

A pasta é recusada se algum processo tem um arquivo aberto ou carregado dentro dela, ou está trabalhando em qualquer lugar do projeto (um servidor de desenvolvimento, ou um terminal parado ali). Feche o processo e rode de novo. A consulta usa o `lsof`; se ele não responder de forma confiável, nada é removido.

É uma proteção, não uma garantia. Passam despercebidos: processos de outros usuários (inclusive `sudo`), um programa que já leu e fechou os arquivos e trabalha fora do projeto, um arquivo aberto por um hard link em outro lugar (como no store do pnpm), um Python do `.venv` rodando a partir de outra pasta, o que roda dentro de contêineres e máquinas virtuais, e o que for aberto no instante da remoção.

## `faxina log`

```sh
faxina log [--limit <n>]
```

Mostra o que foi removido, do mais recente ao mais antigo, com o destino na Lixeira quando houver. O histórico fica em `~/.faxina/history.jsonl`, só no seu Mac. Se o histórico parar de funcionar no meio, o `apply` mostra o que já tinha sido feito e não remove mais nada. Uma linha "em andamento ou interrompido" indica que a remoção começou e ainda não tem resultado: se nenhum `apply` estiver rodando, ela foi interrompida e vale conferir a pasta.

## `faxina config`

```sh
faxina config [--config <arquivo>]
```

Imprime em JSON a configuração efetiva, com os caminhos já expandidos.

## `faxina mcp`

```sh
faxina mcp --enable
faxina mcp --disable
```

Servidor para assistentes que falam o Model Context Protocol, como o Claude Code. Eles podem ver o espaço em disco, procurar projetos parados nas pastas de `roots` e montar planos. **Nenhuma ferramenta remove nada:** você confere e aplica com `faxina apply`.

Vem desligado. `--enable` explica o que passa a sair do seu Mac e pede confirmação; `--disable` vale na hora, também para quem já está conectado. Depois de ligar, diga ao assistente onde está o programa. No Claude Code:

```sh
claude mcp add --scope user faxina -- /caminho/para/faxina mcp
```

O app traz o programa em `Faxina.app/Contents/Helpers/faxina`, e Ajustes, Assistentes, mostra o comando pronto. O plano montado aparece no app, em Projetos parados.

Se o assistente também usa o seu Terminal, não aprove nele o comando `faxina apply`: ele poderia confirmar sozinho. O que cada ferramenta faz e o que é enviado está na [arquitetura](arquitetura.md#assistentes).

## Sobre os planos

Os planos guardam caminhos locais da sua máquina. Revise antes de compartilhar.

## Sobre os tamanhos

Os números são **estimativas**.

- **Aparente:** soma os blocos alocados de cada arquivo, mesmo quando vários dividem os mesmos blocos.
- **Real:** conta uma única vez os blocos compartilhados por hard links e clones APFS. Quando duas pastas compartilham blocos, eles entram na conta de só uma delas.

O valor real é um teto. O espaço liberado de fato pode ser menor, por exemplo quando os blocos também são usados por arquivos fora da varredura (como o store do pnpm) ou estão presos em snapshots do sistema.

## Regras

A Faxina usa, nesta ordem: o arquivo passado em `--config`; senão `~/.faxina/config.json`, se existir; senão os padrões embutidos.

Para personalizar, copie os padrões e edite a cópia:

```sh
mkdir -p ~/.faxina
cp Sources/FaxinaCore/Resources/default.json ~/.faxina/config.json
faxina config
```

O arquivo substitui os padrões por inteiro (não há mesclagem), então mantenha todos os campos.

| Campo | O que é |
|---|---|
| `roots` | Pastas a varrer. |
| `protectedPaths` | Nunca são tocadas, nem nada dentro delas. |
| `idleDays` | Dias sem alteração para um projeto ser considerado parado. |
| `rules` | Lista de regras. |

Chaves desconhecidas são recusadas, para que um erro de digitação não mude o comportamento sem aviso. Os caminhos aceitam `~`. Caminhos relativos valem a partir da pasta do arquivo de configuração.

Cada regra:

```json
{
  "id": "node-modules",
  "match": { "dirName": "node_modules" },
  "require": {
    "siblings": ["package.json"],
    "lockfiles": ["pnpm-lock.yaml", "package-lock.json", "yarn.lock"],
    "gitIgnored": true
  },
  "action": "delete",
  "regenerate": "instalar as dependências do projeto"
}
```

- `match.dirName`: nome exato da pasta (um nome só, sem `/`).
- `require.siblings`: pelo menos um destes arquivos precisa estar ao lado da pasta.
- `require.lockfiles` (opcional): procurados ao lado da pasta e nas pastas acima, até o repositório Git ou a raiz da varredura. Um lockfile de uma pasta acima só vale se ela estiver no mesmo repositório Git ou declarar um workspace (npm, Yarn, Bun, pnpm ou uv) que liste o projeto; no mesmo repositório mas fora de um workspace, o risco sobe para médio. Sem nenhum deles, a ação proposta vira `trash` e o risco sobe.
- `require.gitIgnored`: com `true`, a pasta precisa estar ignorada pelo Git. Com `false`, uma pasta não ignorada também entra, com risco médio. As demais verificações de Git valem sempre.
- `action`: `delete`, `trash`, `clone` ou `archive`.
- `regenerate` (opcional): como recriar o conteúdo.

## Proteções do scan

- Uma pasta só entra no plano se o nome bater com uma regra e houver o arquivo de projeto ao lado.
- Projetos com alterações recentes (menos de `idleDays` dias) ficam de fora. Vale o repositório Git inteiro (ou o workspace, fora do Git), contando arquivos modificados, mesmo sem commit, arquivos criados, renomeados ou removidos, e o último commit, checkout ou merge. Abrir uma pasta do projeto no Finder pela primeira vez cria um `.DS_Store`, e isso também conta. Contam o checkout principal e todos os worktrees ligados, onde quer que estejam, então trabalhar em um deles mantém as pastas dos outros. Um worktree cuja pasta não existe mais é ignorado; se não der para ler alguma parte do projeto ou de um deles, a pasta fica.
- Ficam sempre de fora as pastas com arquivos versionados, que são ou contêm um repositório Git, e os casos em que o Git não responde de forma confiável. Com `gitIgnored: true` (todas as regras padrão) ficam de fora também as que o Git não ignora. Uma pasta sem nenhum arquivo que o Git adicionaria (como um `.venv` com o próprio `.gitignore`) conta como ignorada. Fora de um repositório Git, a pasta entra com risco médio.
- Pastas com outro volume montado dentro ficam de fora.
- Ficam de fora também pastas que têm o nome de algo recriável, mas guardam o que um build não devolve: chaves de programa em `target/deploy`, `gradle.properties`, scripts e certificados em `.gradle`, e um `.venv` ou `venv` sem `pyvenv.cfg`. Ambientes Python e o `target` de projetos Anchor nunca são tratados como certos: vão para a Lixeira.
- Caminhos em `protectedPaths` não são analisados.
- Links simbólicos não são seguidos, e pastas em outro volume ficam de fora.
- `/`, a sua pasta pessoal e as pastas que a contêm não são aceitas como raiz.
- O que é ignorado fica registrado com o motivo (`faxina show --skipped`).
