#!/usr/bin/env bash
# subagent-policy.sh — the Codex half of the sub-agent spawn policy (workflow.subagent_policy in
# .claude/project-profile.json; the Claude half is the subagent-model mod).
#
#   bash .claude/lib/subagent-policy.sh codex-flags <profile>
#
# Prints Codex's sub-agent defaults as `codex` arguments, ONE ARGUMENT PER LINE:
#   -c
#   agents.default_subagent_model=<model>
#   -c
#   agents.default_subagent_reasoning_effort=<effort>
# Callers: codex-bg.sh and roles.sh. The policy never stops a launch, so every outcome but an
# unknown op exits 0: off (no file, no block, `enabled` not true, SUBAGENT_POLICY=off) prints
# nothing; an invalid value or a missing jq prints nothing plus one `subagent-policy:` line on
# stderr. Defaults: model gpt-6.2-sol, effort medium.
set -uo pipefail

[ "${1:-}" = codex-flags ] || { echo "usage: subagent-policy.sh codex-flags <profile>" >&2; exit 2; }
profile="${2:-}"

case "$(printf '%s' "${SUBAGENT_POLICY:-}" | tr '[:upper:]' '[:lower:]')" in off) exit 0 ;; esac
[ -n "$profile" ] && [ -f "$profile" ] || exit 0
command -v jq >/dev/null 2>&1 || { echo "subagent-policy: jq not found — policy off" >&2; exit 0; }

# Validated inside jq: `jq -r` would print JSON 123 and "123" alike, and `$(…)` drops a trailing
# newline, so a type or a second line can only be caught before extraction.
verdict="$(jq -r '
  def efforts: ["low", "medium", "high", "xhigh", "max", "ultra"];
  try (
    .workflow.subagent_policy as $b
    | if ($b | type) != "object" or $b.enabled != true then "off"
      elif ($b | has("codex")) and ($b.codex | type) != "object" then "invalid half"
      else ($b.codex // {}) as $c
        | if ($c | has("model")) and (($c.model | type) != "string"
              or ($c.model | test("\\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\\z") | not)) then "invalid model"
          elif ($c | has("effort")) and (($c.effort | type) != "string"
              or (efforts | any(.[]; . == $c.effort) | not)) then "invalid effort"
          else "ok \($c.model // "gpt-6.2-sol") \($c.effort // "medium")"
          end
      end
  ) catch "invalid profile"
' "$profile" 2>/dev/null)" || verdict="invalid profile"

case "$verdict" in
  off) exit 0 ;;
  "ok "*) ;;
  invalid\ *) echo "subagent-policy: invalid codex ${verdict#invalid } — policy off" >&2; exit 0 ;;
  *) echo "subagent-policy: invalid codex profile — policy off" >&2; exit 0 ;;
esac

read -r _ model effort <<< "$verdict"
# Codex reads a `-c` value as TOML first: a value TOML parses as a non-string goes in quotes.
case "$model" in
  [0-9]* | true | false | inf | nan) model="\"$model\"" ;;
esac
printf '%s\n' -c "agents.default_subagent_model=$model" -c "agents.default_subagent_reasoning_effort=$effort"
