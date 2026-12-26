# Faxina

Limpeza e cuidado do Mac, de código aberto. Encontra o que ocupa espaço, mostra quanto dá para recuperar e **nunca apaga nada sem você confirmar**.

[![CI](https://github.com/vallades/faxina/actions/workflows/ci.yml/badge.svg)](https://github.com/vallades/faxina/actions/workflows/ci.yml)
[![Licença: MIT](https://img.shields.io/badge/licen%C3%A7a-MIT-blue.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black.svg)
![Swift 6](https://img.shields.io/badge/Swift-6-orange.svg)

[English](README.en.md) · [Roadmap](ROADMAP.md) · [Como contribuir](CONTRIBUTING.md) · [Mudanças](CHANGELOG.md)

> [!IMPORTANT]
> **O projeto está no começo.** Hoje existem a linha de comando e um app que limpa dependências e builds de projetos parados; **nada é removido sem a sua confirmação**. As imagens desta página são o **protótipo de design**, com dados inventados: a maior parte das telas ainda não existe.

![Início: uso do disco por categoria e verificação inteligente](docs/imagens/inicio.webp)

## O que funciona hoje

| Recurso | Situação |
|---|---|
| Achar dependências e builds de projetos parados (`node_modules`, `.next`, `.turbo`, `target`, `venv`, `.gradle`) | ✅ pronto |
| Medir o espaço real no APFS, sem contar clones e hard links em dobro | ✅ pronto |
| Apagar ou mandar para a Lixeira, com confirmação, simulação e histórico | ✅ pronto |
| App com interface para essa limpeza | ✅ pronto, compilado a partir do código |
| Barra de menus e monitor: memória, CPU, energia, bateria e rede | ✅ pronto, compilado a partir do código |
| Alertas, avisos do macOS e verificação agendada, que só leem | ✅ pronto, compilado a partir do código |
| Desinstalar apps com as sobras, tudo para a Lixeira | ✅ pronto, compilado a partir do código |
| Itens de início: ligar e desligar os seus | ✅ pronto, compilado a partir do código |
| Atualizações disponíveis, só quando você pede | ✅ pronto, compilado a partir do código |

## Para onde vai

| Grupo | Funções planejadas |
|---|---|
| Limpeza | caches de apps e navegadores, logs, instaladores antigos, Lixeiras, Downloads |
| Arquivos | arquivos grandes, duplicados, verificar um arquivo, mapa do disco, arquivamento em HD externo |
| Aplicativos | atualizações, desinstalar com sobras, itens de início |
| Monitor | memória, CPU, disco, energia, bateria e rede ao vivo |
| Proativo | alertas com sugestão de ação e verificação agendada |
| Desenvolvimento | dependências, builds, caches de ferramentas, Git LFS |

A ordem de construção está no [roadmap](ROADMAP.md).

## O protótipo

| | |
|---|---|
| ![Resultado da verificação](docs/imagens/resultado.webp) | ![Monitor ao vivo](docs/imagens/ao-vivo.webp) |
| Resultado da verificação | Monitor ao vivo |
| ![Arquivos grandes](docs/imagens/arquivos-grandes.webp) | ![Duplicados](docs/imagens/duplicados.webp) |
| Arquivos grandes | Duplicados |
| ![Alertas](docs/imagens/alertas.webp) | ![Painel na barra de menus](docs/imagens/barra-de-menu.webp) |
| Alertas | Barra de menus |

[Ver todas as telas](docs/telas.md)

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

Todas as opções, o formato das regras e como os tamanhos são calculados estão na [documentação da linha de comando](docs/linha-de-comando.md).

## Segurança

Um app de limpeza pode causar perda de dados. Estas são as regras do projeto:

- o scan só lê; apagar é um passo separado e confirmado, que confere tudo de novo;
- pastas em uso por um processo aberto são recusadas;
- nada é apagado automaticamente, nem pela verificação agendada;
- só se apaga de vez o que dá para recriar; o resto vai para a Lixeira;
- links simbólicos não são seguidos, e a sua pasta pessoal não é aceita como raiz;
- projetos com trabalho recente ficam de fora;
- nenhum dado sai do seu Mac.

Achou uma falha que possa apagar o que não devia? Veja a [política de segurança](SECURITY.md).

O software é fornecido **sem garantia**. Tenha backup.

## Contribuir

Ideias, regras novas, correções e traduções são bem-vindas. Comece pelo [guia de contribuição](CONTRIBUTING.md). Convivência segue o [código de conduta](CODE_OF_CONDUCT.md).

## Inspiração e marcas

A Faxina se inspira em apps de limpeza e manutenção para macOS, como o CleanMyMac e outros do gênero.

É um projeto independente, **sem vínculo, patrocínio ou endosso** da MacPaw ou de qualquer outra empresa. CleanMyMac é marca da MacPaw; os demais nomes pertencem aos respectivos donos. O projeto não usa código, regras, ícones ou outros materiais desses produtos.

## Licença

[MIT](LICENSE)
