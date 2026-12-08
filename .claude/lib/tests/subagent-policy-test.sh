#!/usr/bin/env bash
# Offline test for the sub-agent spawn policy (workflow.subagent_policy):
#   (A) .claude/lib/subagent-policy.sh codex-flags — the Codex half as `-c` arguments, one per line;
#   (B) .claude/lib/codex-bg.sh passes them to codex (a stub `codex` records its argv) and names
#       them in LOG, reading the wrapper's own checkout's profile, never REPO's;
#   (C) the subagent-model mod's tests, through `claude plugin test` (the Claude half).
set -euo pipefail
# A session override would turn every default case off; the off cases set it themselves.
unset SUBAGENT_POLICY
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
HELPER="$ROOT/.claude/lib/subagent-policy.sh"
WRAPPER="$ROOT/.claude/lib/codex-bg.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/subagent-policy.XXXXXX") \
  || { echo "subagent-policy-test: FAIL — mktemp"; exit 1; }
trap 'rm -rf "$T"' EXIT
fail() { echo "subagent-policy-test: FAIL — $1"; exit 1; }
[ -f "$HELPER" ] || fail "$HELPER missing"
[ -f "$WRAPPER" ] || fail "$WRAPPER missing"

# --- (A) helper -------------------------------------------------------------------------------

profile() {  # <file> <jq expression over {}> — writes a fixture profile
  jq -n "$2" > "$1"
}
flags() {  # <profile> [env assignments…] → stdout in $T/a.out, stderr in $T/a.err, rc in $rc
  local p="$1"; shift
  rc=0
  env "$@" bash "$HELPER" codex-flags "$p" > "$T/a.out" 2> "$T/a.err" || rc=$?
}
expect_lines() {  # <label> <line>… — stdout is exactly these lines, stderr empty, rc 0
  local label="$1"; shift
  [ "$rc" = 0 ] || fail "$label: exit $rc"
  printf '%s\n' "$@" > "$T/a.want"
  cmp -s "$T/a.out" "$T/a.want" || fail "$label: stdout is '$(cat "$T/a.out")'"
  [ ! -s "$T/a.err" ] || fail "$label: stderr '$(cat "$T/a.err")'"
}
expect_silent() {  # <label> — empty stdout, empty stderr, rc 0
  [ "$rc" = 0 ] || fail "$1: exit $rc"
  [ ! -s "$T/a.out" ] || fail "$1: stdout '$(cat "$T/a.out")'"
  [ ! -s "$T/a.err" ] || fail "$1: stderr '$(cat "$T/a.err")'"
}
expect_invalid() {  # <label> — empty stdout, exactly one subagent-policy: line on stderr, rc 0
  [ "$rc" = 0 ] || fail "$1: exit $rc"
  [ ! -s "$T/a.out" ] || fail "$1: stdout '$(cat "$T/a.out")'"
  [ "$(wc -l < "$T/a.err" | tr -d ' ')" = 1 ] || fail "$1: stderr is not one line: '$(cat "$T/a.err")'"
  grep -q '^subagent-policy: ' "$T/a.err" || fail "$1: stderr '$(cat "$T/a.err")'"
}

P="$T/profile.json"
profile "$P" '{workflow: {subagent_policy: {enabled: true}}}'
flags "$P"
expect_lines "defaults" -c agents.default_subagent_model=gpt-6.2-sol -c agents.default_subagent_reasoning_effort=medium
profile "$P" '{workflow: {subagent_policy: {enabled: true, codex: {model: "gpt-6-sol", effort: "high"}}}}'
flags "$P"
expect_lines "custom" -c agents.default_subagent_model=gpt-6-sol -c agents.default_subagent_reasoning_effort=high
profile "$P" '{workflow: {subagent_policy: {enabled: true, codex: {effort: "ultra"}}}}'
flags "$P"
expect_lines "ultra effort" -c agents.default_subagent_model=gpt-6.2-sol -c agents.default_subagent_reasoning_effort=ultra

for m in 123 3rdparty-sol true inf; do
  profile "$P" "{workflow: {subagent_policy: {enabled: true, codex: {model: \"$m\"}}}}"
  flags "$P"
  expect_lines "quoted $m" -c "agents.default_subagent_model=\"$m\"" -c agents.default_subagent_reasoning_effort=medium
done

profile "$P" '{workflow: {subagent_policy: {enabled: false}}}'
flags "$P"; expect_silent "disabled"
profile "$P" '{workflow: {subagent_policy: {enabled: "true"}}}'
flags "$P"; expect_silent "enabled as a string"
profile "$P" '{workflow: {}}'
flags "$P"; expect_silent "block absent"
flags "$T/no-such-profile.json"; expect_silent "file absent"
profile "$P" '{workflow: {subagent_policy: {enabled: true}}}'
flags "$P" SUBAGENT_POLICY=off; expect_silent "SUBAGENT_POLICY=off"
flags "$P" SUBAGENT_POLICY=OFF; expect_silent "SUBAGENT_POLICY=OFF"

for codex in '{model: "x;rm"}' '{effort: "huge"}' '{model: 123}' '{model: true}' '{model: "gpt-6.2-sol\n"}' \
             '{effort: "medium\nhigh"}' '"gpt-6.2-sol"'; do
  profile "$P" "{workflow: {subagent_policy: {enabled: true, codex: $codex}}}"
  flags "$P"
  expect_invalid "invalid codex $codex"
done
printf '{not json' > "$P"
flags "$P"; expect_invalid "unreadable JSON"

mkdir -p "$T/nojq"
profile "$P" '{workflow: {subagent_policy: {enabled: true}}}'
rc=0
env PATH="$T/nojq" "$(command -v bash)" "$HELPER" codex-flags "$P" > "$T/a.out" 2> "$T/a.err" || rc=$?
[ "$rc" = 0 ] && [ ! -s "$T/a.out" ] && grep -qF 'subagent-policy: jq not found' "$T/a.err" \
  || fail "jq missing: rc $rc, stdout '$(cat "$T/a.out")', stderr '$(cat "$T/a.err")'"

rc=0
bash "$HELPER" nope "$P" > "$T/a.out" 2> "$T/a.err" || rc=$?
[ "$rc" = 2 ] && [ ! -s "$T/a.out" ] || fail "unknown op: rc $rc"
echo "subagent-policy-test: helper OK"

# --- (B) codex-bg.sh --------------------------------------------------------------------------

mkdir -p "$T/repo/.claude/lib" "$T/work" "$T/bin" "$T/codex-home"
cp "$WRAPPER" "$T/repo/.claude/lib/codex-bg.sh"
cp "$HELPER" "$T/repo/.claude/lib/subagent-policy.sh"
printf '# template profile — no value\n' > "$T/repo/.claude/codex-profile"
RP="$T/repo/.claude/project-profile.json"
export STUB_LOG="$T/stub.log"
cat > "$T/bin/codex" <<'STUB'
#!/usr/bin/env bash
out=""; prev=""
for a in "$@"; do
  printf '%s\n' "$a" >> "$STUB_LOG"
  [ "$prev" = "--output-last-message" ] && out="$a"
  prev="$a"
done
printf -- '--END--\n' >> "$STUB_LOG"
[ -z "$out" ] || printf '{}\n' > "$out"
exit 0
STUB
chmod +x "$T/bin/codex"

run_wrapper() {  # [env assignments…] → rc in $rc; REPO is a directory with no profile
  : > "$STUB_LOG"
  rc=0
  env "$@" PATH="$T/bin:$PATH" CODEX_HOME="$T/codex-home" CODEX_EFFORT=high \
    PROMPT="review" OUT="$T/out.md" LOG="$T/run.log" REPO="$T/work" \
    bash "$T/repo/.claude/lib/codex-bg.sh" >/dev/null 2>"$T/err" || rc=$?
}
line_no() {  # <exact argv element> → its first line number in the stub log, or empty
  grep -nxF -- "$1" "$STUB_LOG" | head -1 | cut -d: -f1
}

profile "$RP" '{workflow: {subagent_policy: {enabled: true}}}'
run_wrapper
[ "$rc" = 0 ] || fail "policy on: exit $rc ($(cat "$T/err"))"
[ "$(grep -B1 -xF 'agents.default_subagent_model=gpt-6.2-sol' "$STUB_LOG" | head -1)" = -c ] \
  || fail "policy on: agents.default_subagent_model=gpt-6.2-sol does not follow a -c"
[ "$(grep -B1 -xF 'agents.default_subagent_reasoning_effort=medium' "$STUB_LOG" | head -1)" = -c ] \
  || fail "policy on: agents.default_subagent_reasoning_effort=medium does not follow a -c"
grep -qxF 'model_reasoning_effort=high' "$STUB_LOG" || fail "policy on: the session's own effort changed"
grep -qxF 'codex-bg.sh: subagent policy gpt-6.2-sol/medium' "$T/run.log" || fail "policy on: LOG does not name the policy"

run_wrapper IMAGES="$T/shot.png"
[ "$rc" = 0 ] || fail "images: exit $rc ($(cat "$T/err"))"
m=$(line_no 'agents.default_subagent_reasoning_effort=medium'); d=$(line_no '--')
[ -n "$m" ] && [ -n "$d" ] && [ "$m" -lt "$d" ] || fail "images: the policy flags do not sit before --"

profile "$RP" '{workflow: {subagent_policy: {enabled: false}}}'
run_wrapper
[ "$rc" = 0 ] || fail "policy off: exit $rc"
! grep -q 'agents.default_subagent' "$STUB_LOG" || fail "policy off: flags passed"
grep -qxF 'codex-bg.sh: subagent policy off' "$T/run.log" || fail "policy off: LOG does not say off"

profile "$RP" '{workflow: {subagent_policy: {enabled: true}}}'
run_wrapper SUBAGENT_POLICY=off
! grep -q 'agents.default_subagent' "$STUB_LOG" || fail "SUBAGENT_POLICY=off: flags passed"
grep -qxF 'codex-bg.sh: subagent policy off' "$T/run.log" || fail "SUBAGENT_POLICY=off: LOG does not say off"

rm -f "$T/repo/.claude/lib/subagent-policy.sh"
run_wrapper
[ "$rc" = 0 ] || fail "helper missing: exit $rc"
! grep -q 'agents.default_subagent' "$STUB_LOG" || fail "helper missing: flags passed"
grep -qF 'subagent policy helper missing' "$T/err" || fail "helper missing: stderr '$(cat "$T/err")'"
grep -qxF 'codex-bg.sh: subagent policy off' "$T/run.log" || fail "helper missing: LOG does not say off"
echo "subagent-policy-test: codex-bg OK"

# --- (C) the mod ------------------------------------------------------------------------------

command -v claude >/dev/null 2>&1 || fail "claude not on PATH — the mod tests cannot run"
mkdir -p "$T/home"
out=$(HOME="$T/home" claude plugin test "$ROOT/.claude/skills/subagent-model" 2>&1) \
  || fail "mod tests failed: $(printf '%s\n' "$out" | grep -E '^\(fail\)| fail$' | head -5)"
printf '%s\n' "$out" | grep -qE '^ *0 fail$' || fail "mod tests: no '0 fail' line"
for marker in '(pass) policy: default —' '(pass) policy: pinned agent —' '(pass) policy: mismatch —' \
  '(pass) policy: override —' '(pass) policy: cheaper pick —' '(pass) policy: resume of a kept agent —'; do
  printf '%s\n' "$out" | grep -qF "$marker" || fail "mod tests: '$marker' missing"
done
echo "subagent-policy-test: mod OK"
