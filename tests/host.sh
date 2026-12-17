#!/usr/bin/env bash
# Tests host/gitlab-secret on the Mac with a stub sbx first on PATH: no sandbox, no secret, no token. The stub logs
# its args and the byte count of its stdin.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
script=$repo/host/gitlab-secret
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
# shellcheck disable=SC2016 # the stub expands these when it runs
printf '%s\n' '#!/usr/bin/env bash' \
  'printf "%s\n" "$*" >>"$SBX_STUB_DIR/args"' \
  'wc -c | tr -d " " >>"$SBX_STUB_DIR/bytes"' >"$tmp/bin/sbx"
chmod +x "$tmp/bin/sbx"
export PATH="$tmp/bin:$PATH" SBX_STUB_DIR=$tmp
unset SBX_SANDBOX_NAME

expected='secret set-custom --sandbox t1 --host gitlab.example.com --header PRIVATE-TOKEN --header Authorization --placeholder sbx-cs-abcdefgh --value-stdin'
fails=0
rc=0

t() {
  local what=$1
  shift
  if "$@"; then
    echo "PASS $what"
  else
    echo "FAIL $what"
    fails=$((fails + 1))
  fi
}

# run <env arguments...>: one run of the script, with a fresh stub log
run() {
  rm -f "$tmp/args" "$tmp/bytes"
  rc=0
  env "$@" >"$tmp/out" 2>&1 || rc=$?
  cat "$tmp/out" >>"$tmp/all"
}

calls() { if [ -f "$tmp/args" ]; then wc -l <"$tmp/args" | tr -d ' '; else echo 0; fi; }
is_set() { [ "$rc" -eq 0 ] && [ "$(cat "$tmp/args")" = "$expected" ] && [ "$(cat "$tmp/bytes")" = 16 ]; }
refused() { [ "$rc" -eq 1 ] && [ "$(calls)" = 0 ] && grep -q '^gitlab-secret: ' "$tmp/out"; }
refused_exit_11() { refused && grep -qxF "gitlab-secret: the token command failed (exit 11)" "$tmp/out"; }
both_set() { [ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ] && [ "$(calls)" = 2 ]; }
value_hidden() { ! grep -q glpat-fake-value "$tmp/all"; }

run SBX_SANDBOX_NAME=t1 "$script" gitlab.example.com sbx-cs-abcdefgh printf glpat-fake-value
t "sets the secret" is_set

run SBX_SANDBOX_NAME=t1 "$script" gitlab.example.com sbx-cs-abcdefgh printf 'glpat-fake-value\n'
t "strips one newline" is_set

run SBX_SANDBOX_NAME=t1 "$script" gitlab.example.com sbx-cs-abcdefgh sh -c 'exit 11'
t "fails on a failing command" refused_exit_11

run SBX_SANDBOX_NAME=t1 "$script" gitlab.example.com sbx-cs-abcdefgh true
t "fails on an empty value" refused

run -u SBX_SANDBOX_NAME "$script" gitlab.example.com sbx-cs-abcdefgh printf glpat-fake-value
t "needs the sandbox name" refused

for bad in short -abcdefgh "a'bcdefgh" 'a b c d e f'; do
  run SBX_SANDBOX_NAME=t1 "$script" gitlab.example.com "$bad" printf glpat-fake-value
  t "refuses the placeholder '$bad'" refused
done

for bad in '' https://gitlab.example.com gitlab.example.com/ -gitlab.example.com 'gitlab example.com'; do
  run SBX_SANDBOX_NAME=t1 "$script" "$bad" sbx-cs-abcdefgh printf glpat-fake-value
  t "refuses the host '$bad'" refused
done

run SBX_SANDBOX_NAME=t1 "$script" gitlab.example.com sbx-cs-abcdefgh
t "needs a token command" refused

rm -f "$tmp/args" "$tmp/bytes"
rc1=0 rc2=0
SBX_SANDBOX_NAME=t1 "$script" gitlab.example.com sbx-cs-abcdefgh printf glpat-fake-value >>"$tmp/all" 2>&1 || rc1=$?
SBX_SANDBOX_NAME=t1 "$script" gitlab.example.com sbx-cs-abcdefgh printf glpat-fake-value >>"$tmp/all" 2>&1 || rc2=$?
t "runs twice" both_set

t "never prints the value" value_hidden

if [ "$fails" -gt 0 ]; then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
