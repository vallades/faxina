#!/bin/bash
# Roda os testes no CI. Se passarem do limite, mostra onde cada processo está parado
# antes de encerrar: o log do Swift Testing sozinho não diz qual teste travou.
set -uo pipefail
cd "$(dirname "$0")/.."
limit="${TEST_LIMIT_SECONDS:-600}"

# Os testes da interface esperam por tarefas do Swift, e os do motor ocupam por minutos todas as
# threads delas. Os do servidor para assistentes seguram algumas de propósito. Por isso rodam em
# processos separados, um depois do outro.
run_tests() {
    local result=0
    swift test --skip-build --filter '^FaxinaUITests\.' || result=1
    swift test --skip-build --filter '^FaxinaMCPTests\.' || result=1
    swift test --skip-build --skip '^Faxina(UI|MCP)Tests\.' || result=1
    return "$result"
}
run_tests &
tests=$!

# Os processos iniciados por este script, e os que eles iniciaram.
descendants() {
    local child
    for child in $(pgrep -P "$1"); do
        echo "$child"
        descendants "$child"
    done
}

for ((waited = 0; waited < limit; waited++)); do
    if ! kill -0 "$tests" 2>/dev/null; then
        wait "$tests"
        exit $?
    fi
    sleep 1
done

echo "::error::Os testes passaram de ${limit} s."
stuck=$(descendants "$tests")
for pid in $stuck; do ps -o pid=,ppid=,etime=,command= -p "$pid" | cut -c1-200; done
for pid in $stuck; do
    case "$(ps -o comm= -p "$pid")" in
    *xctest* | *swiftpm-testing-helper* | *PackageTests*)
        echo "::group::Pilhas do processo $pid"
        sample "$pid" 2 -mayDie 2>/dev/null
        echo "::endgroup::"
        ;;
    esac
done
kill "$tests" $stuck 2>/dev/null
exit 1
