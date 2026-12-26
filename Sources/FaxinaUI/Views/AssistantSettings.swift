import AppKit
import FaxinaCore
import SwiftUI

/// Turning assistants on, next to what that sends out of the Mac.
struct AssistantSettings: View {
    let model: AssistantsModel
    @State private var hasCopied = false

    static let sent = [
        "O caminho das pastas de projetos parados, com ~ no lugar da sua pasta pessoal",
        "O tipo, o tamanho, há quantos dias estão paradas, como recriar e se iriam para a Lixeira",
        "Quantas pastas ficaram de fora, sem dizer quais",
        "O tamanho e o espaço livre do disco",
    ]

    var body: some View {
        if let message = model.errorMessage {
            ErrorBanner(message: message) { model.errorMessage = nil }
        }
        VStack(alignment: .leading, spacing: 14) {
            SettingSwitch(
                title: "Acesso de assistentes",
                detail: "O assistente pode procurar projetos parados nas pastas que você escolheu e montar um plano. "
                    + "Ele não tem como remover nada pela Faxina: o plano aparece em Projetos parados, e só você confirma.",
                isOn: Binding(get: { model.isOn }, set: { model.setOn($0) }))
            Divider()
            Text("O que sai do seu Mac").font(.system(size: 13, weight: .semibold))
            SettingNote(
                "Um assistente costuma rodar na internet. Com o acesso ligado, ele recebe, só quando você pede algo a ele:")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Self.sent, id: \.self) { text in
                    Label {
                        Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "arrow.up.right").font(.system(size: 10)).foregroundStyle(Theme.lavender)
                    }
                }
            }
        }
        .card(padding: 18)
        .whileVisible {
            while !Task.isCancelled {
                model.load()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        if model.isOn { connect }
        SettingNote(
            "Um assistente que também usa o seu Terminal poderia rodar o faxina apply e confirmar sozinho. "
                + "Não aprove esse comando nele.")
    }

    private var connect: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Conectar o Claude Code").font(.system(size: 13, weight: .semibold))
            if let command = model.command {
                SettingNote("Rode este comando no Terminal, uma vez. A Faxina não muda a configuração de nenhum assistente.")
                HStack(alignment: .top, spacing: 12) {
                    Text(command)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(hasCopied ? "Copiado" : "Copiar") {
                        NSPasteboard.general.clearContents()
                        hasCopied = NSPasteboard.general.setString(command, forType: .string)
                    }
                    .buttonStyle(CapsuleButtonStyle())
                    .accessibilityLabel("Copiar o comando")
                }
                SettingNote("Em outro assistente, use o mesmo programa, com o argumento mcp.")
            } else {
                SettingNote("Esta cópia da Faxina veio sem a linha de comando. Monte o app com scripts/build-app.sh.")
            }
        }
        .card(padding: 18)
    }
}
