# Faxina

Open source cleanup and care for your Mac. It finds what takes up space, shows how much you can get back, and **never deletes anything without your confirmation**. *Faxina* is Portuguese for a deep cleaning.

[Português](README.md) · [Roadmap](ROADMAP.md) · [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md)

> [!IMPORTANT]
> **In testing.** Every screen of the [roadmap](ROADMAP.md) works, but most are still being checked in real use; **nothing is removed without your confirmation**. The picture here is the app with made-up data. To build the app from source, run `./scripts/build-app.sh` and open `dist/Faxina.app`. Its illustrations are [AI generated](docs/assets.md). The interface and most documents are in Brazilian Portuguese. Issues and pull requests in English are welcome.

![Home screen: free space, what fills the disk and the smart scan](docs/imagens/app/inicio.webp)

## What works today

- Finds dependencies and build folders of idle projects (`node_modules`, `.next`, `.turbo`, `target`, `venv`, `.gradle`).
- Measures real space on APFS, counting clones and hard links once.
- Saves a plan you can review. Scanning changes nothing.
- `faxina apply` checks everything again, asks for confirmation, and removes: only what can be recreated is deleted, the rest goes to the Trash. `--dry-run` simulates, `faxina log` lists what was removed.
- The app also has a smart scan, junk and caches, developer tool caches and Git LFS, large files, duplicates, Downloads, Trash, a disk map, app updates (it tells, it does not install), uninstall with leftovers, startup items, a menu bar monitor (memory, CPU, energy, battery, network), alerts, scheduled checks, archiving to an external disk, and an optional MCP server, off by default, that lets an assistant prepare plans: only you apply them.

## What is planned

An installer. See the [roadmap](ROADMAP.md), and more screens in the [Portuguese README](README.md#as-telas).

## Build and run

Requires macOS 14+, Swift 6 (tested with 6.4) and Git.

```sh
git clone https://github.com/vallades/faxina.git
cd faxina
swift build -c release
```

```sh
.build/release/faxina scan --root ~/code
.build/release/faxina show
.build/release/faxina apply <plan-id> --dry-run
```

## Safety

Scanning only reads. Deleting is a separate, confirmed step that refuses folders in use by an open process. Symbolic links are not followed, recent work is left alone, and none of your data leaves your Mac: the internet is used only by the updates screen and by the Git LFS cleanup, when you ask. The software comes with **no warranty**; keep backups. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Inspiration and trademarks

Faxina is inspired by macOS cleanup and maintenance apps, such as CleanMyMac and others like it. It is an independent project, **not affiliated with, sponsored or endorsed by** MacPaw or any other company. CleanMyMac is a trademark of MacPaw; other names belong to their owners. The project uses no code, rules, icons or other material from those products.

## License

[MIT](LICENSE)
