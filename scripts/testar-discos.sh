#!/bin/zsh
# Testa o arquivamento em discos de verdade, um de cada formato: cria imagens
# pequenas numa pasta temporária, monta, roda os testes e desmonta tudo.
set -eu
cd "${0:A:h}/.."
base=$(mktemp -d "${FAXINA_TEST_DIR:-${TMPDIR:-/tmp}}/faxina-discos.XXXXXX")
base=${base:A}
discos=()

limpar() {
    local disco
    for disco in $discos; do hdiutil detach -quiet "$disco" || hdiutil detach -quiet -force "$disco" || return; done
    rm -rf "$base"
}
trap limpar EXIT

for formato in APFS HFS+ ExFAT "MS-DOS FAT32" "Case-sensitive APFS"; do
    nome=${${formato// /}//+/}
    hdiutil create -quiet -size 60m -fs "$formato" -volname "$nome" "$base/$nome.dmg"
    mkdir "$base/$nome"
    hdiutil attach -quiet -nobrowse -mountpoint "$base/$nome" "$base/$nome.dmg"
    discos+=("$base/$nome")
done

FAXINA_TEST_DISKS=${(j.:.)discos} swift test "$@" --filter ArchiveDiskTests
