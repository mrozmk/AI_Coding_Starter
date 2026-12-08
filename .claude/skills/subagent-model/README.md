# subagent-model

Lowers the model of a built-in subagent spawned without one. A `general-purpose`, `claude` or
`Explore` helper that names no model inherits the session's model; on a session dearer than Opus
that is a top-tier model doing search and summary work. With the opt-in on, this mod hooks
`agent.spawn` and dispatches such a spawn with the alias from a rule table in
`.claude/project-profile.json`. It never raises a model, never blocks a spawn, and is off by
default.

```json
"workflow": {
  "subagent_model": {
    "enabled": false,
    "table": { "general-purpose": "opus", "claude": "opus", "Explore": "opus" }
  }
}
```

No `table` → the default above; a `table` replaces it whole. A row's value must be `haiku`,
`sonnet` or `opus`; a full model id, a typo or a non-string drops that row.
The profile is read from the session's project root when that directory has
`.claude/project-profile.json`, else from the git top level.

This lowering table is the legacy mode: `subagent_model` applies only while the policy below is
off.

## Policy mode

`workflow.subagent_policy` names one model and effort for every unpinned sub-agent spawn
that names no cheaper model. On only when `enabled` is exactly `true`; a missing `claude` object
or field takes the default below.

```json
"workflow": {
  "subagent_policy": {
    "enabled": true,
    "claude": { "model": "opus", "effort": "medium" },
    "codex":  { "model": "gpt-6.2-sol", "effort": "medium" }
  }
}
```

`claude.model` is an alias (`haiku`, `sonnet`, `opus`, `fable`) or a model id
(`^[A-Za-z0-9][A-Za-z0-9._\[\]-]{0,63}$`); `claude.effort` is `low`, `medium`, `high`, `xhigh` or
`max`. A present invalid value turns the Claude half off: the legacy decision runs, and the call's
row says `subagent policy: invalid <field> — off`. The `codex` half is read by
`.claude/lib/subagent-policy.sh`, not by this mod.

Decision order for an `agent.spawn` (first match wins; "pass" = dispatched untouched):

1. Policy off (no profile, no block, `enabled` not `true`, invalid Claude half) → the legacy
   decision.
2. Session override: `SUBAGENT_POLICY=off` in the session's environment → pass.
3. A fork (`fork`, type `fork`) or a teammate → pass. A resume keeps its model; its effort entry
   is deleted and re-added from the current policy when the agent is still governed.
4. Pinned → pass: not an engine built-in (every project, user or plugin agent), or a built-in
   outside `general-purpose`, `claude`, `Explore`, `Plan`. A pinned agent keeps its model and its
   effort. A workflow `agent()` with no `agentType` runs the engine type `workflow-subagent`
   (`WORKFLOW_DEFAULT_TYPE`, verified in engine 2.1.332): it counts as unpinned when the spawn
   carries `workflow`.
5. Request override: a `description` starting with `[operator-override]` → dispatched with the
   marker stripped, model and effort as called. Write it only on the Operator's explicit word; a
   workflow agent has no description of its own, so it cannot carry the marker.
6. Cheaper pick: the call names a model (not `inherit`) whose family ranks below the policy
   model's (`haiku` < `sonnet` < `opus` < `fable` = `mythos`) → dispatched as called, model and
   effort, no policy effort. It does not apply while a model lever is in force or when either side
   is an alias redirected by `ANTHROPIC_DEFAULT_<ALIAS>_MODEL`; a same, dearer or unreadable family
   takes step 7.
7. Otherwise the policy applies: the spawn is dispatched with the policy model (a named model
   that differs is corrected), and once it has started every model request of that subagent
   carries the policy effort (a `turn.step` hook; a step with no effort stays without one).

Environment levers win over the policy: `CLAUDE_CODE_SUBAGENT_MODEL` (anything but empty /
`inherit` / `default`) or `CLAUDE_CODE_SUBAGENT_MODEL_FORCE` leaves the model as called;
`CLAUDE_CODE_SUBAGENT_EFFORT` or `CLAUDE_CODE_EFFORT_LEVEL` leaves the effort.

Each applied spawn draws one line under its call's transcript row:
`subagent policy (workflow.subagent_policy): <model>/<effort>` (`env` where a lever is in force,
`resume` for a resumed agent's model); a cheaper pick draws
`subagent policy (workflow.subagent_policy): <model> kept (cheaper than <policy model>)`. Parallel
workflow agents share one call row; from the second spawn on the line reads `… (<n> spawns)` and
shows the latest spawn's decision. It is a `ui.render` hook on the
`ToolUse` row, not `$.ui.notice`, which shows only under an open permission dialog.

A child's first step can reach `turn.step` before its spawn has resolved. Such a step waits on
the pending spawns, bounded by `STEP_WAIT_MS` (2 s) through `$.clock.sleep`, until its own entry
appears.

## Legacy decision order

First match wins; every rule but the last passes the spawn through unchanged.

1. Profile missing or unreadable, `workflow.subagent_model` absent, or `enabled` not `true`.
2. `CLAUDE_CODE_SUBAGENT_MODEL` set to anything but empty / `inherit` / `default`, or
   `CLAUDE_CODE_SUBAGENT_MODEL_FORCE` set.
3. A fork (`fork`, or type `fork`), a resume, a teammate or a workflow agent.
4. The call names a model (anything but `inherit`).
5. Not an engine built-in, or a built-in that pins its own model (only `general-purpose`,
   `claude`, `Explore` and `Plan` inherit).
6. The type has no row in the table.
7. `ANTHROPIC_DEFAULT_<ALIAS>_MODEL` is set for the row's alias.
8. The row's family is not strictly cheaper than the session model's, or that family cannot be
   read.
9. Otherwise the spawn runs on the row's alias.

## Environment

- `CLAUDE_CODE_SUBAGENT_MODEL` / `_FORCE` win: the mod steps aside. The variable alone is not
  the same lever — it also lowers agents that name no `model:` line of their own and raises
  subagents on a cheaper session.
- `ANTHROPIC_DEFAULT_*_MODEL` redirects an alias; a row using that alias passes through, since
  the alias no longer names the model the row meant.

## Why `Explore → opus`

The engine already runs `Explore` on Opus when the session is above it. The row adds nothing to
the bill; it makes those spawns traceable, and their count decides whether a later
`"Explore": "sonnet"` is worth it.
With `CLAUDE_CODE_DISABLE_EXPLORE_INHERIT_CAP` set the engine runs `Explore` on the session's
model, so on a session above Opus the row does lower it — a real price change, not only a trace.

## Trace

Each spawn whose model the mod changed (lowered by the table, or corrected by the policy) writes
one `subagent` line to the cost layer's runtime log through `.claude/lib/costs/runtime-mark.sh` (opt-in: the directory must exist; `cost.py` does not
report these lines yet):

```bash
jq -c 'select(.type=="subagent")' "${AGENT_COSTS_HOME:-$HOME/.agent-costs}/runtime.jsonl"
```

`model` is the model core started, so a managed `availableModels` allowlist that maps an alias to
an older, dearer model is not detected by the mod but shows here.

## Limits

- Verified on engine 2.1.322; re-verify the built-in allowlist (`INHERIT_BUILTINS`) on an engine
  update — a built-in that later pins a model would be overridden.
- The legacy table has no effort control: `agent.spawn` carries no effort key. Policy mode sets
  effort per step instead.
- A spawn with an empty `tool_use_id` (a resumed or server-launched workflow run) has no row to
  draw the policy line under; it gets none.
- A stalled workflow agent's retry is not raised again: its new id has no effort entry, so its
  effort stays as called.
- A kept agent's id is held in a bounded set (200, oldest first); a resume after eviction or in a
  new process takes the policy effort. A retained kept id stays without the policy effort for the
  rest of the process, even when the policy model is later lowered to the kept model's family.
- A first step that outwaits the bounded wait keeps its own effort; on a model that takes effort
  per message that level can persist through the following tool-result steps.
- The Codex half (`.claude/lib/subagent-policy.sh`) only sets Codex's sub-agent defaults: it
  corrects no explicit per-spawn model or effort, no role file's model and no full-history fork.
  A Codex session resumed by hand (`codex resume --last`) gets no flags.

## Tests

`claude plugin test .claude/skills/subagent-model`; the suite step
`bash .claude/lib/tests/subagent-policy-test.sh` runs it and the Codex helper tests.
Typecheck: `claude plugin validate .claude/skills/subagent-model` compiles the hooks and tests
and reports type errors; alternatively point a scratch tsconfig at an installed mod's
`.claude-plugin/types/` (compiler options from its `tsconfig.json`, `include` this mod's `hooks`
and `tests`) and run `tsc -p` (TypeScript 5) on it.
