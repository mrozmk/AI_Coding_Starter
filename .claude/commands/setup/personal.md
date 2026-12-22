---
description: Show your effective trust level (0–4) with the source of every setting, pick another one and fine-tune your local settings — optional, rerunnable, writes no tracked file
allowed-tools: Bash(python3 -I .claude/lib/personal_settings.py:*), Bash(command -v:*), AskUserQuestion, Read, Write
---

# Setup: Personal — your trust level and local settings

For one developer on one clone, any time after `/setup:start`. Run it from the main checkout: the
script refuses to write from a team clone, a worker clone, a linked worktree or a role session.
Talk to the developer in the project's communication language.

## Guardrails (absolute)

- Every write goes through `python3 -I .claude/lib/personal_settings.py`; its files are per clone or
  per machine and git-ignored. Never write a tracked file.
- Never edit `.claude/project-profile.json`, `.claude/settings.json`, `.claude/claude-profile` or
  `.claude/codex-profile`: the first two are the team's, the last two belong to `/switch-account`.
- A refusal (`error: … — repair: …`, exit 2) changed nothing. Quote it, name the repair, never work
  around it.
- Never pick a level for the developer.

## Step 1 — Show

`python3 -I .claude/lib/personal_settings.py show`. Print a short table: the level and its source, the
repo's level, the repo minimum and the setting behind it, what a team merge does on this machine
(`team_merge_asks`), the solo path with the source of `pr_open` and `solo_merge`. Then every `note:`
line in plain words.

A refusal because the stored level 4 is looser than the repo minimum does not end the command: quote it,
then go on to Step 2 and Step 3 without *keep the current level* — `set` takes level 3 or lower, or
`default`. Any other refusal ends it.

## Step 2 — The ladder

| Level | Work | PR | Merge | Team merges on this machine |
|---|---|---|---|---|
| 0 | manual session | you open it, from the printed draft | you | stop on a card for your word |
| 1 | manual session | the agent opens it | you | stop on a card for your word |
| 2 | manual session | the agent opens it | the agent, after the checks | stop on a card for your word |
| 3 | teams | the team | after your word | stop on a card for your word |
| 4 | teams | the team | the Supervisor on its own | as the repo's policy says |
| 5 | teams at night | the team | decided without you | a typed, timed grant |

- The *Work* column is guidance: no level blocks `/start-team` or a solo session.
- Level 5 is not a setting. It is `/delegate` → *No human needed*, typed for a period; never offer it
  as a value here.
- A repo minimum of 3 rules out level 4 for everyone; say which setting causes it.

## Step 3 — Pick

`AskUserQuestion` takes at most four options, so ask twice. The current choice always comes first;
leave out every level the repo minimum rules out.

1. *How do you work on this machine?* — manual session (0–2) · teams (3–4) · repo default (remove my
   level) · keep the current level.
2. The level inside the chosen group, each option with its row of the ladder.

*Keep* → Step 5.

## Step 4 — Save

`python3 -I .claude/lib/personal_settings.py set --level <0|1|2|3|4|default>`. Exit 0 → one line with
what changes from now on. Exit 2 → the refusal, quoted; both files are as they were.

## Step 5 — Fine-tune anything?

`AskUserQuestion`: *Fine-tune anything?* — nothing (first) · notifications · this machine · the rest
(accounts, Herdr kit, local env). Repeat until *nothing*. Every part can be skipped.

| Part | What to do |
|---|---|
| Notifications | Ask which sessions may ring (`Supervisor`, `Advisor`, `TeamLead`, `stage`, or `none`) and how many minutes a question waits for the Supervisor first; run `personal_settings.py alerts --ring <csv\|none> --wait <minutes>`, with only the options that change. |
| This machine | Ask for the text: how many teams this machine runs, their names, anything local. Write it to a file in the session's scratchpad with Write, then run `personal_settings.py machine --text-file <file>`. |
| Accounts | Read `.claude/claude-profile` and `.claude/codex-profile` when present and show their values. They are tracked, so this command never writes them; name `/switch-account` only when `~/.claude/commands/switch-account.md` exists. |
| Herdr kit | `command -v hc` answers → name `/maintain:sync-herdr-kit`; otherwise skip it. |
| Local env | Say whether `.claude/local-env.json` exists (a committed file, the team's) and name `bash .claude/lib/local-env/local-env-init.sh`, run in the developer's own terminal. |

## Step 6 — Show again

A final `show`, the changed rows only, and one line: rerun `/setup:personal` any time.
