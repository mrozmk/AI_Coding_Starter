---
description: Merge (complete) a pull request on Azure DevOps, GitHub, GitLab or Bitbucket Cloud — invoking it IS the go-ahead. Azure DevOps — publishes a draft, self-approves, completes with the Branch-model strategy (or sets auto-complete and waits while policies run), then cleans up remote and local branches, then (tracker jira) moves the ticket to its merged status; GitHub — publishes a draft, checks the required checks, merges with the Branch-model strategy, cleans up branches, never with --admin; GitLab — publishes a draft, reads the pipeline and approval state, merges with the head pinned and the Branch-model method, never with auto-merge or host source deletion; Bitbucket Cloud — publishes a draft, reads the builds and reviews, merges with the Branch-model strategy and close_source_branch off, the head pinned by a read right before and after the merge. Stops only on a real blocker; never bypasses policies.
argument-hint: "[PR-ID] [--auto <team>]"
allowed-tools: Bash(git status:*), Bash(git branch:*), Bash(git log:*), Bash(git ls-remote:*), Bash(git push origin --delete:*), Bash(git rev-parse:*), Bash(git remote:*), Bash(git switch:*), Bash(git fetch:*), Bash(cat:*), Bash(az account show:*), Bash(az repos show:*), Bash(az repos pr show:*), Bash(az repos pr list:*), Bash(az repos pr policy list:*), Bash(az repos pr update:*), Bash(az repos pr set-vote:*), Bash(bash .claude/lib/team-automerge-check.sh:*), Bash(bash .claude/lib/team-lead.sh:*), Bash(bash .claude/lib/team-tracker.sh show:*), Bash(node .claude/lib/tracker-snapshot.mjs:*), Bash(bash .claude/lib/team-tracker-merged.sh:*), Monitor, Skill, mcp__atlassian__jira_get_issue, mcp__atlassian__jira_get_transitions, mcp__atlassian__jira_transition_issue, Bash(bash .claude/lib/costs/runtime-mark.sh:*), Bash(gh api user:*), Bash(gh pr view:*), Bash(gh pr list:*), Bash(gh pr checks:*), Bash(git pull --ff-only:*), Bash(git merge-base:*), Bash(bash .claude/lib/branch-model.sh:*), Bash(gh repo view:*), Bash(bash .claude/lib/batch-gate.sh due:*), Bash(bash .claude/lib/gitlab-mr.sh coords:*), Bash(bash .claude/lib/gitlab-mr.sh identity:*), Bash(bash .claude/lib/gitlab-mr.sh find:*), Bash(bash .claude/lib/gitlab-mr.sh state:*), Bash(bash .claude/lib/gitlab-mr.sh check:*), Bash(bash .claude/lib/gitlab-mr.sh cleanup-check:*), Bash(bash .claude/lib/bitbucket-pr.sh coords:*), Bash(bash .claude/lib/bitbucket-pr.sh identity:*), Bash(bash .claude/lib/bitbucket-pr.sh find:*), Bash(bash .claude/lib/bitbucket-pr.sh state:*), Bash(bash .claude/lib/bitbucket-pr.sh check:*), Bash(bash .claude/lib/bitbucket-pr.sh cleanup-check:*), Bash(git push --no-follow-tags origin --delete:*), Bash(python3 -I .claude/lib/git_origin.py resolve:*), Bash(bash .claude/lib/pr-delivery.sh:*)
---

# /pr-merge — Merge a Pull Request (Azure DevOps, GitHub, GitLab or Bitbucket)

> **Provider:** see `## Provider` below — Azure DevOps, GitHub, GitLab or Bitbucket Cloud (GitHub team PRs still
> merge through `team-integrate.sh`). In Azure Repos "merge" is called **Complete**.
> **Running `/pr-merge` is the user's decision to merge** — the command asks nothing. It resolves
> every state it can on its own (draft → publish, missing approval → self-approve, policies running
> → auto-complete + wait), cleans up the branches, and stops only on a blocker it must not work
> around. Companion of `/pr-create`. Re-running it on an already completed PR just does the cleanup.

Arguments: **$ARGUMENTS** — `[PR-ID] [--auto <team>]` (both optional; `--auto` needs the PR id)

---

## Provider

`PROVIDER` = `teams.pr_provider` when `.claude/project-profile.json` has a `teams` block, else its
`git_host` unless that is absent or `none`, else the `origin` host (github.com → `github`, an
Azure DevOps origin → `azure-devops`) — the `/pr-create` Step 3 rule: `git_host: none` means
"read the origin", not "no PR layer".

- `none` read from `teams.pr_provider` → STOP: "teams.pr_provider is none — the PR layer is off".
- `azure-devops` → `## Azure DevOps path`.
- `github` → `## GitHub path`.
- `gitlab` → `## GitLab path` — from `teams.pr_provider`, or, when there is no `teams` block, the
  resolved kind `gitlab` of `python3 -I .claude/lib/git_origin.py resolve`.
- `bitbucket` → `## Bitbucket path` — from `teams.pr_provider`, or, when there is no `teams` block,
  the resolved kind `bitbucket` (Bitbucket Cloud; `bitbucket-dc` is not this path; an
  `ssh.bitbucket.org` origin resolves to it only with `git_host: bitbucket` in the profile).
- Anything else → STOP: "merging is supported for azure-devops, github, gitlab and bitbucket only".

---

## Solo merge setting (display only)

`workflow.solo_merge` (and a developer's `.claude/pr.local.json`) decides only whether
`/pr-create` hands a PR it created to this command — never what this command does. Each provider
path prints it once, where the PR's source branch is first known (for an explicit id and an empty
argument alike) and before that path's first write: Azure after Step 3's PR read, GitHub after
Step G2, GitLab after Step L3's `check`, Bitbucket after Step B3's check. Run
`bash .claude/lib/pr-delivery.sh --branch <source branch>` — the PR's source branch, never the
checkout's — and print one line:
`Solo merge setting: <solo_merge> (<solo_merge_source>) — shown only; this invocation merges either way`.
`context=team` → `Solo merge setting: team run — solo settings not read`. With `--auto` there is no
resolver call: `Solo merge setting: team run — solo settings not read`. A resolver error → print
its line as a warning and go on. The line never changes a step below.

---

## Guardrails

- **Never `--bypass-policy`** (denied in `settings.json`) and **never abandon** a PR. A failing or
  pending required policy is reported, not worked around.
- **No questions.** Invocation is consent to publish, complete **this one PR** and delete its source
  branch. Nothing else: never touch another PR, never change policies.
- **Self-approval and auto-complete are project policy, off by default.** Only when
  `.claude/project-profile.json` has `teams.policy.pr.self_approve: true` does this command vote
  `approve` on the user's own PR or arm auto-complete. Without it: a missing required approval or
  a running blocking policy is a **STOP** naming what is missing (`self_approve` is off).
- **Stop, don't work around:** conflicts, a rejected policy, a rejecting reviewer vote (`-10`/`-5`),
  or an `az` error → report verbatim and stop.
- **Branch deletion only after the merge.** Remote `git push origin --delete <source>` and local
  `git branch -D <source>` (ask-tier) run only once the host reports the PR merged (Azure DevOps
  `completed`, GitHub `MERGED`, GitLab `merged`, Bitbucket `MERGED`).
  Never force anything else locally.
- **Long-lived branches are never deleted.** `KEEP` = the `trunk`, `integration`, `maintenance`
  and `protected` lists of `bash .claude/lib/branch-model.sh fields`. Its exit 3 (no Branch model
  block) or an empty `protected=` (exit 0, the Protected field omitted) → the protected part is
  `main`, `master`, `trunk`, `develop` (the `/push` step 2 fallback: block absent or field empty).
  Any other non-zero exit → `KEEP` is unreadable: every source/head branch counts as in `KEEP`
  (nothing is deleted; report "Branch model unreadable — `<branch>` kept" with the script's error).
  A source/head branch in `KEEP` (e.g. a `develop → main` PR) is merged but never deleted by this
  command, remote or local (GitLab `merged` too: `gitlab-mr.sh cleanup-check` reads the same list;
  Bitbucket too: `bitbucket-pr.sh cleanup-check` reads the same list).
- **Tracker comments gate the completion** (Step 4a, opt-in `workflow.tracker_comments`): new, edited
  or uncertain ticket input since the baseline → STOP, no merge. The decision is the user's, recorded
  outside this command; then re-run.
- **Jira is bookkeeping:** a Jira failure is reported, never a reason to stop the cleanup or undo
  the merge.
- **`--auto <team>`** (the Supervisor's automatic merge — team-decision-model.md §5): it needs
  the team layer's gate, run only when present (`team-automerge-check.sh <team>` passed first);
  run only when present: `.claude/lib/team-automerge-check.sh` absent → STOP
  `` `--auto` needs the team layer``, nothing changed. Never Step 5b, never `Monitor`; before Step 5a run, only when present,
  `bash .claude/lib/team-automerge-check.sh <team> --recheck <PR_ID>` (only when present) — exit ≠ 0 →
  STOP with its line, nothing changed. Without `--auto` every step below is unchanged.
- **Azure preflight** (Azure DevOps, in both modes (`--auto` included), after Step 1 and
  before Step 3 (which can clear auto-complete) and Step 4 (publish, vote)): a team installation — a
  `teams` block in `.claude/project-profile.json` or a `.claude/team/` directory — whose
  merge-policy evaluator (`.claude/lib/team-merge-policy.sh`, read only when present) is missing →
  STOP before any write `the merge-policy evaluator is missing — run /maintain:sync-from-starter`
  (or `/setup:teams`); the `--auto` recheck calls the evaluator too. A solo installation —
  no `teams` block in the profile and no `.claude/team/` directory — skips the preflight and the
  enforced-policy bullet below.
- **Team PR under an enforced merge policy** (Azure DevOps, without `--auto`): before Step 4, run
  (only when present) `bash .claude/lib/team-merge-policy.sh --policy-mode` (read-only). `enforce` → decide whose PR it
  is, as GitHub's Step G3 (b) and (c) check it: the checkout's own `.agents/team/team.json` or an
  anchor in `.agents/team/anchors/` names `SOURCE` as its `branch` → when `autoComplete` is set,
  first clear it (`az repos pr update --id <PR_ID> --org "$ORG_URL" --auto-complete false -o none`),
  re-read Step 3 (still set → STOP `auto-complete is still set on a team PR — clear it on the PR`)
  and carry `auto-complete disarmed` into the STOP; then STOP `team PR under an enforced merge policy — run the Supervisor's Auto-merge sequence (/pr-merge <id> --auto <team>)`.
  Not named by a team.json or an anchor → unless the PR is already `completed`, local
  `refs/heads/<SOURCE>` must equal the PR's `lastMergeSourceCommit` (Step 3's `sourceCommit`) — else STOP `<SOURCE> is not
  this checkout's branch at the PR head — a team PR from another machine, or unpulled work; merge
  it where it was made` (anchors exist only on the machine that runs the team). Nothing else
  changes on any STOP; never Step 5b for a team PR; `error — …` → STOP with it. Any other mode →
  every step unchanged. GitHub is unaffected (team PRs merge through `team-integrate.sh`).
- **GitHub:** never `--admin`, never `--auto`, never `--delete-branch`. A pending, failing or
  unreadable required check is reported, not worked around.
- **GitLab:** every host call goes through `.claude/lib/gitlab-mr.sh`; never `glab mr merge` (it arms auto-merge by default),
  never `should_remove_source_branch` true, never `auto_merge` true (the merge call sends
  `auto_merge=false`); a pending, failing or unreadable required pipeline is reported, not worked
  around; a team MR is refused (the settings gate lives in `team-integrate.sh`).
- **Bitbucket:** never a direct `curl`, never `close_source_branch` true, never a decline — every
  host call goes through `.claude/lib/bitbucket-pr.sh` and the merge call sends
  `close_source_branch: false`; a pending, failing or unreadable build is reported, not worked around; a team PR is
  refused (Bitbucket team merges stay closed until #496; anchors are machine-local, so the
  cross-machine limit of Step G3 (c) applies).

---

## Azure DevOps path

### Step 1 — Coordinates and auth

Resolve `ORG_URL`, `<project>`, `<repo>` from `origin`, read from resolve's `display`
(`python3 -I .claude/lib/git_origin.py resolve` — credentials redacted), the `/pr-create` Step 3
forms: `dev.azure.com/<org>/<project>/_git/<repo>`, `dev.azure.com/<org>/_git/<repo>` (project =
repo), `ssh.dev.azure.com:v3/<org>/<project>/<repo>`,
`<org>.visualstudio.com/[DefaultCollection/]<project>/_git/<repo>`,
`vs-ssh.visualstudio.com:v3/<org>/<project>/<repo>` (the display of `<org>@vs-ssh.…`); URL-decode;
any other host → STOP "not an Azure DevOps origin"), then the **Azure preflight** (Guardrails), then probe `az account show -o none` and
`az repos show --repository "<repo>" --org "$ORG_URL" --project "<project>" -o none` — a failure
→ STOP with the `az` message and the fix (`az login`, the `azure-devops` extension). Every `az` call
passes `--org "$ORG_URL"` (and `--project` / `--repository` where the subcommand accepts them).
Pass flags inline — in zsh a `$VAR` holding several flags is not word-split.

### Step 2 — Find the PR

- `$ARGUMENTS` = `<PR-ID> [--auto <team>]`: the first token is the PR id. `--auto` must be
  followed by a team name matching `^[a-z0-9-]+$`, else STOP with the usage line
  `/pr-merge [PR-ID] [--auto <team>]`. `--auto` without a numeric PR id → STOP with the same line
  (the id comes from the gate's stored `pr_id`, never from the branch). `AUTO` = the team, else
  empty.
- `$ARGUMENTS` is a number → `PR_ID`.
- Empty → `BRANCH` = `git rev-parse --abbrev-ref HEAD`, then
  `az repos pr list … --repository "<repo>" --source-branch "<BRANCH>" --status active --query "[].{id:pullRequestId,title:title}" -o json`.
  Exactly one → use it. None → STOP: "No active PR for `<BRANCH>` — run /pr-create first." More
  than one → STOP and list them: "Several active PRs — run `/pr-merge <id>`." (never guess).

### Step 3 — Read the state

Run in parallel:

- `az repos pr show --id <PR_ID> --org "$ORG_URL" --query "{title:title,status:status,isDraft:isDraft,mergeStatus:mergeStatus,source:sourceRefName,target:targetRefName,autoComplete:autoCompleteSetBy.displayName,deleteSource:completionOptions.deleteSourceBranch,commit:lastMergeCommit.commitId,sourceCommit:lastMergeSourceCommit.commitId,reviewers:reviewers[].{name:displayName,vote:vote,required:isRequired}}" -o json`
- `az repos pr policy list --id <PR_ID> --org "$ORG_URL" --query "[].{policy:configuration.type.displayName,blocking:configuration.isBlocking,status:status}" -o json`

With `SOURCE` known from this read (`sourceRefName`), then print the solo merge setting (`## Solo merge setting`) — before any write.

**`--auto`, first action after this read:** `autoComplete` is set (a legacy-armed PR could
complete while the gate builds, defers or refuses) → clear it with
`az repos pr update --id <PR_ID> --org "$ORG_URL" --auto-complete false -o none`, re-read Step 3,
and STOP if it is still set.

`SOURCE` / `TARGET` = the ref names without `refs/heads/`. Votes: `10` approved · `5` approved with
suggestions · `0` no vote · `-5` waiting for author · `-10` rejected. A repo with **no** branch
policies returns an empty policy list — that counts as "all blocking policies passed".

`MERGE` from `CLAUDE.md → ### Branch model` (**Merge** field, or the per-type rule there); absent →
squash for working types, merge commit for `release` / `hotfix`. `SQUASH` = `true` for squash,
`false` for merge commit. `MSG` = `<PR title> (#<PR_ID>)`.

### Step 4 — Decide (no questions)

Apply the first matching row; after any *resolve* action re-read Step 3 (at most 3 loops):

| State | Action |
|---|---|
| `status: completed` | → **Step 6a** (Jira), Step 6b (team run), then Step 6 (cleanup) and Step 7 |
| `status: active`, `autoComplete` set and `deleteSource: true` (armed earlier with source deletion) | *resolve:* `az repos pr update --id <PR_ID> --org "$ORG_URL" --auto-complete false -o none` — disarm before any blocker STOP or vote, so a PR that is blocked now cannot complete on its own once the blocker clears, and carry the line `auto-complete (armed with source deletion) disarmed` into every STOP after it and the Step 7 report; the normal rows then run 4a and 5a / 5b with `--delete-source-branch false`. Still armed after the re-read → **STOP** `auto-complete is still set with source deletion on — clear it on the PR, then re-run` |
| `status: abandoned`, `mergeStatus: conflicts`, a vote `-10`/`-5`, or a blocking policy `rejected` | **STOP** — name the blocker and the fix (conflicts: merge `<TARGET>` into the branch, push, re-run) |
| `isDraft: true` | *resolve:* `az repos pr update --id <PR_ID> --org "$ORG_URL" --draft false -o none` |
| a *Minimum number of reviewers* policy exists, is not `approved`, and the current user has no vote ≥ 5 | `self_approve` off → **STOP** `needs an approval — teams.policy.pr.self_approve is off`. On → *resolve:* `az repos pr set-vote --id <PR_ID> --org "$ORG_URL" --vote approve -o none` — report it as a **self-approval**. No such policy → never vote. |
| a blocking policy `queued` / `running` (e.g. the build, a required reviewer) | `self_approve` off → **STOP** `policies running — re-run when they pass (auto-complete needs teams.policy.pr.self_approve)`. On → **4a**, then **5b** set auto-complete, then **5c** wait. With `--auto` → **STOP** `deferred: policies running — Supervisor retries on the next READY reminder` (no 5b) |
| all blocking policies `approved` / `notApplicable` (or none exist) | **4a**, then **5a** complete now (with `--auto`: the `--recheck` first) |

### Step 4a — Tracker comments (immediately before 5a or 5b)

**Opt-in:** `workflow.tracker_comments` in `.claude/project-profile.json` is not `true` (absent, `false`, no profile) → skip this step; 5a / 5b run as before. Otherwise the gate **applies** without `--auto`, when the effective tracker (as `team-tracker.sh` resolves it)
is not `none` and a ticket key resolves from the PR: github → the `<n>` of `<type>/<n>-…` in `SOURCE`; jira → the first
Jira key token in `SOURCE` — `[A-Z][A-Z0-9_]+-[0-9]+` with a character outside `[A-Za-z0-9_]` or
the text's edge before it and a character outside `[A-Za-z0-9]` or the text's edge after it, so
`OPS_CORE-42` never yields `CORE-42`, `fix/ABC-12_login` yields `ABC-12` and a one-letter `B-2` is no
key — else in the PR title. No key → `Tracker comments: skipped — no
ticket key`, and 5a / 5b runs. Otherwise run [.agents/reference/tracker-comments.md](../../.agents/reference/tracker-comments.md)
§5 (baseline by §5.3, the no-plan row) via
`node .claude/lib/tracker-snapshot.mjs compare <baseline> <fresh>`:

- exit `0` → one report line, then 5a or 5b;
- exit `3` → **STOP, no merge**: list the ids (id, created, first sentence). The user decides — a
  ledger line `informational` (§6 → Solo decisions) or a follow-up ticket — and re-runs;
- exit `4` or a failed read → **STOP, no merge** until the user decides; the baseline stays.

`--auto` (the Supervisor's team path) skips this step: the Supervisor runs the team's merge-time
check itself before it calls `/pr-merge --auto` (`.agents/reference/team-pipeline.md` §5a). Never print the read or the snapshot. Checked once: an armed
auto-complete completes later without another read — the contract's §7 limit.

### Step 5 — Execute

**5a. Complete now:**
```bash
az repos pr update --id <PR_ID> --org "$ORG_URL" --status completed \
  --squash <SQUASH> --delete-source-branch false --merge-commit-message '<MSG>' \
  --query "{status:status,mergeStatus:mergeStatus}" -o json
```
With `--auto`, run (only when present — absent, `--auto` stopped earlier) `bash .claude/lib/team-automerge-check.sh <AUTO> --recheck <PR_ID>` immediately
before this call; exit ≠ 0 → STOP with its `RECHECK: no — …` line, nothing armed.
Azure DevOps completes asynchronously — re-read `az repos pr show` (a few reads) until `status` is
`completed`, then → Step 6a. With `--auto`, compare the completed PR's
`lastMergeSourceCommit.commitId` with the gate's `source` in
`.agents/team/watch/automerge/<AUTO>.json`; a mismatch → report `merged unvalidated commit <sha>`
to the Operator (the merge stands; nothing is undone). Under an enforced merge policy a `merged unvalidated commit` is reported to the Operator as a merge of a revision the merge policy did not clear.

**5b. Set auto-complete** (Azure DevOps merges by itself once every blocking policy passes):
```bash
az repos pr update --id <PR_ID> --org "$ORG_URL" --auto-complete true \
  --squash <SQUASH> --delete-source-branch false --merge-commit-message '<MSG>' -o none
```

In 5a and 5b the message goes in single quotes, each `'` of the title written as `'\''` (a title
is data; backticks or `$(` inside double quotes would run). `--delete-source-branch` is always
`false`: whether the source branch goes is decided once, after `completed`, in Step 6.1.

**5c. Wait for it** — the user asked for a merge, so finish the job instead of handing back a
"re-run later". Start a `Monitor` (background until-loop, one `az repos pr show … --query status`
every 60 s, **max 30 min**) and end the turn; the notification resumes this command:

- `completed` → Step 6a.
- `abandoned`, or a policy flips to `rejected` (check `az repos pr policy list` once when the loop
  ends) → report the blocker and stop. Auto-complete stays set; nothing else is changed.
- Timeout → report what it still waits for (e.g. "Build running 30 min") and say that the source
  branch is deleted only by a re-run after the PR completes: run `/pr-merge <id>` once it is
  `completed` to do the cleanup.

Any `az` error (e.g. "policy not satisfied", 403) → show it verbatim and stop; never retry with
other flags, never `--bypass-policy`.

### Step 6a — Tracker: move the ticket

Runs on every path that reaches `completed`, including a rerun on an already completed PR. The
tracker, the key and every Jira decision come from `.claude/lib/team-tracker-merged.sh`
([tracker-merged.md](../../.agents/reference/tracker-merged.md)); github and none print a `skip:`
line. A tracker failure is reported, never a reason to stop the cleanup.

0. Re-read the completed PR (Step 3's read predates completion):
   `az repos pr show --id <PR_ID> --org "$ORG_URL" --query "{title:title,source:sourceRefName,commit:lastMergeCommit.commitId}" -o json`.
   `COMMIT` = that `commit`; empty → pass it empty (`--commit ''`): `plan` writes
   `merge commit unavailable` into the comment, and the report says the same.
1. `TEAM` = the `--auto` team, else the team an anchor names for `SOURCE` without `refs/heads/`
   (`find .agents/team/anchors -maxdepth 1 -name '*.json' -exec jq -r --arg b '<SOURCE without refs/heads/>' 'select(.branch == $b) | .team' {} +`,
   the branch single-quoted with each `'` written as `'\''` — a branch name is provider data;
   no `.agents/team/anchors` directory, as in a project without teams, means no team).
   Several teams → `Tracker: ambiguous team ownership (<teams>) — not transitioned`, no Jira call,
   go to Step 6. With a `TEAM`, the team form — the run's ticket, whatever the PR title names:
   `bash .claude/lib/team-tracker-merged.sh plan --team '<TEAM>' --pr <PR_ID> --commit '<COMMIT>' --source '<SOURCE>'`.
   Without one, the PR form:
   `bash .claude/lib/team-tracker-merged.sh plan --pr <PR_ID> --commit '<COMMIT>' --title '<title>' --source '<SOURCE>'`.
   Every value is single-quoted, each `'` written as `'\''`. Then follow the procedure; its
   `Tracker:` line goes into the report, and every outcome → Step 6.

### Step 6b — Team run: end its TeamLead

Runs on every path that reaches `completed`, when the PR belongs to a team run: the `--auto
<team>` team, else the team whose clone `.agents/team/team.json` has `branch` = `SOURCE` without
`refs/heads/`. None → skip silently. Run, only when present (absent → skip silently), `bash .claude/lib/team-lead.sh finalize <team> merged`
(idempotent: it ends the run's per-run TeamLead, if any, and marks the run finalized). A failure is
reported with its retry command, never a reason to stop the cleanup.

### Step 6 — Cleanup (only after `completed`)

Step 6b runs first on every path that reaches this step (after Step 6a, whatever its outcome).

1. **Remote branch.** `MERGED_SRC` =
   `az repos pr show --id <PR_ID> --org "$ORG_URL" --query lastMergeSourceCommit.commitId -o tsv`
   (one read). Keep the remote branch, and say why, when any of these holds:
   - `SOURCE` is in `KEEP` (`## Guardrails`) → nothing is deleted on any outcome; run
     `git ls-remote --exit-code origin refs/heads/<SOURCE>` (exact ref) for the report: found →
     "`<SOURCE>` is a long-lived branch — kept"; exit 2 → "`<SOURCE>` is a long-lived branch —
     gone from origin; restore it on the host"; any other exit → the error verbatim and
     "`<SOURCE>` is a long-lived branch — existence on origin unknown";
   - another active PR has it as its source —
     `az repos pr list --org "$ORG_URL" --project "<project>" --repository "<repo>" --source-branch "<SOURCE>" --status active --query "[].pullRequestId" -o json`
     is non-empty, or the lookup fails → "`<SOURCE>` is the source of active PR `#…` — kept";
   - `git ls-remote --exit-code origin refs/heads/<SOURCE>` finds no branch → nothing to do;
   - its sha differs from `MERGED_SRC` (or `MERGED_SRC` is empty) → "`origin/<SOURCE>` moved after
     the merge — kept".

   Otherwise `git push origin --delete <SOURCE>` (merged per the completed PR; covered by this
   command's consent).
2. **Local** — only with a clean working tree (`git status --porcelain` empty; dirty → skip this
   step and say why):
   - `git switch <TARGET>` → `/pull`. The switch fails (e.g. `<TARGET>` is checked out in another
     worktree) → report it verbatim and skip the rest of this item (no pull, no branch deletion, no
     prune).
   - local `<SOURCE>` exists (`git rev-parse --verify --quiet refs/heads/<SOURCE>`), `SOURCE` is
     not in `KEEP` and its tip equals `MERGED_SRC` → `git branch -D <SOURCE>` (ask-tier prompt;
     `-D` because a squash merge is never an ancestor — safe, Azure DevOps confirmed the PR
     completed). In `KEEP` or a different tip → keep it and say why.
   - `git fetch origin --prune`

### Step 7 — Report

✅ PR `#<id>` completed · self-approval if cast · strategy · merge commit (`lastMergeCommit`) ·
remote branch (deleted by this command / kept — why; a long-lived branch as its exact-ref read
found it: kept / gone from origin — restore it on the host / existence on origin unknown, never a
bare "kept") · local state as Step 6.2 ran it (`<TARGET>`
up to date, then local branch removed / kept — why (`KEEP`, tip ≠ `MERGED_SRC`) / absent; or the
local step skipped — why (dirty tree, failed switch); never "removed" for a branch that was not) ·
URL `<ORG_URL>/<project>/_git/<repo>/pullrequest/<id>`. Then one line on
what happens next per `.agents/reference/git-policy.md` (the project's build/deploy after a merge).
Add `Tracker comments: <none new … | the STOP line | skipped — <reason>>` when Step 4a ran.
Add Step 6a's `Tracker:` line (tracker jira; its forms are in tracker-merged.md → Procedure).
Then run `bash .claude/lib/batch-gate.sh due --merged here=<lastMergeCommit>@<TARGET>` (only when present) from the
checkout `/pr-merge` runs in and add its lines to the report verbatim; no output, or no such
script → nothing; it never changes the outcome.
If it stopped or timed out: what it waits for; whether auto-complete is set now — after 5b it is
still set, without source deletion (never with `--auto`, which never arms it); a STOP before 5b
leaves the PR's own setting — and, when Step 4 disarmed one armed with source deletion, the line
`auto-complete (armed with source deletion) disarmed` as history (with no 5b after it the PR does
not complete by itself); and that the source branch is deleted only by a re-run
(`/pr-merge <id>`) after the PR completes. With `--auto` the report is the one-line note
`auto-merge <team> PR #<id> <merge commit> (QA <Verdict>)` for Supervisor, then Step 6a's `Tracker:` line (skip, refusal and error included) · plus the batch-gate lines, if any.

---

## GitHub path

Coordinates: `<owner>/<repo>` is the `path` of `python3 -I .claude/lib/git_origin.py resolve`, run
once before Step G1. This is the `/pr-create` Step 3 parser, so scp-style
(`git@github.com:<o>/<r>.git`), HTTPS and `ssh://git@github.com[:<port>]/<o>/<r>.git` origins give
the same `<owner>/<repo>` (`.git` stripped). When resolve fails, STOP with its own stderr reason
verbatim (an invalid `git_web` in the profile, say). STOP when its `public_kind` is not `github`
(the origin itself is not on github.com, whatever the profile's `git_host` says) or when its
`path` is not exactly two non-empty segments, with the message: "origin `<display>`
is not a github.com repository — /pr-merge's GitHub path merges only there; fix `origin` or the
profile's `git_host`". Every `gh pr` call passes `--repo <owner>/<repo>` (the account-scoped
`gh api user` takes none). No step asks a question; every STOP names its fix.

### Step G1 — Guards and auth

- `.agents/team/session.json` exists → STOP: "a team role never merges — the Supervisor merges
  team PRs (team-mode.md §9)".
- `gh api user --jq .login` fails → STOP with the error and the fix `gh auth login`.

### Step G2 — Find the PR

Same argument grammar as Step 2. `--auto` → STOP: "--auto is the Azure DevOps team path only".

- `<n>` → `gh pr view <n> --repo <owner>/<repo> --json number,title,url,state,isDraft,mergeable,headRefName,headRefOid,baseRefName,headRepositoryOwner,headRepository,mergeCommit`.
- Empty → `BRANCH` = `git rev-parse --abbrev-ref HEAD`, then
  `gh pr list --repo <owner>/<repo> --head <BRANCH> --state open --json number,headRefName,headRepositoryOwner,headRepository`,
  keeping only entries with `headRepositoryOwner.login + "/" + headRepository.name` =
  `<owner>/<repo>` and `headRefName` = `BRANCH` (the `/pr-create` Step 7a filter). Exactly one →
  `gh pr view` it as above. Several → STOP, list them: "run `/pr-merge <n>`" (never guess).
  None → the rerun lookup: the same `gh pr list` with `--state merged` (fields + `headRefOid`) and
  the same filter.
  - Exactly one, and `git rev-parse --verify --quiet refs/heads/<BRANCH>` equals its `headRefOid`
    → `gh pr view` it as above (Step G4 routes it as `MERGED`).
  - Exactly one, local tip different or absent → STOP: "No open PR for `<BRANCH>`; merged PR
    `#<n>` (head `<sha>`) is not this branch's tip — run `/pr-merge <n>` to finish its cleanup, or
    /pr-create". (Step G3(c) is skipped for a merged PR, so an old merged PR of a reused branch
    name must not reach the tracker step and the cleanup.)
  - Several → STOP, list them: "run `/pr-merge <n>`".
  - None → STOP: "No open PR for `<BRANCH>` — run /pr-create first."

`HEAD` = `headRefName`, `BASE` = `baseRefName`, `HEAD_SHA` = `headRefOid`; then print the solo merge setting (`## Solo merge setting`) for `<HEAD>`.

### Step G3 — Whose PR is it

Runs for both lookups, before any write:

- (a) **Fork:** head repository (`headRepositoryOwner.login + "/" + headRepository.name`) ≠
  `<owner>/<repo>` → STOP: "a fork's PR — not merged from here".
- (b) **Team run:** the invoking checkout's own `.agents/team/team.json` has `branch` = `<HEAD>` (a
  team clone, also between role sessions) → the STOP below. Otherwise `find .agents/team/anchors -maxdepth 1 -name '*.json' -exec jq -r --arg b "<HEAD>" 'select(.branch == $b) | .team' {} +`
  prints a team → STOP: "PR of team `<team>` — team PRs merge through team-merge-check.sh →
  team-integrate.sh".
- (c) **Own work:** unless the PR is already `MERGED`, `git rev-parse --verify --quiet refs/heads/<HEAD>` must equal `HEAD_SHA`;
  else STOP. Local `<HEAD>` exists and `git merge-base --is-ancestor <HEAD_SHA> refs/heads/<HEAD>`
  succeeds → "local `<HEAD>` is ahead of the PR head — check out `<HEAD>`, run /push, then
  re-run". Otherwise (absent, behind, diverged, `HEAD_SHA` unknown locally) → "`<HEAD>` is not
  this checkout's branch at the PR head (`<HEAD_SHA>`) — a team PR from another machine, or
  unpulled work; pull it or merge it where it was made". (c) is the cross-machine guard: anchors
  exist only on the machine that runs the team.

### Step G4 — Decide (no questions)

Apply the first matching row; after any *resolve* action re-read Step G2's `gh pr view` (at most 3
loops). `HEAD_SHA` stays the sha Step G3 accepted: a re-read whose `headRefOid`, `headRefName` or
head repository differs → STOP: "the PR head moved after the ownership check — re-run".

| State | Action |
|---|---|
| `state: MERGED` | `MERGE_SHA` = Step G2's `mergeCommit.oid`, then → **Step G6**, then **Step G7** (a rerun finishes the tracker step and the cleanup) |
| `state: CLOSED` | **STOP** — closed without merge |
| `isDraft: true` | *resolve:* `gh pr ready <n> --repo <owner>/<repo>` |
| `mergeable: CONFLICTING` | **STOP** — merge `<BASE>` into the branch, push, re-run |
| `mergeable: UNKNOWN` | *resolve:* re-read (GitHub computes it lazily); still `UNKNOWN` after the loops → **STOP** |
| `mergeable: MERGEABLE` | → **Step G5** |

### Step G5 — Required checks, then merge

Read the required checks: `gh pr checks <n> --repo <owner>/<repo> --required --json name,bucket`.

- The command fails with `no required checks reported` or `no checks reported` (no CI, no branch
  protection, or none marked required) → no required checks, go on. Any other failure → STOP with
  the error verbatim (an unreadable state is not "none").
- Any `bucket` `fail` or `cancel` → STOP naming those checks.
- Any `pending` → start a `Monitor` (background until-loop, the same `gh pr checks … --required`
  every 60 s, **max 30 min**) and end the turn; the notification resumes here. Timeout → report
  what still runs and that `/pr-merge <n>` later continues. Never merge while a check is pending
  (`gh pr merge` would silently arm auto-merge).
- All `pass` / `skipping` → go on.

Then Step 4a (tracker comments, opt-in) exactly as written there, reading its `SOURCE` as `HEAD`
and its "5a or 5b" as the merge below. Then `MERGE` and the strategy from Step 3's rule
(`CLAUDE.md` → Branch model **Merge**; absent → squash for working types, merge commit for
`release` / `hotfix`):

- merge commit → `--merge`
- squash → `--squash`
- rebase → `--rebase`

Immediately before the merge call — after the checks wait and Step 4a, so a long wait cannot make
them stale — two reads:

- **Long-lived head.** `HEAD` in `KEEP` (`## Guardrails`) →
  `gh repo view <owner>/<repo> --json deleteBranchOnMerge --jq .deleteBranchOnMerge`:
  - `true` → STOP: "`<HEAD>` is a long-lived branch (Branch model) and the repository deletes head
    branches on merge — a merge on the host deletes it too; turn off *Automatically delete head
    branches* in the repository settings, then re-run". (The Branch model is local text; GitHub's
    auto-delete does not read it.)
  - A failed read → STOP with the error verbatim: "cannot read `deleteBranchOnMerge` — `<HEAD>` is
    a long-lived branch and an unreadable setting is not `false`; fix the read (`gh auth status`,
    repository access), then re-run".
- **Merge queue and a moved PR.**
  `gh api graphql -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){pullRequest(number:$n){isMergeQueueEnabled baseRefName headRefOid}}}' -f o=<owner> -f r=<repo> -F n=<n> --jq .data.repository.pullRequest`:
  - `isMergeQueueEnabled: true` → STOP: "`<BASE>` requires a merge queue — /pr-merge does not
    enqueue; merge through the queue on the host".
  - `baseRefName` ≠ `BASE` or `headRefOid` ≠ `HEAD_SHA` → STOP: "the PR moved after the checks —
    re-run".
  - A failed read → STOP with the error verbatim (unreadable is not "no queue").

  The seconds between this read and the merge call are not covered — stated and accepted, like the
  Step G7 check-then-delete.

Merge:

`gh pr merge <n> --repo <owner>/<repo> <--merge|--squash|--rebase> --match-head-commit <HEAD_SHA> --subject '<PR title> (#<n>)'`

The subject goes in single quotes, each `'` of the title written as `'\''`: a title is data, and
backticks or `$(` inside double quotes would run. Never `--admin`, never `--auto`, never `--delete-branch`. Any error (head moved, not mergeable,
403) → show it verbatim and STOP; never retry with other flags. Re-read
`gh pr view <n> --repo <owner>/<repo> --json state,mergeCommit,autoMergeRequest` (a few reads) until
`state` is `MERGED`; `MERGE_SHA` = `mergeCommit.oid`. Still not `MERGED` after the reads → STOP with
`gh`'s merge output verbatim and `autoMergeRequest`: "the PR may be queued or armed for auto-merge —
nothing cleaned up; resolve it on the host".

### Step G6 — Tracker

The procedure of [tracker-merged.md](../../.agents/reference/tracker-merged.md) in its PR form,
`bash .claude/lib/team-tracker-merged.sh plan --pr <n> --commit '<MERGE_SHA>' --title '<PR title>' --source '<HEAD>'`
(values quoted as in Step 6a), with `MERGE_SHA` from Step G5 (or, on a rerun, the Step G4 `MERGED`
row). A team PR with an anchor on this machine stops at Step G3 (b); one merged from another
machine has no anchor here and takes the PR form (tracker-merged.md → Rules). Its `Tracker:` line
goes into the report; a tracker failure never skips Step G7.

### Step G7 — Cleanup (only after `MERGED`)

In this order:

- **Long-lived head.** `HEAD` in `KEEP` (`## Guardrails`) → skip item 0 and item 1 (no remote
  deletion) and the local branch deletion in item 2; nothing is deleted on any outcome. Run
  `git ls-remote --exit-code origin refs/heads/<HEAD>` (exact ref) for the report: found →
  "`<HEAD>` is a long-lived branch — kept"; exit 2 → "`<HEAD>` is a long-lived branch —
  gone from origin; restore it on the host"; any other exit → the error verbatim and
  "`<HEAD>` is a long-lived branch — existence on origin unknown".

0. **Shared head.** `gh pr list --repo <owner>/<repo> --head <HEAD> --state open --json number,headRepositoryOwner,headRepository`,
   filtered to `<owner>/<repo>` as in Step G2: another open PR still uses `<HEAD>`, or the lookup
   fails → skip item 1 (deleting the remote branch would close that PR) and report "`<HEAD>` is the
   head of open PR `#…` — remote branch kept".
1. **Remote branch.**
   - `LIVE` = the sha of `git ls-remote --exit-code origin refs/heads/<HEAD>` (exact ref; absent → nothing to do;
     GitHub may have deleted it).
   - `LIVE` = `HEAD_SHA` → `git push origin --delete <HEAD>`.
   - Any other sha → leave it and report "`origin/<HEAD>` moved to `<LIVE>` after the merge — not
     deleted". The check and the delete are two calls: a push in between is not caught (no
     compare-and-swap without `--force-with-lease`, which the deny list blocks) — stated, accepted.
2. **Local** — only with a clean working tree (`git status --porcelain` empty; dirty → skip this
   step and say why):
   - `git switch <BASE>`. The switch fails (e.g. `<BASE>` is checked out in another worktree) →
     report it verbatim and skip the rest of this item (no pull, no branch deletion, no prune).
   - `git pull --ff-only origin <BASE>` (a refusal → report it verbatim, keep going)
   - local `<HEAD>` exists and `git rev-parse refs/heads/<HEAD>` = `HEAD_SHA` → `git branch -D <HEAD>`
     (ask-tier; `-D` because a squash or rebase merge is never an ancestor). A different tip →
     keep it and report "local `<HEAD>` has commits after the merged head — kept".
   - `git fetch origin --prune`
3. **Base state** — only when item 2 reached its pull (a skipped item 2 — dirty tree or failed
   switch — gets no base-state line; its skip reason is the local state):
   `BASE_SHA` = `git rev-parse <BASE>`; `git merge-base --is-ancestor <MERGE_SHA> <BASE>`
   → report "local `<BASE>` at `<BASE_SHA>`, contains the merge commit" (or that it does not, when
   the pull was refused).

### Step G8 — Report

✅ PR `#<n>` merged · strategy · merge commit `MERGE_SHA` · remote branch (deleted by GitHub / by
this command / kept — why; a long-lived head named as such, with its exact-ref read: kept /
gone from origin — restore it on the host / existence on origin unknown, never a bare "kept") ·
local state as Step G7 ran it
(`BASE_SHA`, contains the merge commit, local branch removed or kept — why; or the local step
skipped — why, with no base-state line) · URL. Add `Tracker comments: …` when Step 4a ran and `Tracker: …` (tracker
jira) as in Step 7. Then run `bash .claude/lib/batch-gate.sh due --merged here=<MERGE_SHA>@<BASE>` (only when present)
from the checkout `/pr-merge` runs in and add its lines to the report verbatim; no output, or no
such script → nothing; it never changes the outcome. On a STOP: what blocks and the fix.

## GitLab path

Every GitLab request goes through `.claude/lib/gitlab-mr.sh` (run from the repo root; exit `0` ok ·
`2` coordinates or configuration · `3` a refusal naming its fix · `4` a recoverable host error) —
REST through `glab api` against the web address `/setup:start` recorded, the project by its full
path. The read ops are pre-approved; `ready` and `merge` prompt. Values in single quotes, each `'`
written as `'\''`. The merge request number is its `iid`, written `!<iid>`. No step asks a
question; every STOP names its fix.

### Step L1 — Guards and auth

- `.agents/team/session.json` exists → STOP: "a team role never merges — the Supervisor merges
  team PRs (team-mode.md §9)".
- Coordinates and identity:

```bash
# gitlab-mr:coords
bash .claude/lib/gitlab-mr.sh coords
bash .claude/lib/gitlab-mr.sh identity
```

  A failure → STOP with the helper's line (no recorded web address → `/setup:start --rerun`; a
  glab configuration for another API host, port or protocol, or a failed identity read → the
  `glab auth login --hostname <host> --api-host <host>:<port> --api-protocol https` line). Nothing
  is sent before `coords` has bound glab's endpoint to the recorded web address.

### Step L2 — Find the MR

Same argument grammar as Step 2. `--auto` → STOP: "--auto is the Azure DevOps team path only".

- `<iid>` → `IID`.
- Empty → `BRANCH` = `git rev-parse --abbrev-ref HEAD`, then

```bash
# gitlab-mr:find
bash .claude/lib/gitlab-mr.sh find --source '<BRANCH>' --state opened
```

  (this project's own MRs only — the fork-safe filter). Exactly one → its `iid`. Several → STOP,
  list them: "run `/pr-merge <iid>`" (never guess). None → the rerun lookup:

```bash
# gitlab-mr:find-merged
bash .claude/lib/gitlab-mr.sh find --source '<BRANCH>' --state merged
```

  - Exactly one, and `git rev-parse --verify --quiet refs/heads/<BRANCH>` equals its `sha` → its
    `iid` (Step L4 routes it as `merged`).
  - Exactly one, local tip different or absent → STOP: "No open MR for `<BRANCH>`; merged MR
    `!<iid>` (head `<sha>`) is not this branch's tip — run `/pr-merge <iid>` to finish its cleanup,
    or /pr-create".
  - Several → STOP, list them: "run `/pr-merge <iid>`".
  - None → STOP: "No open MR for `<BRANCH>` — run /pr-create first."

### Step L3 — Whose MR is it, and the method

Before any write:

```bash
# gitlab-mr:check
bash .claude/lib/gitlab-mr.sh check <IID>
```

It refuses a fork's MR, a team role session, a checkout whose `.agents/team/team.json` names the
source branch and an anchor in `.agents/team/anchors/` that does (team MRs merge through
team-merge-check.sh → team-integrate.sh), and — unless the MR is already merged — a local
`refs/heads/<source>` other than the MR head (ahead → "run /push"; absent or diverged → the
cross-machine line of Step G3 (c)). Exit 3 → STOP with its line. On `ok <source> <target> <sha>`:
`HEAD` = source, `BASE` = target, `HEAD_SHA` = sha — fixed here, with the project ids; every later
read that differs in any of them → STOP "the MR moved after the ownership check — re-run" (the
helper's `ready` and `merge` compare them again themselves). With `HEAD` known from the `check`,
then print the solo merge setting (`## Solo merge setting`) for `<HEAD>`.

`MERGE` from Step 3's rule (`CLAUDE.md` → Branch model **Merge**; absent → squash for working types,
merge commit for `release` / `hotfix`) → `METHOD`: merge commit → `merge`, squash → `squash`,
rebase → `rebase`. Every write below carries it, so a project whose merge settings cannot produce
it is refused before any write (the method/settings table in `.agents/reference/pr-host-api.md` §4).

### Step L4 — Decide (no questions)

```bash
# gitlab-mr:state
bash .claude/lib/gitlab-mr.sh state <IID>
```

Apply the row of its `decision` (GitLab's `detailed_merge_status`, made stricter by the required
pipeline); after a *resolve* action read `state` again (at most 3 loops), with the Step L3
comparison:

| `decision` | Action |
|---|---|
| `merged` | `MERGE_SHA` = `landed_sha` (empty when GitLab reports no merge or squash commit), then → **Step L6**, then **Step L7** (a rerun finishes the tracker step and the cleanup) |
| `closed` | **STOP** — closed without merge |
| `armed` | **STOP** "auto-merge is armed on !<iid> — cancel it on the host, then re-run", naming the MR's `force_remove_source_branch` (an armed MR could merge on its own during a wait) |
| `draft` | *resolve:* publish it (below) |
| `wait — host computing` | *resolve:* read again |
| `wait — pipeline …` | start a `Monitor` (background until-loop, one `state` read every 60 s, **max 30 min**, ending when the decision no longer starts with `wait`) and end the turn; the notification resumes here. Timeout → report what still runs and "re-run `/pr-merge <iid>`". Never merge while it waits — the helper refuses too |
| `refuse — …` | **STOP** with the line (it carries the fix: approval, conflicts, rebase, discussions, a failed or unreadable required pipeline, a merge train) |
| `mergeable` | → **Step L5** |

Publish a draft:

```bash
# gitlab-mr:ready
bash .claude/lib/gitlab-mr.sh ready <IID> --sha '<HEAD_SHA>' --source '<HEAD>' --target '<BASE>' --method <METHOD>
```

It re-checks ownership, the coordinates and the method before it removes the `Draft:` prefix of the
title (GitLab's API has no draft field); exit ≠ 0 → STOP with its line.

### Step L5 — Merge

Step 4a (tracker comments, opt-in) exactly as written there, reading its `SOURCE` as `HEAD` and its
"5a or 5b" as the merge below. Then:

```bash
# gitlab-mr:merge
bash .claude/lib/gitlab-mr.sh merge <IID> --sha '<HEAD_SHA>' --source '<HEAD>' --target '<BASE>' --method <METHOD>
```

The helper re-reads right before the call — after the wait and Step 4a — and refuses unless the MR
is still `mergeable` at `HEAD_SHA`, `HEAD` → `BASE`, in this project, with a compatible method; it
clears the MR's own "delete source branch" flag (and, for merge commit and rebase, a stored squash
choice) first, then reads once more and checks everything together. The call pins `sha`, sends
`squash` from `METHOD`, `should_remove_source_branch=false` and `auto_merge=false`; it waits for
`merged` and prints `{"landed_sha","target_branch"}` → `MERGE_SHA` = `landed_sha`. Any exit ≠ 0 →
its line verbatim, STOP; never retry with other flags. `merged into <t>, not <BASE>` → STOP with no
Step L6 / L7 (the target was changed in the seconds between the read and the call — GitLab pins only
the source `sha`; the window Step G5 states, caught after the fact).

### Step L6 — Tracker

The procedure of [tracker-merged.md](../../.agents/reference/tracker-merged.md) in its PR form, with
`MERGE_SHA` from Step L5 (or the Step L4 `merged` row) — empty passed empty, and the report says
"merge commit unavailable":

```bash
# gitlab-mr:tracker
bash .claude/lib/team-tracker-merged.sh plan --pr <IID> --commit '<MERGE_SHA>' --title '<TITLE>' --source '<HEAD>'
```

`<TITLE>` is the MR title. Its `Tracker:` line goes into the report; a tracker failure never skips
Step L7.

### Step L7 — Cleanup (only after `merged`)

1. **Remote branch.**

```bash
# gitlab-mr:cleanup-check
bash .claude/lib/gitlab-mr.sh cleanup-check <IID> --head-sha '<HEAD_SHA>'
```

   One line decides:
   - `delete-remote <HEAD>` (merged, not long-lived, no open MR of this project uses it, every push
     URL of `origin` is the API project, origin's branch still at `HEAD_SHA`) →

```bash
# gitlab-mr:delete-remote
git push --no-follow-tags origin --delete 'refs/heads/<HEAD>'
```

     (the full ref, so a tag of the same name is never the target; `--no-follow-tags`, so
     `push.followTags` adds nothing).
   - `keep-both — long-lived` → nothing is deleted, remote or local; report with G7's exact-ref
     read `git ls-remote --exit-code origin refs/heads/<HEAD>`: found → "`<HEAD>` is a long-lived
     branch — kept"; exit 2 → "`<HEAD>` is a long-lived branch — gone from origin; restore it on
     the host"; any other exit → "`<HEAD>` is a long-lived branch — existence on origin unknown".
   - `keep-both — …` (an open MR still uses it, or the lookup failed; the Branch model unreadable)
     → remote and local branch kept, report why.
   - `keep-remote — …` (moved after the merge, another push destination, origin unreadable) and
     `nothing-remote` → reported; the local item still runs.
   - Exit ≠ 0, or any other output → nothing is deleted, remote or local; report the helper's line.

   The check and the delete are two calls: a push in between is not caught (no compare-and-swap
   without `--force-with-lease`, which the deny list blocks; Step G7 item 1) — stated, accepted.
2. **Local** — Step G7 item 2 with `<BASE>` and `<HEAD>`: clean tree only; `git switch <BASE>` (a
   failure → report it, skip the rest of this item); `git pull --ff-only origin <BASE>`; then
   `git branch -D <HEAD>` only when local `<HEAD>` is at `HEAD_SHA` and the cleanup-check exited 0 with `delete-remote`, `keep-remote` or `nothing-remote` (never `keep-both`)
   (a different tip → "local `<HEAD>` has commits after the merged head — kept"); `git fetch origin --prune`.
3. **Base state** — only when item 2 reached its pull and `MERGE_SHA` is not empty: as Step G7
   item 3.

### Step L8 — Report

✅ MR `!<iid>` merged · method and the history it produced (squash on a merge-commit project: a
squash commit plus a merge commit) · `MERGE_SHA`, or "merge commit unavailable" · remote branch
(deleted by this command / kept — the cleanup-check line; a long-lived head with its exact-ref read)
· local state as Step L7 ran it · URL. Add `Tracker comments: …` when Step 4a ran and `Tracker: …`
from Step L6. Then — only with a non-empty `MERGE_SHA` —
`bash .claude/lib/batch-gate.sh due --merged here=<MERGE_SHA>@<BASE>` (only when present) from the checkout
`/pr-merge` runs in, its lines added verbatim; no output, or no such script → nothing. On a STOP:
what blocks and the fix.

## Bitbucket path

Every Bitbucket Cloud request goes through `.claude/lib/bitbucket-pr.sh` (run from the repo root;
exit `0` ok · `2` coordinates, binding or credential · `3` a refusal naming its fix · `4` a
recoverable host error) — REST 2.0 through `curl`, the credential `BITBUCKET_PR_EMAIL` +
`BITBUCKET_PR_TOKEN` only on curl's stdin, the repository bound from origin and addressed by its
uuid. The read ops are pre-approved; `ready` and `merge` prompt. Values in single quotes, each `'`
written as `'\''`. `REPO_UUID` is the `uuid` the Step B1 `coords` printed; every later call passes
it as `--repo-uuid`, and a call whose fresh binding reads another uuid refuses (origin changed —
re-run). The pull request number is its `id`, written `#<id>`. No step asks a question; every STOP
names its fix.

### Step B1 — Guards and auth

- `.agents/team/session.json` exists → STOP: "a team role never merges — the Supervisor merges
  team PRs (team-mode.md §9)".
- Coordinates and identity:

```bash
# bitbucket-pr:coords
bash .claude/lib/bitbucket-pr.sh coords
bash .claude/lib/bitbucket-pr.sh identity
```

  `REPO_UUID` = the coords JSON's `uuid`. A failure → STOP with the helper's line (the missing
  `BITBUCKET_PR_EMAIL` / `BITBUCKET_PR_TOKEN` with their scopes, a repository access token refused,
  a 403 naming the scope, an origin URL that is not the Bitbucket Cloud repository). Nothing about
  a PR is sent before `coords` has bound origin to the API repository.

### Step B2 — Find the PR

Same argument grammar as Step 2. `--auto` → STOP: "--auto is the Azure DevOps team path only".

- `<id>` → `ID`.
- Empty → `BRANCH` = `git rev-parse --abbrev-ref HEAD`, then

```bash
# bitbucket-pr:find
bash .claude/lib/bitbucket-pr.sh find --repo-uuid '<REPO_UUID>' --source '<BRANCH>' --state OPEN
```

  (this repository's own PRs only — the fork-safe filter). Exactly one → its `id` (Step B3's
  `check` must then print `BRANCH` as its source, else STOP: "PR `#<id>` is not from `<BRANCH>` —
  run `/pr-merge <id>`"). Several → STOP,
  list them: "run `/pr-merge <id>`" (never guess). None → the rerun lookup:

```bash
# bitbucket-pr:find-merged
bash .claude/lib/bitbucket-pr.sh find --repo-uuid '<REPO_UUID>' --source '<BRANCH>' --state MERGED
```

  - Exactly one → its `id`, provisionally: Step B3's `check` must print `BRANCH` as its source and
    a full head equal to `git rev-parse --verify --quiet refs/heads/<BRANCH>` (Step B4 then routes
    it as `merged`). A different source, a different or absent local tip, or `-` → STOP: "No open
    PR for `<BRANCH>`; merged PR `#<id>` is not this branch's tip — run `/pr-merge <id>` to finish
    its cleanup, or /pr-create".
  - Several → STOP, list them: "run `/pr-merge <id>`".
  - None → STOP: "No open PR for `<BRANCH>` — run /pr-create first."

### Step B3 — Whose PR is it, and the method

Before any write:

```bash
# bitbucket-pr:check
bash .claude/lib/bitbucket-pr.sh check <ID> --repo-uuid '<REPO_UUID>'
```

It refuses a fork's PR (also a deleted fork), a team role session, a checkout whose
`.agents/team/team.json` names the source branch and an anchor in `.agents/team/anchors/` that does
(team PRs merge through team-merge-check.sh → team-integrate.sh; Bitbucket team merges stay closed
until #496), a declined or superseded PR, and — unless the PR is already merged — a local `refs/heads/<source>` (the exact ref)
other than origin's branch head, or a PR hash that head does not extend (ahead → "run /push";
absent or diverged → the cross-machine line of Step G3 (c)). Exit 3 → STOP with its line. On
`ok <source> <target> <sha>`: `HEAD` = source, `BASE` = target, `HEAD_SHA` = sha (a merged PR: its
recorded head expanded to the full id; `-` when the host cannot resolve it → `HEAD_SHA` empty) —
fixed here; every later read that differs → STOP "the PR moved after the ownership check — re-run"
(the helper's `ready` and `merge` compare them again themselves). With `HEAD` known from the
`check`, then print the solo merge setting (`## Solo merge setting`) for `<HEAD>`.

`MERGE` from Step 3's rule (`CLAUDE.md` → Branch model **Merge**; absent → squash for working types,
merge commit for `release` / `hotfix`) → `METHOD`: merge commit → `merge` (Bitbucket
`merge_commit`), squash → `squash` (`squash`), rebase → `rebase` (`fast_forward`: the branch's
commits, fast-forwarded). A strategy the repository does not allow is refused by the host at the
merge call — its message verbatim, never a retry with another strategy.

### Step B4 — Decide (no questions)

```bash
# bitbucket-pr:state
bash .claude/lib/bitbucket-pr.sh state <ID> --repo-uuid '<REPO_UUID>'
```

Apply the row of its `decision` (the PR, origin's live head and the commit statuses of that head);
after a *resolve* action read `state` again (at most 3 loops), with the Step B3 comparison:

| `decision` | Action |
|---|---|
| `merged` | `MERGE_SHA` = `landed_sha` (empty when the landed commit cannot be read), then → **Step B6**, then **Step B7** (a rerun finishes the tracker step and the cleanup) |
| `closed` | **STOP** — declined or superseded, not merged |
| `draft` | *resolve:* publish it (below) |
| `wait — build …` | start a `Monitor` (background until-loop, one `state` read every 60 s, **max 30 min**, ending when the decision no longer starts with `wait`) and end the turn; the notification resumes here. Timeout → report what still runs and "re-run `/pr-merge <id>`". Never merge while it waits — the helper refuses too |
| `refuse — …` | **STOP** with the line (it carries the fix: a failed, stopped or unreadable build, requested changes, a head origin has not got, the merge queue) |
| `mergeable` | → **Step B5** |

Publish a draft:

```bash
# bitbucket-pr:ready
bash .claude/lib/bitbucket-pr.sh ready <ID> --repo-uuid '<REPO_UUID>' --sha '<HEAD_SHA>' --source '<HEAD>' --target '<BASE>'
```

It re-checks ownership and the coordinates, sends `{"draft": false}` alone and re-reads: still a
draft, or title, description or reviewers changed → exit 3; exit ≠ 0 → STOP with its line.

### Step B5 — Merge

Step 4a (tracker comments, opt-in) exactly as written there, reading its `SOURCE` as `HEAD` and its
"5a or 5b" as the merge below. Then:

```bash
# bitbucket-pr:merge
bash .claude/lib/bitbucket-pr.sh merge <ID> --repo-uuid '<REPO_UUID>' --sha '<HEAD_SHA>' --source '<HEAD>' --target '<BASE>' --method <METHOD>
```

Bitbucket's merge call takes no head sha, so the helper pins the head by reads: right before the
call — after the wait and Step 4a, and after every status page — the PR must still be `OPEN`, not a
draft, not queued, `HEAD` → `BASE` in this repository, its hash a prefix of `HEAD_SHA`, no
requested changes, and origin's branch at `HEAD_SHA` (a PR flagged to close its source branch is
cleared first, then read again). The call sends the mapped `merge_strategy` and
`close_source_branch: false`; a queued or slow merge (202 / 555) is read until `MERGED`. Right after
it the merged PR must still name `HEAD_SHA` and `BASE`, and the landed commit has `HEAD_SHA` among
its parents (merge commit) or is `HEAD_SHA` (fast-forward). It prints
`{"landed_sha","target_branch"}` → `MERGE_SHA` = `landed_sha`. Any exit ≠ 0 → its line verbatim,
STOP; never retry with another strategy. `merged, but not the checked head` or `merged into <t>,
not <BASE>` → STOP: no tracker step, no cleanup (the branch moved or the PR was retargeted in the
seconds between the read and the call — the window Step G5 states, caught after the fact). `the
merge did not complete here` → STOP, nothing cleaned up; re-run `/pr-merge <id>` once the PR reads
`MERGED` (a destination with a merge queue merges later, after its builds).

### Step B6 — Tracker

The procedure of [tracker-merged.md](../../.agents/reference/tracker-merged.md) in its PR form, with
`MERGE_SHA` from Step B5 (or the Step B4 `merged` row) — empty passed empty, and the report says
"merge commit unavailable":

```bash
# bitbucket-pr:tracker
bash .claude/lib/team-tracker-merged.sh plan --pr <ID> --commit '<MERGE_SHA>' --title '<TITLE>' --source '<HEAD>'
```

`<TITLE>` is the PR title (`state`'s `title`). Its `Tracker:` line goes into the report; a tracker
failure never skips Step B7.

### Step B7 — Cleanup (only after `MERGED`)

1. **Remote branch.**

```bash
# bitbucket-pr:cleanup-check
bash .claude/lib/bitbucket-pr.sh cleanup-check <ID> --repo-uuid '<REPO_UUID>' --head-sha '<HEAD_SHA>'
```

   (`HEAD_SHA` empty → passed as `-`.) One line decides:
   - `delete-remote <HEAD>` (merged, the PR's own recorded head is `HEAD_SHA`, not long-lived, no
     open PR of this repository — or of its parent, for a fork — uses the branch as its source,
     no open PR targets it, origin's branch
     still at `HEAD_SHA`) →

```bash
# bitbucket-pr:delete-remote
git push --no-follow-tags origin --delete 'refs/heads/<HEAD>'
```

     (the full ref, so a tag of the same name is never the target; `--no-follow-tags`, so
     `push.followTags` adds nothing).
   - `keep-both — long-lived` → nothing is deleted, remote or local; report with G7's exact-ref
     read `git ls-remote --exit-code origin refs/heads/<HEAD>`: found → "`<HEAD>` is a long-lived
     branch — kept"; exit 2 → "`<HEAD>` is a long-lived branch — gone from origin; restore it on
     the host"; any other exit → "`<HEAD>` is a long-lived branch — existence on origin unknown".
   - `keep-both — …` (an open PR still uses it, the lookup failed, the merged PR's source commit is
     not resolvable, the Branch model unreadable) → remote and local branch kept, report why.
   - `keep-remote — …` (moved after the merge, origin unreadable) and `nothing-remote` → reported;
     the local item still runs.
   - Exit ≠ 0, or any other output → nothing is deleted, remote or local; report the helper's line.

   The check and the delete are two calls: a push in between is not caught (no compare-and-swap
   without `--force-with-lease`, which the deny list blocks; Step G7 item 1) — stated, accepted.
2. **Local** — Step G7 item 2 with `<BASE>` and `<HEAD>`: clean tree only; `git switch <BASE>` (a
   failure → report it, skip the rest of this item); `git pull --ff-only origin <BASE>`; then
   `git branch -D <HEAD>` only when local `<HEAD>` is at `HEAD_SHA` and the cleanup-check exited 0 with `delete-remote`, `keep-remote` or `nothing-remote` (never `keep-both`)
   (a different tip → "local `<HEAD>` has commits after the merged head — kept"); `git fetch origin --prune`.
3. **Base state** — only when item 2 reached its pull and `MERGE_SHA` is not empty: as Step G7
   item 3.

### Step B8 — Report

✅ PR `#<id>` merged · strategy and the history it produced (merge commit, one squash commit, or
the branch fast-forwarded) · `MERGE_SHA`, or "merge commit unavailable" · remote branch (deleted by
this command / kept — the cleanup-check line; a long-lived head with its exact-ref read) · local
state as Step B7 ran it · URL. Add `Tracker comments: …` when Step 4a ran and `Tracker: …` from
Step B6. Then — only with a non-empty `MERGE_SHA` —
`bash .claude/lib/batch-gate.sh due --merged here=<MERGE_SHA>@<BASE>` (only when present) from the checkout
`/pr-merge` runs in, its lines added verbatim; no output, or no such script → nothing. On a STOP:
what blocks and the fix.

## Stage end marker (token usage)

When this command finishes — after its final report, and on any path that ends it early (STOP,
refusal, blocker) — run exactly this once, as its own Bash call from the repo root, with nothing
chained before or after it:

`bash .claude/lib/costs/runtime-mark.sh stage end pr-merge`

The command does nothing by itself; the stage hook records it as the end of this stage for
`cost.py report --by-stage` (`.agents/reference/token-usage.md` → Stages). Inside a sub-agent the
hook ignores it.
