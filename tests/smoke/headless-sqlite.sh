#!/usr/bin/env bash
set -euo pipefail

evo=${1:?Pass the path to the evo executable}
evo=$(realpath "$evo")
commit=80df714c3ae61c8459ba30aa2179c21bfa9a79f6
work=$(mktemp -d)
server=
cleanup() {
    if [[ -n "$server" ]]; then
        kill "$server" 2>/dev/null || true
        wait "$server" 2>/dev/null || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT

mkdir -p "$work/preset/themes/smoke" "$work/preset/core/custom"
printf 'Installer smoke preset\n' > "$work/preset/themes/smoke/README.txt"
printf 'from local preset\n' > "$work/preset/core/custom/smoke.txt"
export EVO_ADMIN_PASSWORD
EVO_ADMIN_PASSWORD=$(php -r 'echo bin2hex(random_bytes(16));')
options=(--cli --db-type sqlite --db-name smoke.sqlite --admin-email smoke@example.test --preset "$work/preset")

run_install() {
    local log=$1
    shift
    "$evo" install "$@" "${options[@]}" </dev/null >"$log" 2>&1
}

expect_exit() {
    local expected=$1 log=$2 status=0
    shift 2
    run_install "$log" "$@" || status=$?
    if grep -Fq -- "$EVO_ADMIN_PASSWORD" "$log"; then
        echo "Installer output contained the admin password" >&2
        return 1
    fi
    if [[ "$status" != "$expected" ]]; then
        printf 'Expected exit %s, got %s\n' "$expected" "$status" >&2
        tail -50 "$log" >&2
        return 1
    fi
}

"$evo" version
expect_exit 0 "$work/first.log" "$work/site" --commit "$commit"
grep -F "Evolution CMS from commit $commit downloaded and extracted successfully" "$work/first.log"
test -f "$work/site/core/.install"
cmp "$work/preset/core/custom/smoke.txt" "$work/site/core/custom/smoke.txt"
echo "Local preset applied"

port=$(php -r 'echo explode(":", stream_socket_get_name(stream_socket_server("tcp://127.0.0.1:0"), false))[1];')
(
    cd "$work/site"
    exec php -S "127.0.0.1:$port"
) >"$work/http.log" 2>&1 &
server=$!
for path in / /manager/; do
    status=$(curl --silent --show-error --retry 3 --retry-connrefused --location \
        --max-time 15 --output /dev/null --write-out '%{http_code}' "http://127.0.0.1:$port$path")
    echo "$path HTTP $status"
    test "$status" = 200
done
kill "$server"
wait "$server" || true
server=

db="$work/site/core/database/smoke.sqlite"
test -f "$db"
php -r '
    $db = new PDO("sqlite:" . $argv[1]);
    $db->exec("CREATE TABLE smoke_probe (id INTEGER PRIMARY KEY)");
    $db->exec("INSERT INTO smoke_probe (id) VALUES (57)");
' "$db"
checksum=$(sha256sum "$db")
expect_exit 1 "$work/repeat.log" "$work/site" --commit "$commit"
grep -F 'Existing Evolution CMS installation detected' "$work/repeat.log"
printf '%s\n' "$checksum" | sha256sum --check --status
php -r '
    $db = new PDO("sqlite:" . $argv[1]);
    exit((int) $db->query("SELECT id FROM smoke_probe")->fetchColumn() === 57 ? 0 : 1);
' "$db"
echo "Repeat refused and SQLite checksum and row preserved"

expect_exit 1 "$work/unknown.log" "$work/bad" --commit 0000000000000000000000000000000000000000
grep -F 'Failed to download Evolution CMS' "$work/unknown.log"
test ! -e "$work/bad/core"
expect_exit 2 "$work/malformed.log" "$work/bad" --commit main
grep -F 'full 40-character hexadecimal commit SHA' "$work/malformed.log"
expect_exit 2 "$work/conflict.log" "$work/bad" --commit "$commit" --branch 3.6.x
grep -F -- '--commit and --branch cannot be combined' "$work/conflict.log"
