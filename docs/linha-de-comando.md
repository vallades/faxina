# Linha de comando

Hoje a Faxina só lê. **Nada é apagado, movido ou alterado nas pastas varridas.** A única escrita em disco é a do plano, em `~/.faxina/plans`. As ações que aparecem no plano (`apagar`, `lixeira`) são apenas propostas.

Se for copiar o executável para outro lugar, leve junto a pasta `Faxina_FaxinaCore.bundle`, que fica ao lado dele e guarda as regras padrão. Durante o desenvolvimento, `swift run faxina scan` também funciona.

## `faxina scan`

```sh
faxina scan [--root <pasta>]... [--idle-days <n>] [--config <arquivo>]
```

- `--root`: pasta a varrer; pode ser repetido e substitui as raízes da configuração. O padrão embutido é `~/Documents/Projetos`, então quase todo mundo vai querer usar esta opção.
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

## `faxina config`

```sh
faxina config [--config <arquivo>]
```

Imprime em JSON a configuração efetiva, com os caminhos já expandidos.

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
- Projetos com alterações recentes (menos de `idleDays` dias) ficam de fora. Vale o repositório Git inteiro (ou o workspace, fora do Git), contando arquivos modificados e o último commit, checkout ou merge, inclusive em worktrees ligadas.
- Ficam sempre de fora as pastas com arquivos versionados, que são ou contêm um repositório Git, e os casos em que o Git não responde de forma confiável. Com `gitIgnored: true` (todas as regras padrão) ficam de fora também as que o Git não ignora. Uma pasta sem nenhum arquivo que o Git adicionaria (como um `.venv` com o próprio `.gitignore`) conta como ignorada. Fora de um repositório Git, a pasta entra com risco médio.
- Pastas com outro volume montado dentro ficam de fora.
- Caminhos em `protectedPaths` não são analisados.
- Links simbólicos não são seguidos, e pastas em outro volume ficam de fora.
- `/`, a sua pasta pessoal e as pastas que a contêm não são aceitas como raiz.
- O que é ignorado fica registrado com o motivo (`faxina show --skipped`).
