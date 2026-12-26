#!/usr/bin/env bash
# Run from the repository root. No Docker daemon, root or network needed.
set -e
export LC_ALL=C MSYS2_ARG_CONV_EXCL='/CN='
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
source <(sed "s|/etc/letsencrypt/live|$tmp|g" src/modules/certificates.sh)
source <(sed -n '/^check_local_node() {/,/^}/p' install_remnawave.sh)
unset LANG
source "src/lang/${TEST_LANG:-en}.sh"
failures=0
expect() {
    if "$@"; then echo "PASS $*"; else echo "FAIL $*"; failures=$((failures+1)); fi
}
issue() {
    mkdir -p "$tmp/$1"
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 7 \
        -subj "/CN=$1" -addext "subjectAltName=$2" -keyout "$tmp/$1/privkey.pem" \
        -out "$tmp/$1/fullchain.pem" 2>"$tmp/errors" || { cat "$tmp/errors"; exit 1; }
}
resolved() {
    local actual
    actual=$(resolve_certificate_domain "$1" "${3:-local}") || actual=none
    [[ $actual == "$2" ]]
}
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 -subj "/CN=expired.test" -keyout "$tmp/key" -out "$tmp/cert" 2>"$tmp/errors"
mkdir "$tmp/expired.test"
cp "$tmp/key" "$tmp/expired.test/privkey.pem"
openssl x509 -in "$tmp/cert" -signkey "$tmp/key" -days 0 -out "$tmp/expired.test/fullchain.pem"
expect resolved expired.test none
issue shared-cert 'DNS:panel.test,DNS:*.Example.org'
expect resolved panel.test shared-cert
expect resolved NODE.example.org shared-cert
expect resolved deep.node.example.org none
expect resolved node.example.org none remote
issue example.org-0001 'DNS:*.example.org'
expect resolved node.example.org example.org-0001
issue node.example.org 'DNS:other.test'
expect resolved node.example.org example.org-0001
issue example.org-0002 'DNS:*.example.org'
cp "$tmp/shared-cert/privkey.pem" "$tmp/example.org-0002/privkey.pem"
expect resolved node.example.org example.org-0001

sleep() { echo "delay $1"; }
step_ok() { echo "$*"; }
docker() {
    case "$1" in
        inspect) echo "$proxy_state" ;;
        top) [[ "$*" == "top remnanode -eo pid,comm" ]] || return 1
             printf 'PID COMMAND\n11 node\n22 %s\n' "$core" ;;
        *) return 1 ;;
    esac
}
curl() {
    [[ $web == up ]] || return 60
    [[ " $* " == *' -o /dev/null '* ]] || echo html
}
node_case() {
    local core=$2 web=$3 proxy_state=$4 SELFSTEAL_DOMAIN=node.example.org rc=0 output
    # Exercise the actual post-install block without starting services.
    output=$(
        exec 2>&1
        source <(sed -n '/randomhtml || exit 1/,$p' "src/$1/install_node.sh" | sed '1d;$d')
    ) || rc=$?
    [[ $rc == "$5" ]] || return 1
    if [[ $5 == 0 ]]; then
        [[ $output == *"${LANG[NODE_LAUNCHED]}"* ]] || return 1
        if [[ $web == down ]]; then
            [[ $output == *'https://node.example.org'* && $output == *60* ]]
        else
            [[ $output == *"${LANG[NODE_HTTPS_OK]}"* ]]
        fi
    else
        [[ $(grep -c '^delay 15$' <<< "$output") == 4 && $output == *'docker logs remnanode'* ]]
    fi
}
for server in nginx caddy; do
    expect node_case "$server" rw-core down running 0
    expect node_case "$server" xray up running 0
    expect node_case "$server" absent up running 1
    expect node_case "$server" rw-core up restarting 1
done
exit "$failures"
