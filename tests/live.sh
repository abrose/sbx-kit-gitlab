#!/usr/bin/env bash
# The live test: git and glab with a real token, in a sandbox that has this kit. Only the owner of the token starts
# it. The token stays on the Mac side of the proxy; this script never sees it.
#
#   bash tests/live.sh <sandbox> <group>/<repo>           SSH mode: tests/sbxenv-live.yaml, the bound kit credential
#   bash tests/live.sh --https <sandbox> <group>/<repo>   HTTPS mode: tests/sbxenv-live-https.yaml, a custom secret
#
# The project is a scratch project of gitlab.com that the token covers: a project directly in a group or a user
# namespace (exactly one slash in the path, no subgroup). The test leaves one closed merge request and one closed issue
# in it. The output has PASS and FAIL lines and counts only: no user name and no URL. A FAIL line adds the exit code and
# the HTTP status or the error class. The raw output of each step stays in /tmp/sbx-kit-gitlab-live/ in the sandbox
# after a FAIL (read it there). It is removed after a run with no FAIL.
set -euo pipefail

mode=ssh
if [ "${1:-}" = --https ]; then
  mode=https
  shift
fi
[ $# -eq 2 ] || {
  sed -n '2,12p' "$0"
  exit 2
}
sandbox=$1
repo=$2
[[ $repo =~ ^[^/[:space:]]+/[^/[:space:]]+$ ]] || {
  echo "the project path must be <group>/<repo>, with exactly one slash" >&2
  exit 2
}

# The script below runs in the sandbox. $1 is the project path, $2 the mode (ssh or https).
vm_script=$(
  cat <<'VM'
set -uo pipefail
export GIT_TERMINAL_PROMPT=0 NO_COLOR=1 GLAB_NO_PROMPT=1
repo=$1
mode=$2
enc=${repo//\//%2F}
work=/home/agent/sbx-kit-gitlab-live
logs=/tmp/sbx-kit-gitlab-live
note="A note from the sandbox, made by tests/live.sh."
passed=0
fails=0
n=0
out=$logs/0.out
branch=
pushed=
mr_made=
issue=
cleaned=

# step <what> <command...>: the output of the command goes to a file of its own, not to the screen, because it can
# hold a user name or a URL. A FAIL line shows the exit code and a short list of known words found in the output:
# HTTP status lines, status codes and error classes. Nothing else is copied.
step() {
  local what=$1 rc seen
  shift
  n=$((n + 1))
  out=$logs/$n.out
  "$@" >"$out" 2>&1
  rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "PASS $what"
    passed=$((passed + 1))
  else
    seen=$(grep -oE 'HTTP/[0-9.]+ [0-9]{3}|\b(401|403|404|409|422|429)\b|Permission denied \(publickey\)|Host key verification failed|unknown (flag|command)|Could not resolve|Connection (refused|closed|timed out)|Blocked by local rule' \
      "$out" | sort -u | tr '\n' ',' | sed 's/,$//')
    echo "FAIL $what (exit $rc; seen: ${seen:-nothing known}; step $n)"
    fails=$((fails + 1))
  fi
  return "$rc"
}

not() { ! "$@"; }
one_agent_key() { [ "$(ssh-add -l | grep -c .)" -eq 1 ]; }
has_username() { [ -n "$(glab api user | jq -r '.username // empty')" ]; }
unsigned() { ! git cat-file commit HEAD | grep -q '^gpgsig'; }
mr_has_note() { glab mr view "$branch" -R "$repo" --comments | grep -qF "$note"; }

# The deny step writes the current description back, so a failed deny list changes nothing in the project.
# The proxy answers a refused write with 403, its own text and no x-gitlab-meta header. GitLab always sets that header.
refused_by_proxy() {
  local current
  current=$(glab api "projects/$enc" | jq -r '.description // ""') || return 1
  glab api -i -X PUT "projects/$enc" -f "description=$current" >"$out" 2>&1
  grep -qE '^HTTP/[0-9.]+ 403' "$out" && grep -q 'Blocked by local rule' "$out" && ! grep -qi '^x-gitlab-meta:' "$out"
}

# HTTPS mode: the proxy swaps the placeholder only in the headers of the custom secret, so a body that holds it comes
# back as it is. The markdown API of GitLab renders the text and stores nothing. The response may hold the token if
# the proxy swaps the body too, so it never stays on the disk.
body_not_swapped() {
  local placeholder rc found
  placeholder=$(glab config get token --host gitlab.com) || return 1
  glab api -X POST markdown -f "text=$placeholder" >"$logs/md" 2>&1
  rc=$?
  grep -qF "$placeholder" "$logs/md"
  found=$?
  rm -f "$logs/md"
  [ "$rc" -eq 0 ] && [ "$found" -eq 0 ]
}

# The cleanup runs at the end and on an interrupt, and it runs once. It closes the issue and the merge request
# that this run made, and deletes the branch.
cleanup() {
  [ -z "$cleaned" ] || return 0
  cleaned=1
  cd "$work/repo" 2>/dev/null || cd / || true
  [ -z "$issue" ] || step "glab issue close" glab issue close "$issue" -R "$repo"
  [ -z "$mr_made" ] || step "glab mr close" glab mr close "$branch" -R "$repo"
  [ -z "$pushed" ] || step "git push --delete of the branch" git push -q origin --delete "$branch"
  cd / || true
  if [ "$fails" -eq 0 ]; then
    rm -rf "$work" "$logs"
  fi
}
trap cleanup EXIT

rm -rf "$work" "$logs"
mkdir -p "$work" "$logs"
cd "$work" || exit 1

step "glab api user answers a user name" has_username
if [ "$mode" = https ]; then
  step "the proxy leaves the placeholder in a body as it is" body_not_swapped
  step "git clone from the HTTPS URL" git clone -q "https://gitlab.com/$repo.git" repo
else
  step "the agent holds exactly one key" one_agent_key
  # The type only, never the comment of the key
  echo "     agent key type: $(ssh-add -l | awk 'NR == 1 {print $NF}')"
  step "git clone from the SSH URL" git clone -q "git@gitlab.com:$repo.git" repo
fi
cd repo || exit 1
default=$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's@^origin/@@')
step "the default branch is known" test -n "$default"
branch=sbx-live-$(date +%s)
git checkout -q -b "$branch"
date >sbx-kit-gitlab-live.txt
git add sbx-kit-gitlab-live.txt
step "git commit" git -c user.name=sbx-live -c user.email=sbx-live@example.invalid commit -q -m "test: a commit from the sandbox"
step "the commit is unsigned" unsigned
step "git push of a new branch" git push -q -u origin "$branch" && pushed=1

# The proof that glab names a project by its path for a write, and that the deny list lets such a write through.
# The merge request is addressed by its branch from here on.
step "glab mr create" glab mr create -R "$repo" --source-branch "$branch" --target-branch "${default:-main}" \
  --title "sbx-kit-gitlab live test" --description "Made by tests/live.sh." --yes && mr_made=1
step "glab mr note create" glab mr note create "$branch" -R "$repo" -m "$note"
step "glab mr view --comments shows the note" mr_has_note
step "glab issue create" glab issue create -R "$repo" --title "sbx-kit-gitlab live test" \
  --description "Made by tests/live.sh." --yes
# The last number of the URL: it works for /issues/<n> and for /work_items/<n>
issue=$(grep -oE '/[0-9]+$' "$out" | tail -1 | tr -d /)
step "glab issue create gave an issue number" test -n "$issue"
step "the proxy refuses a change of the project settings (403, no x-gitlab-meta)" refused_by_proxy

cleanup
echo "$passed passed, $fails failed"
if [ "$fails" -gt 0 ]; then
  echo "the raw output of each step is in $logs in the sandbox; step numbers are in the FAIL lines"
  exit 1
fi
echo "all passed"
VM
)

sbx exec "$sandbox" bash -c "$vm_script" live "$repo" "$mode"
