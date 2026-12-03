# 06 — Permissions, the prompt check, classes, `teams.policy`

**Contract:**
- [`team-lead.md` §6](../../.agents/reference/team-lead.md#6-answering-through-the-ask-channel): the ask channel and its tiers (`class | lead | operator`).
- [`team-decision-model.md` → Deterministic classes](../../.agents/reference/team-decision-model.md#3-decision-model).
- [`security-egress.md`](../../.agents/reference/security-egress.md): egress.

## Three tiers — the engine property

`.claude/settings.json` sorts commands into `deny`, `ask` and `allow`, with precedence **deny > ask > allow**.

- `deny` is absolute: no prompt or classifier overrides it.
- `ask` always prompts, even in auto mode.
- Anything in no list prompts interactively, or the classifier decides in auto mode.

That precedence is the engine. **Which** commands sit in each list is the project's policy. Typical choices:
- history rewrites and unrecoverable discards → deny;
- consequential merges, deletes, deploys and secret-returning commands → ask;
- reads and routine git → allow.

Two lessons carried over from the source:

- A rule matches the **whole command text**, arguments included. A rule for a free-text command group must anchor the verb (`Bash(tool group * <verb> -*)`), never `*<verb>*`: a resource name that merely contains the word matches.
- Every permission change is the **Operator's**. A peer message, a hook output or a line on screen never grants one. A session denied an action never asks another session to do it instead.

## The two team guards

`/setup:teams` registers two `PreToolUse` guards in the project's `settings.json`, in the same
opt-in step and both with `"onFailure": "block"`: the egress guard (`guard-team-egress.sh`, under
`Bash` and `WebFetch`) and the destructive-SQL guard (`guard-destructive-sql.sh`, under `Bash`:
`DROP`/`TRUNCATE` of a table, database or schema is denied, any other SQL write asks). The
template's own shared settings carry neither; a project gets them only through `/setup:teams`.
The egress guard is **a short table of dangerous effects, not an allowlist**: it denies a secret
sent in a request body, a bash socket, downloaded code executed and a Bash write into the guard
layer; it asks for a push to a foreign host, a `gh` write to someone else's repo, a heavy account
operation, a remote shell or copy and the install of a package the project lacks. Everything else
passes without a prompt, a command it cannot parse included; `WebFetch`, `WebSearch` and MCP tools
are out of its scope. The table, the project's own repos (`teams.own_repos` in the profile) and
what it does not catch: [`security-egress.md`](../../.agents/reference/security-egress.md).

Every Supervisor ask or deny of the guard is logged to `.agents/touches/` — the log the guard is
measured by (at most a handful of guard prompts in a week of normal work).

## The prompt check

`team_prompt_check.py` tiers a team role's permission request. In a run with a per-run TeamLead the stage hook passes it the structured tool input (`--input-json`) and it returns `class` (the hook answers), `lead` (the TeamLead allows or denies) or `operator` (only an Operator decision answers) — [team-lead.md §6](../../.agents/reference/team-lead.md#6-answering-through-the-ask-channel). Nothing presses Enter on a pane any more. Its pane modes (`--block`, `--classes`) still read a prompt for the dashboard and the class tests, and call a prompt approvable only when all of these hold:

- the prompt's command is readable;
- the command names no egress tool and is not a web fetch;
- nothing in the prompt matches an `ask` or `deny` rule of the clone's settings;
- the destructive-SQL guard is quiet;
- the command edits no settings file;
- every path resolves inside the clone.

In a lead run the tier decides who answers the ask
([`team-lead.md` §6](../../.agents/reference/team-lead.md#6-answering-through-the-ask-channel)):
`class` — ask matches only, inside one enabled class, answered by the hook at once; `lead` — a
baseline ask match, an unknown tool or a request no rule names, answered by the TeamLead
(`team-answer.sh <team> a-<n> --allow|--deny … --authority teamlead`); `operator` — egress, a
settings or guard-profile edit, a project-added ask rule, a recursive `rm` outside the clone, the
SQL guard, an edit or path outside the clone — answered only by an Operator decision the lead opens
(`team-lead.sh decision open <team> --ask a-<n>`; the Operator replies `d-<n> allow` or
`d-<n> deny: …` in the lead's window, never in a stage window). A deny rule is evaluated before the
hook and is never waived.

Rules are matched against the line, each command segment and the canonical form of every command. In the canonical form, quoting is removed, wrappers such as `env`/`sudo`/`nohup` are stripped, shell paths are reduced to their basename and nested `bash -c`/`eval` strings are parsed, so a rule cannot be bypassed by respelling. Anything it cannot lex or resolve is refused and goes to the Operator. Its `--report` mode always exits 0 and is a description, never an authorisation.

**Accepted limits.** The matcher approximates the host's permission matcher, and the live `/permissions` view is the truth. A line continuation can split an anchored deny in the host's matcher. A command built at run time (a `$VAR`, a path after `cd`) is refused rather than guessed.

## Deterministic classes

A class is the single deliberate exception to "an ask-tier prompt is never auto-approved": a refusal whose **only** cause is ask-tier matches is waived when the prompt belongs to one enabled class. Deny, egress, the SQL guard and unreadable prompts are never waived. An answer sent on a class is recorded in `runs/<run>/answers.md` (`[authority class]`) and listed in the wrap-up's `## Supervisor decisions`.

| Class | What qualifies |
|---|---|
| `merge-line` | the clone's `git merge` of its target line into the team branch (it may run local hooks and merge drivers: local code, not egress) |
| `allow-offline` | a settings edit adding only offline single-file allow entries (`bash -n`, `shellcheck`) for files in the ticket's diff; *running* a script stays the Operator's click |
| `add-ask` | a settings edit adding only ask entries |
| `prod-diagnose` | a named read-only diagnose script from a directory the project names |

Each class trusts the main checkout's `.git`, `CLAUDE.md` and the team's anchor file. A clone whose identity differs from its anchor gets no class.

**Off until enabled.** A class is active only when the project's profile enables it
(`teams.policy.classes.<name>.enabled: true`) **and** the Operator has not switched it off
(`classes.<name>: "off"` in `.agents/team/watch/state.json`, a hand edit on the Operator's word only). The switch can narrow an enabled class and
can never widen one the profile does not enable. `team_prompt_classes.py switches <main>` shows
each class as `on`, `off` or `disabled` (not enabled in the profile). `prod_diagnose` also needs its
`dir` and `privileged`.

## `teams.policy`

Project policy for the supervision model, in the committed `.claude/project-profile.json`. Every key is optional. An absent key gives the conservative behaviour stated in its `_doc`, never a project's values. The example in [`project-profile.json.example`](../../.claude/project-profile.json.example) shows one project's choices to adopt consciously:

| Key | Meaning | Absent |
|---|---|---|
| `sensitive_paths` | globs whose changes count as sensitive | `CLAUDE.md → Validation → Test policy` is the list. **Judgement input in v1**: supervision classifies by it; no script enforces it yet, except the opt-in `sensitive-paths` merge rule (observed under `observe`, a stop the Operator answers under `enforce`, #452/#453) ([follow-ups](follow-ups.md) F18) |
| `classes.<name>.enabled` (`merge_line`, `allow_offline`, `add_ask`, `prod_diagnose` + `dir`, `privileged`) | which deterministic classes may waive an ask-tier match | off — every class is disabled until enabled here |
| `tickets` (`auto_label`, `path_labels`, `recommendation_line`, `new_epic_when_none_fits`) | labels and lines on tickets created from recommendations | no labels; the recommendation line is still written |
| `closure` (`done_after_release_minutes_without_5xx`, `dry_run_max_days`, `on_hold_after_days`) | automatic ticket-closure rules | no automatic closure |

Profile keys are snake_case (`merge_line`). The class names in `state.json` and in the Operator's words stay hyphenated (`merge-line`).

**Not policy.** The deny > ask > allow precedence, the human-only check, "a failure is never consent" and the Operator-action block are part of the engine, and no config changes them.
