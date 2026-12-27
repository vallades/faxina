# Como contribuir

Obrigado por querer ajudar. Issues e pull requests podem ser em português ou em inglês (contributions in English are welcome).

## Formas de ajudar

- **Relatar um problema:** abra uma [issue de bug](https://github.com/vallades/faxina/issues/new/choose).
- **Propor uma regra de limpeza:** há um modelo só para isso. É a contribuição mais simples e uma das mais úteis.
- **Sugerir uma função:** abra uma issue antes de programar.
- **Pegar um item do [roadmap](ROADMAP.md):** avise na issue para evitar trabalho repetido.
- **Perguntas e ideias soltas:** use as Discussions, quando estiverem ativas.

Falha que possa causar perda de dados não vai em issue pública: veja [SECURITY.md](SECURITY.md).

## Preparar o ambiente

Requisitos: macOS 14 ou mais novo, Swift 6 e Git.

1. Faça um fork e clone o seu.
2. Crie um branch: `git switch -c minha-mudanca`.
3. Compile e teste:

```sh
swift build
swift test
```

Os testes criam pastas temporárias. Nunca rode experimentos que apagam arquivos nos seus projetos reais.

## Organização do código

| Pasta | O que tem |
|---|---|
| `Sources/FaxinaCore` | o motor: regras, scan, medição, proteções, planos |
| `Sources/faxina` | a linha de comando |
| `Sources/FaxinaUI`, `Sources/FaxinaApp` | o app |
| `scripts/` | montagem do app e ensaio em discos de vários formatos |
| `Tests/` | testes do motor e dos modelos do app |

Mais detalhes em [docs/arquitetura.md](docs/arquitetura.md).

## Regras que não se negociam

1. Scan só lê.
2. Nada é apagado sem confirmação explícita. A única exceção são os [planos antigos](docs/arquitetura.md) que a própria Faxina gravou em `~/.faxina/plans`.
3. Na dúvida (Git não responde, caminho estranho, permissão negada), a pasta fica de fora.
4. Links simbólicos não são seguidos.
5. Mudança em proteção ou em ação sobre o disco vem com teste.
6. Nenhum dado do usuário sai do Mac. Há três exceções, e a pessoa é avisada antes: a busca de atualizações e a limpeza do Git LFS, só quando ela pede, e o `faxina mcp`, só se ela ligar, que responde a um assistente com uma [lista fechada de informações](docs/arquitetura.md#assistentes).
7. Dependência externa nova precisa ser discutida antes.

## Sobre direitos autorais

Envie apenas trabalho seu, ou material com licença compatível com a MIT, com o crédito devido. **Não envie código, listas de regras, ícones, textos ou imagens copiados ou extraídos de outros aplicativos.** Regras novas devem partir da documentação pública da ferramenta ou da sua própria observação, e a PR deve dizer qual.

Ao contribuir, você concorda que sua contribuição é distribuída sob a [licença MIT](LICENSE).

## Pull requests

- Uma mudança por PR, pequena quando possível.
- Commits no padrão [Conventional Commits](https://www.conventionalcommits.org/pt-br/): `feat:`, `fix:`, `docs:`, `test:`, `chore:`.
- Mudança visível para quem usa entra no [CHANGELOG](CHANGELOG.md), em "Não lançado".
- Preencha o modelo da PR.

## Fluxo de aprovação

```
issue → fork e branch → pull request → CI verde → revisão → squash na main
```

| Passo | Quem | Critério |
|---|---|---|
| Triagem da issue | mantenedor | cabe no escopo do roadmap |
| CI | automático | `swift build` e `swift test` passam |
| Revisão | mantenedor (`CODEOWNERS`), nas PRs de outras pessoas | regras acima, testes e documentação |
| Merge | mantenedor; nas próprias PRs, pode ser automático | squash, com o título em Conventional Commits |

As PRs do mantenedor não passam por uma revisão separada: podem entrar sozinhas quando o CI fica verde. PRs de outras pessoas só entram quando o mantenedor revisa e faz o merge.

Mudanças em `Safety/`, em ações que apagam ou movem arquivos e nas regras padrão recebem revisão mais rigorosa: a PR precisa dizer o que poderia dar errado e qual teste cobre.

O CI de quem contribui pela primeira vez pode esperar a liberação de um mantenedor.

## Versões

O mantenedor lança: atualiza o CHANGELOG, cria a tag `vX.Y.Z` e a release no GitHub.
