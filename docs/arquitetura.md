# Arquitetura

## Pilha

| Camada | Escolha |
|---|---|
| Linguagem | Swift |
| Projeto | um Swift Package |
| Linha de comando | `swift-argument-parser`, única dependência externa |
| Interface (planejada) | SwiftUI, com `MenuBarExtra` na barra de menus |
| Regras | JSON editável |
| Estado e histórico | JSON, sem banco |
| Privilégio | nenhum: sem root e sem helper |

## Camadas

```
CLI (hoje)        App SwiftUI (planejado)        Servidor MCP (opcional)
     └──────────────────────┬──────────────────────────┘
                        FaxinaCore
      Regras → Scanners → Medidor → Plano → Guarda → Ações → Log
```

**Regra central: scan só lê e gera um plano; só o `apply` mexe no disco, e só no que está no plano.**

| Pasta | Responsabilidade | Situação |
|---|---|---|
| `Model/` | regra, item candidato, plano | pronto |
| `Scan/` | percorrer pastas e decidir se um projeto está parado | pronto para desenvolvimento |
| `Measure/` | tamanho real no APFS | pronto |
| `Safety/` | proteções de caminho e de Git | pronto para leitura |
| `Store/` | configuração e planos | pronto |
| `Act/` | apagar, Lixeira, clonar, arquivar | etapa 1 |

No app entram dois módulos: **Monitor** (amostras de CPU, memória, disco, rede e bateria) e **Alertas** (limites, agenda e notificações).

## Segurança na hora de agir (etapa 1)

O plano é um arquivo, então o `apply` não confia nele. Item por item, na hora:

1. Está dentro de uma raiz permitida e fora da lista protegida.
2. Não é link simbólico, nem nenhuma pasta no caminho.
3. Mesmo volume, e nada mudou desde o scan.
4. Git: nada rastreado dentro, e a pasta continua ignorada.
5. Nenhum processo usando.
6. Apagar de vez só o que tem como recriar. O resto vai para a Lixeira.

A Lixeira não libera espaço até ser esvaziada, e o app precisa dizer isso.

## Tamanho real

O APFS compartilha blocos entre clones, e somar arquivos conta em dobro. O medidor usa o identificador de clone e o tamanho privado de cada arquivo, trata hard links por volume e inode e consulta a posição dos blocos só nos casos que precisam. O resultado é um teto.

## O que o macOS permite (sem administrador)

| Dado | Como | Observação |
|---|---|---|
| Memória, CPU e energia por processo | `proc_pid_rusage` | só parte dos processos responde |
| Memória geral | `host_statistics64` | |
| Rede total | contadores das interfaces | |
| Rede por app | ferramenta `nettop` | não há API pública |
| Bateria | `system_profiler SPPowerDataType` | usar a porcentagem que o sistema informa |
| Atualizações | `brew outdated`, App Store, feed do próprio app | parte dos apps não tem como verificar |

### Limites que o produto respeita
- Sem botão de "liberar RAM": a ação útil é encerrar o app pesado.
- Itens de início registrados pelos próprios apps só mudam em Ajustes do Sistema.
- Apagar um clone APFS não libera espaço.
- Acesso a algumas pastas exige Acesso Total ao Disco.
