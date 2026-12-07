---
description: Install or update the team harness from the starter (manifest-driven), then fill the teams profile
argument-hint: "<starter-root> [--check]"
allowed-tools: Bash(bash *team-setup.sh*), Bash(bash *team-mail-setup.sh*), Bash(bash *team-mail.sh*), Bash(bash *team-channel.sh*), Bash(command -v:*), Bash(jq:*), Bash(git rev-parse:*), Bash(git check-ignore:*), AskUserQuestion, Read
---

# Setup: Teams — install the team harness into this project

## Input: $ARGUMENTS

Runs in the **target** repo root. `<starter-root>` is required: when it is missing, ask for the starter clone's path (never assume a layout). The installer is always called **from the starter** (`bash <starter-root>/.claude/lib/team-setup.sh <starter-root> <repo-root>`), because the target may not have it yet. `--check` stops after Step 2 (plan only, nothing written).

## Guardrails (absolute)

- Never overwrite a file: a difference is a `conflict`, reported for a hand merge.
- Never guess a profile value: ask, recommendation first, one question per message.
- Never touch `.claude/settings.local.json`.
- Never commit or push: the human (or supervisor) commits the result.
- `team-setup.sh` adds `permissions.allow` for `team-*.sh` and `permissions.ask` for the supervisor-only trunk writers `team-integrate.sh`, `team-integrate-lock.sh`, `team-merge-check.sh`, `team-starter-land.sh` and the channel step `team-mail-setup.sh` (`ask` beats `allow`, so a role never integrates unattended) — except under the profile's `workflow.team_merge: auto` or `policy` (the `/setup:start` answer), where the four trunk writers are left out and removed; the channel step stays behind ask. It also registers the egress guard `guard-team-egress.sh` under the `Bash` and `WebFetch` matchers with `"onFailure": "block"` (the template's shared settings do not carry it — the team layer opts in here) and ignores `.agents/team/` and `.agents/agent-mail/`. Mention this in the Report.

## Step 1 — Preflight

`command -v jq claude codex git python3 perl`, the session host — `bash .claude/lib/session-host.sh --check-host` prints the one a start would use: `herdr` needs `hc` with its core answering, `tmux` needs `tmux`, `auto` (the default) takes Herdr when it answers and tmux otherwise — plus `teams.required_tools` when a profile exists (the hooks and the runner need the last two); `sqlite3` only when Step 5c installs the agent-mail kit. Anything missing: list it and STOP. If the profile has `build_check`, print the absolute paths it names and `test -e` each; a missing one is a **warning** (venv, `.hcc`), not a STOP.

## Step 2 — Plan

Run `bash <starter-root>/.claude/lib/team-setup.sh <starter-root> <repo-root> --check`. Show the table and the summary counters; highlight `own` conflicts.

## Step 3 — Consent

`AskUserQuestion`: Install / Report only / Cancel. No consent: STOP.

## Step 4 — Install

Run `team-setup.sh` without `--check`; print its output verbatim. A `removed retired <path>` line is a file the layer no longer ships, deleted because it was an unchanged starter copy; a `conflict (retired — …)` line is such a file the project changed: show it and let the user delete or keep it. Exit 3 means "no `teams` block in the profile": continue to Step 5. Exit 1 means conflicts (everything else is installed): continue, handle in Step 6.

## Step 5 — Profile interview (exit 3, or `--rerun`)

Ask via `AskUserQuestion`: `tracker` (jira|github|none), `pr_provider` (offer `none` plus every marked adapter — each `.claude/lib/team-pr-<p>.sh` whose line 2 is `# team-pr-adapter: <p>`, what `team_pr_adapter` accepts); `github.repo` when **tracker or pr_provider** is github; only for tracker=github `project_owner`, `project_number`, then `project_id` via `gh project view <n> --owner <o> --format json --jq .id` (required separately) and the status field/option IDs via `gh project field-list <n> --owner <o> --format json` (show them; the user picks `started` / `delivered`); then `trunk`, `branch_types`, `clone_parent` (optional), `clone_name` (optional; must end with `{team}`/`{Team}`), `build_check`, `test_gate`, `gates` (auto|manual-mql5), `seed_files` (warn: no tracked files, `team-new` preflight rejects them), `required_tools`, `env_file_required`.

**A top-level `github` block already exists** (written by `/setup:start` for `tracker=github` without teams) → do not ask `github.*` again and never copy it into `teams.github`: the team layer reads `teams.github // github`, so one block serves both paths. Offer to reuse it; when `teams.tracker=github` and the block has no Project fields (its "No Project" answer), ask the Project questions above and add the six fields **to that top-level block** — teams require a Project, the single-session path does not.

**GitLab (`pr_provider: gitlab`).** The block `teams.gitlab // gitlab` (`web` `{scheme, host, port}`, `project`, `project_id`, `merge_mode`) — the team layer reads the whole effective block. **A top-level `gitlab` block already exists** (written by `/setup:start` for a GitLab platform) → reuse it, never copy it into `teams.gitlab`, ask only its missing fields into that top-level block; none → ask into `teams.gitlab`. The questions always edit the **effective** block (`teams.gitlab` when it exists, else the top-level one), so a changed merge mode is the one the loader exports. Ask `web` (default from `git_web`, else `https://<origin host>`; `https` only), `project` (default the origin path, `python3 -I .claude/lib/git_origin.py resolve` → `path`) and `merge_mode` with the `/setup:start` question and copy (*Jak zespoły AI mergują w GitLabie? / How do the AI teams merge on GitLab?* — *Push (Recommended)* · *Fast-forward na hoście / Host fast-forward*, each with its prerequisite line). Then read `project_id` with the block below — it checks first that the proposed `web` and `project` bind to origin (fetch and every push URL, `team_gl_origin_require`) and that glab's endpoint for the host is that `web` (`team_gl_endpoint_problem`), and only then makes one GET:

```bash
# setup-teams:gitlab-project-id
# Run from the repo root: GL_SCHEME=<scheme> GL_HOST=<host> GL_PORT=<port or empty> GL_PROJECT=<project> [GL_SKIP_READ=1] bash <file>
# → the project id on stdout. Exit: 0 ok · 2 bad input or a failed binding (origin, glab endpoint, advertised URL) · 4 the read gave no usable identity.
set -u
source .claude/lib/team-profile.sh || exit 2
T="$(mktemp -d)" || exit 4
trap 'rm -rf "$T"' EXIT
# The proposed web and project, checked by the loader's own field rules (dies 2, naming the field).
jq -n --arg s "${GL_SCHEME:-}" --arg h "${GL_HOST:-}" --arg p "${GL_PORT:-}" --arg j "${GL_PROJECT:-}" \
  '{gitlab: {web: {scheme: $s, host: $h, port: (if $p == "" then null else ($p | tonumber? // $p) end)}, project: $j}}' > "$T/coords.json" || exit 2
team_profile_gl_coords "$T/coords.json"
team_gl_origin_require "$PWD"
ep="$(team_gl_endpoint_problem)" || { printf '%s\n' "$ep" >&2; exit 2; }
[ "${GL_SKIP_READ:-}" != 1 ] || exit 0
enc="$(jq -rn --arg p "$TEAM_GL_PROJECT" '$p | @uri')"
glab api --hostname "$TEAM_GL_HOST" "projects/$enc" > "$T/project.json" 2>/dev/null || { echo "glab could not read projects/$enc on $TEAM_GL_WEB" >&2; exit 4; }
id="$(jq -r '.id | if type == "number" and . == floor and . > 0 then tostring else "" end' "$T/project.json" 2>/dev/null)"
[ -n "$id" ] || { echo "the project read for $TEAM_GL_PROJECT returned no positive id" >&2; exit 4; }
# Every origin URL must be the project the instance advertises for its transport — SSH port included.
key() { python3 -I .claude/lib/git_origin.py parse "$1" 2>/dev/null | jq -r '"\(.family) \(.host | ascii_downcase) \(.port) \(.path | sub("^/"; "") | sub("^~/"; ""))"' 2>/dev/null; }
{ git remote get-url origin && git remote get-url --push --all origin; } > "$T/urls" 2>/dev/null || { echo "origin has no readable fetch and push URL" >&2; exit 2; }
while IFS= read -r u; do
  [ -n "$u" ] || continue
  k="$(key "$u")"
  case "$k" in ssh\ *) a="$(jq -r '.ssh_url_to_repo // ""' "$T/project.json")" ;; https\ *) a="$(jq -r '.http_url_to_repo // ""' "$T/project.json")" ;; *) a="" ;; esac
  if [ -z "$k" ] || [ -z "$a" ] || [ "$(key "$a")" != "$k" ]; then
    echo "origin $(python3 -I .claude/lib/git_origin.py redact "$u") is not the URL the instance advertises for $TEAM_GL_PROJECT ($(python3 -I .claude/lib/git_origin.py redact "${a:-none}")) — two instances on one host?" >&2
    exit 2
  fi
done < "$T/urls"
echo "$id"
```

Show the id for confirmation. Exit 2 → say which binding failed and stop: no typed id (it would bind an unverified or contradicting instance). Exit 4 → say why; offer to type the id (rerun the block with `GL_SKIP_READ=1`: it runs the two binding checks only and exits 0, then the write) or stop; never write half a block. Write the four fields with this program, applied to Step 5's **proposed** profile (the object Step 5 is about to write; `{"schema":1}` for a new file — never read from a file that may not exist) as `jq --argjson g '<{web, project, project_id, merge_mode}>' -f <the program saved to a temp file in .claude/>` — the effective block when one exists, else `teams.gitlab`:

```jq
# setup-teams:gitlab-write
if (.teams.gitlab | type) == "object" then .teams.gitlab = $g
elif (.gitlab | type) == "object" then .gitlab = (.gitlab + $g)
else .teams.gitlab = $g end
```

The result goes into Step 5's single write after the id is confirmed — and only after the candidate loads: write it to `<tmp>/.claude/project-profile.json` and run `team_profile_load <tmp>` (a typed id included); a refusal → show it, nothing written.

**Bitbucket (`pr_provider: bitbucket`).** The block `teams.bitbucket // bitbucket` (`workspace`, `repo`, `repository_uuid`) — the team layer reads the whole effective block. One write order: an existing `teams.bitbucket`, else an existing top-level `bitbucket`, else a new `teams.bitbucket`. Ask `workspace` and `repo` (defaults from origin's path, `python3 -I .claude/lib/git_origin.py resolve` → `path`). The credential: `BITBUCKET_TEAM_TOKEN` in `.env` (add `.env` to `seed_files` and set `env_file_required: true`) — recommended a **repository access token** for this one repository with pull-request write and repository read (sent as Bearer), or a personal API token together with `BITBUCKET_TEAM_EMAIL` (sent as Basic); never the /pr-comments variables (`BITBUCKET_TOKEN` / `BITBUCKET_EMAIL`). Say it plainly: team merges on Bitbucket are closed until #496 records the push experiment — a team PR stays open, and there is no hand-merge step. `teams.starter_root is not supported with pr_provider=bitbucket` — the loader refuses the pair. Then read `repository_uuid` with the block below — it checks first that the proposed `workspace` and `repo` bind to origin (fetch and every push URL, `team_bb_origin_require`) and that the team credential is there, and only then makes one GET:

```bash
# setup-teams:bitbucket-uuid
# Run from the repo root: BB_WORKSPACE=<workspace> BB_REPO=<repo> bash <file>
# → the repository uuid on stdout. Exit: 0 ok · 2 bad input, a failed binding or credential · 4 the read gave no usable uuid.
set -u
source .claude/lib/team-profile.sh || exit 2
T="$(mktemp -d)" || exit 4
trap 'rm -rf "$T"' EXIT
# The proposed coordinates, checked by the loader's own field rules (dies 2, naming the field).
jq -n --arg w "${BB_WORKSPACE:-}" --arg r "${BB_REPO:-}" '{bitbucket: {workspace: $w, repo: $r}}' > "$T/coords.json" || exit 2
team_profile_bb_coords "$T/coords.json"
team_bb_origin_require "$PWD"
team_bb_cred_load "$PWD"
code="$(team_bb_curl -o "$T/repo.json" -w '%{http_code}' "https://api.bitbucket.org/2.0/repositories/$TEAM_BB_WORKSPACE/$TEAM_BB_REPO" 2>/dev/null)" || code=000
case "$code" in
  200) ;;
  401|403|404) echo "the repository read of $TEAM_BB_WORKSPACE/$TEAM_BB_REPO answered HTTP $code — the token needs repository read on it" >&2; exit 2 ;;
  *) echo "the repository read of $TEAM_BB_WORKSPACE/$TEAM_BB_REPO failed (HTTP $code)" >&2; exit 4 ;;
esac
fn="$(jq -r '.full_name // "" | strings | ascii_downcase' "$T/repo.json" 2>/dev/null)"
[ "$fn" = "$TEAM_BB_WORKSPACE/$TEAM_BB_REPO" ] || { echo "the API names the repository '$fn', not $TEAM_BB_WORKSPACE/$TEAM_BB_REPO" >&2; exit 2; }
# Every origin URL must be the clone link the API gives for its transport — SSH port included.
{ git remote get-url origin && git remote get-url --push --all origin; } > "$T/urls" 2>/dev/null || { echo "origin has no readable fetch and push URL" >&2; exit 2; }
while IFS= read -r u; do
  [ -n "$u" ] || continue
  k="$(team_bb_addr_key "$u")"
  a="$(jq -r --arg f "${k%% *}" 'first(.links.clone[]? | select(.name == $f) | .href | strings) // ""' "$T/repo.json" 2>/dev/null)"
  if [ -z "$k" ] || [ -z "$a" ] || [ "$(team_bb_addr_key "$a")" != "$k" ]; then
    echo "origin $k is not the clone link the API gives for $TEAM_BB_WORKSPACE/$TEAM_BB_REPO (${a:+$(team_bb_addr_key "$a")})" >&2
    exit 2
  fi
done < "$T/urls"
uuid="$(jq -r '.uuid // "" | strings' "$T/repo.json" 2>/dev/null)"
[[ "$uuid" =~ ^\{[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\}$ ]] || { echo "the repository read returned no usable uuid" >&2; exit 4; }
echo "$uuid"
```

Show the uuid for confirmation. Exit 2 → say which binding or credential failed and stop; exit 4 → say why and stop — never a typed uuid (it would bind an unverified repository). Write the three fields with this program, applied to Step 5's **proposed** profile (`{"schema":1}` for a new file) as `jq --argjson b '<{workspace, repo, repository_uuid}>' -f <the program saved to a temp file in .claude/>`:

```jq
# setup-teams:bitbucket-write
if (.teams.bitbucket | type) == "object" then .teams.bitbucket = $b
elif (.bitbucket | type) == "object" then .bitbucket = (.bitbucket + $b)
else .teams.bitbucket = $b end
```

The result goes into Step 5's single write only after the candidate loads: write it to `<tmp>/.claude/project-profile.json` and run `team_profile_load <tmp>`; a refusal → show it, nothing written.

Shapes and examples: `.claude/project-profile.json.example` (installed with the layer). Easy to get wrong: `build_check` is one shell command (a string); `test_gate` is a script path or `none`; `env_file_required` is `true|false`; `branch_types` and `required_tools` are non-empty arrays. `pr_provider: none` turns the PR layer off: setup, the channel, the operator kit and the supervision roles work, but team runs, PRs and merges refuse with a message naming the setting; only `github` needs a `github.com` `origin`; `gitlab` needs an origin (fetch and push URL) on the block's host and project; `bitbucket` needs an origin (fetch and push URL) on `bitbucket.org/<workspace>/<repo>`.

Write only with `jq --arg/--argjson` into `.claude/project-profile.json`: merge into the existing object, keep `schema`; a new file is `{"schema":1,"teams":{...}}`.

**Merge policy (`teams.policy.merge`).** This program is the only writer of the key; `/setup:start` A.3 runs it too, in its own profile write. Run it as `jq --arg prev <the stored workflow.team_merge, "" when absent> --arg mode <"" or the chosen mode> -f <the program saved to a temp file in .claude/>`, merging the result like the rest of Step 5:

```jq
# setup-teams:merge-policy
(.workflow.team_merge // "confirm") as $q7
| if (.teams | type) != "object" then .
  elif $mode != "" then
    if ($mode == "off" or $mode == "observe" or $mode == "enforce")
    then .teams.policy.merge = ((.teams.policy.merge // {}) + {mode: $mode})
    else error("mode must be off, observe or enforce") end
  elif $q7 == "policy" then
    .teams.policy.merge |= ((. // {}) |
      if $prev == "policy" and (.mode == "off" or .mode == "observe" or .mode == "enforce") then .
      else . + {mode: "observe"} end)
  elif ($q7 == "confirm" or $q7 == "auto") and $prev == "policy"
       and ((.teams.policy.merge | type) == "object") and .teams.policy.merge.mode != "off" then
    .teams.policy.merge.mode = "off"
  else . end
```

- **(a) First interview (exit 3):** build the proposed profile from the Step 5 answers, pipe it through the program with `--arg mode ""` and write the result **once** (one temp file, one move — never the `teams` block first and the policy second: once a `teams` object exists, a retry no longer enters this interview). A saved `workflow.team_merge: policy` becomes `{"mode": "observe"}` — the shipped default rules, no `rules` key — with no question.
- **(b) `--rerun` on a profile with a `teams` block** (exit 3 under `--rerun` — no `teams` block yet — runs (a) instead; switch the mode with a later `--rerun`): **first**, before the general interview, ask **Merge policy mode** via `AskUserQuestion`: the current `teams.policy.merge.mode` first, marked Recommended (`off` when the key is absent — absent = today's merge), then the other two of `off` · `observe` · `enforce`. A stored value outside the three → say it is invalid, offer the three and recommend `observe`; only these three are ever written. Copy: `observe` records before each merge which rules would have stopped it; `enforce` stops such a merge until the Operator answers its `merge-<n>` card; `off` = today's merge. Then save the block below to a temp file in `.claude/` and run it from the repo root as `MODE=<answer> bash <that file>`: it writes nothing when the answer is the current mode, changes only `teams.policy.merge.mode` and leaves `workflow.team_merge` alone. Then ask *Also re-run the full profile interview?* — **No — mode only** (Recommended when the mode changed) goes straight to Step 5b; **Yes** runs the interview from the saved profile.

```bash
# setup-teams:mode-write
# MODE=<off|observe|enforce> → switches teams.policy.merge.mode in the saved profile, nothing else.
set -u
: "${MODE:?MODE must be off, observe or enforce}"
P=.claude/project-profile.json
jq -e '(.teams | type) == "object"' "$P" > /dev/null \
  || { echo "no teams block — run the first interview (/setup:teams without --rerun) first; nothing written" >&2; exit 1; }
cur="$(jq -r '.teams.policy.merge.mode // "off"' "$P")" || exit 1
if [ "$MODE" = "$cur" ]; then echo "kept (merge policy mode $cur)"; exit 0; fi
W="$(mktemp -d .claude/.mode-write.XXXXXX)" || exit 1
prev="$(jq -r '.workflow.team_merge // ""' "$P")" \
  && awk '$0 == "# setup-teams:merge-policy" { f = 1 } f && $0 == "```" { exit } f { print }' \
    .claude/commands/setup/teams.md > "$W/policy.jq" \
  && jq --arg prev "$prev" --arg mode "$MODE" -f "$W/policy.jq" "$P" > "$W/profile.json" \
  && jq -e 'type == "object"' "$W/profile.json" > /dev/null \
  && mv "$W/profile.json" "$P"
rc=$?
rm -rf "$W"
[ "$rc" -eq 0 ] || { echo "nothing written" >&2; exit 1; }
echo "written (merge policy mode $MODE)"
```

A jq error leaves the profile unchanged; show the message.

### Step 5b — Codex home

The runner refuses to start a role when `.claude/codex-profile` has no value line (the installer copies only the commented template). A value line already present: keep it. Otherwise ask for the directory (recommend `~/.codex-<project>`) and write one line under the comments (a leading `~/` is fine: the runner and the channel step expand it to `$HOME`). Validate exactly as the runner does: first non-comment line, `~/` becomes `$HOME`, `cd <dir> && pwd -P` must succeed; otherwise STOP with the message.

**Claude home (optional).** `.claude/claude-profile` names the `CLAUDE_CONFIG_DIR` the harness launches every Claude session on — team roles, supervision roles and `roles.sh here`. No value line (the installer copies only the commented template) keeps today's behaviour: the launcher forwards its own `CLAUDE_CONFIG_DIR`, when set. Ask only when the project runs on its own Claude config dir (recommend `~/.claude-<project>`); write one line, validated like the Codex home. A declared dir that does not resolve makes every launcher refuse before a session starts.

## Step 5c — Optional — agent-mail kit (cross-machine mail)

The team layer does not need agent-mail: role messages are inbox files with the session host's doorbell. This step is the opt-in kit for mail between machines, and it is the only path through `/setup:teams` that writes under `~/.agent-mail`. Run it when the profile has `teams.channel` or the target already has `.agents/team/channel.local.json` (an installed kit: everything below behaves as before); otherwise ask once via `AskUserQuestion` — "Skip (recommended)" first, then "Install the agent-mail kit" — and on Skip go to Step 6 and say "agent-mail kit: not installed (optional)" in the Report.

Binds the project to its agent-mail box through the machine registry `~/.agent-mail/projects.json` (schema, protocol and modes: `.agents/reference/agent-mail.md`). Skipped under `--check` unless the target already has `.claude/lib/team-mail-setup.sh`; then only its `--dry-run` is shown. Names come from `teams.channel` in the profile (`project_code`, `mail_suffix`, `advisor`); when the block is missing, ask for `project_code` and `mail_suffix` (recommend a short upper-case code for both) and write them with `jq` like Step 5.

1. Plan: `bash .claude/lib/team-mail-setup.sh <repo-root> --dry-run`; print it verbatim. The `mode` line says **reuse** (an entry whose `repo` is this checkout), **extend** (registry without such an entry) or **fresh** (no registry). A refusal (exit 1): show it and skip the step — never edit the registry by hand to get past it.
2. **extend** while the registry already has entries: `AskUserQuestion` — "New box for this project (recommended)" or one option per existing key ("reuse `<KEY>` — `<repo>`"). A picked key: rerun the dry-run with `--key <KEY>`; it becomes **reuse**.
3. Consent: `AskUserQuestion` Apply / Skip. **reuse** never creates a tool or a box and never rewrites the entry's `tool` (one tool per box) — say so. **extend** / **fresh** copy the vendored tool to `~/.agent-mail/tools/agent_mail-<hash>` (named by its content, so an uncommitted fresh install works and two projects with the same tool share one copy) (`create tool-copy`; `keep tool-copy` when an identical copy exists) and the entry points at that copy, never at the checkout. When the plan has an `offer roles` line, add the option "Apply and add the role names to the entry" (`--add-roles`).
4. Apply: the same command without `--dry-run` (plus the chosen `--key` / `--add-roles`); print it verbatim. It registers the missing Claude roles with `--adapter monitor`, never overwrites a recipient, writes the gitignored `.agents/team/channel.local.json`.
5. Verify: `bash .claude/lib/team-mail.sh --here check` must print `OK` and `bash .claude/lib/team-channel.sh show` must exit 0; otherwise show it and STOP. A `tool behind checkout (<old> → <new>)` line is a warning, not a failure: show it with its command and say that the re-sync (`--resync-tool`) is the Operator's decision — never run it from this step.
6. Hand the `reviewer:` block of the output to the user unchanged: the Reviewer registers itself from its Codex window (it needs its own thread UUID), then the Advisor restarts the `deliver` loop. With `advisor: solo` the block says there is no Reviewer.

## Step 6 — `shared` conflicts

For every `conflict (shared — merge by hand)` line give one instruction: which starter fragment the harness requires; project customizations stay.

| file | required fragment |
|---|---|
| `quick-change.md` | section `## Team mode (quick planner)` |
| `check-implementation.md` | `--base <rev>` (argument-hint, Step 0b, passed to reviewers, memory in team mode) |
| `brainstorm.md` | ticket file `.agents/team/ticket.md` as the topic; memory goes to `notes.md` in team mode; auto-approve in team mode (if the project has a gate) |
| `execute.md` | memory reflection skipped in team mode |
| `AGENTS.md` | integrator lock (`team-integrate-lock.sh`) around the worker-flow `merge --ff-only` |
| `codex-bg.sh` | per `codex-spawn.md` → Project variant |
| `tree-fingerprint.sh` | copy the starter's, when missing |

## Step 7 — Validate

`bash -c 'source .claude/lib/team-profile.sh; team_profile_load; [ "$TEAM_PR_PROVIDER" = none ] || team_profile_require_supported; team_clone_dir alfa'` and print the resolved Codex home (Step 5b). On error show it verbatim and STOP.

## Report (Polish)

Status table, conflicts with instructions, the `alfa` clone path, the allow/ask permission note, the agent-mail kit (not installed, or the channel mode reuse/extend/fresh, key, box and the Reviewer step), and the reminder: **the profile must be committed and pushed to the trunk before the first `/start-team`** (clones read `origin/<trunk>`).
Add one sentence on the merge policy: `Merge policy mode` = the saved `teams.policy.merge.mode` (or `absent — off`); switch it with `/setup:teams --rerun` → *Merge policy mode* (`enforce` stops a merge on a rule hit until the Operator answers its `merge-<n>` card); the profile must be committed and pushed, because the evaluator reads it from `origin/<trunk>`.
Add one sentence: the egress guard stops only the effects of its table (`security-egress.md`); when the project has more than one repo of its own, list the others under `teams.own_repos` in the profile — a push or a `gh` write outside that list asks. `/setup:teams` never writes `settings.local.json`.
Then the next step — role sessions: `bash .claude/lib/supervisor-sessions.sh check`, then `/roles`
(starts the standing roles) and `bash .claude/lib/supervisor-sessions.sh preflight`.
Optional, Herdr users only: print (never run) the Herdr notification mod's install line,
`bash .claude/team/herdr-mod/install.sh --dry-run --dock <layout>` then without `--dry-run` (a
layout of the user's, never Herdr's `main`; without `--dock` no strip is docked), and the switch
`{"version": 1, "herdr": {"enabled": true}}` for `~/.agent-comms/notify.json` (mode 0600; the
user writes it). README: `.claude/team/herdr-mod/harness-notify/README.md`.
Optional, macOS: print (never run) the iMessage channel's steps — the user adds `imessage`
(`enabled`, `recipient`, `quiet`) to the same file, then runs `bash .claude/team/notify-kit/install.sh
--dry-run` and without it from the main checkout (the quiet-end flush job). README:
`.claude/team/notify-kit/README.md`.
The installer registered its SessionStart hook (L `session-registry.sh`); runbook:
`.agents/reference/supervisor-sessions.md`.

## Re-run

A second run reports only `kept`; the interview runs only when the `teams` block is missing or with `--rerun`.
