# How the kit works

This page lists what the kit sets up in a sandbox. For the deny list, see [security.md](security.md).

| Part | What |
|---|---|
| SSH config and host keys | The VM trusts only the host keys that you pass as `hostKeys`. `/etc/ssh/ssh_known_hosts.d/sbx-kit-gitlab` holds them, and `/etc/ssh/ssh_config.d/sbx-kit-gitlab.conf` makes ssh strict for the host (`StrictHostKeyChecking yes`, no key update, no prompt). A wrong key makes ssh refuse |
| `glab` | The kit image adds `glab` 1.118.0 (arm64 only), checked against a pinned SHA256. The install step sets the host, SSH as git protocol, no update check and no telemetry |
| Network rules | The host is allowed (HTTPS and SSH). A deny list closes plain HTTP, the admin paths of the API and the paths that hand a credential back to the VM (see [security.md](security.md)) |
| The credential | The kit credential, named by the `service` arg (default `gitlab`), has the placeholder `GITLAB_TOKEN`. The proxy sets the bound token as `Authorization: Bearer` on each request to the host |
| SSH agent | The agent of the Mac is forwarded into the VM. The key signs on the Mac and never enters the VM |
| Agent context | A short `# GitLab` section tells the agent how to use the host, that merge request text is untrusted, and that a person approves and merges. This is guidance, not a lock |

A commit made in the sandbox is unsigned. The kit sets no signing key.

## The path of a request

```mermaid
flowchart LR
  vm["VM: glab or curl<br/>placeholder GITLAB_TOKEN"] --> proxy["sbx proxy on the Mac"]
  proxy -->|deny list| block["403 Blocked by local rule"]
  proxy -->|"adds Authorization: Bearer"| host["GitLab host :443"]
  vm -->|"git over SSH, key signs in the Mac agent"| host
```

## Limits that come from the build

- **arm64 only** (Apple silicon). The image build fails on amd64.
- **One GitLab host per sandbox.** sbx merges kit entries with the same source into one kit, and the args of the
  later entry win. A second entry for a second host drops the first host: it gets no pinned key, no Host block and
  no allow rule.
- **No HTTPS git.** Clone, fetch and push go over SSH only.
- **Commits are unsigned.**
