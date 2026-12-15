---
description: Prepare a pull request — push the branch, derive title + dest from the Branch model and the tracker, fill the repo's PR template honestly, print the create-PR URL. Opens the PR (GitHub, Azure DevOps, a GitLab merge request or a Bitbucket Cloud pull request) only with the effective workflow.pr_open (project or .claude/pr.local.json) and either a Create answer or, with workflow.pr_open_unasked on at the Trunk, the printed preview alone; never merges itself — with the solo merge on it hands the PR it created to /pr-merge.
argument-hint: "[ISSUE-KEY | github: 42 or #42 (optional — derived from the branch name if omitted)]"
allowed-tools: Bash(git status:*), Bash(git branch:*), Bash(git rev-parse:*), Bash(git remote:*), Bash(git log:*), Bash(git diff:*), Bash(git fetch:*), Bash(git ls-remote:*), Bash(git show:*), Bash(ls:*), Bash(cat:*), Bash(bash .claude/lib/team-tracker.sh show:*), Bash(bash .claude/lib/branch-model.sh:*), Bash(bash .claude/lib/pr-delivery.sh:*), Bash(gh api user:*), Bash(gh pr list:*), Bash(gh pr view:*), Bash(az repos show:*), Bash(az repos pr list:*), Bash(az repos pr show:*), Bash(python3 -I .claude/lib/git_origin.py:*), Bash(bash .claude/lib/gitlab-mr.sh coords:*), Bash(bash .claude/lib/gitlab-mr.sh identity:*), Bash(bash .claude/lib/gitlab-mr.sh find:*), Bash(bash .claude/lib/bitbucket-pr.sh coords:*), Bash(bash .claude/lib/bitbucket-pr.sh identity:*), Bash(bash .claude/lib/bitbucket-pr.sh find:*), mcp__atlassian__jira_get_issue, Skill, AskUserQuestion
---

# /pr-create — Prepare a Pull Request (host-agnostic)

Prepare everything needed to open a PR, then **stop and hand the user a ready-to-paste PR**. The
command **never creates the PR and never merges** — the user opens it from the host UI so the PR
is authored by **them**, not by a token or bot identity, and so the outward-facing act (reviewers
get notified) stays a human one. Output: push confirmation · create-PR URL · title · filled
description + checklist · post-merge reminder. A project may opt in to having the command open the
PR (`workflow.pr_open`, Step 7a) — still only after the user has read the full draft and answered
**Create**, or, when the project also turns on `workflow.pr_open_unasked` and that is merged on the
Trunk, right after the full draft is printed, with no question; the default stays off for the reason
above.

Issue key argument: **$ARGUMENTS** (optional)

---

## Guardrails

- **Never create the PR unless Step 7a's effective opt-in is on and either the user answered Create
  or the resolver reports `create_question=skip` (then after the printed preview); never merge — Step 7b only invokes `/pr-merge <id>`, never a host merge call; never commit.** Dirty tree
  → tell the user to run `/commit` first. Outside Step 7a never call a host API (`gh`, `glab`, `az`,
  `curl`, `.claude/lib/gitlab-mr.sh`, `.claude/lib/bitbucket-pr.sh`) — the one exception is
  Step 7b's read-only re-read of the PR right before a handoff. On GitLab every host call goes
  through `.claude/lib/gitlab-mr.sh`; never a `glab mr` verb. On Bitbucket every host call goes through
  `.claude/lib/bitbucket-pr.sh`; never a direct `curl`. Never pass `--auto-complete` or `--bypass-policy`, never
  retry a failed create with other flags; one PR per branch and destination. Reading the issue through
  `team-tracker.sh show` is fine. No tracker status is moved here: delivery is the merge.
- **Protected-branch refuse.** Current branch listed under **Protected** in `CLAUDE.md → ### Branch
  model` (fallback when the block is absent: `main`, `master`, `trunk`, `develop`) → STOP: "You are on
  protected branch `<b>` — PRs are opened from a working branch."
- **PR layer off.** `.claude/project-profile.json` has `teams.pr_provider: none` → STOP:
  "teams.pr_provider is none — the PR layer is off for this project; set it to github,
  azure-devops, gitlab or bitbucket to open PRs."
- **The only outward actions are the push**, delegated to `/push` (own branch, never `--force*`),
  **and, opt-in only, the PR the user approved in Step 7a, or the one `create_question=skip` creates
  after its preview.** The create call (`gitlab-mr.sh create` and
  `bitbucket-pr.sh create` too) is deliberately not in `allowed-tools`: the permission prompt is a second gate after the
  question (and the gate that stays when there is no question).
- **Faithful checklist.** Fill the template from the actual diff. Check `[x]` only what is genuinely
  true; otherwise mark **N/A** with a one-line reason. Never tick "tests pass" without having run
  the project's Validation commands in this session.

---

## Process

### Step 1 — Preflight

Run in parallel: `git rev-parse --abbrev-ref HEAD` (→ `BRANCH`), `git status --porcelain`,
`python3 -I .claude/lib/git_origin.py resolve` (→ `KIND`, `WEB`, `RPATH` — the project path; its
`display` is the origin with user info removed, the only form ever printed), and `cat CLAUDE.md`
sections **Branch model** + **Validation**.

- Detached `HEAD` → stop. Protected branch → refuse per Guardrails.
- Dirty tree with un-committed owned changes → STOP: run `/commit` first. Unrelated untracked
  files: note them, do not block.

### Step 2 — Derive type, key, dest, merge strategy

- `TYPE` = first path segment of `BRANCH`. Valid types and their **Base → PR dest** come from the
  Branch model. Unknown type → warn, continue with dest = **Integration** (else **Trunk**).
- **Tracker** — the effective one: `.claude/project-profile.json` → `teams.tracker` when a `teams`
  block exists, else the top-level `tracker`, else `none`.
- `KEY` — **github:** `$ARGUMENTS` if given (`^#?\d+$`, `#` dropped), else the number in
  `BRANCH` matching `^[^/]+/(\d+)-`. **Otherwise:** `$ARGUMENTS` if given, else the first
  `[A-Z]+-\d+` match in `BRANCH`, uppercased. May be empty (keyless maintenance branch) — proceed
  with a warning, no prefix.
- `DEST` from the Branch model's **Base → PR dest** row for `TYPE`. Block absent → resolve
  `git symbolic-ref refs/remotes/origin/HEAD`, then `main`, then `master`; **never assume
  `develop`**.
- **Recorded line** — `bash .claude/lib/branch-model.sh line <BRANCH>` (written by `/start-task`):
  - recorded `L` = `bash .claude/lib/branch-model.sh default-base --type <TYPE>` → keep the row's
    `DEST` (gitflow's `release`/`hotfix` back-merge note stays);
  - any other recorded `L` (a Maintenance line, or Trunk/Integration chosen with `--line`) →
    `DEST = L`. A Maintenance `DEST` gets one informational line in the output: "Fix on a
    maintenance line — port it to <Integration> if it applies there too.";
  - nothing recorded (exit 1: a branch made by hand or before `/start-task` recorded lines) → the
    row's `DEST` as above. When `branch-model.sh fields` lists Maintenance lines, `git fetch origin
    <L>` and count `git log --oneline origin/<L>..HEAD` for the row's `DEST` and each of them, then ask once with
    `AskUserQuestion` which line the work belongs to — the row's `DEST` first, the closest one marked
    "looks cut from here" (a **suggestion**: history cannot tell which line the work was started
    on, so it is never applied silently). Answer `L` → `DEST = L` as above and `branch-model.sh
    record <BRANCH> <L>`, so the question is not asked again.
- **Retired check:** a `DEST` listed under `retired=` (`branch-model.sh fields`) → STOP:
  "`<DEST>` is retired — target the Integration or a Maintenance line."
- `MERGE` from the Branch model's **Merge** field; absent → squash for working types, merge commit
  for `release` / `hotfix` (CLAUDE.md rule). If the preset routes `release`/`hotfix` into a second
  branch as well, surface that second merge in the output.
- `git fetch origin <DEST>` then `git log --oneline origin/<DEST>..HEAD`. No commits ahead → STOP:
  "Branch has no commits ahead of `<DEST>` — nothing to PR."

### Step 3 — Host detection

Read the platform with `python3 -I .claude/lib/git_origin.py resolve` (the profile's `git_host` / `git_web`, else the public host of `origin`) — Step 1's result: `KIND`, `WEB`, and `RPATH` as `<owner>/<repo>` / `<path>` below (`.git` already stripped; nested groups kept; a GitHub path in the origin's own spelling).

| Host | Create-PR URL | PR template lookup order |
|------|---------------|--------------------------|
| `github.com` | `https://github.com/<owner>/<repo>/compare/<DEST>...<BRANCH>?expand=1` | `.github/PULL_REQUEST_TEMPLATE.md`, `.github/pull_request_template.md`, `PULL_REQUEST_TEMPLATE.md`, `docs/PULL_REQUEST_TEMPLATE.md` |
| `bitbucket.org` | `https://bitbucket.org/<owner>/<repo>/pull-requests/new?source=<BRANCH>&dest=<DEST>` | `.bitbucket/pull_request_template.md` |
| `kind gitlab` (gitlab.com or self-hosted) | the link printed by `python3 -I .claude/lib/git_origin.py pr-link --source '<BRANCH>' --dest '<DEST>'` (both values single-quoted; a `'` inside a name is written `'\''`) — shape `<web>/<path>/-/merge_requests/new?merge_request%5Bsource_branch%5D=…&merge_request%5Btarget_branch%5D=…`, web port and nested groups kept, branches URL-encoded | `.gitlab/merge_request_templates/Default.md` (else first file there) |
| `kind bitbucket-dc` (the Bitbucket Data Center form) | the link printed by the same `pr-link` command — shape `<web>/projects/<KEY>/repos/<slug>/pull-requests?create&sourceBranch=refs%2Fheads%2F…&targetBranch=refs%2Fheads%2F…` | none |
| Azure DevOps (`dev.azure.com/<org>/<project>/_git/<repo>`, `dev.azure.com/<org>/_git/<repo>` → project = repo, `ssh.dev.azure.com:v3/<org>/<project>/<repo>`, `<org>.visualstudio.com/[DefaultCollection/]<project>/_git/<repo>`, `vs-ssh.visualstudio.com:v3/<org>/<project>/<repo>`; URL-decode, `ORG_URL = https://dev.azure.com/<org>`) | `<ORG_URL>/<project>/_git/<repo>/pullrequestcreate?sourceRef=<BRANCH>&targetRef=<DEST>` | read from the default branch (`git show origin/<default>:<path>`; Azure Repos applies only those): `.azuredevops/`, `.vsts/`, `docs/`, root — `pull_request_template/branches/<DEST>.md` first, then `pull_request_template.md` |
| `kind other`, a null kind, or `pr-link` exit 1 | none — print `BRANCH` and `DEST` and tell the user to open the PR manually; a null `WEB` of `gitlab` / `bitbucket-dc` (a profile from before the web address was recorded) adds "run /setup:start --rerun to record the web address" | none |

The Azure DevOps forms are read from resolve's `display` (the origin with user info removed).
GitHub's compare URL prefills nothing beyond the branches; Bitbucket Cloud ignores title/body
params — so in every case the title and description are pasted from the blocks below.

### Step 4 — Title (tracker soft-fail)

**github**, `KEY` set: `bash .claude/lib/team-tracker.sh show <KEY> --out <scratch>/issue.json`
(`<scratch>` = one `mktemp -d`; it answers for a closed issue too).
- Success → `TITLE = "<issue title verbatim> (#<KEY>)"`; keep its `url`. Note the state if it is
  `CLOSED`.
- Any failure → no hard stop. `TITLE = "<slug words, capitalised> (#<KEY>)"` and flag "⚠️ tracker
  unreachable — replace the title with the real issue title."

**jira**, `KEY` set: `mcp__atlassian__jira_get_issue(issue_key="<KEY>", fields="summary,status")`.
- Success → `TITLE = "<KEY>: <summary verbatim>"` (the ticket summary, not the branch slug —
  readable in the PR list). Note the status if it is Done/Closed.
- Any failure (MCP absent, 401/403/404, literal `${JIRA_URL}`) → no hard stop. `TITLE = "<KEY>:
  <slug words, capitalised>"` and flag "⚠️ tracker unreachable — replace the title with the real
  summary."

No `KEY` → concise human title from the slug, no prefix.

### Step 5 — Push

Invoke `/push`. It sets the upstream on first push, runs the secret scan, and asks before a
protected-branch push (which Step 1 already ruled out). Push rejected → surface the error with
URL user info masked (`python3 -I .claude/lib/git_origin.py redact -`) and stop.

### Step 6 — Build the description

- Template found (Step 3) → use its exact section structure. None → use: **Description** ·
  **Screenshots** (visual changes only) · **Checklist** · **Validation**.
- **Description:** 4–10 lines of *what changed and why*, from `git diff origin/<DEST>..HEAD --stat`
  plus the key hunks. End with the issue link line (omit if keyless):
  - **jira:** `Closes <KEY>`.
  - **github tracker, PR on github.com, `DEST` = the default branch** (`git symbolic-ref
    refs/remotes/origin/HEAD`): `Closes #<KEY>` when the effective github block's `repo`
    (`teams.github`, else the top-level `github`) is `origin`'s `owner/repo`, else
    `Closes <repo>#<KEY>` — a bare `#<KEY>` would name an issue of the code repo.
  - **github tracker, PR on github.com, `DEST` is not the default branch:** GitHub ignores closing
    keywords there and does not link the PR → `Refs <issue url>` and the warning "GitHub will not
    close #<KEY> on this merge — close it by hand once `<DEST>` reaches `<default>`".
  - **github tracker, PR on another host** (GitLab, Bitbucket): their own keyword syntax would
    close *their* issue → `Refs <issue url>` and the warning "close #<KEY> on GitHub by hand after
    the merge".
- **Screenshots:** required when the diff touches user-facing visual surface
  (`*.html|*.tsx|*.jsx|*.vue|*.svelte|*.css|*.scss|*.less` or component templates). State that the
  author must attach desktop and mobile captures — you cannot. Otherwise "N/A — no visual change".
- **Checklist:** each item faithfully (Guardrails). Non-UI / tooling change → UI/QA items N/A with
  reason.
- **Validation:** name the commands from `CLAUDE.md → Validation` that ran in this session and
  their result. Not run → say "not run in this session", never imply green.

### Step 7 — Emit (prepare-only)

In the user's communication language:

1. ✅ push confirmation (branch + upstream).
2. **🔗 Create-PR URL** from Step 3 (or the manual instruction).
3. **Title** — copy block.
4. **Description + checklist** — one copy-paste markdown block.
5. **Post-approval reminder:** `MERGE` strategy for this type, delete source branch, merge message
   `Closing <KEY>`; the second merge for `release`/`hotfix` if the preset needs it. **github with a
   Project:** the board moves only through the Project's own workflow — "item closed" must set the
   option the profile calls `delivered` (GitHub's default sets `Done`); otherwise move the item by
   hand after the merge.
6. Repeat any warning (tracker unreachable, unknown branch type, keyless, the issue will not close
   on this merge) so it is not missed.
7. **Solo PR path** — run `bash .claude/lib/pr-delivery.sh` once (Step 7a reads this result; it
   reads the profile, `.claude/pr.local.json` and — offline, local refs only — the profile at the
   Trunk, no host). `path=merge-deferred` and
   `.claude/commands/pr-merge.md` exists → one line: "merge deferred — after you open the PR, run
   `/pr-merge <id>`". The result also carries `create_question` (`ask` · `skip` · `none`) and
   `create_question_note`; a note other than `none` is printed as one line. An error → print its line
   (Step 7a then ends here).

### Step 7a — Open the PR (opt-in)

**Opt-in:** `workflow.pr_open` resolved by `bash .claude/lib/pr-delivery.sh` (project value, a developer's `.claude/pr.local.json` wins per key; the Step 7 item 7 result) is not `true` → the command ends with Step 7: no host API call, no question.
A resolver error → print its error line, then Step 7 only. Team mode
(the resolver's `context=team`) also ends there — the team PR path is not this step: team
runs follow the provider-specific `.claude/team/pr/` blocks, and this command never opens a team PR.

Otherwise — every exit of this step, a STOP included, prints one typed line
`Outcome: created <id> published | created <id> draft | recovered <id> | existing <id> | cancelled | stopped <why>`
(one value; item 7 and Step 7b read it):

1. **Provider** — `teams.pr_provider` when a `teams` block exists, else the Step 3 host: github.com
   → `github`, Azure DevOps → `azure-devops`, `kind gitlab` → `gitlab`, `bitbucket.org` (resolved
   `kind bitbucket`) → `bitbucket`. Anything else → one line
   "opening is supported for github, azure-devops, gitlab and bitbucket only — open it from the URL above",
   stop (`Outcome: stopped <unsupported provider>`).
2. **Identity** — github: `gh api user --jq .login` (the account `gh` will create with).
   azure-devops: `az repos show --org "$ORG_URL" --project "<project>" --repository "<repo>" --query id -o tsv`
   proves access only; `az repos` may use a PAT (`az devops login`) or the `az login` account, so the
   author is shown as **"not verified — the identity behind your `az repos` credentials"**, never
   as a confirmed name. A failed probe → STOP with the error and the fix (`gh auth login` · `az login`
   / `az devops login --org <ORG_URL>`) — `Outcome: stopped <identity>` (the same for a helper's
   identity failure below).
   gitlab: the coordinates and the identity, two calls from the repo root —
   ```bash
   # gitlab-mr:identity
   bash .claude/lib/gitlab-mr.sh coords
   bash .claude/lib/gitlab-mr.sh identity
   ```
   The author is the printed username (confirmed: the token owner `glab` sends the requests as).
   A failure → STOP with the helper's line — it carries the fix (`/setup:start --rerun` to record
   the web address, or the `glab auth login --hostname … --api-host … --api-protocol https` line).
   bitbucket: the coordinates and the identity, two calls from the repo root —
   ```bash
   # bitbucket-pr:identity
   bash .claude/lib/bitbucket-pr.sh coords
   bash .claude/lib/bitbucket-pr.sh identity
   ```
   Keep `REPO_UUID` = the `uuid` of the coords JSON; every later call passes it. The author is the
   printed name (confirmed: the owner of `BITBUCKET_PR_TOKEN`, whom the requests are sent as). A
   failure → STOP with the helper's line — it carries the fix (the missing `BITBUCKET_PR_EMAIL` /
   `BITBUCKET_PR_TOKEN` and their scopes, a repository access token refused, an origin that is not
   the Bitbucket Cloud repository).
3. **Preview, then ask — or, with `pr_open_unasked`, create.** Publication is immediate and notifies reviewers, so the user sees the
   **full** description before Create — print one block: repo, `BRANCH → DEST`, the pushed tip
   (`git rev-parse HEAD` after the push — local, no host call; Step 7b compares it), `MERGE`,
   template used, author (step 2); then the title and the complete description exactly as they will
   be sent (azure-devops caps the description at 4000 characters: trim prose before this preview,
   never checklist items; gitlab and bitbucket have no such cap — nothing is trimmed). The title and
   the description are printed by commands, not retyped. First write both with the Write tool (item 4's files):
   the description to the path `git rev-parse --git-path PR_DESCRIPTION.md` prints,
   the title to the path `git rev-parse --git-path PR_TITLE.txt` prints. Then run each line of this
   block as its own Bash call, with the literal paths:
   ```bash
   # pr-create:preview
   cat '<title path from git rev-parse --git-path PR_TITLE.txt>'
   cat '<description path from git rev-parse --git-path PR_DESCRIPTION.md>'
   ```
   The two outputs are the preview of record in both branches below; the create calls send exactly
   these files. A failed write or read → no create call (`Outcome: stopped <preview>`).

   **Per-action words** — read from the developer's messages in this session, never from `$ARGUMENTS`
   (Step 2 parses those as the issue key): "ask me first" or "as draft" for this PR → the question
   branch, whatever the resolver says; "leave it open" vetoes every handoff (Step 7b) and skips
   the question only when the resolver reports `create_question=skip` — else the question is asked as
   usual.

   **Unasked branch** — the resolver reported `create_question=skip` and no word above asks for the
   question: after the block above, print the action line `Create: unasked` (or
   `Create: unasked, leave open` after a "leave it open" word) followed by
   ` — workflow.pr_open_unasked is on (<source>); creating it published` (`<source>` = the resolver's
   `pr_open_unasked_source`), plus `; /pr-merge follows at once` on `path=open-merge` when
   `.claude/commands/pr-merge.md` exists and no leave-open word was said. Then continue at item 4 as
   **Create PR** — **Create and merge after checks** when the line carries the `/pr-merge` part —
   always published, never a draft; the create call's permission prompt still shows. A gitlab title
   that `gitlab-mr.sh` reads as a draft (`draft:`, `[draft]` or `(draft)` at its start, any case) →
   the question branch instead, with the line "the title marks a GitLab draft — Edit it or create it as a draft".

   **Question branch** — every other case (`create_question=ask`, an "ask me first" or "as draft"
   word, a GitLab draft title, the quick-actions refusal of item 6): `AskUserQuestion` (four answers, the tool's maximum):
   **Create PR** (labelled **Create and merge after checks** when the resolver's `path` is `open-merge` and `.claude/commands/pr-merge.md` exists) · **Create as draft** · **Edit** (apply the change, rewrite
   both files, run the preview block again, ask again) · **Cancel** (the branch stays pushed; nothing else happens —
   `Outcome: cancelled`). A "create, but leave it open" answer through *Other* creates as Create PR
   does, without the handoff (Step 7b). After the answer print the line `Create: asked — <answer>`. Anything but
   Create → no create call.
   (This rule is the question branch's; the unasked branch above creates after the preview alone.)
4. After Edit, re-run the Retired check on `DEST`. The files item 3 wrote are the ones sent — the
   description at the path `git rev-parse --git-path PR_DESCRIPTION.md` prints (inside the git dir,
   so it can never be committed; works in a linked worktree) and the title beside it: after every
   Edit rewrite both with the Write tool and run the preview block again — the previewed text, unchanged.
5. **Find the PR this branch already has** (before the create, and again after it):
   - github: `gh pr list --repo <owner>/<repo> --head <BRANCH> --base <DEST> --state open --json number,url,isDraft,headRefName,baseRefName,headRepositoryOwner,headRepository`,
     keep only entries with `headRepositoryOwner.login + "/" + headRepository.name` = `<owner>/<repo>`,
     `headRefName` = `BRANCH` and `baseRefName` = `DEST` (`--head` also matches a fork's branch of the
     same name — `team-pr.sh` `find_open` applies the same filter);
   - azure-devops: `az repos pr list --org "$ORG_URL" --project "<project>" --repository "<repo>" --source-branch <BRANCH> --status active -o json`,
     keep entries with `repository.name` = `<repo>` and `sourceRefName` = `refs/heads/<BRANCH>`;
     one whose `targetRefName` is not `refs/heads/<DEST>` → STOP "an active PR of this branch targets
     `<its target>` — not the previewed `DEST`";
   - gitlab (values single-quoted, each `'` written as `'\''`):
     ```bash
     # gitlab-mr:find
     bash .claude/lib/gitlab-mr.sh find --source '<BRANCH>' --dest '<DEST>' --state opened
     ```
     It keeps this project's own MRs (source and target project = the API project, the fork-safe
     filter); exit 3 → STOP with its line (an open MR of the branch to another target, or several);
     `[]` → step 6.
   - bitbucket (values single-quoted as for gitlab):
     ```bash
     # bitbucket-pr:find
     bash .claude/lib/bitbucket-pr.sh find --repo-uuid '<REPO_UUID>' --source '<BRANCH>' --dest '<DEST>' --state OPEN
     ```
     It keeps this repository's own PRs (source and destination repository = the bound uuid);
     exit 3 → STOP with its line (an open PR of the branch to another target, several, or origin now
     naming another repository); `[]` → step 6.

   Exactly one → report it (URL, draft state) and stop: no second PR — `Outcome: existing <id>`.
   More than one → STOP, list them, create nothing — `Outcome: stopped <several open PRs>`. Every
   other STOP of this item (another target, a helper's exit 3, a failed lookup) →
   `Outcome: stopped <its line>`.
6. **Create** (none found). `<TITLE>` is the text of the title file item 3 printed. github and
   azure-devops: the title and the branch names single-quoted, each `'` written as `'\''` — a title is
   data, and a `$(` or a backtick inside double quotes would run:
   - github: `gh pr create --repo <owner>/<repo> --base '<DEST>' --head '<BRANCH>' --title '<TITLE>' --body-file <path from 4>`
     plus `--draft` for Create as draft;
   - azure-devops: `az repos pr create --org "$ORG_URL" --project "<project>" --repository "<repo>" --source-branch '<BRANCH>' --target-branch '<DEST>' --title '<TITLE>' --description @<path from 4> --query "{id:pullRequestId,isDraft:isDraft}" -o json`
     plus `--draft true` for Create as draft;
   - gitlab (values single-quoted as in step 5):
     ```bash
     # gitlab-mr:create
     bash .claude/lib/gitlab-mr.sh create --source '<BRANCH>' --dest '<DEST>' --title '<TITLE>' --body-file '<path from 4>'
     ```
     plus ` --draft` for Create as draft (the title gets GitLab's `Draft: ` prefix). The helper
     refuses a description holding GitLab quick actions (a line starting `/target_branch`, `/draft`,
     … — GitLab runs them on create): exit 3 with a line starting `quick actions:` (after the
     helper's `gitlab-mr:` prefix) → show the line, back to Edit — in an unasked run
     the #611 question with the refusal line (Edit available), then `Create: asked — <answer>`; any other exit 3 (another target,
     several MRs) or exit 4 → the error verbatim, stop — `Outcome: stopped <its line>`. It re-runs
     the lookup after the POST itself — its printed `{iid, web_url, draft, outcome}` is the result;
     `outcome: "existing"` (exit 0 — an MR was open before the POST) → report it as
     `existing <iid>` (`Outcome: existing <iid>`), stop.
   - bitbucket (values single-quoted as in step 5):
     ```bash
     # bitbucket-pr:create
     bash .claude/lib/bitbucket-pr.sh create --repo-uuid '<REPO_UUID>' --source '<BRANCH>' --dest '<DEST>' --title '<TITLE>' --body-file '<path from 4>'
     ```
     plus ` --draft` for Create as draft. The PR is created with `close_source_branch: false`. The
     helper looks up the branch's open PR before and after the POST itself — its printed
     `{id, url, draft, outcome}` is the result (`outcome: "existing"` → `Outcome: existing <id>`);
     exit ≠ 0 → the error verbatim, stop — `Outcome: stopped <its line>`.

   github / azure-devops: whatever the create printed, run step 5 again — a create that succeeded and lost its answer must
   not lead to a second PR. Exactly one → the result. None → the create's error verbatim; stop (no
   retry with other flags) — `Outcome: stopped <create failed>`.

   **Provenance** — only a PR this run's own create call made is `created`:
   - github / azure-devops: `created` only when the create call exited 0 and printed the PR the re-lookup finds (GitHub: the
     printed URL; Azure: the printed `id`), else `recovered`. Published only when the create
     answer (GitHub: sent without `--draft`; Azure: its `isDraft`) and the re-lookup's `isDraft`
     both say `false` — a conflict or a missing field is not published (`created <id> draft`).
   - gitlab / bitbucket: the helper's `outcome` (`created` · `recovered` · `existing`); published
     only when its printed `draft` is `false` — `true` is a draft, `null` (unknown) is never
     handed off (`created <id> draft`).
7. **Report:** ✅ PR `#<n>` (GitLab: MR `!<iid>`; Bitbucket: PR `#<id>`; draft or published) + URL, title, `DEST`, author line; then the typed line
   `Outcome: created <id> published | created <id> draft | recovered <id> | existing <id> | cancelled | stopped <why>`
   (one value); next: Step 7b; review, then `/pr-merge <id>` (when `.claude/commands/pr-merge.md`
   exists), else the host's merge; repeat every warning.

### Step 7b — Solo merge handoff

`/pr-create` never merges itself: this step only decides whether the session invokes `/pr-merge`
for the PR it has just created. It runs after Step 7a's report and hands off only when **all** hold:

1. Step 7a printed `Outcome: created <id> published` — never `existing`, `recovered`, `draft`
   (`created <id> draft`), `cancelled` or `stopped`;
2. the answer was **Create and merge after checks**, or the action line is `Create: unasked` on
   `path=open-merge` — not Create PR, not a "create, but leave it open" answer through *Other*,
   not `Create: unasked, leave open`; a "leave it open" word vetoes the handoff in every branch;
3. Re-run `bash .claude/lib/pr-delivery.sh` (a second call, not the Step 7 result) and it still
   reports `context=solo`, `pr_open=true`, `solo_merge=true` and `path=open-merge` and, when Step 7a
   ran unasked, `create_question=skip` — a resolver error or any change (a setting switched off
   since the Create answer or the unasked create) → no handoff;
4. a read-only re-read of the PR matches the preview — source branch, destination, head sha (the
   preview's pushed tip) and a published state: github `gh pr view <id> --repo <owner>/<repo> --json headRefName,baseRefName,headRefOid,isDraft`;
   azure-devops `az repos pr show --id <id> --org "$ORG_URL" --query "{source:sourceRefName,target:targetRefName,head:lastMergeSourceCommit.commitId,isDraft:isDraft}" -o json`;
   gitlab / bitbucket the helper's `find` output (the step 5 block: `target_branch`, `sha` / `hash`,
   `draft`; Bitbucket's `hash` is abbreviated, so it matches when it is a 7-40 hex prefix of the
   pushed tip — the helper's head-pin rule). Unavailable or a mismatch → no handoff;
5. `.claude/commands/pr-merge.md` exists.

Then run the stage end marker below first (this command's end), and invoke `/pr-merge <id>` with
the Skill tool — that command waits for the required checks and never bypasses a policy.
`context=worker` (a worker clone) → never invoke it there:
"run `/pr-merge <id>` from the main checkout" (`.agents/reference/worker-clone.md` → Stage 6 and merge). Any other case → "`/pr-merge <id>` left"
(without `pr-merge.md`: the host's merge).

End with one line, exactly one value:
`Handoff: invoked` (this session ran `/pr-merge <id>`) · `Handoff: none — open path` (the merge
was never on: Create PR on `path=open`, or the prepare-only paths) · `Handoff: refused — <reason>`
(the setting changed or the resolver failed on the re-run, the PR changed since the preview, not
`created <id> published`, a leave-it-open answer, no `pr-merge.md`) · `Handoff: left to the main checkout`
(`context=worker`).

---

## Notes

- Assumes the work is committed. Never stages, commits, or amends.
- Everything — host, owner/repo, type, key, dest, merge strategy — is derived at run time from
  `origin` and the Branch model; nothing project-specific is hardcoded.

## Stage end marker (token usage)

At this command's definitive end — its work is done, or it stops for good (STOP, refusal, blocker) —
run exactly this once, as its own Bash call from the repo root with nothing chained before or after
it, as the last step **before** the final report (or handback):

`bash .claude/lib/costs/runtime-mark.sh stage end pr-create`

Never at a pause that waits for the user (a question, an approval): the stage goes on after the
answer, and a plain reply records no new start. The call writes nothing itself; when the team
harness has registered the stage hook, the hook records it as this stage's end for
`cost.py report --by-stage` (`.agents/reference/token-usage.md` → Stages). Without the hook, and
inside a sub-agent, it does nothing.
