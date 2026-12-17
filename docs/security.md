# Security: the deny list and its limits

The deny list is a second lock for a token that is wider than the README asks for. It is not complete. The scope of
the token is the first lock. The deny list lives in `gitlab.yaml`, under the network policy. Its comments there give
the reasons for each rule.

## What a sandbox can reach

- The proxy gives every process in the VM the full scope of the token on the host. In SSH mode no header is needed.
  In HTTPS mode the token reaches every HTTPS request to the host that carries the placeholder in `PRIVATE-TOKEN` or
  `Authorization`. The placeholder is in glab's config, so it is no secret. Code in the VM can call the API without
  `glab`.
- In HTTPS mode the push power is the token's: git pushes with it, to every project that the token reaches. The
  scope `api` of a personal token already includes that power. A project or group token gets it only with the scope
  `write_repository`, and keeps it to one project or one group.
- The proxy swaps the placeholder in those two headers only. `tests/live.sh --https` checks that a request body with
  the placeholder comes back as it is, so an agent cannot read the token back through a note.
- The deny list applies in both modes. It acts on the API paths, not on git's paths.
- A narrow token does **not** make a narrow sandbox. Anything in the VM that can write the repo can run a pipeline: a
  push over SSH or HTTPS, and also the token alone, through the commits API. The pipeline sees every CI variable that is not
  protected, and the VM reads its job log. Mark each secret CI variable as protected, and protect the default branch.
  A deploy key does not close this path.
- SSH mode: `git` over SSH uses the client key, and that key has the rights of its whole account. The VM can push, also with
  force on unprotected branches, to every project that the account reaches. For a narrow sandbox, make the client key
  a deploy key with write access on the one project.
- SSH mode: a forwarded SSH agent signs with every key it holds. Give sbx a separate agent that holds only the
  client key.
- The text of a merge request, an issue or a comment is untrusted input. An agent that reads it can get an instruction
  from a stranger.

## The merge lock

The kit does not block approve or merge. With a token that may merge, any process in the VM can merge: through REST,
through the quick actions `/merge` and `/approve` in a note, and through GraphQL.

The deny list guards the settings that lock merges: `protected_branches`, `protected_tags`, `push_rule`,
`approval_rules`, `approvals` and `approval_settings` of a project. It guards them only over REST. A token with the
Maintainer role cannot weaken them over REST. It can through GraphQL and by a PUT on a subgroup project.

The real lock is the role of the token user. A Developer cannot change these settings by any path. A personal token
of a user with the Maintainer or Owner role on the project breaks the lock. Then any process in the VM can change the
settings and merge. The deny list does not stop an approve or a merge.

The checklist of GitLab settings is in the README, section
[Before the first task: GitLab settings](../README.md#before-the-first-task-gitlab-settings).

## Ports

- The deny list names `<host>:443`. A deny path rule on a bare host makes sbx inspect every connection to it as HTTP,
  and the proxy then closes SSH. The sbx log says "l7 enforcement unavailable" on port 22. So the path rules name
  port 443 only.
- A host that serves its API on another HTTPS port gets no deny list.
- Plain HTTP (port 80) is closed entirely, on every path and every method. The token never goes out in clear text.
- Port 22 (SSH) stays open for git. The kit allows the bare host for it, because the schema has no port field.

## What is denied

A rule applies to every method unless the text says otherwise.

### Reads that hand back a credential

Every method, GET too, is refused on these paths:

- `variables`, `triggers`, `secure_files`, `cluster_agents` and `pipeline_schedules` below a project
- `variables` below a group

They return CI variables, trigger tokens (they run pipelines with the CI variables), signing files, agent tokens
(a POST on a cluster agent mints a token and returns it) and the variables of a schedule. The `glab` commands for CI
variables, schedules and cluster agents do not work in the sandbox. A read below a folder with such a name is refused
too.

### Writes (POST, PUT, PATCH, DELETE)

- A new project, and the settings or the removal of a project by its numeric id (`/api/v4/projects/*`) or by the path
  of a project in one group (`/api/v4/projects/*/*`).
- Below a project, a write on any of these names: `fork`, `members`, `invitations`, `share`, `hooks`, `deploy_keys`,
  `deploy_tokens`, `access_tokens`, `protected_branches`, `protected_tags`, `remote_mirrors`, `integrations`,
  `services`, `job_token_scope`, `approval_rules`, `approvals`, `approval_settings` and `push_rule`. These cover
  grants, the CI job tokens of other projects, events, mirrors to other hosts and the merge lock.
- Below `/api/v4/user`: `keys`, `gpg_keys`, `personal_access_tokens`, `runners` and `emails`. A new email address of
  the account is a way into it from outside the VM.
- Below `/api/v4`: `personal_access_tokens`, `groups`, `users` and `runners`. The rotation of a token sends the new
  value back in the response body, into the VM. `users` covers tokens and impersonation of other users (admin).
  `runners` covers runner tokens. A GET on `personal_access_tokens` stays open, for `glab auth status`.
- `users/**` is denied, so harmless user writes such as follow are refused too.

## The forms of a path

GitLab and the proxy read a path in more than one way. The rules cover each form that is known:

- **The `.*` suffix.** GitLab takes a format suffix (`.json`, `.txt`, `.xml`), so each name also stands with `.*`.
  A suffix on the last segment does not help: `hooks.json` and `services.yaml` are refused too.
- **`/**` below a name.** A branch or tag name can hold a slash, so each name also stands with `/**` below it.
- **`**` for the project.** The proxy decodes `%2F` before it matches, so `group%2Fproject` is two or more segments.
  A rule below a project takes `**` for the project. A rule for the project itself cannot know its depth: it names a
  numeric id (`*`) and a project of one group (`*/*`). A project of a subgroup, by its path, is not covered there.
- **Method override.** GitLab takes a POST with `X-HTTP-Method-Override` or a form field `_method` as PUT or DELETE.
  So every entry denies POST too. The price: a POST on `/projects/<numeric id>/<name>` (issues, merge requests) is
  closed. The project path that `glab` uses stays open. For a write, name the project by its encoded path
  (`group%2Fproject`), not its numeric id.
- **Encoded slash.** `%2F` and `%2f` both count as a slash.
- **Letter case.** The proxy matches a path without regard to letter case.
- **A path with a denied name.** A write by path is refused on a project, group, branch or file whose path has a
  segment named like a denied name. A read is refused too for the credential names `variables`, `triggers`,
  `secure_files`, `cluster_agents` and `pipeline_schedules`: for example the file `ci/variables/x.yml` read through
  the API, or any read of a project named `triggers`.
- **No workaround by numeric id.** A POST on `/projects/<id>/<name>` is refused (the method-override fix above).

## What passes

- **GraphQL.** `/api/graphql` is one path for every project, so no rule can bind it without breaking `glab`. GraphQL
  mutations and queries pass the deny list.
- **Quick actions.** `/merge` and `/approve` in a note or a description are not stopped.
- **A project in a subgroup.** A PUT or DELETE on a project in a subgroup, addressed by its path, is not denied. That
  PUT carries the merge settings. The Developer role of the token user is the lock there.
- **Writes the list does not name.** A new merge request, a note, a thread reply or an issue note goes to GitLab.

## The role is the only lock for GraphQL and CI

With the Developer role, GraphQL cannot mint tokens or read CI variables. With a personal token, code in the VM can do
both through `/api/graphql`, and the deny list cannot stop it. A pipeline can print a CI variable that is not
protected into its job log, whatever the deny list does. See the README, section [The token](../README.md#the-token).

## Known gaps

- `projects/**/runners`
- `/api/v4/hooks`
- `/api/v4/application/**`
- GraphQL mutations and queries
