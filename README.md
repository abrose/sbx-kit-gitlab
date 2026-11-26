# sbx-kit-gitlab

A [Docker Sandboxes](https://docs.docker.com/ai/sandboxes/) kit (schema 3, mixin). It lets `git` over SSH and the
`glab` CLI work in a sandbox for one GitLab host. The token stays on the Mac side of the sbx proxy. The VM holds only
a placeholder. The SSH key stays in an agent on the Mac.

> [!WARNING]
> The proxy gives **every process in the VM** the full scope of the token on the host, with no header needed. Code in
> the VM can call the API without `glab`. Use the narrowest token you can (see "The token").
>
> The text of a merge request, an issue or a comment is **untrusted input**. An agent that reads it can get an
> instruction from a stranger. Never let such text steer a sandbox that holds a wide token.
>
> A narrow token does **not** make a narrow sandbox. Anything in the VM that can write the repo can run a pipeline:
> a push over SSH, and also the token alone, through the commits API. The pipeline sees every CI variable that is not
> protected, and the VM reads its job log. **Mark each secret CI variable as protected, and protect the default
> branch.** A deploy key does not close this path.
>
> `git` over SSH uses the client key, and that key has the rights of its whole account: the VM can push, also with
> force on unprotected branches, to every project that the account reaches. For a narrow sandbox, make the client key
> a **deploy key with write access on the one project**.
>
> A forwarded SSH agent signs with **every key it holds**. Give sbx a **separate agent** that holds only the client
> key (see "The SSH agent"). Never forward your everyday agent.

## What the kit does

| Part | What |
|---|---|
| SSH config and host keys | The VM trusts only the host keys that you pass as `hostKeys`. `/etc/ssh/ssh_known_hosts.d/sbx-kit-gitlab` holds them, and `/etc/ssh/ssh_config.d/sbx-kit-gitlab.conf` makes ssh strict for the host (`StrictHostKeyChecking yes`, no key update, no prompt). A wrong key makes ssh refuse |
| `glab` | The kit image adds `glab` 1.118.0 (arm64 only), checked against a pinned SHA256. The install step sets the host, SSH as git protocol, no update check and no telemetry |
| Network rules | The host is allowed (HTTPS and SSH). A deny list closes plain HTTP, the admin paths of the API and the paths that hand a credential back to the VM (see "Limits") |
| The credential | The kit credential, named by the `service` arg (default `gitlab`), has the placeholder `GITLAB_TOKEN`. The proxy sets the bound token as `Authorization: Bearer` on each request to the host |
| SSH agent | The agent of the Mac is forwarded into the VM. The key signs on the Mac and never enters the VM |
| Agent context | A short `# GitLab` section tells the agent how to use the host, that merge request text is untrusted, and that a person approves and merges. This is guidance, not a lock |

A commit made in the sandbox is unsigned. The kit sets no signing key.

## The token

1. Create a **project access token** or a **group access token** with the scope `api` only and the shortest expiry
   that you can live with. Give it the role Developer, not Maintainer or Owner. The token then lives in one project
   or one group. On gitlab.com, project and group access tokens need a Premium or Ultimate subscription. Self-managed
   GitLab has them in every tier.
2. Fallback: a personal access token with the scope `api` only. It has the power of your whole account on the host.
   Use it only when a project or group token is not an option, for example on gitlab.com Free. With it, code in the
   VM can mint tokens and read the CI variables of each project that you maintain, through `/api/graphql`. The deny
   list cannot stop that (see "Limits").
3. A fine-grained token is an option only on GitLab 19.2 or newer.
4. Mark each secret CI variable as protected, and protect the default branch. Else any token or key that can write
   the repo can run a pipeline that prints the variable into a job log that the VM reads.
5. Store the token in gopass. The project file below reads it with a command, so the value never stands in a file:

   ```bash
   gopass insert sbx/gitlab-token
   ```

The gopass path `sbx/gitlab-token` is the one that `tests/sbxenv-live.yaml` uses. Change the path in that file if
yours differs.

## Before the first task: GitLab settings

The kit does not block approve or merge. With a token that may merge, any process in the VM can merge: through REST,
through the quick actions `/merge` and `/approve` in a note, and through GraphQL. For merges, the deny list guards
only the settings that form the lock, and only over REST (see "Limits"). GraphQL and a PUT on a project in a subgroup
pass it. The real lock is the role of the token user: a Developer cannot change these settings by any path. A
personal token of a user with the Maintainer or Owner role on the project breaks the lock. Then any process in the
VM can change the settings and merge. Check these settings for each project:

- [ ] Use a token whose user has the Developer role on the project.
- [ ] Protect the target branch with "Allowed to merge: Maintainers" and "Allowed to push: Maintainers" (or "No one"). Turn force push off.
- [ ] Require at least 1 approval.
- [ ] Turn on "Prevent approval by the author".
- [ ] Mark each secret CI variable as protected.

## The SSH agent

Start a **separate** agent. Load only the client key into it. Then point sbx at it.

1. Start the agent on a socket of your choice:

   ```bash
   ssh-agent -a <socket>
   ```

2. Load only the client key, with a lifetime in hours:

   ```bash
   SSH_AUTH_SOCK=<socket> ssh-add -t <hours> <path of the client key>
   ```

3. Tell sbx to forward that agent, and restart the daemon. Run all three commands in the sbx instance that the
   project uses:

   ```bash
   sbx settings set ssh.agentForwardingEnabled true
   sbx settings set ssh.agentSocketPath <socket>
   sbx daemon restart
   ```

After each reboot of the Mac, load the key again **before** you start a sandbox. The separate agent is gone after a
reboot, and with no key `git` over SSH fails fast with "Permission denied (publickey)".

## The host keys

The `hostKeys` arg pins the SSH host keys. Do not take them from `ssh-keyscan` alone: that trusts the first answer.

1. Get the fingerprints from the admin of the host, or from its published list. For gitlab.com that is the page
   "SSH host keys fingerprints" in docs.gitlab.com.
2. Compare them with what the host answers now:

   ```bash
   ssh-keyscan <host> | ssh-keygen -lf -
   ```

3. Pass the keys as `hostKeys`: `<type> <base64>` pairs with commas between them.

   ```text
   ssh-ed25519 AAAA...,ecdsa-sha2-nistp256 AAAA...,ssh-rsa AAAA...
   ```

`tests/sbxenv.yaml` holds the three published keys of gitlab.com as an example.

## The project file

The file of the sbx environment. `quillmart` is a sample name.

```yaml
schemaVersion: "1"
agent: sbx-kit-claude
kits:
  - docker.io/docker/sbx-kit-claude:latest
  - source: git+https://<kit host>/<kit owner>/sbx-kit-gitlab.git#<sha of the commit>
    args:
      host: <host>                      # for example gitlab.com
      hostKeys: >-
        <type> <base64>,<type>
        <base64>
workspace: ./quillmart
# The approval of the kit credential. The service name is the kit arg "service" (default gitlab).
bindings:
  gitlab:
    apiKey:
      domains: [<host>]
secrets:
  gitlab:
    command: /opt/homebrew/bin/gopass show -o sbx/gitlab-token
    snapshot: true
```

- Pin the kit by the SHA of a commit, never by a branch name.
- The `bindings` entry approves the credential for the host. Without it the proxy injects nothing.
- The `secrets` entry tells sbx where the value comes from. `snapshot: true` reads it at create time.
- `kit.allowedSources` in the sbx settings must allow the kit source.
- The first `sbx env create` runs in **the terminal of the owner**, because sbx asks to approve the network rules and
  the binding.

## Args

| Arg | Required | Meaning |
|---|---|---|
| `host` | yes | The GitLab host, for example `gitlab.com` |
| `hostKeys` | yes | The SSH host keys, `<type> <base64>` pairs with commas between them. Types: ed25519, ecdsa-nistp256/384/521, rsa |
| `sshPort` | no | The SSH port of the host, 1 to 65535. Default `22` |
| `service` | no | The name of the kit credential. The project file binds the token to it. Default `gitlab` |

## Limits

**The deny list** is a second lock for a token that is wider than this README asks for. It is not complete. The scope
of the token is the first lock.

- **Ports.** The deny list names `<host>:443`. A deny path rule on a bare host makes sbx inspect every connection to
  it as HTTP, and the proxy then closes SSH (the sbx log says "l7 enforcement unavailable" on port 22). A host that
  serves its API on another HTTPS port gets no deny list. Plain HTTP (port 80) is closed entirely, so the token never
  goes out in clear text.
- **`**` in the rules.** The proxy decodes `%2F` before it matches, so `group%2Fproject` is two or more segments. The
  rules use `**` for the project.
- **Reads that hand back a credential are denied.** Every method, GET too, is refused on `variables`, `triggers`,
  `secure_files`, `cluster_agents` and `pipeline_schedules` below a project, and on `variables` below a group. These
  paths return CI variables, trigger tokens, signing files and agent tokens. The `glab` commands for CI variables,
  schedules and cluster agents do not work in the sandbox.
- **Approve and merge are not blocked.** The deny list guards the settings that lock merges: `protected_branches`,
  `protected_tags`, `push_rule`, `approval_rules`, `approvals` and `approval_settings` of a project. A token with the
  Maintainer role cannot weaken them over REST. It can through GraphQL and by a PUT on a subgroup project. The
  Developer role is the real lock. The deny list does not stop an approve or a merge. See "Before the first task:
  GitLab settings".
- **A path with a denied name.** A write by path is refused on a project, group, branch or file whose path has a
  segment named like a denied name. The denied names are `fork`, `members`, `invitations`, `share`, `hooks`,
  `deploy_keys`, `deploy_tokens`, `access_tokens`, `protected_branches`, `protected_tags`, `remote_mirrors`,
  `integrations`, `services`, `job_token_scope`, `approval_rules`, `approvals`, `approval_settings` and `push_rule`.
  A read is refused too for the credential names `variables`, `triggers`, `secure_files`, `cluster_agents` and
  `pipeline_schedules`: for example the file `ci/variables/x.yml` read through the API, or any read of a project
  named `triggers`. A suffix on the last segment does not help: `hooks.json` and `services.yaml` are refused too.
  There is no workaround by numeric
  id, because a POST on `/projects/<id>/<name>` is refused (the method-override fix: GitLab takes a POST with
  `X-HTTP-Method-Override` or `_method` as PUT or DELETE, so every entry denies POST).
- **A project in a subgroup.** A PUT or DELETE on a project in a subgroup, addressed by its path, is not denied. That PUT
  carries the merge settings. The Developer role of the token user is the lock there.
- **`users/**` is denied.** Harmless user writes such as follow are refused too.
- **The role is the only lock for GraphQL and CI.** With the Developer role, GraphQL cannot mint tokens or read CI
  variables. With a personal token, code in the VM can do both through `/api/graphql`, and the deny list cannot stop
  it: `/api/graphql` is one path for every project, so no rule can bind it without breaking `glab`. A pipeline can
  print a CI variable that is not protected into its job log, whatever the deny list does (see "The token").
- **Known gaps:** `projects/**/runners`, `/api/v4/hooks`, `/api/v4/application/**`, and GraphQL mutations and
  queries.
- **No HTTPS git.** Clone, fetch and push go over SSH only.
- **One GitLab host per sandbox.** sbx merges kit entries with the same source into one kit, and the args of the
  later entry win. A second entry for a second host drops the first host: it gets no pinned key, no Host block and
  no allow rule.
- **arm64 only** (Apple silicon). The image build fails on amd64.
- **Rate limit.** gitlab.com rate-limits requests without a token per IP address. `tests/check.sh` retries once and
  then exits 3 with "gitlab.com rate limit: wait an hour and run again".
- **Commits are unsigned.**

## Tests

`tests/check.sh` needs no token. It creates the sandboxes `check-gitlab` and `check-gitlab-badkey` on the base image
`sbx-stack-base`, asserts the rules, the SSH config and the host keys, and removes both. It reads public projects of
gitlab.com only. Run `build.sh` in `sbx-stack-base` first.

```bash
bash tests/check.sh
```

`tests/live.sh` needs a real token, so only the owner of the token starts it. It runs on a scratch project that the
token covers. It leaves one closed merge request and one closed issue there. Before the run:

- The scratch project is on gitlab.com. The test knows no other host.
- The path is `<group>/<repo>`, with exactly one slash. A project in a subgroup does not work.
- The SSH agent of the sbx instance holds one key, and that key can push to the scratch project (see "The SSH agent").

The test prints PASS and FAIL lines and counts, and no user name and no URL.

```bash
sbx env create --name check-gitlab-live tests/sbxenv-live.yaml
bash tests/live.sh check-gitlab-live <group>/<repo>
sbx env rm --force --name check-gitlab-live tests/sbxenv-live.yaml
```

## License

MIT. See [LICENSE](LICENSE).
