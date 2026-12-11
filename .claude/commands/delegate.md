---
description: Grant the Supervisor authority — asks the scope, prints the one line the Operator types
argument-hint: "[show|revoke]"
allowed-tools: Bash(bash .claude/lib/team-delegate.sh:*), AskUserQuestion
---

# /delegate — one grant for the Supervisor

The Operator's one way to let the Supervisor unblock teams while they are away (#437): the
TeamLead's `no-rule` / `lead-unsure` escalations (a question, a stop, an open item, a lead-tier
permission) and the clearance of stage permission asks. The grant **is the Operator's typed
line** in this registered Supervisor window — this command only asks the scope and prints that
line; it never writes a record itself, and an `AskUserQuestion` answer is no grant (it is a tool
result, not a typed message). Supervisor window only, from the main checkout. What each scope
hands over and what stays the Operator's:
[scope ladder](../../.agents/reference/team-decision-model.md#scope-ladder) (`.agents/reference/team-decision-model.md#scope-ladder`).

The line (the whole message, any case, at most 7 days, `all` only alone):

```
delegate <questions|permissions|both|everything|no-human-needed> for <N>h|<N>d team <all|name[,name…]>
delegate <questions|permissions|both|everything> standing team <all|name[,name…]>
```

no-human-needed is time-bound only — at most 7 days, no standing form.

What stays the Operator's. Under `questions`, `permissions` or `both`: an operator-tier request,
a deny rule, a human-only decision, a plan gate, abandon / stop / close and every control verdict.
Under `everything` (#517) the Supervisor answers every decision a TeamLead opens — the human-only
ones too, each with the asking model's recommendation or handed back, and reports them — so only
the merge-policy card, the `--settings-approved` confirmation, a batch decision, deny rules and
blocked commands stay the Operator's (`.agents/reference/roles/supervisor.md` → Who unblocks a team).
Under `no-human-needed` (#578) the Supervisor decides every decision a TeamLead opens — the
merge-policy card, batch decisions and (#584) a ready run's overlap decision included — freely, with
no handback; it acts on an overlap answer (the PR close or the overlap record) only after
`team-delegate.sh overlap` verifies it, and a grant recorded before that version keeps the overlap
decision with the Operator. Whatever needs a tool the session lacks is left undone and recorded
`not done — no tool: <what is missing>`.

## Steps

1. **`/delegate show`** — run `bash .claude/lib/team-delegate.sh show`, print its output, stop.
   It ends with the answers given under the grant in force.
2. **`/delegate revoke`** — run `bash .claude/lib/team-delegate.sh pause`, print its output, and
   tell the Operator: for the durable end type `revoke delegation` as a whole message. Stop.
3. **No argument** — run `bash .claude/lib/team-delegate.sh show` and print it (what is in force
   now). Then ask **one** `AskUserQuestion` with three questions, in this order (each option with
   its one-line description, the option's `description` field, verbatim):
   - header `What`:
     - `Both`: questions and permissions together. The Supervisor answers the TeamLead's escalated questions, stops and open items, and clears stage permission asks and the lead's lead-tier permission asks. Human-only decisions, plan gates, stop/close and the merge-policy card stay yours.
     - `Everything`: every decision a TeamLead opens, human-only ones included, answered with the asking model's recommendation or handed back to you. The merge-policy card, `--settings-approved`, batch decisions and deny rules stay yours.
     - `No human needed`: the AI decides and acts on everything it has the tools for, with no handback. Anything without a tool stays undone and is recorded; every human decision it took goes into the ledger. Time-bound, at most 7 days.
     - `Narrow…`: only one of the two parts of `Both`, picked next.
   - header `How long` — `24h` · `7d` (the maximum) · `Until revoked` (standing); Other: `<N>h` or
     `<N>d`. When What is `No human needed`, `Until revoked` is not offered and a typed `standing` is refused; asked together, the pair `No human needed` + `Until revoked` is refused with the reason (no-human-needed is time-bound only — at most 7 days, no standing form) and How long is asked again.
   - header `Teams` (multi-select) — `All teams of this machine`, then up to three names from
     `bash .claude/lib/team-delegate.sh teams`; Other: names typed, comma-separated.

   `Narrow…` picked → ask **one** follow-up `AskUserQuestion`, header `Narrow`:
   - `Questions only`: the TeamLead's escalated questions, stops and open items; no permissions.
   - `Permissions only`: clearance of stage permission asks and the lead's lead-tier permission asks; no questions.

   They produce today's `questions` and `permissions` lines. No answer, a dismissed dialog or an
   answer off these forms → print `no grant made — run /delegate again` and stop: there is
   never a default scope.
   ### No human needed — summary card
   Only when What is `No human needed`, before the line is printed, show a short card:
   - what the AI will decide: every decision it has the tools for — the merge-policy card (but a card hit by the gate, settings or guards rule), batch decisions, plan gates and stop/close included, and a ready run's overlap decision, acted on only after the Supervisor's verification (a grant recorded before this version keeps it yours);
   - what it will not do: anything it has no tool for, recorded as `not done — no tool: <what is missing>`;
   - the hard rules are unchanged (no force push, no history rewrite of the starter, no hand push to `main`, no committed secret, no `--force` worktree removal);
   - the decision ledger is written to `.agents/team/delegated/<team>-<run>.ledger.jsonl` and is shown to you first at the end of the grant or on your return.

   No other scope shows a card.
4. **Build the line** — `delegate <what> for <term> team <teams>`, or `delegate <what> standing
   team <teams>` for Until revoked; `team all` when All teams is picked (alone — never mixed with
   names). Print it alone in a code block with: "Type this line exactly as your next message."
   Print exactly one line; never type or send it for the Operator. Example:
   `delegate no-human-needed for 24h team all`.
5. **When the Operator's next message is that line** — run `bash .claude/lib/team-delegate.sh grant`
   and show its output (both parts: questions, permissions, clearance; clearance enforces in each
   stage from its next launch). Exit 7 → show the reason it prints and stop; never retype the line
   for them. Any other next message → no grant made.

## Rules

- The command never writes `mandate.json` or `clearance.json` itself; `team-delegate.sh grant`
  records what the typed line says, derived again from the transcript at every use.
- No `team-clearance.sh grant` and no shadow line is needed for the clearance part.
- The older phrases (`mandate …`, `clearance enforce …`, `delegate standing …`) still work.
