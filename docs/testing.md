# Testing

The kit has three test scripts. Two need no token. The live test needs a real token and a scratch project.

## `tests/check.sh` - no token

`tests/check.sh` creates sandboxes on the base image [`sbx-stack-base`](https://github.com/abrose/sbx-stack-base),
asserts the rules, the SSH config, the host keys and the HTTPS setup, and removes them all. It reads public projects of
gitlab.com only. It binds no credential and sets no custom secret.

| Sandbox | Project file | Mode |
|---|---|---|
| `check-gitlab` | `tests/sbxenv.yaml` (the three published host keys of gitlab.com and a placeholder) | both |
| `check-gitlab-badkey` | `tests/sbxenv.yaml`, with a key of github.com and no placeholder | SSH only |
| `check-gitlab-https` | `tests/sbxenv-https.yaml` (a placeholder, no host keys) | HTTPS only |
| `check-gitlab-none` | `tests/sbxenv-https.yaml`, with no placeholder | neither: the create must fail |

Run `build.sh` in `sbx-stack-base` first. Then run:

```bash
bash tests/check.sh
```

Set `KEEP=1` to leave the sandboxes and the workspace for a look after a failure.

### What it covers

1. **The arg patterns.** `sbx kit validate` accepts a good host, good host keys and the ports 1, 2222 and 65535. It
   refuses a host with a quote, a space, a leading dash, a semicolon or nothing. It refuses host keys with a quote, a
   newline, an unknown type or a trailing comma. It refuses the ports `22a`, `0`, `022`, `65536` and `99999`. It
   accepts empty host keys with a placeholder, and refuses the placeholders `a'b`, `short`, `-abcdefgh` and
   `a b c d e f`.
2. **The sandbox setup** of `check-gitlab`, before and after a stop and a start:
   - `glab` is the pinned version, and is set up for the host over SSH, with no update check and no telemetry.
   - glab holds the placeholder, glab is git's helper, and SSH URLs stay SSH.
   - The host keys are pinned, and ssh is strict for the host.
   - ssh reaches the host with the pinned key. With no agent key, `git` fails fast with "Permission denied (publickey)".
   - The API of the host answers. `glab` with no token fails fast with 401.
   - The placeholder is not a token. The agent context of the kit is there.
3. **The deny list**, with a made-up token header on each request. A closed path returns 403 with the text "Blocked by
   local rule" and no `x-gitlab-meta` header, so GitLab never sees it. It covers:
   - the removal and the settings of a project, by path and by numeric id, and a new project
   - a write on each denied name below a project, and reads that hand back a credential
   - the merge lock paths, the job token scope, the user paths, token rotation, runners and new users
   - the path forms: `.json` and `.txt` suffixes, a trailing slash, lower-case `%2f`, a subgroup path, an escaped
     letter, an empty and a dot segment, a trailing dot on the host, and a change of letter case
   - the method override (`X-HTTP-Method-Override` and `_method`)
   - plain HTTP of the host
4. **What stays open.** A read of the token (for `glab auth status`) and a new merge request, a note, a thread reply
   or an issue by project path reach GitLab, which refuses the made-up token with 401. A path parameter is no route of
   GitLab (404). A new issue by numeric project id is closed (the price of the method-override lock).
5. **No other blocked host.** The policy log of the run shows allowed requests to gitlab.com, requests that a rule of
   the kit denied, and no other blocked host.
6. **A wrong host key.** In `check-gitlab-badkey`, the kit gets a key of github.com. The known-hosts file holds only
   that key, ssh refuses the host, and the known-hosts files stay unchanged. With no placeholder, glab's token is
   `proxy-managed` and git has no helper of the kit.
7. **HTTPS mode.** In `check-gitlab-https`: no SSH files, glab uses https and holds the placeholder, glab is git's
   helper, `git credential fill` gives the placeholder, SSH URLs read as HTTPS, a public clone works over HTTPS and
   from an SSH URL, `glab api user` gets 401 (no secret), and the agent context names both URL forms. The deny list
   and the blocked-host check run there too.
8. **Neither mode.** The create of `check-gitlab-none` fails with "sbx-kit-gitlab needs hostKeys (SSH) or
   placeholder (HTTPS)".

## `tests/host.sh` - no token, no sandbox

`tests/host.sh` runs `host/gitlab-secret` with a stub `sbx` and fake token commands. It checks the exact
`sbx secret set-custom` call, the byte count of the value (one trailing newline stripped), a failing token command
(exit 11), an empty value, a missing `SBX_SANDBOX_NAME`, bad placeholders, bad hosts (a scheme, a path, a space), a missing
token command, two runs, and that
no output holds the value.

```bash
bash tests/host.sh
```

### The rate limit and exit 3

gitlab.com rate-limits requests without a valid token per IP address (429, a window of one hour). On a 429 the check
waits `retry-after` (at most 60 seconds) and tries once more. A second 429 stops the run with exit 3 and this text:

```text
gitlab.com rate limit: wait an hour and run again
```

So a rate limit never reads as a broken rule.

## `tests/live.sh` - with a real token

`tests/live.sh` needs a real token, so only the owner of the token starts it. It runs git and `glab` in a sandbox that
has this kit: over SSH with a bound `gitlab` secret, or with `--https` over HTTPS with the custom secret. The script
never sees the token.

It runs on a scratch project that the token covers. It leaves one closed merge request and one closed issue there.
Before the run:

- The scratch project is on gitlab.com. The test knows no other host.
- The path is `<group>/<repo>`, with exactly one slash. A project in a subgroup does not work.
- The SSH agent of the sbx instance holds one key, and that key can push to the scratch project (see
  [The SSH agent](../README.md#the-ssh-agent)).
- The token is in gopass at `sbx/gitlab-probe-token`, or you change the path in `tests/sbxenv-live.yaml` and
  `tests/sbxenv-live-https.yaml`.

### The four commands

1. Check the agent: the instance that the project uses holds exactly one key.
2. Create the sandbox from the live project file:

   ```bash
   sbx env create --name check-gitlab-live tests/sbxenv-live.yaml
   ```

3. Run the test:

   ```bash
   bash tests/live.sh check-gitlab-live <group>/<repo>
   ```

4. Remove the sandbox:

   ```bash
   sbx env rm --force --name check-gitlab-live tests/sbxenv-live.yaml
   ```

### HTTPS mode

No SSH agent is needed. The token needs the scopes `api` and `write_repository`. sbx asks to approve the host command
of `tests/sbxenv-live-https.yaml`, which sets the custom secret.

```bash
sbx env create --name check-gitlab-live-https tests/sbxenv-live-https.yaml
bash tests/live.sh --https check-gitlab-live-https <group>/<repo>
sbx env rm --force --name check-gitlab-live-https tests/sbxenv-live-https.yaml
```

The steps are the same, with two changes: no agent key step, and the clone is from the HTTPS URL. One step comes in
before the clone: a request body with the placeholder comes back from GitLab's markdown API as it is, so the proxy
swaps only the headers.

### What it covers

The test prints PASS and FAIL lines and counts, and no user name and no URL. A FAIL line adds the exit code and the
HTTP status or the error class. The raw output of each step stays in `/tmp/sbx-kit-gitlab-live/` in the sandbox after
a FAIL, and is removed after a run with no FAIL.

1. `glab api user` answers a user name.
2. The agent holds exactly one key (the type is shown, never the comment).
3. `git clone` from the SSH URL, and the default branch is known.
4. `git commit`, the commit is unsigned, and `git push` of a new branch.
5. `glab mr create`, `glab mr note create`, and `glab mr view --comments` shows the note. This proves that `glab`
   names a project by its path for a write, and that the deny list lets such a write through.
6. `glab issue create` and the issue number.
7. The proxy refuses a change of the project settings: 403, "Blocked by local rule", no `x-gitlab-meta`. The step
   writes the current description back, so a failed deny list changes nothing in the project.
8. The cleanup closes the issue and the merge request and deletes the branch. It runs once, also on an interrupt.
