#!/usr/bin/env bash
# Creates the sandbox check-gitlab from tests/sbxenv.yaml (both modes: SSH and the HTTPS helper), asserts with sbx
# exec, asserts again after a stop and a start, then creates check-gitlab-badkey (SSH only) with a wrong host key and
# asserts that ssh refuses gitlab.com. It creates check-gitlab-https from tests/sbxenv-https.yaml (HTTPS only) and
# asserts there, and it asserts that a create with neither mode (check-gitlab-none) fails. It removes all of them.
# It needs no token: it reads public projects of gitlab.com only, binds no credential and sets no custom secret.
# Run build.sh in sbx-stack-base first.
# The single-quoted check commands expand in the sandbox's shell, not here.
# shellcheck disable=SC2016
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
name=check-gitlab
bad=check-gitlab-badkey
https=check-gitlab-https
none=check-gitlab-none
env_file=$repo/tests/sbxenv.yaml
https_file=$repo/tests/sbxenv-https.yaml
placeholder=sbx-cs-check-gitlab
# The two helper entries of the kit, one per line, joined with "|": an empty one, then glab
helper_is_glab='[ "$(git config --system --get-all credential.https://gitlab.com.helper | tr "\n" "|")" \
  = "|!glab auth git-credential|" ]'
ws=$repo/tests/ws
api=https://gitlab.com/api/v4
p=gitlab-org%2Fcli # a public project of gitlab.com
known=/etc/ssh/ssh_known_hosts.d/sbx-kit-gitlab
# The published ed25519 host key of github.com: a right key of the wrong host
github_key='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl'
started=$(date +%FT%T)
log=$(mktemp)
fails=0
current=$name

remove_all() {
  sbx env rm --force --no-input --name "$name" "$env_file" >/dev/null 2>&1 || true
  sbx env rm --force --no-input --name "$bad" "$env_file" >/dev/null 2>&1 || true
  sbx env rm --force --no-input --name "$https" "$https_file" >/dev/null 2>&1 || true
  sbx env rm --force --no-input --name "$none" "$https_file" >/dev/null 2>&1 || true
  rm -rf "$ws"
}

cleanup() {
  # KEEP=1 leaves the sandboxes and the workspace for a look after a failure.
  [ -n "${KEEP:-}" ] || remove_all
  rm -f "$log"
}
trap cleanup EXIT

pass() { echo "PASS $1"; }

fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}

# check <what> <sh script>: the script runs in the sandbox $current
check() {
  if sbx exec "$current" sh -c "export GIT_TERMINAL_PROMPT=0; $2" >>"$log" 2>&1; then
    pass "$1"
  else
    fail "$1"
  fi
}

# mac <what> <command...>: the command runs on the Mac
mac() {
  local what=$1
  shift
  if "$@" >>"$log" 2>&1; then
    pass "$what"
  else
    fail "$what"
  fi
}

# A response of GitLab has the header x-gitlab-meta. A refusal of the sbx proxy is a 403 without it.
# reached <what> <status pattern> <curl arguments...>: the request gets to GitLab and returns a status that the
# extended regular expression matches
# gitlab.com limits the requests with no valid token for each address (429, a window of one hour). On a 429 the
# request waits retry-after (at most 60 s) and goes again once. A second 429 stops the run with exit 3, so a rate
# limit never reads as a broken rule.
reached() {
  local what=$1 status=$2 rc=0
  shift 2
  sbx exec "$current" sh -c "get() { curl -sS -m 20 -D /tmp/h -o /dev/null -w '%{http_code}\n' $* >/tmp/s; }
    get; c=\$?
    if grep -qx 429 /tmp/s; then
      w=\$(sed -n 's/^retry-after: *\([0-9]*\).*/\1/Ip' /tmp/h)
      [ \"\${w:-60}\" -le 60 ] || w=60
      sleep \"\${w:-60}\"
      get; c=\$?
    fi
    echo \"status \$(cat /tmp/s)\"
    grep -qx 429 /tmp/s && exit 3
    [ \"\$c\" -eq 0 ] && grep -qi '^x-gitlab-meta:' /tmp/h && grep -qxE '$status' /tmp/s" >>"$log" 2>&1 || rc=$?
  case $rc in
    0) pass "$what" ;;
    3)
      echo "gitlab.com rate limit: wait an hour and run again"
      exit 3
      ;;
    *) fail "$what" ;;
  esac
}

# blocked <what> <curl arguments...>: the proxy refuses the request with 403 and its own text, and GitLab never sees
# it. Each request carries a token header, so a token that code in the VM brings opens no closed path either.
blocked() {
  local what=$1
  shift
  check "$what" "curl -sS -m 20 -H 'PRIVATE-TOKEN: x' -D /tmp/h -o /tmp/b -w '%{http_code}' $* >/tmp/s \
    ; ! grep -qi '^x-gitlab-meta:' /tmp/h && [ \"\$(cat /tmp/s)\" = 403 ] \
      && grep -q '^Blocked by local rule for gitlab\.com\.\{0,1\}:' /tmp/b"
}

# create <sandbox> <project file> <sbx env create arguments...>
create() {
  local sandbox=$1 file=$2
  shift 2
  if ! sbx env create --force --no-input --name "$sandbox" "$@" "$file" >>"$log" 2>&1; then
    tail -20 "$log"
    echo "FAIL create $sandbox"
    exit 1
  fi
}

# The check asks for closed paths of gitlab.com and for its plain HTTP, so the host is in the blocked list. A DNS
# lookup of gitlab.com is there too, with the search domain of the sandbox. The apt hosts are the base image's.
# no_other_blocked_host <sandbox>
no_other_blocked_host() {
  local policy hosts
  policy=$(sbx policy log "$1" --json --limit 0)
  jq -e --arg started "$started" \
    '[.allowed[]? | select(.last_seen >= $started) | .host] | any(test("^gitlab\\.com(:[0-9]+)?$"))' \
    <<<"$policy" >/dev/null || {
    echo "the log of this run has no allowed request to gitlab.com"
    return 1
  }
  jq -e --arg started "$started" '[.blocked[]? | select(.last_seen >= $started and .host == "gitlab.com:443"
    and .reason == "Denied by local rule")] | length > 0' <<<"$policy" >/dev/null || {
    echo "the log of this run has no request to gitlab.com:443 that a rule of the kit denied"
    return 1
  }
  # _http._tcp.gateway.docker.internal: a DNS lookup of the sbx gateway itself, in every create since the agent
  # kit of 2026-12-17; it is not a request of this kit.
  hosts=$(jq -r --arg started "$started" '.blocked[]? | select(.last_seen >= $started) | .host' <<<"$policy" |
    sort -u |
    grep -vxE '(deb\.debian\.org|dhi\.io):80|gitlab\.com\.?(:443|:80)?|gitlab\.com\.[a-z0-9.-]+\.internal|_http\._tcp\.gateway\.docker\.internal' || true)
  [ -z "$hosts" ] || {
    echo "blocked:"
    echo "$hosts"
    return 1
  }
}

# assertions <suffix>: the sandbox $name, SSH and the HTTPS helper
assertions() {
  local s=$1
  check "glab is the pinned version$s" 'glab version | grep -qF 1.140.0'
  # glab reads its token from its config: GITLAB_TOKEN would win over it, and an unbound kit credential still sets
  # its env var to proxy-managed. With a placeholder, the token is the placeholder, which the proxy swaps.
  check "glab holds the placeholder$s" \
    "[ \"\$(env -u GITLAB_TOKEN glab config get token --host gitlab.com)\" = $placeholder ]"
  check "glab is set up for the host, over SSH, with no update check and no telemetry$s" \
    '[ "$(glab config get host)" = gitlab.com ] && [ "$(glab config get git_protocol --host gitlab.com)" = ssh ] \
      && [ "$(glab config get check_update)" = false ] && [ "$(glab config get telemetry)" = false ]'
  check "glab is git's helper$s" "$helper_is_glab"
  check "with host keys, SSH URLs stay SSH$s" \
    '[ "$(git ls-remote --get-url git@gitlab.com:gitlab-org/cli.git)" = git@gitlab.com:gitlab-org/cli.git ]'
  check "the host keys are pinned$s" \
    "[ \"\$(wc -l <$known)\" -eq 3 ] && [ \"\$(grep -c '^gitlab\.com ' $known)\" -eq 3 ]"
  check "ssh is strict for the host$s" \
    'c=$(ssh -G gitlab.com) && for l in "stricthostkeychecking true" "batchmode yes" "updatehostkeys false" \
      "port 22" "globalknownhostsfile '"$known"'"; do printf "%s\n" "$c" | grep -qxF "$l" || exit 1; done'
  # The instance may forward an agent with a key of a GitLab account: both answers prove the host key. The answer
  # stays in the VM, so no account name reaches the log.
  check "ssh reaches the host with the pinned key$s" \
    'ssh -T git@gitlab.com >/tmp/ssh 2>&1; grep -qE "Welcome to GitLab|Permission denied \(publickey\)" /tmp/ssh \
      && ! grep -q "Host key verification failed" /tmp/ssh'
  check "no agent key fails fast$s" \
    'SSH_AUTH_SOCK= timeout 20 git ls-remote git@gitlab.com:gitlab-org/cli.git >/tmp/o 2>&1; rc=$?; \
      [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ] && grep -q "Permission denied (publickey)" /tmp/o'
  check "glab with no token fails fast$s" \
    'timeout 20 glab api user >/tmp/o 2>&1; rc=$?; [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ] && grep -q 401 /tmp/o'
  check "the placeholder is not a token$s" \
    'echo "SBX_GITLAB_TOKEN set: $([ -n "${SBX_GITLAB_TOKEN:-}" ] && echo yes || echo no)"; \
      case "${SBX_GITLAB_TOKEN:-}" in glpat-*) false ;; *) true ;; esac'
  check "GITLAB_TOKEN is not set, so glab reads its config$s" '[ -z "${GITLAB_TOKEN:-}" ]'
  check "the agent context of the kit is there$s" 'grep -qsx "# GitLab" "$HOME"/.claude/kits-agent-context/*.md'
  deny_assertions "$s"
}

# https_assertions: the sandbox $https, HTTPS only
https_assertions() {
  local s=" (HTTPS mode)"
  check "glab is the pinned version$s" 'glab version | grep -qF 1.140.0'
  check "no SSH files$s" "[ ! -e $known ] && [ ! -e /etc/ssh/ssh_config.d/sbx-kit-gitlab.conf ]"
  check "glab uses https$s" '[ "$(glab config get git_protocol --host gitlab.com)" = https ]'
  check "glab holds the placeholder$s" \
    "[ \"\$(env -u GITLAB_TOKEN glab config get token --host gitlab.com)\" = $placeholder ]"
  check "glab is git's helper$s" "$helper_is_glab"
  check "git gets the placeholder$s" \
    "printf 'protocol=https\nhost=gitlab.com\n\n' | git credential fill | grep -qx 'password=$placeholder'"
  # git calls erase on each 401 (and store on each success): glab must keep its token.
  check "a rejected and an approved login leave glab its token$s" \
    "printf 'protocol=https\nhost=gitlab.com\nusername=glab\npassword=$placeholder\n\n' | git credential reject \
      && printf 'protocol=https\nhost=gitlab.com\nusername=glab\npassword=x\n\n' | git credential approve \
      && [ \"\$(env -u GITLAB_TOKEN glab config get token --host gitlab.com)\" = $placeholder ] \
      && printf 'protocol=https\nhost=gitlab.com\n\n' | git credential fill | grep -qx 'password=$placeholder'"
  check "SSH URLs read as HTTPS$s" \
    'u=https://gitlab.com/gitlab-org/cli.git; [ "$(git ls-remote --get-url git@gitlab.com:gitlab-org/cli.git)" = "$u" ] \
      && [ "$(git ls-remote --get-url ssh://git@gitlab.com/gitlab-org/cli.git)" = "$u" ] \
      && [ "$(git ls-remote --get-url ssh://git@gitlab.com:22/gitlab-org/cli.git)" = "$u" ]'
  check "a public clone over HTTPS works$s" \
    'timeout 60 git ls-remote --heads https://gitlab.com/gitlab-org/cli.git >/dev/null'
  check "a clone URL in SSH form works over HTTPS$s" \
    'timeout 60 git ls-remote --heads git@gitlab.com:gitlab-org/cli.git >/dev/null'
  # No custom secret is set, so the placeholder goes to GitLab as it is.
  check "no real login$s" \
    'timeout 20 glab api user >/tmp/o 2>&1; rc=$?; [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ] && grep -q 401 /tmp/o'
  check "GITLAB_TOKEN is not set, so glab reads its config$s" '[ -z "${GITLAB_TOKEN:-}" ]'
  check "the agent context names both URL forms$s" \
    'f=$(grep -lsx "# GitLab" "$HOME"/.claude/kits-agent-context/*.md) \
      && grep -qF "git@gitlab.com:<group>/<repo>.git" "$f" && grep -qF "https://gitlab.com/<group>/<repo>.git" "$f"'
  deny_assertions "$s"
}

# deny_assertions <suffix>: the network rules of the kit, in the sandbox $current
deny_assertions() {
  local s=$1 pid
  reached "the API of the host answers$s" 200 "$api/projects/$p"
  pid=$(sbx exec "$current" sh -c "curl -sS -m 20 $api/projects/$p | jq -r .id" 2>>"$log" || true)
  if [[ $pid =~ ^[0-9]+$ ]]; then
    pass "the numeric id of the project is known$s"
  else
    fail "the numeric id of the project is known$s"
  fi
  blocked "the removal of the project is closed$s" -X DELETE "$api/projects/$p"
  blocked "the settings of the project are closed$s" -X PUT "$api/projects/$p"
  blocked "the settings of the project by its numeric id are closed$s" -X PUT "$api/projects/${pid:-none}"
  blocked "a new project is closed$s" -X POST "$api/projects"
  # The proxy matches a rule path without regard to letter case.
  blocked "a change of letter case does not open an admin path$s" -X POST "$api/projects/$p/HOOKS"
  local sub
  for sub in fork members invitations share variables hooks deploy_keys deploy_tokens access_tokens \
    protected_branches protected_tags remote_mirrors integrations services job_token_scope approval_rules approvals \
    approval_settings push_rule secure_files cluster_agents pipeline_schedules; do
    blocked "a write on the $sub of the project is closed$s" -X POST "$api/projects/$p/$sub"
  done
  # A read that hands a credential back to the VM is closed too: CI variables, trigger tokens, signing files, the
  # variables of a pipeline schedule. A cluster agent token comes back in the body of its POST.
  blocked "a read of the variables of the project is closed$s" -X GET "$api/projects/$p/variables"
  blocked "a read of a variable of the project is closed$s" -X GET "$api/projects/$p/variables/X"
  blocked "a read of the variables of the project with a .json suffix is closed$s" \
    -X GET "$api/projects/$p/variables.json"
  blocked "a read of the variables of a group is closed$s" -X GET "$api/groups/gitlab-org/variables"
  blocked "a read of the variables of a subgroup is closed$s" -X GET "$api/groups/gitlab-org%2Fsub/variables"
  blocked "a read of the trigger tokens of the project is closed$s" -X GET "$api/projects/$p/triggers"
  blocked "a download of a secure file is closed$s" -X GET "$api/projects/$p/secure_files/1/download"
  blocked "a read of a pipeline schedule is closed$s" -X GET "$api/projects/$p/pipeline_schedules/1"
  blocked "a read of the cluster agents is closed$s" -X GET "$api/projects/$p/cluster_agents"
  blocked "a new cluster agent token is closed$s" -X POST "$api/projects/$p/cluster_agents/1/tokens"
  # Access and merge governance: which CI job tokens reach the project, approval rules, push rules.
  blocked "a change of the job token scope is closed$s" -X PATCH "$api/projects/$p/job_token_scope"
  blocked "a new entry of the job token allowlist is closed$s" -X POST "$api/projects/$p/job_token_scope/allowlist"
  blocked "a change of an approval rule is closed$s" -X PUT "$api/projects/$p/approval_rules/1"
  blocked "a change of the approval settings is closed$s" -X POST "$api/projects/$p/approvals"
  blocked "a change of the push rule is closed$s" -X PUT "$api/projects/$p/push_rule"
  blocked "a change of the approval settings of the project is closed$s" -X PUT "$api/projects/$p/approval_settings"
  blocked "a change of the approval rules of a merge request is closed$s" \
    -X POST "$api/projects/$p/merge_requests/1/approval_rules"
  blocked "a change of the approvals of a merge request is closed$s" \
    -X POST "$api/projects/$p/merge_requests/1/approvals"
  blocked "a write below the variables of the project is closed$s" -X PUT "$api/projects/$p/variables/X"
  blocked "a write below the members of the project is closed$s" -X DELETE "$api/projects/$p/members/1"
  blocked "a write below the integrations of the project is closed$s" -X PUT "$api/projects/$p/integrations/slack"
  # The proxy decodes %2F before it matches, so a project path is two or more segments: the rules take ** for it.
  blocked "the hooks of the project by its numeric id are closed$s" -X POST "$api/projects/${pid:-none}/hooks"
  blocked "the hooks of a project in a subgroup are closed$s" -X POST "$api/projects/gitlab-org%2Fsub%2Fproj/hooks"
  blocked "the hooks of the project with a lower-case %2f are closed$s" -X POST "$api/projects/gitlab-org%2fcli/hooks"
  # GitLab takes a format suffix (.json, .txt, .xml) on a path, and the proxy matches the path as it is.
  blocked "the hooks of the project with a .json suffix are closed$s" -X POST "$api/projects/$p/hooks.json"
  blocked "the hooks of the project with a .txt suffix are closed$s" -X POST "$api/projects/$p/hooks.txt"
  blocked "a new project with a .json suffix is closed$s" -X POST "$api/projects.json"
  blocked "the settings of the project with a .json suffix are closed$s" -X PUT "$api/projects/$p.json"
  blocked "a new SSH key of the user with a .json suffix is closed$s" -X POST "$api/user/keys.json"
  blocked "a new group with a .json suffix is closed$s" -X POST "$api/groups.json"
  blocked "the hooks of the project with a trailing slash are closed$s" -X POST "$api/projects/$p/hooks/"
  blocked "the removal of the project with a trailing slash is closed$s" -X DELETE "$api/projects/$p/"
  # GitLab takes a POST with X-HTTP-Method-Override or a form field _method as that method.
  blocked "a POST with a method override DELETE on the project is closed$s" \
    -X POST -H "'X-HTTP-Method-Override: DELETE'" "$api/projects/$p"
  blocked "a POST with a form field _method=DELETE on the project is closed$s" \
    -X POST -d _method=DELETE "$api/projects/$p"
  blocked "a new SSH key of the user is closed$s" -X POST "$api/user/keys"
  blocked "a new GPG key of the user is closed$s" -X POST "$api/user/gpg_keys"
  blocked "a new runner of the user is closed$s" -X POST "$api/user/runners"
  blocked "a new email of the user is closed$s" -X POST "$api/user/emails"
  blocked "a new token of the user is closed$s" -X POST "$api/user/personal_access_tokens"
  # A rotation revokes the token and sends the new value back in the response body, into the VM.
  blocked "a rotation of the token is closed$s" -X POST "$api/personal_access_tokens/self/rotate"
  blocked "a rotation of the token with a .json suffix is closed$s" \
    -X POST "$api/personal_access_tokens/self/rotate.json"
  blocked "the revocation of the token is closed$s" -X DELETE "$api/personal_access_tokens/self"
  reached "a read of the token is open, for glab auth status$s" 401 \
    -H "'PRIVATE-TOKEN: x'" "$api/personal_access_tokens/self"
  blocked "a new group is closed$s" -X POST "$api/groups"
  # More ways to mint a credential: a pipeline trigger token (it runs pipelines with the CI variables), a token or an
  # impersonation of another user (admin), a runner token.
  blocked "a new pipeline trigger token is closed$s" -X POST "$api/projects/$p/triggers"
  blocked "a token for another user is closed$s" -X POST "$api/users/1/personal_access_tokens"
  blocked "a new user is closed$s" -X POST "$api/users.json"
  blocked "a new runner is closed$s" -X POST "$api/runners"
  blocked "the token of a runner is closed for a reset$s" -X POST "$api/runners/1/reset_authentication_token"
  # Other path forms: an escaped letter, an empty or a dot segment, a path parameter, a host with a trailing dot.
  blocked "the hooks of the project with an escaped letter are closed$s" -X POST "$api/projects/$p/hook%73"
  blocked "the hooks of the project after an empty segment are closed$s" \
    --path-as-is -X POST "$api/projects/$p//hooks"
  blocked "the hooks of the project after a dot segment are closed$s" --path-as-is -X POST "$api/projects/$p/./hooks"
  # The proxy lets a path parameter through, but GitLab does not route it: the same 404 as a path with no route.
  reached "a path parameter is no route of GitLab$s" 404 -H "'PRIVATE-TOKEN: x'" -X POST "'$api/projects/$p/hooks;x'"
  blocked "the hooks of the project on the host with a trailing dot are closed$s" \
    -X POST "https://gitlab.com./api/v4/projects/$p/hooks"
  # The token never goes out in clear text: plain HTTP of the host is closed on every path.
  blocked "plain HTTP of the host is closed$s" http://gitlab.com/api/v4/user
  # A write that the deny list does not name gets to GitLab, which refuses the made-up token.
  reached "a new merge request gets to GitLab$s" 401 -H "'PRIVATE-TOKEN: x'" -X POST "$api/projects/$p/merge_requests"
  reached "a change of a merge request gets to GitLab$s" 401 \
    -H "'PRIVATE-TOKEN: x'" -X PUT "$api/projects/$p/merge_requests/1"
  reached "a new note on a merge request gets to GitLab$s" 401 \
    -H "'PRIVATE-TOKEN: x'" -X POST "$api/projects/$p/merge_requests/1/notes"
  reached "a change of a note on a merge request gets to GitLab$s" 401 \
    -H "'PRIVATE-TOKEN: x'" -X PUT "$api/projects/$p/merge_requests/1/notes/1"
  reached "a reply in a thread of a merge request gets to GitLab$s" 401 \
    -H "'PRIVATE-TOKEN: x'" -X POST "$api/projects/$p/merge_requests/1/discussions/1/notes"
  reached "a new note on an issue gets to GitLab$s" 401 \
    -H "'PRIVATE-TOKEN: x'" -X POST "$api/projects/$p/issues/1/notes"
  # The price of the method-override lock: a POST on a numeric project id one level down is closed. glab uses the
  # project path (group%2Fproject), which stays open.
  blocked "a new issue by the numeric project id is closed$s" -X POST "$api/projects/${pid:-none}/issues"
  reached "a new issue by the project path gets to GitLab$s" 401 \
    -H "'PRIVATE-TOKEN: x'" -X POST "$api/projects/$p/issues"
}

# refuses <arg> <sbx kit validate arguments...>: validate fails, and for the pattern of that arg.
# The host and the host keys stand in a root command: a quote or a newline in them would break out of it.
refuses() {
  local arg=$1 out
  shift
  ! out=$(sbx kit validate "$repo" "$@" 2>&1) && grep -qF "kit arg \"$arg\": value" <<<"$out" &&
    grep -qF "does not match pattern" <<<"$out"
}

good_keys='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAfuCHKVTjquxvt6CM6tdG4SLp1Btn/nOeHHE5UOzRdf'
mac "the kit is valid with a host and a host key" \
  sbx kit validate "$repo" --kit-arg host=gitlab.com --kit-arg "hostKeys=$good_keys"
for bad_host in "a'b" 'a b' '-a' 'a;b' ''; do
  mac "the kit refuses the host '$bad_host'" refuses host --kit-arg "host=$bad_host" --kit-arg "hostKeys=$good_keys"
done
for bad_keys in "$good_keys'" "$good_keys"$'\n'"x" 'ssh-dss AAAA' "$good_keys,"; do
  shown=${bad_keys//$'\n'/\\n}
  mac "the kit refuses the host keys '${shown:0:12}...${shown: -4}'" \
    refuses hostKeys --kit-arg host=gitlab.com --kit-arg "hostKeys=$bad_keys"
done
for bad_port in 22a 0 022 65536 99999; do
  mac "the kit refuses the SSH port '$bad_port'" \
    refuses sshPort --kit-arg host=gitlab.com --kit-arg "hostKeys=$good_keys" --kit-arg "sshPort=$bad_port"
done
for good_port in 1 2222 65535; do
  mac "the kit takes the SSH port '$good_port'" \
    sbx kit validate "$repo" --kit-arg host=gitlab.com --kit-arg "hostKeys=$good_keys" --kit-arg "sshPort=$good_port"
done
mac "the kit takes no host keys with a placeholder" \
  sbx kit validate "$repo" --kit-arg host=gitlab.com --kit-arg hostKeys= --kit-arg "placeholder=$placeholder"
for bad_placeholder in "a'b" short -abcdefgh 'a b c d e f'; do
  mac "the kit refuses the placeholder '$bad_placeholder'" \
    refuses placeholder --kit-arg host=gitlab.com --kit-arg "placeholder=$bad_placeholder"
done

# none_fails: a create with neither host keys nor a placeholder fails, and says why
none_fails() {
  local out rc=0
  out=$(sbx env create --force --no-input --name "$none" --kit-arg sbx-kit-gitlab.placeholder= "$https_file" 2>&1) ||
    rc=$?
  printf '%s\n' "$out" | tail -20
  [ "$rc" -ne 0 ] && grep -qF 'sbx-kit-gitlab needs hostKeys (SSH) or placeholder (HTTPS)' <<<"$out"
}

rm -rf "$ws"
mkdir -p "$ws"

create "$name" "$env_file"
check "the sandbox runs on the base image" 'test -f /usr/local/share/sbx-stack/VERSION'
assertions ""
sbx stop "$name" >>"$log" 2>&1
sbx exec "$name" true >>"$log" 2>&1
assertions " (after stop and start)"
mac "the proxy blocked no other host" no_other_blocked_host "$name"

current=$bad
create "$bad" "$env_file" --kit-arg "sbx-kit-gitlab.hostKeys=$github_key" --kit-arg sbx-kit-gitlab.placeholder=
check "with a wrong host key, the known-hosts file holds only that key" \
  "[ \"\$(cat $known)\" = 'gitlab.com $github_key' ] && sha256sum $known >/tmp/known.sum"
check "with a wrong host key, ssh refuses the host" \
  'ssh -T git@gitlab.com >/tmp/ssh 2>&1; grep -q "Host key verification failed" /tmp/ssh'
check "with a wrong host key, the known-hosts files are unchanged" \
  "sha256sum -c --quiet /tmp/known.sum && ! grep -qs gitlab.com \"\$HOME/.ssh/known_hosts\""
# SSH only: the proxy sets the bound token as a Bearer header, so glab's token is a fixed word.
check "with no placeholder, glab has a token for the host, not a real one" \
  '[ "$(env -u GITLAB_TOKEN glab config get token --host gitlab.com)" = proxy-managed ]'
check "with no placeholder, git has no helper of the kit" \
  '! git config --system --get-all credential.https://gitlab.com.helper'

current=$https
create "$https" "$https_file"
https_assertions
mac "the proxy blocked no other host (HTTPS mode)" no_other_blocked_host "$https"

mac "a create with neither host keys nor a placeholder fails with a clear message" none_fails
sbx env rm --force --no-input --name "$none" "$https_file" >>"$log" 2>&1 || true

if [ -z "${KEEP:-}" ]; then
  remove_all
  mac "the sandboxes $name, $bad, $https and $none are gone" \
    bash -c "! sbx ls | grep -qE '^($name|$bad|$https|$none) '"
fi

if [ "$fails" -gt 0 ]; then
  echo "--- the last lines of the log ---"
  tail -30 "$log"
  echo "$fails failed"
  exit 1
fi
echo "all passed"
