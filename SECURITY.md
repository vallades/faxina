# Política de segurança

A Faxina lida com arquivos das pessoas. Qualquer coisa que possa apagar, mover ou expor o que não devia é tratada como falha de segurança.

## O que conta

- agir fora das pastas permitidas ou dentro de uma pasta protegida;
- seguir um link simbólico para fora do lugar;
- apagar sem confirmação (fora os planos antigos da própria Faxina, em `~/.faxina/plans`), ou apagar de vez o que deveria ir para a Lixeira;
- executar comando a partir de nome de arquivo, plano ou configuração;
- enviar dados do usuário para fora do Mac.

## Como relatar

Não abra issue pública. Use **Security → Report a vulnerability** no repositório.

Se essa opção não aparecer, abra uma issue sem detalhes, pedindo um contato privado.

Inclua a versão ou o commit, o macOS, os passos para reproduzir em uma pasta de teste e o que aconteceu. Não envie caminhos ou nomes pessoais.

## Versões com correção

Enquanto o projeto estiver em `0.x`, só a `main` recebe correções.

Este é um projeto mantido de forma voluntária, sem prazo garantido de resposta.
