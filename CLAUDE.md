# Faxina

App de código aberto para limpeza e cuidado do Mac. Swift Package: `FaxinaCore` (motor), `faxina` (CLI) e o app SwiftUI (`FaxinaUI` e `FaxinaApp`).

## Comandos

```sh
swift build
swift test
swift run faxina scan --root <pasta>
./scripts/build-app.sh   # monta dist/Faxina.app
```

## Onde está cada coisa

- `ROADMAP.md`: ordem das etapas e critério de conclusão. Seguir a ordem.
- `docs/arquitetura.md`: camadas, segurança e limites do macOS.
- `docs/telas.md`: protótipo das telas, referência para a interface.
- `CONTRIBUTING.md`: fluxo de contribuição.

## Invariantes

- Scan só lê. Só o `apply` mexe no disco, com confirmação, e revalida tudo em vez de confiar no plano.
- Na dúvida, a pasta fica de fora.
- Nunca seguir link simbólico.
- Testar ações destrutivas só em pastas temporárias, nunca em projetos reais.
- Nenhum dado do usuário sai do Mac. Exceções, só quando a pessoa pede ou liga: a busca de atualizações, a limpeza do Git LFS e o que `faxina mcp` responde a um assistente (lista fechada em `docs/arquitetura.md`).

## Como trabalhar

- Sempre em branch e pull request; nada direto na `main`.
- Conventional Commits.
- Atualizar `CHANGELOG.md` e marcar o item no `ROADMAP.md` na mesma PR.
- O repositório é público: sem nomes, caminhos, e-mails ou dados de máquina reais em código, testes, documentação, commits ou PRs.
- Não copiar código, regras, ícones ou textos de outros aplicativos.
- Configure o git com um e-mail sem dados pessoais (o `noreply` do GitHub) antes de commitar.
