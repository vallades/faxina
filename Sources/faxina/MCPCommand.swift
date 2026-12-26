import ArgumentParser
import FaxinaCore
import FaxinaMCP
import Foundation

struct MCPCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Servidor para assistentes (MCP): eles procuram e montam planos. Só você aplica."
    )

    private static let confirmation = "ligar"

    @Flag(name: .long, help: "Abre a Faxina para assistentes, depois de explicar o que eles recebem.")
    var enable = false

    @Flag(name: .long, help: "Fecha a Faxina para assistentes.")
    var disable = false

    func validate() throws {
        if enable, disable { throw ValidationError("Use --enable ou --disable, não os dois.") }
    }

    func run() async throws {
        guard getuid() != 0, geteuid() != 0 else {
            throw ValidationError("Não rode o mcp como administrador.")
        }
        let isTerminal = isatty(STDIN_FILENO) != 0
        if disable {
            try AssistantStore().setEnabled(false)
            print("Fechada para assistentes. Vale já, também para os que estão conectados.")
        } else if enable {
            guard isTerminal, isatty(STDOUT_FILENO) != 0 else {
                throw ValidationError("Abrir para assistentes pede confirmação: rode num terminal.")
            }
            try askToEnable()
        } else if isTerminal {
            print(
                """
                Este comando é aberto pelo assistente, que conversa com ele por entrada e saída.
                Para abrir a Faxina a assistentes: faxina mcp --enable
                Para fechar: faxina mcp --disable
                """)
        } else {
            await serve()
        }
    }

    private func askToEnable() throws {
        print(
            """
            Um assistente, como o Claude, costuma rodar na internet. Com a Faxina aberta para assistentes, o que \
            ela responder a eles sai deste Mac:

              - o caminho das pastas de projetos parados, com ~ no lugar da sua pasta pessoal
              - o tipo, o tamanho, há quantos dias estão paradas e como recriar
              - quantas pastas ficaram de fora, sem dizer quais
              - o tamanho e o espaço livre do disco

            Os nomes das pastas dentro da sua pasta pessoal vão como são.

            Eles não têm como remover nada pela Faxina: só montam planos, e quem confere e aplica é você. Um \
            assistente que também usa o seu Terminal poderia rodar o faxina apply sozinho: não aprove esse comando nele.
            """)
        print("\nDigite \(Self.confirmation) para confirmar: ", terminator: "")
        fflush(stdout)
        tcflush(STDIN_FILENO, TCIFLUSH)
        guard readLine()?.trimmingCharacters(in: .whitespaces) == Self.confirmation else {
            print("Cancelado. Nada mudou.")
            throw ExitCode.failure
        }
        try AssistantStore().setEnabled(true)
        print("Aberta para assistentes. Para fechar: faxina mcp --disable")
    }

    private func serve() async {
        // Only messages may go to the output: anything printed by mistake goes to the errors.
        let output = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        guard output >= 0 else { return }
        // A client that is gone shows up as an error when writing.
        signal(SIGPIPE, SIG_IGN)
        _ = fcntl(output, F_SETFD, FD_CLOEXEC)

        let server = Server(tools: .live, version: "0.2.0") { message in
            var rest = message + Data("\n".utf8)
            while !rest.isEmpty {
                Self.waitForClient(output)
                // With room for at least this much, writing does not wait.
                let count = rest.prefix(Int(PIPE_BUF)).withUnsafeBytes { write(output, $0.baseAddress, $0.count) }
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return }
                rest = Data(rest.dropFirst(count))
            }
        }
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                var lines = LineReader(STDIN_FILENO)
                while let line = lines.next() {
                    switch line {
                    case .whole(let data): server.receive(data)
                    case .tooLong: server.receiveTooLong()
                    }
                }
                continuation.resume()
            }
        }
        await server.close()
    }

    /// Ends the program when the client does not read: soon if it also closed the other end,
    /// which nobody would see while this waits.
    private static func waitForClient(_ output: Int32) {
        for second in 1...60 {
            var end = pollfd(fd: output, events: Int16(POLLOUT), revents: 0)
            if poll(&end, 1, 1000) != 0 { return }
            var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLHUP), revents: 0)
            if second >= 3, poll(&input, 1, 0) > 0, input.revents & Int16(POLLHUP) != 0 { break }
        }
        _exit(1)
    }
}
