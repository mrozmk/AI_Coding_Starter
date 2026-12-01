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
result, not a typed message). Supervisor window only, from the main checkout.

The line (the whole message, any case, at most 7 days, `all` only alone):

```
delegate <questions|permissions|both> for <N>h|<N>d team <all|name[,name…]>
delegate <questions|permissions|both> standing team <all|name[,name…]>
```

What stays the Operator's under any grant: an operator-tier request, a deny rule, a human-only
decision, a plan gate, abandon / stop / close and every control verdict
(`.agents/reference/roles/supervisor.md` → Who unblocks a team).

## Steps

1. **`/delegate show`** — run `bash .claude/lib/team-delegate.sh show`, print its output, stop.
2. **`/delegate revoke`** — run `bash .claude/lib/team-delegate.sh pause`, print its output, and
   tell the Operator: for the durable end type `revoke delegation` as a whole message. Stop.
3. **No argument** — run `bash .claude/lib/team-delegate.sh show` and print it (what is in force
   now). Then ask **one** `AskUserQuestion` with three questions, in this order:
   - header `What` — Questions (the TeamLead's escalated questions, stops and open items) ·
     Permissions (clearance of stage permission asks and the lead's escalated lead-tier
     permission asks) · Both.
   - header `How long` — 24h · 7d (the maximum) · Until revoked (standing); Other: `<N>h` or `<N>d`.
   - header `Teams` (multi-select) — `All teams of this machine`, then up to three names from
     `bash .claude/lib/team-delegate.sh teams`; Other: names typed, comma-separated.
   No answer, a dismissed dialog or an answer off these forms → print `no grant made — run
   /delegate again` and stop: there is never a default scope.
4. **Build the line** — `delegate <what> for <term> team <teams>`, or `delegate <what> standing
   team <teams>` for Until revoked; `team all` when All teams is picked (alone — never mixed with
   names). Print it alone in a code block with: "Type this line exactly as your next message."
   Print exactly one line; never type or send it for the Operator.
5. **When the Operator's next message is that line** — run `bash .claude/lib/team-delegate.sh grant`
   and show its output (both parts: questions, permissions, clearance; clearance enforces in each
   stage from its next launch). Exit 7 → show the reason it prints and stop; never retype the line
   for them. Any other next message → no grant made.

## Rules

- The command never writes `mandate.json` or `clearance.json` itself; `team-delegate.sh grant`
  records what the typed line says, derived again from the transcript at every use.
- No `team-clearance.sh grant` and no shadow line is needed for the clearance part.
- The older phrases (`mandate …`, `clearance enforce …`, `delegate standing …`) still work.
