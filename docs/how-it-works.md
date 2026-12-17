# How the kit works

This page lists what the kit sets up in a sandbox. For the deny list, see [security.md](security.md).

The args pick the mode: `hostKeys` turns on SSH, `placeholder` turns on HTTPS, and both together give both. With
neither, the create fails.

| Part | Mode | What |
|---|---|---|
| SSH config and host keys | SSH | The VM trusts only the host keys that you pass as `hostKeys`. `/etc/ssh/ssh_known_hosts.d/sbx-kit-gitlab` holds them, and `/etc/ssh/ssh_config.d/sbx-kit-gitlab.conf` makes ssh strict for the host (`StrictHostKeyChecking yes`, no key update, no prompt). A wrong key makes ssh refuse |
| SSH agent | SSH | The agent of the Mac is forwarded into the VM. The key signs on the Mac and never enters the VM |
| The kit credential | SSH | The kit credential, named by the `service` arg (default `gitlab`), has the env var `SBX_GITLAB_TOKEN`. The proxy sets the bound token as `Authorization: Bearer` on each request to the host |
| git's credential helper | HTTPS | The system git config names `!glab auth git-credential` as the helper for `https://<host>`, after an empty entry that drops broader helpers. glab hands git the placeholder as the password |
| URL rewrite | HTTPS, no `hostKeys` | `url.https://<host>/.insteadOf` turns `git@<host>:` and `ssh://git@<host>/` (and the forms with port 22 and with the SSH port) into HTTPS |
| The custom secret | HTTPS | `host/gitlab-secret` on the Mac sets one custom secret for the sandbox. The proxy swaps the placeholder for the token in the headers `PRIVATE-TOKEN` and `Authorization`, also inside a Basic login |
| `glab` | both | The kit image adds `glab` 1.140.0 (arm64 only), checked against a pinned SHA256. The install step sets the host, the git protocol of the mode, no update check and no telemetry. glab's token in its config is the placeholder, or `proxy-managed` in SSH mode alone |
| Network rules | both | The host is allowed (HTTPS and SSH). A deny list closes plain HTTP, the admin paths of the API and the paths that hand a credential back to the VM (see [security.md](security.md)) |
| Agent context | both | A short `# GitLab` section tells the agent which clone URL form to use, that merge request text is untrusted, and that a person approves and merges. This is guidance, not a lock |

A commit made in the sandbox is unsigned. The kit sets no signing key.

## The path of a request

```mermaid
flowchart LR
  vm["VM: glab, git or curl<br/>glab's token: a placeholder"] --> proxy["sbx proxy on the Mac"]
  proxy -->|deny list| block["403 Blocked by local rule"]
  proxy -->|"SSH mode: adds Authorization: Bearer"| host["GitLab host :443"]
  proxy -->|"HTTPS mode: swaps the placeholder in PRIVATE-TOKEN and Authorization"| host
  vm -->|"SSH mode: git over SSH, key signs in the Mac agent"| host
  mac["Mac: host/gitlab-secret after the create"] -->|"sbx secret set-custom"| proxy
```

In HTTPS mode, git asks glab for a login, glab answers with the placeholder, and git sends it in a Basic login. glab
sends the placeholder in `PRIVATE-TOKEN`. The proxy swaps it in both headers. A kit credential cannot carry both forms
on one host: it sends only its first inject entry ([sbx-releases #596](https://github.com/docker/sbx-releases/issues/596)).

## Limits of the setup

- **arm64 only** (Apple silicon). The image build fails on amd64.
- **One GitLab host per sandbox.** sbx merges kit entries with the same source into one kit, and the args of the
  later entry win. A second entry for a second host drops the first host: it gets no pinned key, no Host block and
  no allow rule.
- **HTTPS mode binds no kit credential.** Its Bearer header would replace git's Basic login.
- **HTTPS mode uses `sbx secret set-custom`**, which sbx marks experimental. A rotated token needs a new sandbox.
- **Commits are unsigned.**
