# Faxina

Limpeza e cuidado do Mac, de código aberto. Encontra o que ocupa espaço, mostra quanto dá para recuperar e **nunca apaga nada sem você confirmar**.

[![CI](https://github.com/vallades/faxina/actions/workflows/ci.yml/badge.svg)](https://github.com/vallades/faxina/actions/workflows/ci.yml)
[![Licença: MIT](https://img.shields.io/badge/licen%C3%A7a-MIT-blue.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black.svg)
![Swift 6](https://img.shields.io/badge/Swift-6-orange.svg)

[English](README.en.md) · [Roadmap](ROADMAP.md) · [Como contribuir](CONTRIBUTING.md) · [Mudanças](CHANGELOG.md)

> [!IMPORTANT]
> **Em teste.** As telas do [roadmap](ROADMAP.md) já funcionam, mas ainda estão sendo conferidas em uso real, e não há instalador: compile a partir do código. **Nada é removido sem a sua confirmação.** As imagens desta página são telas do app com dados inventados.

![Início: uso do disco por categoria e verificação inteligente](docs/imagens/app/inicio.webp)

## O que funciona hoje

| Recurso | Situação |
|---|---|
| Achar dependências e builds de projetos parados (`node_modules`, `.next`, `.turbo`, `target`, `venv`, `.gradle`) | ✅ pronto |
| Medir o espaço real no APFS, sem contar clones e hard links em dobro | ✅ pronto |
| Apagar ou mandar para a Lixeira, com confirmação, simulação e histórico | ✅ pronto |
| Verificação inteligente: uma busca só, com o resumo de tudo | ✅ pronto |
| Lixo e caches de apps e navegadores, logs antigos e instaladores | ✅ pronto |
| Caches do Homebrew, npm, pnpm, uv e arquivos antigos do Git LFS | ✅ pronto |
| Arquivos grandes, duplicados, Downloads, Lixeiras e mapa do disco | ✅ pronto |
| Atualizações dos apps, mostrando a origem; a Faxina não baixa nem instala | ✅ pronto |
| Desinstalar apps com as sobras, tudo para a Lixeira | ✅ pronto |
| Itens de início: ligar e desligar os seus | ✅ pronto |
| Barra de menus e monitor: memória, CPU, energia, bateria e rede | ✅ pronto |
| Alertas, avisos do macOS e verificação agendada, que só leem | ✅ pronto |
| Arquivar em HD externo: copia, confere e só então, com outra confirmação, tira o original | ✅ pronto |
| Assistentes (opcional): servidor MCP que só lê e monta planos; aplicar continua com você | ✅ pronto |

## Para onde vai

- **Instalador** para quem não compila.

A ordem de construção está no [roadmap](ROADMAP.md).

## As telas

| | |
|---|---|
| ![Resultado da verificação, com o que dá para recuperar e o que é para rever](docs/imagens/app/resultado.webp) | ![Projetos parados, com as pastas que podem ser recriadas](docs/imagens/app/projetos-parados.webp) |
| Resultado da verificação | Projetos parados |
| ![Arquivos grandes, com filtros por tipo, tamanho e data](docs/imagens/app/arquivos-grandes.webp) | ![Duplicados: qual cópia fica e quais vão para a Lixeira](docs/imagens/app/duplicados.webp) |
| Arquivos grandes | Duplicados |
| ![Monitor ao vivo: memória, CPU, disco e quem mais consome](docs/imagens/app/ao-vivo.webp) | ![Alertas, cada um com uma sugestão](docs/imagens/app/alertas.webp) |
| Monitor ao vivo | Alertas |

<img src="docs/imagens/app/barra-de-menu.webp" width="372" alt="Painel da barra de menus: espaço livre, memória, CPU, bateria e rede">

O desenho que serviu de referência está em [telas do protótipo](docs/telas.md).

## Instalar e usar

Requisitos: macOS 14 ou mais novo, Swift 6 (testado com 6.4; Xcode ou Command Line Tools) e Git. A primeira compilação baixa o `swift-argument-parser`.

Ainda não há instalador: compile a partir do código.

```sh
git clone https://github.com/vallades/faxina.git
cd faxina
swift build -c release
```

```sh
.build/release/faxina scan --root ~/codigo
.build/release/faxina show
```

Para o app, monte e abra `dist/Faxina.app`:

```sh
./scripts/build-app.sh
open dist/Faxina.app
```

A cópia que você compila tem assinatura local, que muda a cada build. Por isso o macOS pode pedir de novo a permissão de pastas e de notificações, e "Abrir com o Mac" pode precisar ser ligado outra vez. Se você tem um certificado de desenvolvedor, passe o nome dele em `FAXINA_SIGN_IDENTITY` ao montar o app.

As ilustrações do app foram [geradas por IA](docs/assets.md).

| Comando | O que faz |
|---|---|
| `faxina scan` | varre as pastas e salva um plano em `~/.faxina/plans` |
| `faxina show` | mostra o plano mais recente |
| `faxina apply <plano>` | confere tudo de novo, pede confirmação e remove |
| `faxina log` | histórico do que foi removido |
| `faxina config` | mostra a configuração em uso |
| `faxina mcp` | servidor para assistentes, que procuram e montam planos |

Todas as opções, o formato das regras e como os tamanhos são calculados estão na [documentação da linha de comando](docs/linha-de-comando.md).

## Segurança

Um app de limpeza pode causar perda de dados. Estas são as regras do projeto:

- o scan só lê; apagar é um passo separado e confirmado, que confere tudo de novo;
- pastas em uso por um processo aberto são recusadas;
- nada é apagado automaticamente, nem pela verificação agendada;
- só se apaga de vez o que dá para recriar; o resto vai para a Lixeira;
- links simbólicos não são seguidos, e a sua pasta pessoal não é aceita como raiz;
- projetos com trabalho recente ficam de fora;
- nenhum dado seu sai do seu Mac. A internet só é usada em Atualizações e na limpeza do Git LFS, quando você pede, e a tela diz antes quem será consultado. A exceção é o acesso de assistentes, desligado até você ligar: eles recebem os caminhos (sem o seu nome de usuário) e os tamanhos das pastas de projetos parados.

Achou uma falha que possa apagar o que não devia? Veja a [política de segurança](SECURITY.md).

O software é fornecido **sem garantia**. Tenha backup.

## Contribuir

Ideias, regras novas, correções e traduções são bem-vindas. Comece pelo [guia de contribuição](CONTRIBUTING.md). Convivência segue o [código de conduta](CODE_OF_CONDUCT.md).

## Inspiração e marcas

A Faxina se inspira em apps de limpeza e manutenção para macOS, como o CleanMyMac e outros do gênero.

É um projeto independente, **sem vínculo, patrocínio ou endosso** da MacPaw ou de qualquer outra empresa. CleanMyMac é marca da MacPaw; os demais nomes pertencem aos respectivos donos. O projeto não usa código, regras, ícones ou outros materiais desses produtos.

## Licença

[MIT](LICENSE)
