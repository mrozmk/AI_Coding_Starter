---
name: hot-fix
description: Fix one concrete problem in this session and ship it right away — diagnose, minimal fix, the checks that cover it, then the project's delivery path (commit, push, PR and merge, or a direct deploy). Invoking it is the Operator's consent to the whole path; the agent asks only when the path or the target is unclear.
argument-hint: "<what is broken> [--no-ship] [--to staging|prod]"
---

# /hot-fix — Fix It Here, Ship It Now

Fix what the user names **in this session**: no ticket, no team, no spec, no separate QA stage.
Then deliver it by the project's own path without stopping between the steps.

Input: `$ARGUMENTS` — what is broken. Empty → the problem under discussion in this conversation;
if that is not one clear problem, ask what to fix.

## Consent

Running `/hot-fix` is the Operator's decision to fix **and** ship this one change. Do not ask
"shall I commit / push / open the PR / merge?" between the steps — each of them is covered. The
consent covers this one fix only: nothing else waiting in the working tree, no other branch, no
other PR.

The invocation also answers the confirmations the delivery commands ask for this change:
`/pr-create`'s Create question is answered **Create and merge after checks** when it is shown, else
**Create PR**, after its preview is printed. With `create_question=skip` (`workflow.pr_open_unasked`
on at the Trunk) there is no question — `/pr-create` creates it published after the preview; the
merge rules of Deliver stay. A "leave it open" word in this session still means no merge.
An "ask me first" or "as draft" word for this PR wins over the consent: the question `/pr-create`
then shows is not answered for you — the developer answers it (#611 D6 precedence). Whether `/pr-create` opens the PR at all follows the
effective `workflow.pr_open` (`bash .claude/lib/pr-delivery.sh` — the project value, a developer's
`.claude/pr.local.json` wins): off → `/pr-create` ends at the create-PR URL; report it as where the
change landed and name `/pr-merge <id>` as the step left — never a raw `gh`, `glab` or `az` open or
merge in its place. A refusal
is not a question — `/push` refusing a protected branch, `/commit` refusing to stage, a red
required check: it stops the run as a blocked step, reported, never worked around.

`--no-ship` → stop after the commit and report. `--to staging|prod` names the deploy target.

## Steps

1. **Reproduce and find the cause.** Read the code, reproduce the failure (a failing command, a
   test, a log line). State the root cause in one or two sentences before editing. No clear cause
   after a real attempt → report what you found and stop; a guess is not a hot-fix.
2. **Fix, minimally.** Change only what the cause needs. No refactor, no clean-up beside it, no
   new abstraction. Follow the project's rules (`CLAUDE.md`): language, style, where a change
   must land (e.g. an upstream repo first, then the port).
3. **Prove it.** Add or adjust the test that would have caught it when the project tests that
   layer. Run the checks that cover the changed files — the project's per-change gate when
   `CLAUDE.md` defines one, never the whole suite by default. A red check → fix it or stop and
   report; never ship red, never weaken a test to get green.
4. **Deliver** — by the first path that applies:
   - **the project has the delivery commands** → follow them as the delivery steps, in this
     order: `/commit` → `/push` → `/pr-create` → `/pr-merge`. When the path goes through a PR
     and the current branch is protected, cut a working branch first (the branch step
     `CLAUDE.md` names, else `git switch -c <type>/<slug> --no-track` off the fresh base) —
     `/commit` refuses a protected branch. Read each command's file and do its steps: they carry
     the rules that keep the run free of blocks and avoidable prompts (explicit paths, staging
     apart from the commit, the PR preview, the branch clean-up after the merge — its local
     `git branch -D` stays an ask-tier prompt). Skip a step the project's path does not use — a
     project that pushes directly ends after `/push`; a deploy command or `/release` comes where `CLAUDE.md` puts it; a step whose
     command the project lacks is done by the next branch below — except `/pr-create` and
     `/pr-merge`: a missing one → report the branch and stop, never a hand-written host open or
     merge. When `/pr-create` ends with a create-PR URL instead of a PR (`workflow.pr_open`
     effectively off), report the URL as where the change landed and name `/pr-merge <id>` as the
     step left. **The merge step** reads `/pr-create`'s last two lines: run `/pr-merge <id>` (this
     invocation is the consent) **only** when it reported `Outcome: created <id> published` and
     `Handoff: none — open path` and `bash .claude/lib/pr-delivery.sh` still says `context=solo`;
     `Handoff: invoked` → `/pr-create` already ran it, nothing more; `Handoff: refused — …` is
     final (a setting or PR change Step 7b honoured) → report, no merge; `context=worker` or
     `Handoff: left to the main checkout` → report the id for `/pr-merge <id>` from the main
     checkout; `created <id> draft` (`draft` — `/pr-merge` would publish it), `existing`,
     `recovered`, `cancelled`, `stopped` or the user's "leave it open" → report, no merge. When `CLAUDE.md` gives an
     order across repos (an upstream repo first, then the port), that order wins: run the steps
     per repo, with the path `CLAUDE.md` names for each;
   - `CLAUDE.md` describes the path in prose (branch model, protected branches, deploy steps) →
     follow it;
   - neither → plain git: a working branch when the current one is protected, one commit with the
     project's message format, push.

   Hand-written git is the fallback only when the project has none of these commands; a PR is
   never opened or merged by hand (`gh`, `glab`, `az`).
   Wherever a step is done by hand — that case, a step whose command the project lacks, the
   working branch above — name every repo as a literal path (`git -C <absolute path>`),
   never through a shell variable, and stage and commit in two separate calls.

   Typical shapes: **PR-gated** — working branch → commit → push → open the PR → merge it →
   delete the branch → update the base branch. **Direct push** — commit → push the branch the
   project deploys from. **Deploy** — commit → push → the project's deploy to the named target.
5. **Verify after delivery** where the project offers a way: the merged commit is on the base
   branch, the deploy answers, the failing command now passes.
6. **Report**, short: the cause, what changed (files), which checks ran and their result, where
   it landed (commit, PR, merge commit, environment), and anything left open.

## When to ask the Operator

Ask once, with a concrete recommendation, only when the answer changes what you do:

- **The delivery path is unclear** — the project documents none, or several fit (PR or direct
  push; staging or production) and neither the request nor `CLAUDE.md` settles it.
- **Production.** A deploy to production is done without asking only when the user named it
  (`--to prod`, "deploy to prod") or the project's documented hot-fix path ends there. Otherwise
  deploy to staging if there is one and ask before production.
- **The fix is not small** — it needs a design decision, a data migration, a schema or public-API
  change, or it touches far more than the cause. Say so and propose the normal path instead.
- **The working tree holds someone else's changes** in the files you must touch.

Everything else — branch name, commit message, PR title and text, the merge strategy the project
names — decide yourself.

## Never

- `--force`, `--force-with-lease`, `reset --hard`, history rewrite, `--no-verify`, a bypassed
  policy or required check — a blocked step is reported, not worked around.
- Commit files you did not change for this fix; stage with explicit paths.
- Secrets, `.env` or credentials in a commit.
- AI attribution in commits or PRs.
- A second fix "while here". Note it in the report; it is its own request.
