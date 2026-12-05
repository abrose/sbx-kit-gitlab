# sbx-kit-gitlab

A [Docker Sandboxes](https://docs.docker.com/ai/sandboxes/) kit (schema 3, mixin) for people who run a coding agent in
an sbx sandbox and want it to work with one GitLab host. With this kit, `git` over SSH and the `glab` CLI work in the
sandbox. The token stays on the Mac side of the sbx proxy. The VM holds only a placeholder. The SSH key stays in an
agent on the Mac.

> [!WARNING]
> The proxy gives **every process in the VM** the full scope of the token on the host, with no header needed. Code in
> the VM can call the API without `glab`. Use the narrowest token you can (see [The token](#the-token)).
>
> The text of a merge request, an issue or a comment is **untrusted input**. An agent that reads it can get an
> instruction from a stranger. Never let such text steer a sandbox that holds a wide token.
>
> Give sbx a **separate SSH agent** that holds only the client key (see [The SSH agent](#the-ssh-agent)). Never forward
> your everyday agent. A forwarded agent signs with every key it holds.
>
> The kit does not block approve or merge. The role of the token user is the merge lock: use a token whose user has
> the **Developer** role (see [Before the first task: GitLab settings](#before-the-first-task-gitlab-settings)).
>
> A narrow token does not make a narrow sandbox. Any process that can write the repo can run a pipeline. Mark each
> secret CI variable as **protected**, and protect the default branch (see [Limits](#limits)).

## What you get

- `git` clone, fetch and push over SSH to one GitLab host. The VM trusts only the host keys that you pin.
- `glab` for merge requests, issues and comments, with the token added by the sbx proxy. The VM never sees the token.
- A network deny list that closes plain HTTP and the admin paths of the GitLab API.
- A short note for the agent: how to use the host, that merge request text is untrusted, and that a person approves
  and merges.

A commit made in the sandbox is unsigned. The kit sets no signing key.

## Quick start

1. Use sbx v0.54.0 or newer (the version the tests ran on). Check that `kit.allowedSources` in the sbx settings
   allows the kit source.
2. Create a token and store it in gopass (see [The token](#the-token)).
3. Set the GitLab settings of the project (see
   [Before the first task: GitLab settings](#before-the-first-task-gitlab-settings)).
4. Start a separate SSH agent and tell sbx to use it (see [The SSH agent](#the-ssh-agent)).
5. Get and check the host keys of your GitLab host (see [The host keys](#the-host-keys)).
6. Write the project file (see [The project file](#the-project-file)).
7. Create the sandbox in your own terminal. sbx asks you to approve the network rules and the binding:

   ```bash
   sbx env create --name <name> <project file>
   ```

## The token

1. Create a **project access token** or a **group access token** with the scope `api` only and the shortest expiry
   that you can live with. Give it the role Developer, not Maintainer or Owner. The token then lives in one project
   or one group. On gitlab.com, project and group access tokens need a Premium or Ultimate subscription. Self-managed
   GitLab has them in every tier.
2. Fallback: a personal access token with the scope `api` only. It has the power of your whole account on the host.
   Use it only when a project or group token is not an option, for example on gitlab.com Free. With it, code in the
   VM can mint tokens and read the CI variables of each project that you maintain, through `/api/graphql`. The deny
   list cannot stop that (see [docs/security.md](docs/security.md)).
3. A fine-grained token is an option only on GitLab 19.2 or newer.
4. Mark each secret CI variable as protected, and protect the default branch. Else any token or key that can write
   the repo can run a pipeline that prints the variable into a job log that the VM reads.
5. Store the token in gopass. The project file below reads it with a command, so the value never stands in a file:

   ```bash
   gopass insert sbx/gitlab-token
   ```

If your gopass path differs, use the same path in the `secrets` entry of the project file.

## Before the first task: GitLab settings

The kit does not block approve or merge. With a token that may merge, any process in the VM can merge: through REST,
through the quick actions `/merge` and `/approve` in a note, and through GraphQL. The real lock is the role of the
token user. A Developer cannot change the merge settings by any path. A personal token of a user with the Maintainer
or Owner role on the project breaks the lock. Then any process in the VM can change the settings and merge. For the
reasons, see [docs/security.md](docs/security.md). Check these settings for each project:

- [ ] Use a token whose user has the Developer role on the project.
- [ ] Protect the target branch with "Allowed to merge: Maintainers" and "Allowed to push: Maintainers" (or "No one").
  Turn force push off.
- [ ] Require at least 1 approval.
- [ ] Turn on "Prevent approval by the author".
- [ ] Mark each secret CI variable as protected.

## The SSH agent

`git` over SSH uses the client key. That key has the rights of its whole account: the VM can push, also with force on
unprotected branches, to every project that the account reaches. For a narrow sandbox, make the client key a
**deploy key with write access on the one project**. A deploy key does not stop a pipeline run (see
[Limits](#limits)).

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
  - source: git+https://github.com/abrose/sbx-kit-gitlab.git   # newest commit of main; add #ref=<sha> to keep one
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
- The first `sbx env create` runs in **your own terminal**, because sbx asks to approve the network rules and
  the binding.

## Args

| Arg | Required | Meaning |
|---|---|---|
| `host` | yes | The GitLab host, for example `gitlab.com` |
| `hostKeys` | yes | The SSH host keys, `<type> <base64>` pairs with commas between them. Types: ed25519, ecdsa-nistp256/384/521, rsa |
| `sshPort` | no | The SSH port of the host, 1 to 65535. Default `22` |
| `service` | no | The name of the kit credential. The project file binds the token to it. Default `gitlab` |

## Limits

The deny list is a second lock. The scope and the role of the token are the first lock. Each point below has its
detail in [docs/security.md](docs/security.md).

- **One GitLab host per sandbox.** A second entry of the kit for a second host drops the first host.
- **No HTTPS git.** Clone, fetch and push go over SSH only.
- **Merges are guarded by GitLab settings and the token role.** The kit does not block approve or merge.
- **The deny list is not complete.** It closes the admin paths of the REST API. GraphQL passes it. A path that
  contains a denied name, such as `hooks` or `members`, is refused for writes.
- **A pipeline can leak CI variables that are not protected.** Any process that can write the repo can run one.
- **`glab` commands for CI variables, schedules and cluster agents do not work.** Their API paths are closed.
- **arm64 only** (Apple silicon). The image build fails on amd64.
- **Commits are unsigned.**

## More

- [docs/security.md](docs/security.md) - the deny list in depth, the merge lock, the ports.
- [docs/how-it-works.md](docs/how-it-works.md) - what the kit installs in the sandbox.
- [docs/testing.md](docs/testing.md) - the two test scripts and what they cover.

## License

MIT. See [LICENSE](LICENSE).
