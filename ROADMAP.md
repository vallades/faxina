# Roadmap

**Ordem:** primeiro o que libera espaço com segurança, depois o uso diário, por último a conveniência. Cada etapa termina em algo que dá para usar e só fecha quando cumpre o "pronto quando".

Quer pegar um item? Abra uma issue antes, para não haver trabalho repetido. Veja o [guia de contribuição](CONTRIBUTING.md).

## Visão geral

| # | Etapa | O que entrega | Tamanho | Depende de | Situação |
|---|---|---|---|---|---|
| 0 | Base | scan somente leitura e projeto aberto | M | — | ✅ |
| 1 | Apagar com segurança | `faxina apply` | M | 0 | ✅ |
| 2 | App e fluxo de limpeza | app com interface | G | 1 | ✅ |
| 3 | Arquivos | grandes, duplicados, mapa do disco | G | 2 | falta conferir |
| 4 | Limpeza e verificação inteligente | caches, logs, um botão que verifica tudo | M | 3 | falta conferir |
| 5 | Monitor | barra de menus, memória, bateria, rede | M | 2 | falta conferir |
| 6 | Proativo | alertas e verificação agendada | M | 4 e 5 | falta conferir |
| 7 | Aplicativos | atualizar, desinstalar, itens de início | M | 2 | falta conferir |
| 8 | Arquivamento | mover arquivos e pastas para um HD externo | M | 2 | falta conferir |
| 9 | Assistentes (opcional) | servidor MCP somente leitura | P | 4 | falta conferir |

"Falta conferir" quer dizer que o código está pronto e testado, e falta o uso real pedido no "pronto quando".

Tamanho é relativo entre as etapas: P pequeno, M médio, G grande.

## 0. Base ✅

- [x] Scan de dependências, builds, Python e Gradle (`scan`, `show`, `config`)
- [x] Medição de tamanho real no APFS
- [x] Proteções de caminho e de Git
- [x] Protótipo das telas
- [x] Licença, documentação, CI e modelos de contribuição

## 1. Apagar com segurança ✅

É a única parte que pode causar perda, por isso vem antes da interface.

- [x] `faxina apply <plano>`, exigindo o plano e a confirmação
- [x] Conferir de novo, na hora de agir: regra, raízes, pastas protegidas, Git e se nada mudou desde o scan
- [x] Recusar o que está em uso por um processo aberto
- [x] Apagar só o que dá para recriar; o resto vai para a Lixeira
- [x] Simulação (`--dry-run`)
- [x] Histórico do que foi removido (`faxina log`)
- [x] Testes com links simbólicos, mudança no meio, repositório com alterações e disco montado dentro da pasta
- [x] Raiz padrão neutra, ou escolha guiada no primeiro uso
- [x] Planos com mais de 30 dias saem sozinhos, menos os 20 mais novos

**Pronto quando:** os testes passam e uma limpeza real pequena foi conferida à mão.

## 2. App e fluxo de limpeza ✅

- [x] App em SwiftUI usando o mesmo `FaxinaCore`, empacotado e assinado (localmente, sem notarização)
- [x] Tema, barra lateral e ícones a partir do protótipo, com identidade visual própria
- [x] Conferir a licença das imagens geradas antes de incluí-las ([registro](docs/assets.md))
- [x] Pedido de Acesso Total ao Disco

**Telas:** primeira execução, revisão (dependências, builds, Python e Gradle), ignorados, confirmação, limpando, concluído, histórico.

**Pronto quando:** dá para limpar um projeto parado do começo ao fim sem o terminal.

## 3. Arquivos

- [x] Varredura profunda com progresso e cancelamento
- [x] Arquivos grandes, com filtros por tipo, tamanho e tempo sem abrir
- [x] Duplicados e "verificar um arquivo", marcando clones que não liberam espaço
- [x] Downloads e Lixeiras
- [x] Uso do disco por categoria e mapa do disco

**Telas:** início, arquivos grandes, duplicados, Downloads, Lixeiras, mapa do disco.

**Pronto quando:** nenhum arquivo pessoal vem marcado, tudo vai para a Lixeira com confirmação e os tamanhos batem com uma conferência manual.

## 4. Limpeza e verificação inteligente

- [x] Regras de caches de apps e navegadores
- [x] Logs e instaladores antigos
- [x] Avisar quando o app precisa ser fechado
- [x] Caches de ferramentas e `git lfs prune` pelos comandos de cada uma
- [x] Verificação inteligente: roda os scans e resume num só resultado

**Telas:** lixo e caches, caches e Git LFS, varrendo, resultado.

**Pronto quando:** depois de limpar, os apps abrem normalmente.

## 5. Monitor

Pode andar em paralelo com as etapas 3 e 4.

- [x] Coletor de memória, CPU, disco, energia, rede e bateria
- [x] Painel na barra de menus com quatro abas
- [x] Encerrar um app pesado, com confirmação
- [x] Histórico de bateria e disco guardado só no próprio Mac

**Telas:** barra de menus, ao vivo, bateria, rede.

**Pronto quando:** os números batem com o Monitor de Atividade e o consumo do próprio app foi medido e é baixo.

## 6. Proativo

- [x] Abrir com o Mac
- [x] Alertas com ação sugerida: disco, memória, bateria, Lixeira
- [x] Verificação agendada, que só lê
- [x] Notificações e horário de silêncio
- [x] Ajustes completos

**Telas:** alertas, notificações, ajustes.

**Pronto quando:** um alerta não se repete sem parar e cada um leva à tela certa.

## 7. Aplicativos

- [x] Atualizações: Homebrew, App Store e feed do próprio app, mostrando a origem
- [x] Desinstalar com as sobras, tudo para a Lixeira
- [x] Itens de início: desligar os agentes do usuário; para os demais, abrir Ajustes do Sistema

**Telas:** atualizações, desinstalar, itens de início. No protótipo todo item de início tem liga e desliga; o app precisa separar os que só mudam em Ajustes do Sistema.

**Pronto quando:** desinstalar um app de teste não deixa sobras nem leva arquivo de outro app.

## 8. Arquivamento

- [x] Copiar um arquivo ou uma pasta para o HD, conferir o conteúdo e gravar um manifesto
- [x] Tela Arquivar: escolher, copiar e, numa segunda confirmação, mandar o original para a Lixeira
- [x] Lista do que foi arquivado, conferir de novo e continuar uma cópia interrompida

**Telas:** arquivar.

**Pronto quando:** um projeto arquivado abre a partir do HD.

## 9. Assistentes (opcional)

- [x] Servidor MCP que só lê e monta planos; aplicar continua sendo uma ação da pessoa
- [x] No app: rever o plano que um assistente montou e ligar o acesso em Ajustes

**Pronto quando:** um plano montado por um assistente é conferido e aplicado no app, e o assistente não tem como remover nada sozinho.

## Fora do escopo

Antivírus, limpeza de histórico e senhas, controle de permissões de outros apps, e-mail, serviços de nuvem, detecção de imagens parecidas e telemetria.

## A confirmar no caminho

- Se a assinatura local basta para notificações e para abrir com o Mac (etapas 2 e 6)
- Desligar itens de início pelo `launchctl` (etapa 7)
- Instalador e distribuição assinada para quem não compila (depois da etapa 2)
