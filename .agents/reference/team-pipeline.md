# Reference: parallel team pipeline — supervisor runbook

Two AI teams on two tickets at once on one Mac. Each team is a git clone (`teams.clone_name`,
default `../<repo>-<team>`); planner → coder → qa → wrapup run there as fresh Claude sessions on
the session host (tmux or Herdr, [session-host.md](session-host.md)), driven by `team-run.sh`. You (the supervisor, in the main checkout) answer blockers, run the
merge check and merge with `/pr-merge`; the wrapup role reconciles memory in the team's PR. Role contract: [team-mode.md](team-mode.md).

**Why clones, not worktrees.** A worktree shares the parent repo's `.git`, and two team runs would
collide on that shared state: `refs/stash` is shared (one run could pop another's stash), the
branch namespace is shared (two runs creating the same branch name clobber each other), and git's
per-repo locks and config are shared. A clone gives each team an isolated stash, branch namespace
and working tree.

Human overview (starter repo only, not installed by `/setup:teams`): `docs/teams/03-team-pipeline.md`.

---

## Quick start

In any Claude window of the main checkout: `/start-team alfa ABC-777` (and `/start-team gamma ABC-778` in another).
`/start-team` provisions or reuses the clone and launches the runner. Herdr: the runner places each
role it launches (`TEAM_ATTACH=all`, default; `TEAM_ATTACH=planner` only the attended planner and
wrapup) as a pane in the team's own tab of the main checkout's Herdr space (named after the team:
its TeamLead left, the working stage right); the pane carries the role's own status and closes when the stage ends. tmux: no window
opens; the runner prints `attach: tmux attach -t …` for the planner and the wrapup, and
`bash .claude/lib/session-host.sh hint <team>-<role>` names how to look at any role. Coder and QA run alone; the TeamLead answers what it may, and only a
decision that needs you notifies you (`notify.sh`, opt-in channels — below). After answering: `/start-team alfa`. To look at a role:
`bash .claude/lib/session-host.sh hint alfa-coder`. Merge: ask the supervisor ("merge alfa").

- **Which mode** — the run's TeamLead chooses it before any stage, by the **When** rules in
  [team-lead.md → Mode choice](team-lead.md) (§1a); `status` and the team snapshot show it with
  the reason. One line per mode:
  - `brainstorm` — typical tickets: spec + plan, then coder → QA → wrapup.
  - `quick` — small, clear changes: a Codex-reviewed short plan instead of a spec, then coder → QA
    (no wrapup; the ticket moves on merge).
  - `cli` — very simple changes: the TeamLead makes the change itself in its own conversation
    (gates, `/codex-review`, the PR) — no QA, no wrapup.

  The Operator overrides the choice with `--mode` (`/start-team alfa ABC-801 --mode quick`): the
  mode is then fixed for the ticket and no choice is made. Without `--mode` the clone is written
  in mode `lead`.

- **Model and effort per role** come from `.claude/team/roles.json` (default: Opus [1M] for all; effort
  planner high, coder medium, qa high). The planner runs `/brainstorm` at its role effort and
  `/plan-feature` at the command's `effort: medium` (frontmatter). Proof in a run:
  `jq -r 'select(.type=="assistant") | .effort' <planner transcript>` shows `high` before the
  `plan-feature` Skill call and `medium` after it. The runner reads `roles.json` from the main checkout, so a local edit
  applies at the next role launch; commit it to change the default. The qa role's
  `/check-implementation` spawns the two pinned finders in parallel (`correctness-reviewer`,
  `structure-reviewer`; models and efforts in their agent files), proves their model and effort with
  `.claude/lib/finder-model.sh`, and applies their findings itself. When a pinned model is
  rate-limited or unavailable twice, the finder re-runs on the qa role's own model
  (`workflow.finder_fallback`, default `session`; `off` stops the run); the QA report's `Warnings:`
  and the PR description name every fallback. So the qa model in `roles.json` drives the apply, the
  gate and that fallback, not the finders. Codex reviews inside
  `/brainstorm`, `/plan-feature` and `/check-implementation` run on the project profile, which the
  runner exports per role session (`CODEX_HOME`) from `.claude/codex-profile`; their config is
  `$CODEX_HOME/config.toml`. A role launched before that change keeps the environment it started
  with ([codex-spawn.md → Codex profile](codex-spawn.md#codex-profile)). The same holds for
  `CLAUDE_CONFIG_DIR`: an optional `.claude/claude-profile` in the main checkout names it, else the
  runner forwards its own value; it is recorded as `claude_config_dir` in the role's `session.json`,
  where the transcript readers (`team-answer`) take it from.
  Per ticket, without a commit: `/start-team alfa ABC-787 --roles planner=claude-fable-5-2/high`
  (or `bash .claude/lib/team-run.sh alfa roles …` on a running team) writes the clone's
  `.agents/team/roles.override.json`, merged per role and key over `roles.json`; validated at write
  and at each launch, shown by `status`, kept across resumes, archived by `team-next`, removed with
  `roles --clear`. A role already running keeps its model. Entry grammar
  `<role>=[<model>][/<effort>][/<auto|manual>]` (e.g. `coder=//manual`); roles launch in auto
  permission mode by default. `/start-team alfa ABC-900 --permission-mode manual` writes
  `coder=//manual qa=//manual` (mode cli: `cli=//manual`; planner and wrapup stay auto) —
  **mandatory for tickets editing
  `.claude/settings*.json`**, which the auto-mode classifier refuses as self-modification. A clone
  without the `guard-team-egress` hook (or an older `claude`) launches manual with a `warn:` line.
- **No window needs to stay open.** When a team waits for you, open the waiting role
  (the line `bash .claude/lib/session-host.sh hint alfa-coder` prints), answer the
  prompt, detach with `Ctrl-b d`. In auto mode reads no longer prompt: what remains are ask-tier
  commands, egress (`guard-team-egress`), menus and questions. A Herdr pane closes by itself when the role
  ends; a tmux attach ends when you detach (Ctrl-b d).
- **Supervisor egress:** the guard asks the Supervisor only for a row of its table (a push to a foreign host, a `gh` write to someone else's repo, a heavy account operation, a remote shell, a new package) and denies the deny rows; reads, commits and publications on the project's own repos pass — `security-egress.md` → the table.
- **One window for all teams:** Herdr: one tab per team (its name), each with the team's TeamLead
  and the stage running now; a team may not be named like the roles tab `Supervisor`. tmux: `tmux attach`, then `Ctrl-b s` lists every session — arrows + Enter switch.
  `bash .claude/lib/team-run.sh alfa status` peeks without attaching.
- **Notifications** reach you for four producer events (a human decision, an abandon decision, an
  unrepaired failure, a release step), plus `supervisor_waiting` from the notify kit's opt-in
  Supervisor watch (`alerts.supervisor_wait_min`), through `.claude/lib/notify.sh`, on the channels
  you switch on in `~/.agent-comms/notify.json` (Herdr, iMessage; both off by default). With both
  off, what waits for you shows in `/tasks-status`. Prompts, "ready" and stops never notify; a wait
  notifies only through the opt-in Supervisor watch.
- **The supervisor session is not notified.** `/start-team` returns after
  launching; ask it for "status alfa", "show alfa coder" or "merge alfa" when you want.
- **`/tasks-status`** is the Supervisor's on-demand report: what waits for the Operator's decision
  first, then what waits on the team (`attention[]`, PRs awaiting
  merge), then every open task with its team run and PR state. Nothing is pushed — you ask for it.
- **The per-run TeamLead** (brainstorm and quick mode): the runner starts one lead per run and
  you work from the Supervisor's inbox — §5a.

## 1. One-time setup

- `brew install jq`, plus a session host: `brew install tmux`, or Herdr (`teams.session_host`, session-host.md §3)
- `chmod 600 .env` — `team-new.sh` refuses to copy a `.env` with any other mode.
- The PR provider's login for `teams.pr_provider` (`gh auth login` for `github`, `az login` for `azure-devops`), with the right to open pull requests on the repo.
- Disk: one clone ≈ the repo plus its build output after the first build.
- Install and channel order for a new machine: `docs/teams/09-setup.md` in the starter (not installed).
- The runner resolves `.claude/codex-profile` from the role clone first, matching the wrapper
  inside that clone. It falls back to the main checkout only if the clone has no declaration.
  An existing invalid/unresolvable clone declaration refuses before changing `session.json`
  or launching a session; it never falls back to a different profile.
- Never `tmux set-environment -g CODEX_HOME` — the runner sets it per session
  ([codex-spawn.md → Codex profile](codex-spawn.md#codex-profile)).

- Clone directory: `teams.clone_name` is a template (default `<repo>-{team}`; `{Team}` is the capitalized team name). The placeholder must END the template, because the clone glob is a prefix. A team name that collides with an existing directory under that prefix is rejected (APFS ignores case).
- Seed files: a tracked file whose content differs is rejected by the `team-new`/`team-next` preflight.
- Installing into an existing project: run `/setup:teams` (manifest-driven), never copy files by hand.

### One Mac, two projects with teams

Give each project its own tmux server through `env.TMUX_TMPDIR` in the project's `.claude/settings.local.json` (seeded into clones). The runner passes `CLAUDE_CONFIG_DIR` and `CODEX_HOME` per session; `session-host.sh hint <team>-<role>` names the attach command. Verify with `ps eww -p <pid>`.

## 2. Choose tickets

- Any ticket type — code, docs/harness, or operations (rollout, Azure DevOps admin). Operations run
  inside the coder's `/execute` as plan tasks; production/ADO changes are `ask`-tier, so the run
  pauses on a permission prompt until you approve it in the role's window (`needs attention: <hint>`) —
  in auto mode too; the classifier skips only the prompts for ordinary reads and builds.
  This includes deploys: read the target instance in the prompt before approving. Merging stays the
  supervisor's (`/pr-merge` in merge mode host, `team-integrate.sh` in merge mode push).
- Two teams at once only for disjoint code tickets: different files, no schema migration in both, no
  running app needed — the merge check catches textual and build-level breakage only.
- **Operations tickets run one at a time**, never alongside another team, and never two tickets that
  edit the same docs (e.g. ABC-777 → ABC-778 in sequence). The PR carries only the doc changes; the
  production effect happens at approval time, not at merge.
- Permissions come from `.claude/settings.json` plus your `.claude/settings.local.json`, which
  `team-new.sh` copies into the clone — change the local file before provisioning, not after.
- Target line must carry the harness: `teams.trunk` (or a maintenance line that has it).

### Prerequisite

The pipeline runs only after the team harness itself is on the target line: a clone takes its
harness from the base revision, and `team-new.sh` refuses a base without
`.claude/lib/team-record.sh`.

## 3. Provision — once per team, then reuse

Clones are permanent workstations: create `alfa`/`beta` once, then move each to its next ticket.

```bash
bash .claude/lib/team-new.sh  alfa ABC-xxx feature/ABC-xxx-slug origin/<trunk>   # first time
bash .claude/lib/team-next.sh alfa ABC-yyy feature/ABC-yyy-slug origin/<trunk>   # every next ticket
```

Both preflights list every problem at once (tools, `az` login, names, branch pattern, branch
already on origin or used by another team, `.env` mode, harness at base). `team-next.sh` also
refuses while the previous ticket is in flight — runner lock, open `session.json`, live tmux
session, dirty clone, a PR that is not `completed` (an `abandoned` one only with `--abandoned`,
which keeps the old local branch), a completed PR whose merged source is not the old branch's
local tip, or commits without a PR. The clone fetch, the base and new-branch checks and the
`git switch` to the new branch all run before the archive, so a failure leaves the previous
ticket's state in place. It then archives the previous run to
`.agents/team/archive/<ticket>-<UTC>/`, deletes the old local branch (unless abandoned) and
re-copies `.env` and `settings.local.json`.

```bash
bash .claude/lib/team-remode.sh alfa brainstorm   # quick planner failed "too big for quick"
```

After a quick planner's `failed "too big for quick: …"` record, `team-remode.sh`
restarts the same ticket in brainstorm mode. The Supervisor runs it from the main checkout (with role
sessions, the TeamLead profile denies it). It refuses any other last planner
record, another role's records, an accepted planner record, a non-quick mode, a dirty clone, and
commits or a pushed branch beyond `base_sha`. The checks run before `team-run.sh stop` and again
under the runner lock after it, so a record written during the stop is caught. Then: audit final
`archived`, `runs run acked cancel session.json` move to `archive/<ticket>-remode-<UTC>/`, a new
run starts with the notes carried over, and `team.json` mode becomes `brainstorm`; the branch,
`base_sha` and `roles.override.json` stay. Next: `/start-team alfa`.

### Claim at the start

Two machines (or a team and a solo session) may start the same ticket. A NEW `/start-team`
(step 3b) and `/start-task` (step 6b) therefore claim the ticket in the tracker **before** any clone
or branch names it (`/start-team` refuses a memory-only ticket first, step 3a, `team-scope.sh
memory-only`), in this order:

1. **Check** — refuse when the ticket is closed, in the `started` or `delivered` status (Jira: status
   category `In Progress` or `Done`), held by another machine or team (an unreleased claim comment),
   or has an open PR (`closes`/`branch`) or a remote branch `<type>/<KEY>-…` carrying its key.
   The open-PR check asks `team-pr.sh prs <KEY>` on every provider; when the PR layer does not
   offer it (Azure DevOps, `pr_provider: none`, a solo non-GitHub origin) the check prints
   `pr-check skipped (<reason> — …)` and the branch check stands alone; any other failure stops the
   start (exit 4). On GitLab the check lists the project's whole MR history; past 5000 MRs that list is refused, so every claim there stops until the adapter lists open MRs only. The
   refusal is one line naming the status, the PR URLs, the branches and the holder's team and machine:
   `refused: #<KEY> — <findings>`.
2. **Claim** — post one claim comment whose last line is the marker
   `team:claim v1 id=<machine>.<who>.<UTC> machine=… who=<team|solo> branch=… at=… previous=<status>`
   (`<!-- … -->` on GitHub, plain on Jira; `previous` percent-encoded, `none` for no status,
   `no-project` without a board).
3. **Confirm** — read every comment again: the **first unreleased claim wins** (ordered by the
   numeric comment id; a `takeover=` claim clears the earlier ones). A loser posts
   `team:claim-released v1 id=<id> reason=lost-race` and stops naming the holder — it never writes
   the status. Only the winner moves the ticket to `started`. A failed post or status move stops the
   start with a release comment; `skipped (no project)` is the one tolerated status answer.

GitHub runs all three in one call, `bash .claude/lib/team-claim.sh claim <KEY> --who <team|solo>
--branch <branch> [--takeover]`, composing `team-tracker.sh` (`show`, `item-status`, `comment`,
`set-status`) and `team-pr.sh prs` — it calls no `gh` itself. Jira runs them through the session's
MCP (`jira_get_issue` with `include="comments", comment_limit=100`, judged by
`tracker-snapshot.mjs` — `possibly-truncated` stops, `unknown` passes only in Check;
`team-claim.sh refs`, `body` and `holder`), transitions the winner to `jira.started_status` (asked
once and saved when missing; `/setup:start` asks it up front), and `guard-jira-transition.sh` rules
apply. Tracker `none` has no shared signal: one line, and the start continues as before.

- **Release on a failed start.** A start that fails after a won claim and before the clone or
  branch names the ticket gives it back: `team-claim.sh release <KEY> --id <id> --reason
  start-failed` restores the status to the claim marker's `previous` **first** (only while that
  claim still holds and the status still reads `started`; `previous` comes from the marker, never
  from a fresh read), then posts the release comment. A rerun writes nothing new.
- **Release after a close before the mode choice** — the Supervisor's, on the `closed` event with
  reason `abandon-before-mode` (§5a), `--reason closed`; no other close releases the claim.
- **Resume never claims.** `/start-team <team>` and `/start-task` on an existing local branch skip
  the claim. An own unreleased claim from a crashed start passes as `held` — no second comment, the
  `previous` of its first marker — unless the status has moved past `started` (refused).
- **Takeover** only with `--takeover` written by the Operator in that invocation; the new marker
  records `takeover=<superseded id|status>`. It still refuses a closed ticket and a remote branch
  equal to the new branch.
- **Limits.** An open issue sitting in a "Done"-like column that is not the profile's `delivered`
  option is not detected; an issue off the board stops with the hint `team-tracker.sh project-add
  <KEY>`. The claim and release comments are own entries for the tracker-comments freshness check.

## 4. Run

The runner blocks for hours — longer than a Claude Bash call (10 min max) — so `/start-team` starts it
in its own session through the driver, from the main checkout:

```bash
bash .claude/lib/session-host.sh start alfa-runner --kind team --cwd "$PWD" --cli script \
  -- "bash .claude/lib/team-run.sh alfa; read"
bash .claude/lib/session-host.sh hint alfa-runner   # how to watch it
```

or from the supervisor session with `run_in_background`. Open the planner
(`bash .claude/lib/session-host.sh hint alfa-planner`), answer `/brainstorm` and `/plan-feature`, detach; the runner moves
on to coder, qa and wrapup by itself. With a per-run TeamLead the run's lead answers the planner's
questions (§5a); attaching still works. Wrapup opens its window with a plain summary of the run (also
posted as a Jira comment) and asks one question only when it recommends memory or new tickets.

`bash .claude/lib/team-run.sh alfa status` prints team, run, newest record per role, live
sessions, lock holder and the last attention line. All `team-*.sh` scripts are `allow` in
`settings.json`; deploy and Azure DevOps commands inside roles stay `ask`.

## 5. Exit codes

| Code | Meaning | What to do |
|---|---|---|
| 0 | stage(s) advanced; after qa: ready | run the merge check |
| 1 | `failed` record | read the printed reason; fix in the session or relaunch the stage |
| 2 | `blocked` record | attach, answer the question in the session, then `/start-team <team>` (it checks the runner pid, not the runner's session — that outlives the runner on `; read`) |
| 3 | stalled (coder 4 h, cli 4 h, qa 3 h); one Operator event `stalled-[r<n>-]<role>-<attempt>` | attach and look; rerun to keep waiting |
| 4 | a `done` record failed validation a 3rd time in one attempt with no TeamLead (the first two are sent back to the stage with the reason; with a lead the 3rd rings the lead); one Operator event `rejected-[r<n>-]<role>-<attempt>` | read the printed check; fix in the session, rerun |
| 5 | dead session left partial work, or retry limit hit | inspect the clone; decide by hand |
| 6 | cancelled by `stop` | rerun when ready — the stopped session is gone: a stage with no trace relaunches as attempt 2; partial work or attempt 2 → exit 5 |
| 7 | orphan role session without `session.json` | attach or `stop` |
| 8 | closed without merge by the per-run TeamLead (`runs/<run>/closed.json`, event `closed`) | §5a — `closed` |

Every exit also writes the run's audit (team-mode.md §2); `warn: team audit failed` never changes the code.
The 3 and 4 events go through `notify.sh` (`team-run-stop.sh`, marker `runs/<run>/operator-<decision>`)
and are resolved when the run goes on: a record accepted or a new attempt launched.

`bash .claude/lib/team-run.sh alfa stop` asks a live runner to stop (up to 90 s), then ends role
sessions and removes the lock. A stale `lock/` (runner killed, `status` says `lock: stale`) →
`bash .claude/lib/team-run.sh alfa unlock`: it removes the lock only when its pid is dead and the
lock is older than 10 s; the runner never removes a lock by itself (that would race a start).

## 5a. Per-run TeamLead — the Supervisor's runbook

In every mode except a cli run fixed with `--mode cli` the runner launches one TeamLead per run before
the first stage and keeps it until the run ends; `supervisor-sessions.sh` never starts it.
It gates the plan against the order (there is no spec gate — the planner approves its own spec),
answers the stages on an authority, accepts against the order and orders rework;
the contract is [team-lead.md](team-lead.md). Before you rely on it, read the limits in
[team-decision-model.md](team-decision-model.md) §3, "Where the trust ends". What you do:

1. **Order brief.** A NEW run needs one: `/start-team` step 4c writes it with
   `bash .claude/lib/team-brief.sh write <team> <file>` (`## Ticket`, `## Not ordered`,
   `## In-flight work`). Without it the runner exits 4 before any session (team-lead.md §1).
2. **Inbox.** Four run events (and `decision`: a lead's decision waiting for the Operator, shown to
   them as a card — roles/supervisor.md → Decision cards) arrive in `<main>/.agents/team/inbox/Supervisor/new/`, each with a
   doorbell to your registered socket. List them with `bash .claude/lib/team-inbox.sh list Supervisor`;
   after acting, `bash .claude/lib/team-inbox.sh done Supervisor <file>`.

   | Event | Means | Run |
   |---|---|---|
   | `accepted` | the lead accepted the delivery and the wrapup is done (quick: right after the accept); the runner printed `ready:` | (both providers, first) the merge-policy evaluator `bash .claude/lib/team-merge-policy.sh <team>` ([supervisor-sessions.md → Auto-merge](supervisor-sessions.md#auto-merge) item 2; §6 step 2); then (push) `bash .claude/lib/team-starter-land.sh <team>` when the run has a starter half (§6), then the auto-merge gate `bash .claude/lib/team-automerge-check.sh <team>` (it runs `team-merge-check.sh` itself), then `bash .claude/lib/team-integrate.sh <team>`, then the tracker step (§6 step 6); (host) `bash .claude/lib/team-starter-land.sh <team>` when the run has a starter half (§6), then `bash .claude/lib/team-merge-check.sh <team>`, then `/pr-merge` (its Step 6a is the same tracker step); (closed — Bitbucket until #496) the merge check refuses; the PR stays open; no merge step; the brief is the event's `ref` |
   | `closed` | the run ended without merge (exit 8); the body says `PR <id> to abandon before team-next`, `clone free`, or (reason `abandon-before-mode`) `clone free — release the claim` | reason `remode` → `bash .claude/lib/team-remode.sh <team> brainstorm`, then `/start-team <team>`; any other reason but `abandon-before-mode` → abandon the named PR (if any) and free the clone with `team-next`; reason `abandon-before-mode` (a close before the mode choice) → in this order: (1) the anchor `<main>/.agents/team/anchors/<team>.json` still names the event's ticket (`.ticket`) and run (`.lead_sessions.run`) — another ticket or run means the clone has moved on: mark **only this inbox file** done and stop (no cleanup, no release, no `team-next`: every later command addresses the team's current run); an unreadable or missing anchor is an error and the event stays pending; (2) `bash .claude/lib/team-run.sh <team> status` names the event's run, prints `closed: abandon-before-mode` and shows no live runner lock (`unlock` a stale one); then `bash .claude/lib/session-host.sh alive <team>-runner` → `kill` the idle `; read` session; (3) github `bash .claude/lib/team-claim.sh check <KEY> --who <team>` → `held id=<id> …` → `bash .claude/lib/team-claim.sh release <KEY> --id <id> --reason closed` (`free` → already released; `refused:` — a foreign holder, a closed or moved ticket — say so, post nothing, go on to (4)); jira the MCP release of `/start-team` step 4, with `CLAIM_ID` and the decoded `previous` taken only from a complete re-read (snapshot `.status` `complete`) whose `holder --who <team>` prints `self=yes` (`self=no`, verified by a complete read: this team no longer holds the ticket — no transition, no comment, go on to (4); `holder none` → already released → (4); an incomplete read keeps the event pending); none: nothing; (4) `bash .claude/lib/team-inbox.sh done Supervisor <file>`. The clone is then free: the next `/start-team <team> <KEY>` reuses it through `team-next` after its own steps 3a and 3b; nothing runs `team-next` by hand here (it needs the next ticket). A failed call (exit 4) keeps the event pending; rerun the steps from the tracker's state. **Release before reuse:** while such an event is pending, the clone gets no `team-next` and no `/start-team <team> <KEY>` — `team-next` rewrites the anchor step (1) binds to. Only `abandon-before-mode` releases a claim |
   | `collision` | the lead found another team's in-flight work touching this run | answer the lead: `bash .claude/lib/team-inbox.sh write <team> collision-answer --from Supervisor --ticket <k> --run <run> --message "<line>"` |
   | `session_dead` | the lead died, or a stage died with partial work (`ref` = its `.session`) | `/start-team <team>` (it relaunches the lead, or resumes the stage) |
   | `stage_error` | the runner stopped resuming a stage's API error and escalated it to the lead (`ref` = the run's `attention` file, message `attention:<n> <role> <attempt>: <error>`) | print an Operator line; answer the lead's health decision when it arrives `delegated` (`continue|relaunch|close`), or leave it to the Operator |
   | `stage_idle` | a stage stalled past `TEAM_STAGE_IDLE_EVENT_SECS` with no ask open (once per stall) | print an Operator line |
   | `delegated` (only under the Operator's mandate) | a team's pending decision the mandate covers (`ref` = the decision file) | answer it as a delegate or hand it back (`roles/supervisor.md` → Mandate) |

3. **Exit 8.** `closed.json` is written first, so a resume is refused (`run closed (<reason>)`);
   the next ticket is `team-next`, a remode is `team-remode.sh`.
4. **The log.** At merge or close the lead's notes go to `<main>/.agents/team/teamlead-log.md`, one
   block per run (team-lead.md §10): read it to tune rules and the lead's prompt.
5. **Tracker comments before the merge** (opt-in `workflow.tracker_comments: true`, tracker not
   `none`; otherwise skip). After `accepted`, before `team-merge-check.sh` and `team-integrate.sh` /
   `/pr-merge --auto`, run the freshness check of
   [tracker-comments.md](tracker-comments.md) §5 for the run's ticket. The lead is not involved
   after `ready`.
   - Fresh read and snapshot (§2–§3) into your scratchpad.
   - Baseline: the plan's snapshot. The run's `teamlead-acceptance-<n>.json` `tracker` line names
     it as `baseline <artifact>@<rev>`: that artifact's `## From tracker comments` `Read:` line
     gives the path, and `git -C <clone> show <rev>:<path>` gives the file.
   - `--reconciled`: every `<id>@<sha>` of the acceptance gate's own fresh snapshot
     (`runs/<run>[/r<n>]/tracker-acceptance-<n>.json`, newest), because the gate accepted those.
   - `node .claude/lib/tracker-snapshot.mjs compare <baseline> <fresh> --reconciled <list>`:
     exit `0` → merge as before. Exit `3` or `4` (or a failed read) → **no merge** and one Operator
     question: informational (record `- <id>@<sha>: informational — Operator <date>` under
     `## Tracker comments` in the PR description, then merge), or close and restart the ticket
     (`team-next` / a new `/start-team`), or a follow-up ticket. Reopening a ready run for one more
     round is not supported.

The Operator answers human-only decisions in the `<team>-lead` window; you are never asked for a
team question.

## 6. Merge

**GitHub, in order:**
1. **Start signal** — the `accepted` event (wrapup done; quick: the accept) in a run with a TeamLead; in mode cli
   (no TeamLead, no `accepted` event) the runner's `ready:` line with an accepted cli record.
2. **Release freeze, the tracker check and the merge policy** — §5 item 5, as before; then, for
   every run and before the starter half, the merge-policy evaluator
   `bash .claude/lib/team-merge-policy.sh <team>` ([supervisor-sessions.md → Auto-merge](supervisor-sessions.md#auto-merge)
   item 2): no output = no policy; in `observe` it records and never stops; in `enforce` go on to
   step 3 only on `approved` or `none`. A card with an `always-ask` rule (a personal level of 3 or
   lower, or the trunk's rule) is sent only after the auto-merge gate ran, before the starter half
   ([always-ask](supervisor-sessions.md#always-ask)); after the word: step 3, then the integration,
   without a second full gate.
3. **The starter half** — only in the project that develops the starter (`teams.starter_root` set),
   when the PR description names starter commits: `bash .claude/lib/team-starter-land.sh <team>`.
   It merges the run's starter worktree branch (`<starter>-<team>-<ticket>`, or `--worktree`) into
   the starter's `main` with `--no-ff`, pushes it and removes the worktree and the branch. Exit 0 —
   `landed: <b> into main M=<sha>` (or `already merged: … M=<sha>`), then one line per cleanup step
   (`removed:` / `deleted:` / `kept: … — <why>`); 2 — not configured, or the starter checkout is
   not the `starter_repo`; 3 — refused, nothing merged or pushed — the local `main` may have been
   fast-forwarded to `origin/main` (run not ready, no or a wrong worktree, the
   starter checkout dirty, off `main`, or `main` ahead of `origin/main`); 4 — merged locally, the
   push refused (plain mode: reconcile by hand as printed, then rerun; in `--resolved` mode it
   stops for the Operator); 5 — a merge conflict left in the starter checkout for you — resolve it
   on the starter's `main`, commit, and rerun the lander with
   `--resolved <the merge commit>`, which checks and pushes it (below). A refusal stops both halves: nothing is merge-checked or integrated
   until the starter half is landed. After a starter conflict resolved in the starter (exit 5 or an
   enforced-policy conflict), compare each
   resolved path the team PR also carries with the PR's version before step 4 — a difference on a
   path the project PR also conflicts on means the PR needs the same resolution: follow
   **PR conflicting outside memory** below, taking the landed starter bytes; a difference on a path
   the project merges cleanly stops for the Operator (a resolution may change only conflicted
   paths). A rerun after a successful landing
   finds no worktree (exit 3): the earlier `landed: … M=<sha>` line, or that merge on the starter's
   `origin/main`, is the evidence to continue at step 4. A run without a starter half skips this.
   With `teams.pr_provider` = `github` or `azure-devops`, after the target fetch the lander runs the
   overlap check (`team-overlap.sh`, both repos, below) before any merge — a refusal is exit 3, nothing merged —
   and after the landing it writes the receipt `.agents/team/overlap/<team>-<run>.starter.json`
   (exit 6 when that write fails: landed and pushed, rerun before step 4). On Azure DevOps the step
   is the same and comes before the merge check.
   After the overlap check and the merge-policy gate, and before its merge, the lander runs the
   settings classifier (`team_settings_diff.py`) on the starter half (worktree tip vs `origin/main`):
   a refusal is exit 3, `settings (starter): … — refused, nothing merged` (no approval flag); a check
   failure is exit 3 too, `settings (starter): settings check failed (exit <n>) — nothing merged,
   nothing to approve` (no approval case); a change the Operator approves is landed by hand as the refusal prints, and the
   rerun finds it `already merged:` and writes the receipt. After its own merge it classifies the
   merge commit again (a merge driver may write other settings): a refusal there is exit 4, merged
   locally, not pushed.
   After an exit-5 conflict or an enforced-policy conflict (`blocked — merge conflict (starter)`),
   resolve and commit the merge on the starter's `main`, then run
   `bash .claude/lib/team-starter-land.sh <team> --resolved <the merge commit>`. It refuses (exit 3,
   not pushed) a merge whose parents are not `origin/main` and the worktree tip, a local `main` not
   at that merge, a pair that merges cleanly, a resolution that changes a path outside the replayed
   conflict, a provider without the overlap check, a review due on the merge, a merge-policy
   refusal and a refused settings verdict of the tip or of the merge (that last one stays the
   Operator's hand push, below). On a pass it pushes exactly that commit, writes the receipt and
   cleans up; a refused push is exit 4 and stops for the Operator. In this mode the branch model is
   read from the published `origin/main`, not from the checkout.
   The hand path remains for a plain-mode exit 4 and for a settings refusal the Operator approved;
   such a starter merge goes, on that merge commit:
   the overlap check → the merge-policy gate (enforce) → the settings check → the push of exactly that commit
   — the settings check is `python3 -I .claude/lib/team_settings_diff.py <starter> <main checkout> <target sha> <the merge commit>`.
   After a refused push (exit 4) the pushed commit is the reconciled HEAD, but the overlap check stays
   on the lander's merge `M` with `--starter-target <origin/main sha>` (its second parent must be the
   team tip); the policy gate, the settings check and the push take the reconciled HEAD — as the
   lander's printed recovery names them.
4. **The auto-merge gate** — `bash .claude/lib/team-automerge-check.sh <team>`
   ([supervisor-sessions.md → Auto-merge](supervisor-sessions.md#auto-merge)). It runs
   `bash .claude/lib/team-merge-check.sh <team>` itself (below), which runs the overlap check
   (both providers) after its memory checks and prints its `overlap:` line. On GitHub, after a reviewed
   `memory overlap` refusal run the merge check alone with --memory-reviewed (the gate cannot pass the flag on), then go on to step 5;
   after the Supervisor's own resolution merge (**PR conflicting outside memory**) run the merge check alone with --resolution-reviewed, record the overlap review it asks for, rerun, then go on to step 5;
   with the starter half still unlanded, after the reviewed merge check run the settings check on
   the starter pair (`python3 -I .claude/lib/team_settings_diff.py <starter> <main checkout> <starter origin/main sha> <worktree tip>`),
   handle its verdict (a refusal is the Operator's), land (step 3), then step 5;
   on Azure DevOps a `memory overlap` refusal stays the Operator's `Merge <team>?` question
   (supervisor-sessions.md → Auto-merge item 7).
5. `bash .claude/lib/team-integrate.sh <team>` (§8a of team-mode.md). It deletes the team's remote
   branch itself: `deleted: <branch>`, `kept: <branch> moved to <sha> after validation`,
   `kept: <branch> — head of open PR #<n>` (or another `kept: … — <reason>`), or
   `delete failed: <error>` — none of them fails the integration, and a rerun retries the delete.
   Under its lock, before the push, it runs the gate's settings classifier (`team_settings_diff.py`)
   on the validated pair itself: a settings change the gate refuses is refused (exit 3,
   `settings: … — refuse: …`, nothing pushed) even when step 4 was skipped — malformed JSON included
   (`settings.json: unreadable — refuse: …`); any other settings file is refused by its path
   (`<path> changed`), unread — read it before approving; a classifier failure (a failed git read, or
   a `.claude/settings.json` blob that is not UTF-8 text) is `settings check failed` (exit 3, no
   approval possible — rerun the merge check, then read the PR's settings files). A refused change the Operator approves is integrated by the Operator in a terminal:
   `bash .claude/lib/team-integrate.sh <team> --base <line> --settings-approved`, typing the PR number
   back at the prompt; the intent records `settings_approved`. The refusal protects this repo's PR
   base only: a starter half is already public after step 3, so when the PR description shows a
   `.claude/**/*settings*.json` change in the starter half, run the gate before the landing. That
   gate also classifies the unlanded starter half (worktree tip vs the starter's `origin/main`) and
   refuses `settings (starter): …`; the lander checks it again before its merge.
   With the starter half still unlanded, land it first
   — a project-only `settings: …` refusal from a pre-landing gate (its starter slot passing) is
   answered after the landing: land (step 3), confirm the receipt, then the Operator's terminal
   `--settings-approved` integrate for the project half; never integrate the project PR while its
   starter half is unlanded.
6. **Tracker** — after `integrated:` or `already integrated:`, the procedure of
   [tracker-merged.md](tracker-merged.md) in its team form:
   `bash .claude/lib/team-tracker-merged.sh plan --team <team> --run <run>` — `<run>` is the
   `accepted` event's run (cli mode, started by the runner's `ready:` line: omit `--run`, the
   anchor's run is the run just accepted); the PR and M come from that run's done integration
   intent, so a reused clone cannot move another ticket. Tracker github or none prints `skip:`;
   jira moves the ticket once. A tracker failure goes into the report to the Operator and never
   undoes the merge. After a restart, or after the Operator's terminal `--settings-approved`
   integration, first bind the event: its ticket and run must equal the anchor's `ticket` and
   `run`, as for a delayed `closed` event (§5 table). Another run means the clone moved on: report
   the stale event, then neither integrate, finalize nor clean up. Then dispatch by the run's
   integration intent:
   - `done` → this step, then the integrator once more for its remaining cleanup. Its done-state
     rerun re-reads the base and retries the branch delete, the TeamLead finalize and the
     batch-gate line. A refusal there (`base moved past M — manual check`) goes to the Operator as
     the outstanding cleanup.
   - Any other state → the event stays pending. The integrator's own recovery runs first (step 5),
     then this step.

   `Tracker: refused — …` keeps the event pending.

```bash
bash .claude/lib/team-merge-check.sh alfa
```

It checks the final record is accepted — the mode's last role: the wrapup in brainstorm (and a pre-#296
quick clone), the qa in quick, the cli in cli (an old run gets a wrapup on `/start-team <team>`); then, after a wrapup, the PR
source is the wrapup revision, every change after QA is under `.agents/memory/`, no wrapped-up
memory file also changed on the line since the wrapup's `target_rev`, ADO's merge is current (`mergeStatus succeeded`, source
and target commits match the live tips), builds and runs `test-gate.sh` on `refs/pull/<id>/merge`,
and prints `VERDICT` plus `validated source=<sha> target=<sha>`. Right before `/pr-merge <id>`
compare that pair with `git ls-remote origin <branch> <line>`; a moved tip means rerun.
After merging the first team, rerun the check for the second — its target moved.
It holds the machine gate lock (§12) from after its local refusals until
the gate ends. Behind another clone's gate it waits up to 30 min; a timeout is exit 3 naming
the holder.

**cli mode:** the accepted cli record replaces qa + wrapup — the PR source must be the cli revision;
there are no memory checks. The tracker step (§6 step 6 on GitHub, `/pr-merge` Step 6a on Azure DevOps) moves a Jira ticket to its merged status.

`memory overlap: <files>` → read those files in the PR against the line; harmless → rerun with
`--memory-reviewed`; a real conflict → fix the memory in the clone, commit and push on the team
branch (memory files only), then rerun with `--memory-reviewed`.

`overlap: review due — <n> places` / `overlap: unresolved — <what>` (the merge check and the
starter land, both providers, exit 3) → the run's delta met the line since its base or another
team of this machine in the listed places (`file`, `symbol`, `contract`, each with both
locations), or a side could not be read. Run the reader (roles/supervisor.md → Cross-run reader):
it packs the places, reads them and records the verdict; a reader that gives no verdict is
recorded unresolved, and the check then prints `overlap: unresolved — reader: <why>` and refuses.
- an Advisor's ruling on a disputed finding, or the Operator's word — harmless →
  `bash .claude/lib/team-overlap.sh record <team> <the printed pins> --list <digest>
  --by <you> --note "<what you read>"`, then rerun. The refusal prints the full command;
- a real fault → the run not yet merged adapts, through its TeamLead. A record clears only the
  places it fingerprinted: a later move of either side makes a touched place due again, and a
  digest that is not the current list is refused with the `new:` / `gone:` places;
- a fault only the peer can fix once the candidate is on the line, the peer's lead having taken
  the finding (its `overlap-finding` item in `done/`) → `… record <team> <pins> --list <digest>
  --by Supervisor --note "<why>" --defer-to <peer team>` clears the candidate. The peer's check
  then prints a `deferred: <ticket> r<n> — <finding>` line per deferred finding and refuses
  (exit 3) until the peer's whole list is read clean — or, with no shared place left, ruled by a
  manual record. Refused unless every outstanding finding names that peer.

A peer that commits to an already listed place while the reader reads does not void the read:
`record --reader` reproduces the read list from the peer tips its `pack.json` pinned, records the
verdict against the current list and prints one `drift: <place> — <peer side> <old>→<new>` line
per moved place. Any other change (the candidate, the line, a new or gone place) is still refused.

An overlap refusal of the merge check (review due or unresolved — not a memory-overlap or other
refusal) also removes this run's `merge-check.json` and its auto-merge gate result, so `--recheck`
answers `no`; a refusal of the starter land touches neither. Known limitation: on Azure DevOps a
peer team whose PR was squash-completed keeps its branch until its `team-next`, so it stays listed
as a peer: read it, it is harmless once its PR is completed, and record the review.

`overlap: none` / `overlap: not applicable` → nothing to do. Another machine's runs are not
visible here; they are compared when they land on the line.

**PR conflicting in memory files** — the provider reports the PR as conflicting
(`team-pr.sh readiness` → `conflict`, GitHub `CONFLICTING`) and every conflicted path is a
union-merged memory log (`git check-attr merge -- <path>` → `union`). `merge=union`
(`.gitattributes`) applies to local merges only; the PR merge on the provider does not rely on it.
The procedure:
0. the overlap first — this procedure routes around the refused merge check, and merging the line
   into the branch would empty the run's own delta afterwards: in the team clone `git fetch origin`
   **once**, note `T` (`git rev-parse origin/<line>`), then from the main checkout run
   `bash .claude/lib/team-overlap.sh check <team> --source <PR head> --target <T>` and resolve or
   record every listed place. Steps 1 and 5 use that exact `T`; a line that moved anywhere in
   between restarts at step 0;
1. in the team clone: `git merge --no-ff --no-commit <T>` (the sha from step 0, not a newly
   fetched `origin/<line>`) into the team branch — `--no-commit` because
   with `merge=union` a clean merge would otherwise commit itself before the review in step 2;
   never rebase, never force-push;
2. keep both entries at the top of each conflicted file, the newer one (date in its heading)
   above; same date → the team branch's entry above. `merge=union` always puts the team branch's
   lines first and can drop the blank line between the two entries, so its output is right only
   when the team branch's entry is the newer one. When `origin/<line>` added a newer entry (e.g. a
   `[2026-10-23]` entry from the line must go above the branch's `[2026-10-22]` one), move it above by hand and
   restore the blank line, then `git add -- <edited files>`. Review every touched memory file
   (`rg -n '^## ' <file> | head -5` for the order, `git diff --cached -- .agents/memory/` for the
   rest): date order, a blank line between entries, no entry duplicated or spliced; `git diff`
   must be empty before the commit;
3. commit as `chore(memory): merge <line> into #<ticket> branch, keep both <topic> entries` with
   `Refs #<ticket>` in the body — the issue number, not the PR number; do not push yet;
4. `team-merge-check.sh` refuses this tip **before** its build check (the merge brings files
   outside `.agents/memory/` after wrapup — typically other teams' merged code and tests), so the merged tree is untested. Run the
   profile's build check yourself from the clone root on that commit, with a clean tree
   (`jq -r .teams.build_check .claude/project-profile.json`), then the test gate when
   `jq -r .teams.test_gate .claude/project-profile.json` is not `none`; green = both exit 0. With
   `origin/<line>` an ancestor of the commit, that tree is what the PR merge produces;
5. green → plain push, check `git ls-remote origin refs/heads/<branch>` equals the tested sha;
   the merge is then an Operator action: the Operator merges the PR in the
   provider's UI after checking `git ls-remote origin refs/heads/<line>`
   still equals `T` from step 0 (moved → repeat from step 0). Red → stop, nothing
   pushed; bring the output to the Operator.

**PR conflicting outside memory** — the provider reports the PR as conflicting and the conflict is
mechanical: both sides edited the same lines of a path outside `.agents/memory/` and the right
result keeps both changes. Push merge mode only (GitHub, GitLab); on Azure DevOps it stays the
Operator's. It does not apply to:
(i) a run whose starter half changes `.claude/**/*settings*.json` — the gate-before-landing order
holds, so a project conflict there stops both repos for the Operator before the starter is published;
(ii) a run the full auto-merge gate refuses for anything else (QA report, records, readiness) — the
flagged merge check runs only after the gate, rerun on the pushed `R`, refused at its merge check
with "someone pushed after".
The procedure:
0. land the starter half first (step 3 above) — the resolution takes its landed bytes;
1. in the team clone `git fetch origin` **once**, note `T` (`git rev-parse origin/<line>`), then
   `git merge --no-ff <T>` on the team branch at the final revision; never rebase, never force-push;
2. resolve **only** the conflicted paths: keep both changes; a path the starter half carries takes
   the landed bytes (`git -C <starter> show <landed>:<path>`); commit as
   `chore(merge): merge <line> into #<ticket> branch, resolve <paths>` with `Refs #<ticket>` in the body;
3. plain push, check `git ls-remote origin refs/heads/<branch>` equals the commit;
4. rerun the full gate (`bash .claude/lib/team-automerge-check.sh <team>`); only its merge-check
   refusal "someone pushed after" leads on to
   `bash .claude/lib/team-merge-check.sh <team> --resolution-reviewed` (add `--memory-reviewed` for
   a reported union-log overlap). It checks that the source is one merge `R` on the final revision
   `W` whose second parent is on the line; that `R` changes only the paths git's own replay of `W`
   and that parent leaves conflicted; that no resolved path takes the line's version of a change
   the run made; that every resolved path the starter half carries equals the landed starter tree
   (the receipt; an unlanded half refuses) and keeps those bytes in the tested merge; that the
   suite registrations of both parents survive and the suite steps naming the resolved paths pass
   on the tested merge; and that an overlap review is recorded for `R` listing every resolved
   path. Record the overlap review it names for `R`, rerun;
5. `bash .claude/lib/team-integrate.sh <team>`.

Under an enforced merge policy the integrator refuses this source (`merge policy: refused — … source moved …`) — the Operator decides; nothing else changes (#502 decision).
A conflict that is not mechanical — the resolution needs a decision (keeping the line's version drops the run's change and is refused), a rename or directory conflict, or any refusal of the check — is the Operator's.

A conflict in an excluded memory file (`git check-attr merge` → `unspecified`: `index.md`,
`architecture.md`, …) is not covered by this procedure; a mechanical conflict outside `.agents/memory/` goes through **PR conflicting outside memory** above; anything else — `git merge --abort`, stop and bring it to the Operator.

That stop still holds for a git conflict in `docs/coding-standards.md`. A reviewed overlap there
(the merge check's `memory overlap`) is resolved by keeping both additions; when both runs took the
same `CS-<n>`, the later one takes the next free id and its `patterns.md` pointer is renumbered with
it in the same fix — the merge check refuses a pointer to a missing id (`standards item not intact
after the merge`).

## 7. Memory reconciliation

The `wrapup` role does it, inside the team's PR: role hand-offs verbatim, other learnings through
`.agents/memory/reflection-protocol.md` (default: save nothing), only after
acceptance per team-decision-model.md §3. The supervisor only reviews a memory overlap the merge
check reports (§6).

## 8. Pilot checklist

- [ ] two disjoint tickets reach published PRs
- [ ] a blocked question answered and resumed
- [ ] a killed session (`bash .claude/lib/session-host.sh kill beta-coder`) recovered or stopped as designed
- [ ] a failed gate stops publication
- [ ] recorded: tokens, wall time, interventions, rejected work → `.agents/memory/domain/harness.md`
      via the reconciliation PR

## 9. Keep clones

Clones stay; `team-next.sh` reuses them. Remove one only to retire the team or to discard
unfinished work — manually (`rm-in-project.sh` does not reach outside the repo), then `team-new.sh`.

## 10. Team snapshot

`bash .claude/lib/team-snapshot.sh --out <file>` writes one read-only JSON picture of the whole
harness (`schema: 1`): the supervisor session, every team's roles, this session's sub-agents, live
Codex runs, an event log, and `attention[]` — what waits for a human. It never acts. Its reader
today is `supervisor-sessions.sh` (interrupted runs after a restart). The snapshot lives where its caller
puts it; nothing is written inside the repo.

**Env knobs:**
- `TEAM_DASH_SESSION` — pin the supervisor transcript; unset → the newest one in the main
  checkout's project dir; set but empty → no supervisor (`unknown`). The id is the transcript file name (without `.jsonl`) under
  `~/.claude/projects/<slug>/`. `TEAM_DASH_PROJECT_DIR` overrides that dir.
- `TEAM_DASH_SECS` — the caller's refresh interval, recorded as `interval_secs` (default 3).
- `TEAM_DASH_CACHE` / `TEAM_DASH_PR_SECS` — the PR-state cache dir and the `az` time-box (below).

**What it reads:**
- the pinned supervisor transcript — model and effort of its last real reply (never `<synthetic>`),
  and its skill trail: the last 8 skill starts (`Skill` calls and typed slash commands) from a
  bounded 4 MB tail — "last invoked", never "running now" (a transcript has no skill-end event);
- its sub-agents under `<session>/subagents/` — type, model, effort, `running`/`done`/`idle`
  (`running` also covers a pending tool call — a long build writes nothing until it returns);
  `owner` = the first `/command` in `.claude/agents/<type>.md`'s description, `runs` = its
  preloaded `skills:` + a forked skill's `meta.name` + its own `Skill` calls;
- the live team role's transcript, only when unambiguous (one transcript in the clone's project
  dir started after the launch, whose first prompt names this team, role, run and attempt) — else
  `skills ?` and an `errors[]` line;
- each clone `../<repo>-<team>/.agents/team/` — `team.json`, `run`, `session.json`, records,
  `acked`, `lock/pid`, `attention`; role model/effort are the configured ones from `roles.json`
  merged with the clone's `roles.override.json` — configured values for the next launch; a role
  started before an override change still runs on the old one;
  a blocked/failed role with the runner not `up` adds `resume_hint: /start-team <team>`;
- the session host (through the driver, tmux or Herdr) — whether the current role's session lives
  and whether its screen shows a permission prompt (the same check `team-answer.sh` uses);
- the process table — live `codex exec` runs (`ps`), their log (`lsof`) and its last `STATUS:` line.

**States:** `unknown` — the source could not be read (no transcript, no session host, a probe
error other than "gone"); `errors[]` says why. `stopped` — the current role's
session is gone. `runner stale` — `lock/` exists but its pid is dead.

**`attention[]` and finished teams.** `attention[]` lists a role waiting on a permission prompt or
a question (the pane shows a prompt, or the newest `attention` line other than `permission_prompt`
is no older than the role transcript's last write; the pane check covers prompts — its commands
follow the pane: `AskUserQuestion` menu → `pick`/`other`, prompt → `yes`/`no`, else `say`), a
`blocked`/`failed` record (its message, the `session-host.sh hint` line and the resume hint), and a PR ready to
merge (`team-merge-check.sh`, `/pr-merge <id>`); each item names the role's window (its hint). A team whose
runner is `down` (not `stale`) and whose mode's last role is `done` gets `teams[].state`: `free`
(PR `completed`/`abandoned`), `awaiting merge` (PR `active`, also an `attention[]` item) or
`PR status ?` (ADO unreachable — no item). Only for such teams the snapshot calls
`az repos pr show`, time-boxed by `TEAM_DASH_PR_SECS` (4 s) and cached in `TEAM_DASH_CACHE` when the
caller sets one (`completed` for good, other states for 60 s — `abandoned` included, ADO can
reactivate it). After one `az` timeout the rest of that snapshot skips ADO (`PR status ?`), so a
hung ADO costs one timeout per snapshot, not one per finished team. Finished sub-agents stay listed
for 10 min after `finished_at`; the snapshot never drops a finish younger than 10 min, older ones
fill the history up to 12.

## 11. Ask channel

In a run with a per-run TeamLead every stage stop reaches the lead as a file
(`runs/<run>/asks/a-<n>.json`) through Claude Code hooks and goes back as hook JSON; the screen
sender (pane capture, parse, transcript binding, keys) is retired. The contract is
[team-lead.md](team-lead.md) §6.

**Measured hook facts** (Claude Code 2.1.322, the probe of the change): `PreToolUse`
`AskUserQuestion` takes `allow` + `updatedInput` with `answers` (multi-select labels
comma-joined) and shows no menu; a sub-agent's `PermissionRequest` carries `agent_id` and
`agent_type`; a `PreToolUse` hook's own `ask` (the egress guard's, in default and auto mode)
reaches `PermissionRequest`; a background shell or sub-agent shows in the `Stop` payload's
`background_tasks`, a pending `ScheduleWakeup` in `session_crons`; a 700 s `PermissionRequest` wait
works (registration timeout 900). The runner registers every ask hook with **715 s**
(`TEAM_ASK_TIMEOUT_SECS`; the hook answers by its own deadline 15 s earlier) — raise it only after
measuring a longer wait.

**Worked proof (once per hook-contract change, attended).** In a disposable main checkout (a
copy of the starter, one commit) and a fixture clone at the path its profile resolves for a team
`proof` (`team.json`, `run`, `session.json` role `coder` with a fresh session id, `teamlead.json`
of the same run with a second id, the anchor in the main checkout): materialise
`stage-hooks.settings.json` as `launch` does and the lead's profile with `team-lead.sh materialize
proof` from the main checkout. Start two real sessions in tmux, both with cwd = the clone: the stage
(`claude --session-id <sid> --settings <clone>/.agents/team/stage-hooks.settings.json
--permission-mode auto`) asking one `AskUserQuestion` with two questions, spawning a sub-agent that
runs a command a clone-local ask rule (with its baseline entry) tiers `lead`, then ending with a
plain-text question; and the lead (`env TEAM_SESSION_ROLE=TeamLead TEAM_RUN_TEAM=proof claude
--session-id <lid> --settings <clone>/.agents/team/teamlead.settings.json --permission-mode auto
--disallowedTools AskUserQuestion`) polling `team-lead.sh pending proof` and answering each ask with
`team-answer.sh proof a-<n> … --authority teamlead`. Pass: three answer files, three `delivered`
asks, and the stage's next text after each follows the answer.

## 12. Machine gate lock and run audit

**Machine gate lock.** One full gate run per machine at a time: parallel builds and test runs of
several clones starve each other. `.claude/lib/gate-lock.sh` (+ `gate_lock.py`) holds
`~/.agent-ops/locks/test-gate` (`TEAM_GATE_LOCK_DIR`): a FIFO queue of tickets, one holder
published by a rename, a stale holder reclaimed only when no process of its group still runs a
gate. `team-merge-check.sh` takes it after its local refusals and holds it to the end of the test
gate (timeout → exit 3 naming the holder); the QA and cli roles run the gate as
`bash .claude/lib/test-gate.sh`, which queues behind it and then runs the project's
`teams.test_gate` (a caller that already holds the lock passes `TEAM_GATE_LOCK_TOKEN` and is not
queued again). Waits are bounded by `TEAM_GATE_LOCK_WAIT` (1800 s) and visible: `lock waited
<n>s` and `load avg:` lines, copied into the QA report's `Load:` line. The lock is machine-wide on
purpose — two projects on one Mac queue behind each other. A project whose gate starts its own
build tools names them in `TEAM_GATE_LOCK_WORKLOAD` (a regex, e.g. `dotnet (build|test)`), so a
crashed holder's surviving build keeps the lock. Smoke: `.claude/lib/tests/gate-lock-smoke.sh`.

**Run audit.** `team-audit.sh` writes `<main checkout>/.agents/team/audit/` from the runner's exit
trap and from `team-next.sh` (team-mode.md §2); config `.claude/team/audit.json`. It is material
only — never a gate. **Retro is off by default**: only with `teams.audit.retro: true` in the
project profile does a flagged or sampled final run get one detached, report-only `/retro` in its own
session `helper:retro-<run>` (prompt `.claude/team/prompts/retro-run.md`) — a Claude session, so a cost the
project opts into; `audit.json` keeps only its knobs (`on_flag`, `sample_every_clean`, model).

**Team supervision layer.** A message reaches a role session as an inbox file rung by the
session-host doorbell ([session-host.md](session-host.md) §12). The role
sessions — launcher, profiles, preflight — are [supervisor-sessions.md](supervisor-sessions.md);
the operator kit is a separate layer.

## 13. Tests

Starter repo only: the team layer's tests are not distributed, so a downstream has none of this.
The one gate is `.claude/lib/tests/team-suite.sh`. It runs purity, every smoke part by name
(serial parts last, alone), the standalone suites, the agent-mail unittest and the role-profile
check, and prints `ok <step> <n> checks` per step (0 checks is a FAIL). It refuses to start with
the real `HOME` or the system `TMPDIR`, and it resolves the starter root from its own path, so it
runs from any directory:

```bash
HOME=<scratch>/home TMPDIR=<scratch>/tmp/ bash .claude/lib/tests/team-suite.sh [--parallel] [--keep-going] [--out <dir>]
```

The redacted log (`<out>/suite-<utc>.log`) passes the purity deny-list and can be pasted into
evidence. Part 11 is load-sensitive, so run the suite while nothing else runs tests.
