# Mudanças

Segue o formato do [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/) e o [versionamento semântico](https://semver.org/lang/pt-BR/). Enquanto a versão for `0.x`, comandos e formatos podem mudar.

## [Não lançado]

### Adicionado
- **Assistentes**, desligado até você ligar em Ajustes: um assistente como o Claude procura projetos parados e monta um plano, que aparece em Projetos parados para você rever. Ele não tem como remover nada: quem confere e aplica é você, no app ou no Terminal. Recebe os caminhos sem o seu nome de usuário, tipos, tamanhos e o espaço em disco, e só das pastas que você já escolheu.
- Arquivar ganha a lista **Já arquivados**: mostra o que foi para cada HD, confere de novo se o que está lá continua igual e deixa remover o original depois. Uma cópia interrompida **continua de onde parou**: a Faxina completa o que faltou e nunca escreve por cima de um conteúdo diferente do original. Tirar da lista não mexe no HD.
- Tela **Arquivar**: leva um arquivo ou uma pasta para um HD externo, lê tudo de volta e compara com o original. Só depois, com outra confirmação e uma nova leitura do HD, o original vai para a Lixeira. Uma diferença basta para ele ficar. Não sobrescreve nem apaga nada no HD, grava ao lado da cópia uma lista para conferir no futuro e avisa antes o que o formato do disco não guarda.
- Tela **Atualizações**: mostra quais apps têm versão nova e de onde ela vem: App Store, feed do próprio app ou Homebrew. Só usa a internet quando você clica em Procurar, e diz antes quem será consultado. Não baixa nem instala nada.
- Tela **Itens de início**: mostra o que abre com o Mac ou de tempos em tempos. Liga e desliga os agentes da sua pasta, sem apagar nada, e avisa quando o programa de um deles não existe mais. Os do sistema aparecem só para leitura.
- Tela **Desinstalar**: o app vai para a Lixeira junto com o que deixou pelo Mac. Só vem marcado o que tem o identificador exato do app; pastas em que só o nome confere vêm desmarcadas. O que outro app instalado também usa fica. Apps abertos, da Apple ou que instalam partes no sistema não saem por aqui.
- **Verificação agendada**, desligada até você ligar: faz a verificação inteligente uma vez por semana ou por dia, na hora escolhida. Só lê. Por padrão, só na tomada; se o Mac estava dormindo, verifica uma vez ao voltar. Não mexe em telas com algo marcado e deixa os duplicados de fora. O que ela achar aparece em Alertas.
- **Abrir com o Mac**, desligado por padrão: a Faxina abre só na barra de menus, sem janela.
- Ajustes em seções: Geral, Alertas, Agenda e Pastas.
- **Avisos do macOS** para disco quase cheio e memória sob pressão, desligados até você ligar em Ajustes. No máximo um por dia de cada, com horário de silêncio (das 22h às 8h, ajustável). O texto não cita apps, arquivos nem pastas, e o clique abre a tela certa.
- Tela **Alertas**: avisa quando o disco está quase cheio, a memória fica sob pressão, a bateria perde capacidade ou a Lixeira cresce demais, e leva à tela onde dá para resolver. Só lê. Cada alerta aparece uma vez, até passar ou você dispensar, com contador no menu lateral e no painel da barra. Os limites ficam em Ajustes.
- **Barra de menus**: o espaço livre sempre à vista e um painel com as abas Visão geral, Memória, Energia e Rede. Com o ícone ligado, fechar a janela não encerra a Faxina: ela sai do Dock e fica só na barra. Desligue em Ajustes, se preferir.
- Tela **Rede**: quanto o Mac recebe e envia agora, o total desde que ele ligou e quanto passa por app. Só conta bytes: com quem cada app conversa não é lido nem mostrado.
- Tela **Bateria**: capacidade em comparação com quando era nova, condição, ciclos, carga, tempo restante e os apps que mais gastam energia agora.
- Histórico da bateria e do espaço livre: um registro por dia em que a Faxina está aberta, em `~/.faxina/monitor.jsonl`, só neste Mac e sem nomes de apps.
- Tela **Ao vivo**: memória, pressão de memória, CPU e espaço livre agora, e os apps que mais usam memória, CPU e energia. Só lê enquanto a tela está à vista, e não grava nada. "Encerrar" pede ao app para fechar, depois de uma confirmação, sem forçar.
- **Verificação inteligente**, no Início: procura projetos parados, lixo e caches, arquivos grandes, duplicados e mede as Lixeiras, uma busca por vez, e resume tudo numa tela. Só lê. O total soma apenas projetos e lixo; arquivos pessoais aparecem à parte, para rever. "Limpar" leva à confirmação de Lixo e caches.
- Uma pasta escolhida para procurar arquivos grandes ou duplicados que não existe mais, como a de um disco desconectado, agora aparece como não verificada.
- Cancelar a busca de projetos parados agora interrompe a leitura do disco, em vez de só esconder o resultado.
- Tela **Caches e Git LFS**: limpa os caches do Homebrew, npm, pnpm e uv e os arquivos antigos do Git LFS pelo comando de cada ferramenta. Mostra o comando exato antes, não marca nada sozinha e só apaga arquivos do Git LFS depois que o servidor confirma ter uma cópia.
- **Lixo e caches** também encontra logs, relatórios de falhas e instaladores (`.dmg` e `.pkg`) com mais de 30 dias. Vêm desmarcados e só vão para a Lixeira.
- Tela **Lixo e caches**: encontra os caches de navegadores e de apps instalados. O cache de navegador que a Faxina conhece é apagado de vez, porque o navegador cria de novo; os outros vêm desmarcados e vão para a Lixeira. Se o app estiver aberto, o cache fica como está, e um botão pede para ele fechar.
- Tela **Início**: espaço livre, o que ocupa o disco por categoria e atalhos para cada busca. O app passa a abrir nela.
- Tela **Mapa do disco**: blocos proporcionais ao tamanho das pastas da sua pasta pessoal e dos Aplicativos. Só mede; pastas protegidas aparecem como não lidas.
- Tela **Downloads**: lista os arquivos de mais de 1 MB da pasta Downloads, com filtros, e move para a Lixeira só o que você marcar e confirmar.
- Tela **Lixeiras**: mostra quanto ocupam a sua Lixeira e as dos discos externos, e abre o Finder. A Faxina não esvazia nenhuma.
- Tela **Duplicados**: encontra arquivos com o mesmo conteúdo, ou as cópias de um arquivo que você escolher. Você diz qual fica em cada grupo; clones que não liberam espaço ficam onde estão. Uma cópia só vai para a Lixeira depois de comparada, byte a byte, com a que fica.
- Tela **Arquivos grandes**: procura nas pastas que você escolher, filtra por tipo, tamanho e data, e move para a Lixeira só o que você marcar e confirmar. Nada vem marcado e nada é apagado de vez.
- App para macOS com o fluxo de limpeza: primeira execução, revisão por tipo, ignorados, confirmação, resultado, histórico e ajustes. Monta com `scripts/build-app.sh` (Apple Silicon e Intel).
- O app e o `faxina apply` recusam continuar se a configuração mudar depois da conferência, e o app não muda os ajustes durante uma limpeza.
- `faxina apply <plano>`: remove as pastas de um plano depois de conferir tudo de novo e pedir confirmação. `--dry-run` só mostra o que seria feito. Apaga de vez apenas o que dá para recriar; o resto vai para a Lixeira.
- `faxina log`: histórico do que foi removido.
- Recusa de pastas em uso por um processo aberto.
- `faxina scan`: acha `node_modules`, `.next`, `.turbo`, `target`, `venv` e `.gradle` de projetos parados e salva um plano, sem alterar nada.
- `faxina show` e `faxina config`.
- Regras editáveis em JSON.
- Detecção de projeto parado, incluindo monorepos e worktrees.
- Tamanho real no APFS, contando clones e hard links uma única vez.
- Proteções de caminho e de Git que, na dúvida, deixam a pasta de fora.
- Pastas com o nome de algo recriável, mas com chaves, senhas ou ambiente montado à mão, ficam de fora ou vão para a Lixeira.
- Licença MIT, documentação, protótipo das telas, CI e modelos de contribuição.

### Alterado
- Os planos com mais de 30 dias saem sozinhos de `~/.faxina/plans` depois de uma varredura. Os 20 mais novos sempre ficam.
- O app traz a linha de comando dentro dele, em `Faxina.app/Contents/Helpers/faxina`.
- **Desinstalar** e **Atualizações** dizem quando faltam apps porque a pasta Aplicativos está protegida nos Ajustes.
- O total de arquivos grandes conta uma vez só o espaço que as cópias dividem.
- Quando o Spotlight está lendo uma pasta ou um arquivo, a recusa pede para esperar, em vez de fechar o programa.
- Não há mais pasta raiz padrão: o primeiro `scan` pergunta qual analisar, ou use `--root`.

### Corrigido
- Arquivos grandes não mostra mais "divide espaço com outra cópia" em um arquivo comum que acabou de ser gravado.
- O seletor do painel da barra de menus não passa mais da margem.
- Desinstalar: o que você salva no app com a confirmação aberta não vai mais junto para a Lixeira, e o que ficou por estar em uso pode ser tentado de novo. Se uma atualização puser o app de volta no meio, os agentes dele voltam a rodar.
- Alterações não commitadas em uma worktree ligada agora contam como atividade de todo o repositório.
- Criar, renomear ou remover arquivos agora conta como atividade, mesmo quando as datas dos arquivos são antigas. Se não der para ler parte do projeto, a pasta fica.
