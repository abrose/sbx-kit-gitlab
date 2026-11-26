#!/usr/bin/env bash
# The live test: git over SSH and glab with a real token, in a sandbox that has this kit and a bound gitlab secret.
# Only the owner of the token starts it. The token stays on the Mac side of the proxy; this script never sees it.
#
#   bash tests/live.sh <sandbox> <group>/<repo>
#
# The project is a scratch project of gitlab.com that the token covers (a project access token with the scope api).
# The test leaves one closed merge request and one closed issue in it. The output has PASS and FAIL lines and counts
# only: no user name and no URL. The raw output of the last step stays in /tmp/sbx-kit-gitlab-live.out in the sandbox
# until the end of the run.
set -euo pipefail

[ $# -eq 2 ] || {
  sed -n '2,9p' "$0"
  exit 2
}
sandbox=$1
repo=$2

# The script below runs in the sandbox. $1 is the project path.
vm_script=$(
  cat <<'VM'
set -uo pipefail
export GIT_TERMINAL_PROMPT=0 NO_COLOR=1 GLAB_NO_PROMPT=1
repo=$1
enc=${repo//\//%2F}
work=/home/agent/sbx-kit-gitlab-live
out=/tmp/sbx-kit-gitlab-live.out
note="A note from the sandbox, made by tests/live.sh."
passed=0
fails=0

# step <what> <command...>: the output of the command is not printed, because it can hold a user name or a URL
step() {
  local what=$1
  shift
  if "$@" >"$out" 2>&1; then
    echo "PASS $what"
    passed=$((passed + 1))
  else
    echo "FAIL $what"
    fails=$((fails + 1))
  fi
}

not() { ! "$@"; }
one_agent_key() { [ "$(ssh-add -l | grep -c .)" -eq 1 ]; }
has_username() { [ -n "$(glab api user | jq -r '.username // empty')" ]; }
# The proxy answers with its own 403 and no x-gitlab-meta header. GitLab answers with that header.
refused_by_proxy() {
  glab api -i -X PUT "projects/$enc" -f description=x >"$out" 2>&1
  [ -s "$out" ] && grep -q '403' "$out" && ! grep -qi '^x-gitlab-meta:' "$out"
}
unsigned() { ! git cat-file commit HEAD | grep -q '^gpgsig'; }
mr_has_note() { glab mr view "$mr" -R "$repo" --comments | grep -qF "$note"; }

rm -rf "$work"
mkdir -p "$work"
cd "$work" || exit 1

step "glab api user answers a user name" has_username
step "the agent holds exactly one key" one_agent_key
# The type only, never the comment of the key
echo "     agent key type: $(ssh-add -l | awk 'NR == 1 {print $NF}')"
step "git clone from the SSH URL" git clone -q "git@gitlab.com:$repo.git" repo
cd repo || exit 1
default=$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's@^origin/@@')
step "the default branch is known" test -n "$default"
branch=sbx-live-$(date +%s)
git checkout -q -b "$branch"
date >sbx-kit-gitlab-live.txt
git add sbx-kit-gitlab-live.txt
step "git commit" git -c user.name=sbx-live -c user.email=sbx-live@example.invalid commit -q -m "test: a commit from the sandbox"
step "the commit is unsigned" unsigned
step "git push of a new branch" git push -q -u origin "$branch"

# The proof that glab names a project by its path for a write, and that the deny list lets such a write through
step "glab mr create" glab mr create -R "$repo" --source-branch "$branch" --target-branch "${default:-main}" \
  --title "sbx-kit-gitlab live test" --description "Made by tests/live.sh." --yes
mr=$(grep -oE 'merge_requests/[0-9]+' "$out" | grep -oE '[0-9]+$' | tail -1)
step "glab mr create gave a merge request number" test -n "$mr"
step "glab mr note" glab mr note "${mr:-0}" -R "$repo" -m "$note"
step "glab mr view --comments shows the note" mr_has_note
step "glab issue create" glab issue create -R "$repo" --title "sbx-kit-gitlab live test" \
  --description "Made by tests/live.sh." --yes
issue=$(grep -oE 'issues/[0-9]+' "$out" | grep -oE '[0-9]+$' | tail -1)
step "glab issue create gave an issue number" test -n "$issue"
step "the proxy refuses a change of the project settings (403, no x-gitlab-meta)" refused_by_proxy

step "glab issue close" glab issue close "${issue:-0}" -R "$repo"
step "glab mr close" glab mr close "${mr:-0}" -R "$repo"
step "git push --delete of the branch" git push -q origin --delete "$branch"

cd /
rm -rf "$work" "$out"
echo "$passed passed, $fails failed"
[ "$fails" -eq 0 ] || exit 1
echo "all passed"
VM
)

sbx exec "$sandbox" bash -c "$vm_script" live "$repo"
