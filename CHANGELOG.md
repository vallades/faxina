# Mudanças

Segue o formato do [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/) e o [versionamento semântico](https://semver.org/lang/pt-BR/). Enquanto a versão for `0.x`, comandos e formatos podem mudar.

## [Não lançado]

### Adicionado
- `faxina scan`: acha `node_modules`, `.next`, `.turbo`, `target`, `venv` e `.gradle` de projetos parados e salva um plano, sem alterar nada.
- `faxina show` e `faxina config`.
- Regras editáveis em JSON.
- Detecção de projeto parado, incluindo monorepos e worktrees.
- Tamanho real no APFS, contando clones e hard links uma única vez.
- Proteções de caminho e de Git que, na dúvida, deixam a pasta de fora.
- Licença MIT, documentação, protótipo das telas, CI e modelos de contribuição.
