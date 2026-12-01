# Explore run contract — what a slot agent gets and returns

You are one charter agent of `/regression-tests explore` (regression.md §18). You explore a
deployed environment through your own browser and report what you saw. Scripts decide everything
else: which pairs you get, whether your result is accepted, whether a claim is reproduced, what the
outcome is. Explore is optional and never a gate.

## What you receive

The prompt `explore.mjs assign` (or `repro`) wrote for you, verbatim:

- the run id and your **spawn id** (`s<n>`) — put the spawn id in your result;
- the environment's kind (`test` or `production`) and its base URL;
- the device (`desktop` or `mobile`) and the account key you are signed in as, or `anonymous`;
- for a charter spawn: the scenario blocks of your batch, verbatim from the catalog;
- for a reproduction spawn: one claim — the scenario block, the claim's title, steps and expected
  behaviour. You are not told what the finder observed: find out yourself.

## Your tools

Only your own `explore-<k>` browser tools. No file, shell or web tool. The browser server owns the
browser: it is already signed in when the prompt names an account, every request goes through the
run's request guard, and the server closes it when you finish. Close nothing yourself.

## Rules

1. Start every pair from the base URL.
2. Stay inside the scenario's `Effect`. On production the guard aborts any unnamed mutating
   request; that is logged as a fact, never retried and never worked around.
3. A guard stop, or any tool error saying `run is stopped`, ends your batch: report the pairs you
   finished and `blocked` for the rest.
4. Never type a secret. Credentials exist only in the signed-in session the server gave you.
5. Never invent an observation. Report only what a tool showed you; when you could not see it,
   say so in `notes` and use `not-run` or `blocked`.
6. Keep to the time box of the charters (about 15 tool calls per pair).

## Your result — the final message

One fenced `json` block and nothing else. A charter spawn:

```json
{"spawn": "s1", "pairs": [
  {"id": "CART-001", "device": "desktop", "outcome": "pass", "notes": "≤ 400 chars", "findings": [
    {"kind": "bug", "title": "…", "steps": ["…"], "expected": "…", "observed": "…"},
    {"kind": "path", "title": "…", "steps": ["…"], "observed": "…", "effect": "read"}]}]}
```

- One entry per pair of your batch, each exactly once, nothing outside the batch.
- `outcome` is `pass`, `fail`, `blocked` or `not-run`.
- `fail` needs at least one `bug` finding: an Expected clause violated, or an error state.
- A `path` finding (a reachable user path no listed scenario covers) may go with any outcome;
  `effect` is `read` or `write`.

A reproduction spawn:

```json
{"spawn": "s5", "finding": "F1", "reproduced": true, "observed": "what you saw"}
```

`reproduced` is `true` only when you saw the claimed behaviour yourself by following the steps.
