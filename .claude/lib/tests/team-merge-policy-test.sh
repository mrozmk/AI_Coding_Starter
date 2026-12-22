#!/usr/bin/env bash
# Offline test of the merge-policy evaluator (#452): .claude/lib/team-merge-policy.sh and its core
# team_merge_policy.py, run as the Supervisor runs them — from a fixture main checkout, against a
# bare origin, a team clone with an accepted run and (for the starter cases) a starter checkout with
# a team worktree. Expected lines come from the spec (.agents/specs/2026-12-02-merge-policy-
# evaluator-observe.md → Output, Record), never from the evaluator's own output.
set -u
SRC="$(cd "$(dirname "$0")/../../.." && pwd)"
WRAP="$SRC/.claude/lib/team-merge-policy.sh"
CORE="$SRC/.claude/lib/team_merge_policy.py"
T=$(mktemp -d "${TMPDIR:-/tmp}/merge-policy.XXXXXX") || { echo "team-merge-policy-test: FAIL — mktemp"; exit 1; }
trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid \
  GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid TRUNK_TRUST_LS_REMOTE_TIMEOUT=10
# The live-session check must never see the developer's own sessions or main checkout.
unset HARNESS_MAIN HARNESS_REGISTRY TEAM_PROFILE_LOADED SH_LIB
mkdir -p "$T/home" "$T/tmp"
die() { echo "team-merge-policy-test: FAIL — fixture setup: $1"; exit 1; }
n=0; fail=0
ok() { n=$((n + 1)); if eval "$1"; then echo "PASS $2"; else echo "FAIL [$2]"; fail=1; fi; }
# A case collects its checks in G; chk prints what failed, so a FAIL line has its reason above it.
G=1
chk() { eval "$1" || { G=0; echo "  check failed: $1"; echo "    rc=$RC out=[$OUT] err=[$ERR]"; }; }
fin() { ok '[ "$G" = 1 ]' "$1"; G=1; }

RUN=alfa-20261202-000001
RECREL=".agents/team/merge-policy/alfa-$RUN.json"
U_BASE="import { it, test } from 'node:test';
it.skip('old', () => {});
/*
block comment
*/
const t = \`
template line
\`;
test('a', () => {});
"

# fx <name> [legacy] → a fresh tree under $T/<name>: origin, main checkout M (cloned, so origin/HEAD
# exists), the runner anchor and the team clone CL with an accepted brainstorm run. Sets D O M CL REC.
# `legacy`: no Branch model in CLAUDE.md and no branch-model.sh (the trunk is the default branch).
fx() {
  D="$T/$1"; O="$D/origin.git"; M="$D/main"; CL="$D/clone-alfa"; S="$D/seed"
  REC="$M/$RECREL"
  mkdir -p "$S/.claude/lib/tests" "$S/.claude/hooks" "$S/docs" "$S/tests" "$S/src/old" || die "mkdir $1"
  git init -q --bare -b main "$O" || die "origin $1"
  if [ "${2:-}" = legacy ]; then
    printf '# P\n\nNo branch model here.\n' > "$S/CLAUDE.md"
  else
    printf '# P\n\n### Branch model\n\n**Preset:** trunk · **Trunk:** `main` · **Integration:** `main`\n' > "$S/CLAUDE.md"
    cp "$SRC/.claude/lib/branch-model.sh" "$S/.claude/lib/" || die "branch-model $1"
  fi
  jq -n --arg p "$D" '{teams: {tracker: "none", pr_provider: "none", gates: "auto", trunk: "main",
      build_check: "true", test_gate: "none", env_file_required: false, branch_types: ["feat"],
      required_tools: ["git"], clone_parent: $p, clone_name: "clone-{team}",
      batch_gate: {gates: {here: {skip: ["purity"]}}}}}' > "$S/.claude/project-profile.json"
  printf 'l1\nl2\nl3\n' > "$S/docs/a.md"
  printf 'm1\nm2\nm3\nm4\nm5\n' > "$S/docs/m.txt"
  printf 'STANDALONE=(a-test b-test c-test)\nKNOWN=" self-test purity agent-mail-unittest ${STANDALONE[*]} "\n' \
    > "$S/.claude/lib/tests/team-suite.sh"
  printf 'case "$1" in\n  all) parts=(1 2 3) ;;\nesac\n' > "$S/.claude/lib/tests/team-smoke.sh"
  printf 'echo x\n' > "$S/.claude/lib/tests/x-test.sh"
  mkdir -p "$S/.claude/lib/tests/fixtures" && printf "it.skip('f', () => {});\n" > "$S/.claude/lib/tests/fixtures/f.test.mjs"
  printf '%s' "$U_BASE" > "$S/tests/u.test.mjs"
  printf '#!/bin/bash\nexit 0\n' > "$S/.claude/hooks/guard-push.sh"
  printf 'echo lead\n' > "$S/.claude/lib/team-lead.sh"
  mkdir -p "$S/.claude/commands" || die "commands $1"
  for f in .claude/lib/team-evidence.sh .claude/lib/team-mandate.sh .claude/lib/team-lead-lib.sh \
    .claude/lib/team-profile.sh .claude/claude-profile .claude/commands/pr-merge.md; do
    printf 'seed\n' > "$S/$f"
  done
  printf 'x = 1\n' > "$S/.claude/lib/team_overlap.py"
  printf '{}\n' > "$S/.claude/settings.json"
  printf 'r\n' > "$S/src/old/r.txt"
  git -C "$S" init -q -b main . && git -C "$S" add -A && git -C "$S" commit -qm base \
    && git -C "$S" push -q "$O" main || die "seed $1"
  # --no-local: a local clone copies object files one by one and failed under the suite's load.
  git clone -q --no-local "$O" "$M" || die "main clone $1"
  printf '.agents/\n' >> "$M/.git/info/exclude"
  mkdir -p "$M/.agents/team/anchors" || die "anchors $1"
  jq -n --arg r "$RUN" '{team: "alfa", ticket: "7", branch: "feat/7-x", line: "main", run: $r}' \
    > "$M/.agents/team/anchors/alfa.json"
  git clone -q --no-local "$O" "$CL" || die "clone $1"
  printf '.agents/\n' >> "$CL/.git/info/exclude"
  mkdir -p "$CL/.agents/team/runs/$RUN" || die "clone dirs $1"
  jq -n '{team: "alfa", ticket: "7", branch: "feat/7-x", line: "main", mode: "brainstorm"}' \
    > "$CL/.agents/team/team.json"
  echo "$RUN" > "$CL/.agents/team/run"
  CUR_REV="$(git -C "$CL" rev-parse HEAD)"
  set_mode brainstorm
}
# jput <file> <jq filter> [args…] — rewrite a JSON file in place.
jput() { local f="$1" q="$2"; shift 2; jq "$@" "$q" "$f" > "$f.tmp" && mv "$f.tmp" "$f" || die "jput $f"; }
# set_mode <brainstorm|cli> → team.json mode and the accepted records of that mode's last roles.
set_mode() {
  local r rd="$CL/.agents/team/runs/$RUN"
  jput "$CL/.agents/team/team.json" '.mode = $m' --arg m "$1"
  rm -f "$rd"/*.json "$rd"/*.json.accepted
  if [ "$1" = cli ]; then set -- cli; else set -- qa wrapup; fi
  # The PR comes from the qa (cli: cli) record, as the integrator reads it; the wrapup names none.
  for r in "$@"; do
    jq -n --arg r "$r" --arg o "$CUR_REV" '{role: $r, verdict: "done", output_rev: $o}
      + (if $r == "wrapup" then {} else {pr_id: 7} end)' > "$rd/$r-1-1.json"
    touch "$rd/$r-1-1.json.accepted"
  done
}
# set_branch <branch> <rev> → the clone's team.json, the anchor and the accepted records follow it.
set_branch() {
  local f
  CUR_REV="$2"
  jput "$CL/.agents/team/team.json" '.branch = $b' --arg b "$1"
  jput "$M/.agents/team/anchors/alfa.json" '.branch = $b' --arg b "$1"
  for f in "$CL/.agents/team/runs/$RUN/"*.json; do jput "$f" '.output_rev = $o' --arg o "$2"; done
}
# case_branch <name> <function> → a new branch feat/7-<name> off origin/main in the clone, the
# function run in the clone's worktree, committed and pushed (never forced), then set_branch.
case_branch() {
  local b="feat/7-$1"
  git -C "$CL" fetch -q origin || die "fetch $1"
  git -C "$CL" checkout -q --no-track -b "$b" origin/main || die "branch $1"
  (cd "$CL" && "$2") || die "edit $1"
  git -C "$CL" add -A && git -C "$CL" commit -qm "$1" && git -C "$CL" push -q origin "$b" || die "push $1"
  set_branch "$b" "$(git -C "$CL" rev-parse HEAD)"
}
# tpush <msg> <function> → the function run in the main checkout, committed and pushed to origin main.
tpush() {
  (cd "$M" && "$2") || die "trunk edit $1"
  git -C "$M" add -A && git -C "$M" commit -qm "$1" && git -C "$M" push -q origin main || die "trunk push $1"
}
# set_policy <merge JSON | -> [sensitive_paths JSON] → committed and pushed on the trunk.
set_policy() {
  local p="$M/.claude/project-profile.json"
  if [ "$1" = - ]; then jput "$p" 'del(.teams.policy.merge)'; else jput "$p" '.teams.policy.merge = $m' --argjson m "$1"; fi
  if [ -n "${2:-}" ]; then jput "$p" '.teams.policy.sensitive_paths = $s' --argjson s "$2"
  else jput "$p" 'del(.teams.policy.sensitive_paths)'; fi
  git -C "$M" add -A && git -C "$M" commit -qm "policy $1" && git -C "$M" push -q origin main || die "policy push"
}
# mp [team…] → RC OUT ERR of the wrapper run from the main checkout (default team alfa).
mp() {
  if [ $# = 0 ]; then set -- alfa; fi
  OUT="$(cd "$M" && HOME="$T/home" TMPDIR="${MPTMP:-$T/tmp}" bash "$WRAP" "$@" 2>"$T/err")"; RC=$?
  ERR="$(cat "$T/err")"
}
l1() { printf '%s\n' "$OUT" | head -n 1; }
has() { printf '%s\n' "$OUT" | grep -qxF -- "$1"; }
lacks() { ! printf '%s\n' "$OUT" | grep -qF -- "$1"; }
nask() { printf '%s\n' "$OUT" | grep -c '^ask — '; }
rj() { jq -r "$1" "$REC" 2>/dev/null; }

# ================================================================================================
fx base

# 1, 2 — absent and off: silent, nothing written
e_docs() { printf 'more\n' >> docs/a.md; }
case_branch docs e_docs
mp
chk '[ "$RC" = 0 ] && [ -z "$OUT" ] && [ -z "$ERR" ] && [ ! -e "$M/.agents/team/merge-policy" ]'
fin "absent policy: silent, no record"
set_policy '{"mode":"off"}'
mp
chk '[ "$RC" = 0 ] && [ -z "$OUT" ] && [ -z "$ERR" ] && [ ! -e "$M/.agents/team/merge-policy" ]'
fin "mode off: silent, no record"

# 23b — usage before any policy read
OUT="$(cd "$M" && HOME="$T/home" TMPDIR="$T/tmp" bash "$WRAP" 2>"$T/err")"; RC=$?; ERR="$(cat "$T/err")"
chk '[ "$RC" = 2 ] && grep -q "usage:" <<<"$ERR"'
mp 'a/b'
chk '[ "$RC" = 2 ]'
OUT="$(python3 -I "$CORE" 2>"$T/err")"; RC=$?; ERR="$(cat "$T/err")"
chk '[ "$RC" = 2 ] && grep -q "usage:" <<<"$ERR"'
fin "usage: no argument exits 2 with the usage line"
OUT="$(cd "$M" && HOME="$T/home" TMPDIR="$T/tmp" bash "$WRAP" 2>"$T/err")"; ERR="$(cat "$T/err")"
chk '[ "$(tail -n 1 <<<"$ERR")" = "compatible (macOS /bin/bash)." ]'
fin "usage: prints the whole header and no code line"

set_policy '{"mode":"observe"}'

# 16 — docs-only
mp
RC16=$RC
chk '[ "$RC" = 0 ] && [ "$OUT" = "MERGE-POLICY: observe · proceed
record: $RECREL" ] && [ "$(rj .outcome)" = proceed ]'
fin "docs-only diff proceeds"

# 3 — a gate file; 22 — its record
e_gate() { printf '# x\n' >> .claude/lib/team_overlap.py; }
case_branch gate e_gate
GATE_BR="feat/7-gate"; GATE_REV="$CUR_REV"
mp
RC3=$RC
chk '[ "$RC" = 0 ] && [ "$(l1)" = "MERGE-POLICY: observe · ask" ] && has "ask — gate: .claude/lib/team_overlap.py" && has "record: $RECREL"'
fin "gate: a gate file asks"
DIG="sha256:$(printf '%s' '{"mode":"observe"}' | shasum -a 256 | cut -d' ' -f1)"
OTIP="$(git -C "$O" rev-parse main)"
chk '[ "$(rj .schema)" = 2 ] && [ "$(rj .team)" = alfa ] && [ "$(rj .run)" = "$RUN" ] && [ "$(rj .ticket)" = 7 ]'
chk '[ "$(rj .mode)" = observe ] && [ "$(rj .policy.trunk_sha)" = "$OTIP" ] && [ "$(rj .policy.digest)" = "$DIG" ]'
chk '[ "$(rj .halves.project.source)" = "$GATE_REV" ] && [ "$(rj .halves.project.target)" = "$OTIP" ]'
chk '[ -n "$(rj ".halves.project.tree // empty")" ] && [ "$(rj ".hits[0].rule")" = gate ] && [ "$(rj .outcome)" = ask ]'
REC22=$G; G=1

# 29 — enforce names itself and opens a card (#453; the observe-only note of #452 is gone)
set_policy '{"mode":"enforce"}'
mp
chk '[ "$RC" = 0 ] && [ "$(l1)" = "MERGE-POLICY: enforce · ask" ] && has "decision: open — card: merge-1 (unsent)"'
fin "enforce: the head names enforce without the observe note"

# 4 — the policy key edited on the team branch
set_policy '{"mode":"observe","rules":{"ci":true}}'
e_polkey() {
  jq '.teams.policy.merge = {"mode": "off"}' .claude/project-profile.json > p.tmp && mv p.tmp .claude/project-profile.json
  mkdir -p .github/workflows && printf 'on: push\n' > .github/workflows/x.yml
}
case_branch polkey e_polkey
mp
chk '[ "$RC" = 0 ] && [ "$(l1)" = "MERGE-POLICY: observe · ask" ] && has "ask — gate: .claude/project-profile.json" && has "ask — ci: .github/workflows/x.yml"'
fin "gate: the policy key edited on the team branch asks and the trunk copy decides"
# a value retyped (true → 1: equal to Python, invalid to validate) and a profile that is no strict UTF-8
e_retype() { jq '.teams.policy.merge.rules.ci = 1' .claude/project-profile.json > p.tmp && mv p.tmp .claude/project-profile.json; }
case_branch retype e_retype; mp
chk '[ "$(nask)" = 1 ] && has "ask — gate: .claude/project-profile.json"'
e_byte() { jq -c '.teams.note = "BYTE"' .claude/project-profile.json | sed "s/BYTE/$(printf '\377')/" > p.tmp && mv p.tmp .claude/project-profile.json; }
case_branch byte e_byte; mp
chk '[ "$(nask)" = 1 ] && has "ask — gate: .claude/project-profile.json"'
fin "gate: a retyped policy value or a profile that is not UTF-8 asks"
set_policy '{"mode":"observe"}'

# 5 — the effective Trunk of CLAUDE.md
e_trunk1() { printf '# P\n\n### Branch model\n\n**Preset:** trunk · **Trunk:** `dev` · **Integration:** `main`\n' > CLAUDE.md; }
e_trunk2() { printf '# P\n\n### Branches\n\n**Preset:** trunk · **Trunk:** `main` · **Integration:** `main`\n' > CLAUDE.md; }
e_trunk3() { printf '\n## Other\n\n**Trunk:** `x`\n' >> CLAUDE.md; }
case_branch trunk1 e_trunk1; mp
chk 'has "ask — gate: CLAUDE.md"'
case_branch trunk2 e_trunk2; mp
chk 'has "ask — gate: CLAUDE.md"'
case_branch trunk3 e_trunk3; mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · proceed" ] && lacks "ask — gate"'
fin "gate: the Trunk line asks"

# 6, 7, 8 — single-file diffs
e_settings() { printf '{"a": 1}\n' > .claude/settings.json; }
case_branch settings e_settings; mp
chk '[ "$(nask)" = 1 ] && has "ask — settings: .claude/settings.json"'
fin "settings: root settings.json alone asks"
e_guards() { printf 'echo more\n' >> .claude/lib/team-lead.sh; }
case_branch guards e_guards; mp
chk '[ "$(nask)" = 1 ] && has "ask — guards: .claude/lib/team-lead.sh"'
fin "guards: team-lead.sh alone asks"
e_ci() { mkdir -p .github/workflows && printf 'on: push\n' > .github/workflows/x.yml; }
case_branch ci e_ci; mp
chk '[ "$(nask)" = 1 ] && has "ask — ci: .github/workflows/x.yml"'
fin "ci: a workflow file asks"

# 9–12 — removed gates
e_rmtest() { git rm -q tests/u.test.mjs; }
case_branch rmtest e_rmtest; mp
chk '[ "$(nask)" = 1 ] && has "ask — removed-gate: tests/u.test.mjs"'
fin "removed-gate: a deleted test file asks"
# measured on real history: a deleted or edited fixture under tests/ is test data, not a gate
e_rmfix() { git rm -q .claude/lib/tests/fixtures/f.test.mjs; }
case_branch rmfix e_rmfix; mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · proceed" ]'
e_fixskip() { mkdir -p .claude/lib/tests/fixtures && printf "it.skip('g', () => {});\n" > .claude/lib/tests/fixtures/g.test.mjs; }
case_branch fixskip e_fixskip; mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · proceed" ]'
fin "removed-gate: a fixture under tests is not a gate"
e_standalone() { printf 'STANDALONE=(a-test c-test)\nKNOWN=" self-test purity agent-mail-unittest ${STANDALONE[*]} "\n' > .claude/lib/tests/team-suite.sh; }
case_branch standalone e_standalone; mp
chk '[ "$(nask)" = 1 ] && has "ask — removed-gate: .claude/lib/tests/team-suite.sh" && [ "$(rj ".hits[0].detail")" = "step b-test" ]'
fin "removed-gate: a dropped STANDALONE step asks"
e_known() { printf 'STANDALONE=(a-test b-test c-test)\nKNOWN=" self-test purity ${STANDALONE[*]} "\n' > .claude/lib/tests/team-suite.sh; }
case_branch known e_known; mp
chk '[ "$(nask)" = 1 ] && has "ask — removed-gate: .claude/lib/tests/team-suite.sh" && [ "$(rj ".hits[0].detail")" = "step agent-mail-unittest" ]'
fin "removed-gate: a dropped KNOWN literal asks"
e_smoke() { printf 'case "$1" in\n  all) parts=(1 3) ;;\nesac\n' > .claude/lib/tests/team-smoke.sh; }
case_branch smoke e_smoke; mp
chk '[ "$(nask)" = 1 ] && has "ask — removed-gate: .claude/lib/tests/team-smoke.sh" && [ "$(rj ".hits[0].detail")" = "step 2" ]'
fin "removed-gate: a dropped smoke part asks"
e_skip() { jq '.teams.batch_gate.gates.here.skip = ["purity", "x"]' .claude/project-profile.json > p.tmp && mv p.tmp .claude/project-profile.json; }
case_branch skip e_skip; mp
chk '[ "$(nask)" = 1 ] && has "ask — removed-gate: .claude/project-profile.json" && [ "$(rj ".hits[0].detail")" = "batch-gate here skip +x" ]'
fin "removed-gate: a longer batch-gate skip asks"

# 13 — a renamed test file
e_mv() { git mv tests/u.test.mjs tests/v.test.mjs; }
case_branch mv e_mv; mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · proceed" ] && lacks "removed-gate" && lacks "test-skip"'
e_mvskip() { git mv tests/u.test.mjs tests/v.test.mjs && printf "it.skip('new', () => {});\n" >> tests/v.test.mjs; }
case_branch mvskip e_mvskip; mp
chk '[ "$(nask)" = 1 ] && has "ask — test-skip: tests/v.test.mjs"'
fin "removed-gate: a renamed test file does not ask"
e_mvout() { git mv tests/u.test.mjs docs/u.mjs; }
case_branch mvout e_mvout; mp
chk '[ "$(nask)" = 1 ] && has "ask — removed-gate: tests/u.test.mjs"'
fin "removed-gate: a test moved to a path that is not a test asks"

# 14, 15, 15b — skips
e_itskip() { printf "it.skip('x', () => {});\n" >> tests/u.test.mjs; }
case_branch itskip e_itskip; mp
chk '[ "$(nask)" = 1 ] && has "ask — test-skip: tests/u.test.mjs"'
fin "test-skip: an added it.skip asks"
e_quoted() { printf '%s\n' "const s = \"test.skip('a', () => {})\"; // it.skip(" >> tests/u.test.mjs; }
case_branch quoted e_quoted; mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · proceed" ] && lacks "test-skip"'
fin "test-skip: a quoted test.skip in a fixture string does not ask"
e_inside() {
  awk '{ print } /^block comment$|^template line$/ { print "it.skip('"'"'x'"'"', () => {});" }' tests/u.test.mjs > u.tmp \
    && mv u.tmp tests/u.test.mjs
}
case_branch inside e_inside; mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · proceed" ] && lacks "test-skip"'
e_after() { e_inside && printf "it.skip('y', () => {});\n" >> tests/u.test.mjs; }
case_branch after e_after; mp
chk 'has "ask — test-skip: tests/u.test.mjs"'
fin "test-skip: a marker inside an existing block comment or multi-line string does not ask"

# 17 — both sides of a rename
set_policy '{"mode":"observe","rules":{"old-side":{"paths":["src/old/**"]},"new-side":{"paths":["src/new/**"]}}}'
e_ren() { mkdir -p src/new && git mv src/old/r.txt src/new/r.txt; }
case_branch ren e_ren; mp
chk '[ "$(nask)" = 2 ] && has "ask — old-side: src/old/r.txt" && has "ask — new-side: src/new/r.txt"'
fin "rename: both sides matched by path rules"
set_policy '{"mode":"observe"}'

# 18, 19 — project-set rules
e_big() { seq 1 3000 > docs/big.md && mkdir -p src/payments src/pay && printf 'p\n' > src/payments/p.txt; }
set_policy '{"mode":"observe"}' '["src/payments/**"]'
case_branch big e_big; set_mode cli; mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · proceed" ]'
fin "project rules: absent are inactive"
set_policy '{"mode":"observe","rules":{"sensitive-paths":true,"size":{"max_changed_lines":100},"run-mode":{"modes":["cli"]},"payments":{"paths":["src/pay/**"]}}}' '["src/payments/**"]'
e_big2() { e_big && printf 'x\n' > src/pay/x.txt; }
case_branch big2 e_big2; set_mode cli; mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · ask" ] && [ "$(nask)" = 4 ] && has "ask — sensitive-paths: src/payments/p.txt" && has "ask — payments: src/pay/x.txt"'
chk 'printf "%s\n" "$OUT" | grep -q "^ask — size:" && printf "%s\n" "$OUT" | grep -q "^ask — run-mode:"'
set_policy '{"mode":"observe","rules":{"size":{"max_changed_lines":100000}}}'
set_mode brainstorm; mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · proceed" ]'
SIZE_PROJ=$G; G=1

# 20 — invalid policies
set_policy '{"mode":"observe"}'
case_branch inv e_docs
for pol in '{"mode":"maybe"}' '{"mode":"observe","rules":{"gate":false}}' '{"mode":"observe","rules":{"p":{"paths":[]}}}' \
  '{"mode":"observe","rules":{"sensitive-paths":true}}' '{"mode":"observe","x":1}'; do
  set_policy "$pol"; mp
  chk '[ "$RC" = 0 ] && case "$(l1)" in "MERGE-POLICY: error — policy invalid:"*) true ;; *) false ;; esac && [ "$(rj .outcome)" = error ] && lacks proceed'
done
RC20=$RC
fin "invalid policy is an error, never proceed"
set_policy '{"mode":"observe"}'

# 27 — conflict; 28 — source moved
e_conf() { printf 'l1\nbranch\nl3\n' > docs/a.md; }
case_branch conf e_conf
t_conf() { printf 'l1\nmain\nl3\n' > docs/a.md; }
tpush conf t_conf
mp
RC27=$RC
chk '[ "$RC" = 0 ] && [ "$(l1)" = "MERGE-POLICY: observe · blocked — merge conflict (project)" ] && [ "$(rj .outcome)" = blocked ]'
fin "conflict is blocked, not error"
case_branch moved e_docs
printf 'again\n' >> "$CL/docs/a.md"; git -C "$CL" commit -qam again && git -C "$CL" push -q origin feat/7-moved || die "moved"
mp
RC28=$RC
chk 'case "$(l1)" in "MERGE-POLICY: observe · blocked — source moved"*) true ;; *) false ;; esac'
fin "source moved is blocked"

# 17b — the candidate tree drops a change the target already carries
e_carry() { printf 'carry\n' >> docs/a.md && mkdir -p .github/workflows && printf 'on: carry\n' > .github/workflows/c.yml; }
case_branch carry e_carry
t_carry() { mkdir -p .github/workflows && printf 'on: carry\n' > .github/workflows/c.yml; }
tpush carry t_carry
mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · proceed" ] && lacks "ask — ci"'
fin "candidate tree drops a change the target already carries"

# 23c — malformed local profile, failed fetch, unwritable ledger
case_branch prof e_docs
cp "$M/.claude/project-profile.json" "$T/profile.keep"
printf '{\n' > "$M/.claude/project-profile.json"
mp
chk '[ "$RC" = 0 ] && [ "$(l1)" = "MERGE-POLICY: observe · error — local profile unreadable" ]'
cp "$T/profile.keep" "$M/.claude/project-profile.json"
git -C "$M" remote set-url origin "$D/missing.git"
mp
chk '[ "$RC" = 0 ] && case "$(l1)" in "MERGE-POLICY: observe · error — cannot read origin'"'"'s"*) true ;; *) false ;; esac && [ "$(rj .outcome)" = error ]'
git -C "$M" remote set-url origin "$O"
fin "malformed local profile or failed fetch is an outcome, not a crash"

# 23d — anchor mismatch; a run id that is a path
jput "$M/.agents/team/anchors/alfa.json" '.line = "other"'
mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · blocked — anchor mismatch: line" ]'
jput "$M/.agents/team/anchors/alfa.json" '.line = "main"'
echo '../x' > "$CL/.agents/team/run"
mp
chk 'case "$(l1)" in "MERGE-POLICY: observe · error —"*) true ;; *) false ;; esac && has "record: none — no run" && [ ! -e "$M/.agents/team/x.json" ] && [ ! -e "$M/.agents/x.json" ]'
echo "$RUN" > "$CL/.agents/team/run"
fin "anchor mismatch is blocked"

# 23e — a stale clone run never overwrites another run's record
OLD=alfa-20261101-000001
mkdir -p "$M/.agents/team/merge-policy"
printf '{"seeded": true}\n' > "$M/.agents/team/merge-policy/alfa-$OLD.json"
cp "$M/.agents/team/merge-policy/alfa-$OLD.json" "$T/seeded"
echo "$OLD" > "$CL/.agents/team/run"
rm -f "$REC"
mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · blocked — anchor mismatch: run" ] && cmp -s "$T/seeded" "$M/.agents/team/merge-policy/alfa-$OLD.json" && [ -f "$REC" ]'
echo "$RUN" > "$CL/.agents/team/run"
fin "a stale clone run never overwrites another run's record"

# 23f — the clone's git config is never used
case_branch cfg e_docs
git -C "$CL" config remote.origin.uploadpack "sh -c 'touch $T/clone-transport; git-upload-pack \"\$@\"'"
git -C "$CL" remote set-url origin "$D/missing.git"
mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · proceed" ] && [ ! -e "$T/clone-transport" ]'
git -C "$CL" config --unset remote.origin.uploadpack; git -C "$CL" remote set-url origin "$O"
fin "the clone's git config is never used"

# 23g — the candidate tree is built outside the repository
t_attr() { printf 'docs/m.txt merge=mark\n' > .gitattributes; }
tpush attr t_attr
git -C "$M" config merge.mark.driver "touch $T/driver-ran"
e_m1() { printf 'm1 branch\nm2\nm3\nm4\nm5\n' > docs/m.txt; }
case_branch mtxt e_m1
t_m5() { printf 'm1\nm2\nm3\nm4\nm5 main\n' > docs/m.txt; }
tpush m5 t_m5
mp
cnt() { git -C "$M" count-objects -v | grep -E '^(count|size|in-pack):'; }
C1="$(cnt)"
mp
C2="$(cnt)"
chk '[ "$(l1)" = "MERGE-POLICY: observe · proceed" ] && [ -n "$(rj ".halves.project.tree // empty")" ] && [ ! -e "$T/driver-ran" ] && [ "$C1" = "$C2" ]'
fin "the candidate tree is built outside the repository"

# 30 — the publication points call the gate; the merge check publishes nothing and calls none
ok 'grep -qF -- "--gate land" "$SRC/.claude/lib/team-starter-land.sh" && grep -qF -- "--gate integrate" "$SRC/.claude/lib/team-integrate.sh" && grep -qF -- "--gate recheck" "$SRC/.claude/lib/team-automerge-check.sh" && ! grep -q team-merge-policy "$SRC/.claude/lib/team-merge-check.sh"' \
  "the gate is called by the lander, the integrator and the recheck"

# 23c (cont.) — an unwritable ledger, obstructed before the first evaluation (the per-team lock file
# keeps a used ledger directory non-empty)
fx ledgerx
case_branch docs e_docs
set_policy '{"mode":"observe"}'
mkdir -p "$M/.agents/team"; : > "$M/.agents/team/merge-policy"
mp
chk '[ "$RC" = 0 ] && case "$(l1)" in "MERGE-POLICY: observe · error — record not written:"*) true ;; *) false ;; esac && ! grep -q Traceback <<<"$ERR"'
fin "unwritable ledger is an outcome, not a crash"

# ================================================================================================
# 20b, 21 — an unreadable trunk
fx trunk
case_branch docs e_docs
set_policy '{"mode":"observe"}'
cp "$M/.claude/project-profile.json" "$T/profile.good"
jq -c '.teams.policy.merge.rules = {"p": {"paths": ["BYTE"]}}' "$T/profile.good" \
  | sed "s/BYTE/$(printf '\377')/" > "$M/.claude/project-profile.json"
git -C "$M" commit -qam bad && git -C "$M" push -q origin main || die "bad push"
cp "$T/profile.good" "$M/.claude/project-profile.json"
mp
chk '[ "$RC" = 0 ] && case "$(l1)" in "MERGE-POLICY: error — trunk unreadable:"*) true ;; *) false ;; esac && [ "$(rj .policy)" = null ]'
git -C "$M" commit -qam good && git -C "$M" push -q origin main || die "good push"
mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · proceed" ]'
git -C "$M" checkout -q -b side && printf 'side\n' > "$M/side.txt" && git -C "$M" add side.txt \
  && git -C "$M" commit -qm side && git -C "$M" update-ref refs/remotes/origin/main side \
  && git -C "$M" checkout -q main || die "side"
mp
RC21=$RC
chk '[ "$RC" = 0 ] && case "$(l1)" in "MERGE-POLICY: error — trunk unreadable:"*) true ;; *) false ;; esac && [ "$(rj .policy)" = null ] && [ "$(rj .outcome)" = error ]'
fin "unreadable trunk is an error record"

ok '[ "$RC3" = 0 ] && [ "$RC16" = 0 ] && [ "$RC20" = 0 ] && [ "$RC21" = 0 ] && [ "$RC27" = 0 ] && [ "$RC28" = 0 ]' \
  "every evaluated outcome exits 0"

# ================================================================================================
# The starter half. starter → SO ST W beside D; the profile opts in (committed and pushed).
starter() {
  SO="$D/starter.git"; ST="$D/AI_Coding_Starter"; W="$D/AI_Coding_Starter-alfa-7"; SS="$D/sseed"
  mkdir -p "$SS/.claude/hooks" "$SS/.claude/lib" "$SS/docs" || die "sseed"
  git init -q --bare -b main "$SO" || die "starter origin"
  printf 'base\n' > "$SS/s.txt"; printf '#!/bin/bash\nexit 0\n' > "$SS/.claude/hooks/guard-push.sh"
  # The lander reads the starter's Branch model (its long-lived branches).
  cp "$SRC/.claude/lib/branch-model.sh" "$SS/.claude/lib/" || die "starter branch-model"
  printf '# S\n\n### Branch model\n\n**Preset:** trunk · **Trunk:** `main` · **Integration:** `main`\n' > "$SS/CLAUDE.md"
  git -C "$SS" init -q -b main . && git -C "$SS" add -A && git -C "$SS" commit -qm base \
    && git -C "$SS" push -q "$SO" main || die "starter seed"
  SBASE="$(git -C "$SS" rev-parse HEAD)"
  git clone -q --no-local "$SO" "$ST" || die "starter clone"
  git -C "$ST" worktree add --quiet "$W" -b feat/x --no-track main || die "worktree"
  jput "$M/.claude/project-profile.json" '.teams.starter_root = "../AI_Coding_Starter"'
  jq -n --arg r "$SO" '{starter_repo: $r}' > "$M/.claude/.starter-sync.json"
  git -C "$M" add -A && git -C "$M" commit -qm starter && git -C "$M" push -q origin main || die "starter opt-in"
}
wcommit() { git -C "$W" add -A && git -C "$W" commit -qm "$1" || die "worktree commit $1"; }
RCPT() { echo "$M/.agents/team/overlap/alfa-$RUN.starter.json"; }

# 24 — the worktree half
fx s24; starter; set_policy '{"mode":"observe"}'
case_branch docs e_docs
printf 'exit 1\n' >> "$W/.claude/hooks/guard-push.sh"; wcommit hook
WTIP="$(git -C "$W" rev-parse HEAD)"
mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · ask" ] && has "ask — guards: starter:.claude/hooks/guard-push.sh" && [ "$(rj .halves.starter.from)" = worktree ]'
fin "starter: worktree half evaluated with starter: prefix"
chk '[ "$(rj .halves.starter.source)" = "$WTIP" ] && [ "$(rj .halves.starter.target)" = "$(git -C "$SO" rev-parse main)" ]'
[ "$REC22" = 1 ] || G=0
fin "record carries digest, trunk sha, hits, shas and outcome"

# 25 — a landed receipt: M against M^1 (a hand-resolved merge)
fx s25; starter; set_policy '{"mode":"observe"}'
case_branch docs e_docs
printf 'wt\n' > "$W/s.txt"; wcommit wt
WTIP="$(git -C "$W" rev-parse HEAD)"
printf 'main\n' > "$ST/s.txt"; git -C "$ST" commit -qam main && git -C "$ST" push -q origin main || die "s25 main"
git -C "$ST" merge -q --no-ff -m land feat/x >/dev/null 2>&1
printf 'resolved\n' > "$ST/s.txt"; printf 'exit 2\n' >> "$ST/.claude/hooks/guard-push.sh"
git -C "$ST" add -A && git -C "$ST" commit -q --no-edit && git -C "$ST" push -q origin main || die "s25 land"
MM="$(git -C "$ST" rev-parse HEAD)"; MP1="$(git -C "$ST" rev-parse HEAD^1)"
git -C "$ST" worktree remove "$W" || die "s25 rm"
mkdir -p "$M/.agents/team/overlap"
jq -n --arg t "$WTIP" --arg b "$SBASE" --arg m "$MM" '{team: "alfa", run: "x", tip: $t, base: $b, M: $m}' > "$(RCPT)"
mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · ask" ] && has "ask — guards: starter:.claude/hooks/guard-push.sh" && [ "$(rj .halves.starter.from)" = receipt ] && [ "$(rj .halves.starter.target)" = "$MP1" ]'
fin "starter: landed receipt evaluates M against M^1"

# 25b — a fast-forward receipt: base against tip
fx s25b; starter; set_policy '{"mode":"observe"}'
case_branch docs e_docs
printf 'exit 1\n' >> "$W/.claude/hooks/guard-push.sh"; wcommit hook
WTIP="$(git -C "$W" rev-parse HEAD)"
git -C "$ST" merge -q --ff-only feat/x && git -C "$ST" push -q origin main || die "s25b ff"
git -C "$ST" worktree remove "$W" || die "s25b rm"
mkdir -p "$M/.agents/team/overlap"
jq -n --arg t "$WTIP" --arg b "$SBASE" '{team: "alfa", run: "x", tip: $t, base: $b, M: ""}' > "$(RCPT)"
mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · ask" ] && has "ask — guards: starter:.claude/hooks/guard-push.sh" && [ "$(rj .halves.starter.from)" = receipt ] && [ "$(rj .halves.starter.target)" = "$SBASE" ]'
printf 'not json\n' > "$(RCPT)"
mp
chk 'case "$(l1)" in "MERGE-POLICY: observe · error —"*) true ;; *) false ;; esac'
fin "starter: fast-forward receipt evaluates base against tip"

# 26 — configured, nothing found
fx s26; starter; set_policy '{"mode":"observe"}'
case_branch docs e_docs
git -C "$ST" worktree remove "$W" || die "s26 rm"
mp
chk 'has "starter: none found (no worktree, no landing receipt)" && [ "$(rj .halves.starter)" = null ]'
fin "starter: none found line"

# 19 (size across halves) — the size rule sums both halves
fx ssize; starter; set_policy '{"mode":"observe","rules":{"size":{"max_changed_lines":100}}}'
e_p60() { seq 1 60 > docs/p.md; }
e_p50() { seq 1 50 > docs/p.md; }
case_branch p60 e_p60
seq 1 60 > "$W/docs.md"; wcommit s60
mp
chk 'printf "%s\n" "$OUT" | grep -q "^ask — size:" && [ "$(rj ".hits[] | select(.rule == \"size\") | .detail")" = "120 lines" ]'
case_branch p50 e_p50
seq 1 50 > "$W/docs.md"; wcommit s50
mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · proceed" ]'
[ "$SIZE_PROJ" = 1 ] || G=0
fin "project rules: sensitive-paths, size, run-mode and a path rule ask"

# 8b — GitLab and Bitbucket CI files (#488). Expected lines come from
# .agents/specs/2026-12-04-merge-policy-gitlab-bitbucket-ci.md → Acceptance Criteria.
# t_gl → on the trunk: a .gitlab-ci.yml with every documented include form, the files it names (and
# the ones it must not protect) and the Bitbucket files. `$[[` is written only inside single quotes.
t_gl() {
  local q="'" f
  mkdir -p ci/jobs ci/z .bitbucket || return 1
  printf '%s\n' 'spec:' '  include:' '    - local: ci/inputs.yml' '---' 'stages: [build]' 'include:' \
    '  - "local": ci/qlocal.yml' \
    "  - local: $q"'ci/env-$[[ inputs.env ]].yml'"$q" \
    "  - local: ${q}ci/build[1].yml${q}" \
    '    rules:' '      - if: $X == "1"' '    inputs:' '      name: "a"' \
    "  - ${q}/ci/a #1.yml${q}" \
    "  - ${q}https://example.invalid/ci/remote.yml${q}" \
    '  - local: ci/jobs/*.yml' '  - local: ci/old.yml' \
    '  - {"local":"ci/compact.yml"}' "  - local: ${q}ci/z/**/*.yml${q}" \
    "  - project: ${q}grp/other${q}" '    file:' "      - ${q}/ci/proj.yml${q}" \
    '    inputs:' "      local: ${q}ci/input.yml${q}" \
    'job:' '  script: |' '    trigger:' '      include: ci/script-fake.yml' \
    'child:' '  trigger:' '    include:' '      - local: ci/child.yml' '      - artifact: gen.yml' \
    '        job: gen' '    strategy: depend' > .gitlab-ci.yml || return 1
  printf '%s\n' "include: ${q}ci/deep.yml${q}" 'b: {script: echo}' > 'ci/build[1].yml' || return 1
  printf '%s\n' 'include:' '  rules:' '    - if: $Y' '  local: ci/wild-child.yml' > ci/jobs/x.yml || return 1
  for f in ci/deep.yml ci/wild-child.yml ci/child.yml ci/inputs.yml ci/qlocal.yml ci/env-prod.yml \
    'ci/a #1.yml' ci/old.yml ci/proj.yml ci/input.yml ci/remote.yml ci/other.yml ci/build1.yml \
    ci/script-fake.yml gen.yml .bitbucket/shared-pipelines.yml ci/compact.yml ci/z/top.yml; do
    printf 'k: %s\n' "$f" > "$f" || return 1
  done
  printf '%s\n' 'pipelines: {default: []}' > bitbucket-pipelines.yml
}
# g_touch → one line appended to the file $GP names (paths with `[`, `#` or spaces stay quoted).
g_touch() { printf 'x: 1\n' >> "$GP"; }
# gl_ask <name> <path> → the case's branch evaluated: exactly one ask, the ci rule on <path>.
gl_ask() { GP="$2"; case_branch "$1" g_touch; mp; chk '[ "$(nask)" = 1 ] && has "ask — ci: $GP"'; }
fx gl; set_policy '{"mode":"observe"}'; tpush gl t_gl
gl_ask glci .gitlab-ci.yml; fin "ci: .gitlab-ci.yml asks"
gl_ask glbb bitbucket-pipelines.yml; fin "ci: bitbucket-pipelines.yml asks"
gl_ask glbuild 'ci/build[1].yml'; fin "ci: a local include item with rules and inputs asks"
gl_ask glslash 'ci/a #1.yml'; fin "ci: a quoted bare include with a leading slash asks"
gl_ask glwild ci/jobs/x.yml; fin "ci: a wildcard include asks"
gl_ask glwchild ci/wild-child.yml; fin "ci: a wildcard-matched file's single-mapping include asks"
gl_ask glchild ci/child.yml; fin "ci: a child pipeline local include asks"
gl_ask glqlocal ci/qlocal.yml; fin "ci: a quoted local key asks"
gl_ask glenv ci/env-prod.yml; fin "ci: an input-interpolated include asks"
gl_ask glinputs ci/inputs.yml; fin "ci: a spec header include asks"
gl_ask gldeep ci/deep.yml; fin "ci: a nested single-string include asks"
chk '[ "$(rj ".hits[0].detail")" = "gitlab-ci include" ]'
fin "ci: an include path carries the gitlab-ci include detail"
gl_ask glbbimp .bitbucket/shared-pipelines.yml; fin "ci: a Bitbucket import file asks"
gl_ask glcompact ci/compact.yml; fin "ci: a compact flow-map local include asks"
gl_ask glzero ci/z/top.yml; fin "ci: a **/ wildcard include covers a file directly under its directory"
g_switch() {
  awk '{ if ($0 == "  - local: ci/old.yml") print "  - local: ci/new.yml"; else print }' .gitlab-ci.yml > gl.tmp \
    && mv gl.tmp .gitlab-ci.yml && printf 'x: 1\n' >> ci/old.yml && printf 'k: new\n' > ci/new.yml
}
case_branch glswitch g_switch; mp
SW="$(rj '[.hits[] | select(.rule == "ci") | .paths[]] | sort | join(",")')"
chk '[ "$SW" = ".gitlab-ci.yml,ci/new.yml,ci/old.yml" ]'
fin "ci: a switched include reads base and tree"
for f in ci/proj.yml ci/input.yml ci/remote.yml ci/other.yml ci/build1.yml gen.yml ci/script-fake.yml; do
  GP="$f"; case_branch "glneg-$(basename "$f" .yml)" g_touch; mp
  chk '[ "$(l1)" = "MERGE-POLICY: observe · proceed" ] && lacks "ask — ci"'
done
fin "ci: project, input, remote and unrelated files proceed"

# ================================================================================================
# ==== Merge policy 2/3 — enforce (#453): the gate, the card, the answer, the lander. Expected lines
# come from .agents/specs/2026-12-03-merge-policy-enforce-operator-answer.md (Gate verdict, Output
# of the plain step, Verbs), never from the evaluator's own output.
GRUN=""
# gate <point> [args…] → RC OUT ERR of the gate, run from the main checkout as its callers run it.
gate() { local p="$1"; shift; mp alfa --gate "$p" --run "${GRUN:-$RUN}" "$@"; }
ptip() { git -C "$O" rev-parse "refs/heads/$(jq -r .branch "$CL/.agents/team/team.json")"; }
ltip() { git -C "$O" rev-parse "refs/heads/$(jq -r .line "$CL/.agents/team/team.json")"; }
gi() { gate integrate --pin "project=$(ptip):$(ltip)" "$@"; }
# sup_fixture → the registered Supervisor session and its transcript $SUPT (team-ask-test.sh's relay
# fixture): the declared Claude profile names $T/cc, never the caller's environment.
sup_fixture() {
  mkdir -p "$T/cc" "$M/.agents/team/registry" || die "sup dirs"
  printf '%s\n' "$T/cc" > "$M/.claude/claude-profile"
  jq -n --arg c "$M" '{address: "Supervisor", session_id: "sup-1", cwd: $c}' > "$M/.agents/team/registry/Supervisor.json"
  SUPT="$T/cc/projects/$(printf '%s' "$M" | sed 's/[^A-Za-z0-9]/-/g')/sup-1.jsonl"
  mkdir -p "$(dirname "$SUPT")" && : > "$SUPT" || die "sup transcript"
}
say() {  # say <uuid> <text> [timestamp] — the Operator typed it in the Supervisor window
  jq -nc --arg u "$1" --arg t "$2" --arg ts "${3:-2099-01-01T00:00:00Z}" \
    '{type: "user", uuid: $u, timestamp: $ts, message: {role: "user", content: $t}}' >> "$SUPT"
}
sv() { TEAM_SESSION_ROLE=Supervisor mp alfa "$@"; }  # sv <verb> [args…] → RC OUT ERR of a Supervisor verb
ans() { sv answer --text "$1"; }
sent() { sv sent "$1"; }
card_id() { rj '.cards[-1].id'; }
nans() { rj '.answers | length'; }
approve() { local c; c="$(card_id)"; say "$1" "alfa $c approve"; ans "alfa $c approve"; }
efx() { fx "$@"; jput "$M/.agents/team/anchors/alfa.json" '.mode = "brainstorm"'; sup_fixture; }
land() { OUT="$( (cd "$M" && HOME="$T/home" TMPDIR="$T/tmp" bash "$SRC/.claude/lib/team-starter-land.sh" alfa "$@") 2>&1)"; RC=$?; ERR=""; }
outhas() { grep -qF -- "$1" <<<"$OUT"; }
t_doc() { printf 'trunk line\n' >> docs/t.txt; }
whook() { printf 'exit 1\n' >> "$W/.claude/hooks/guard-push.sh"; wcommit hook; }
smain() { git -C "$SO" rev-parse main; }
spush() {  # spush <name> → another commit on the starter's origin main, pushed from a side clone
  git clone -q --no-local "$SO" "$D/$1" && printf '%s\n' "$1" > "$D/$1/$1.txt" && git -C "$D/$1" add -A \
    && git -C "$D/$1" commit -qm "$1" && git -C "$D/$1" push -q origin main || die "starter side push $1"
}

# 8c — incomplete GitLab includes (#488): a trunk include the reader cannot fully read asks on
# .gitlab-ci.yml for a docs-only branch, under observe; the gate refuses it under enforce.
# gl_incomplete <name> <function> <reason> <label>
EINC=1
gl_incomplete() {
  efx "$1"; set_policy '{"mode":"observe"}'; tpush "$1" "$2"
  case_branch docs e_docs; mp
  GD="$(rj '[.hits[] | select(.rule == "ci") | .detail] | join("; ")')"; GR="gitlab-ci includes incomplete — $3"
  chk 'has "ask — ci: .gitlab-ci.yml" && case "$GD" in *"$GR"*) true ;; *) false ;; esac'
  fin "$4"
  set_policy '{"mode":"enforce"}'; mp; gi
  chk '[ "$RC" = 1 ] && case "$OUT" in "merge policy: refused — ask — ci (card "*) true ;; *) false ;; esac'
  [ "$G" = 1 ] || EINC=0; G=1
}
t_gla() {
  printf '%s\n' ".inc: &inc ['ci/a.yml']" 'include: *inc' 'job: {script: echo}' > .gitlab-ci.yml \
    && mkdir -p ci && printf 'k: a\n' > ci/a.yml
}
t_glf() { printf '%s\n' "\"include\": ['ci/a.yml'," "  'ci/b.yml']" 'job: {script: echo}' > .gitlab-ci.yml; }
t_glc() {
  local i
  printf '%s\n' 'include:' "  - local: 'ci/n/*.yml'" > .gitlab-ci.yml && mkdir -p ci/n || return 1
  for i in $(seq 1 151); do printf 'k: %s\n' "$i" > "ci/n/f$i.yml" || return 1; done
}
gl_incomplete gla t_gla "unsupported include form in .gitlab-ci.yml" "ci: an unsupported include form asks on .gitlab-ci.yml"
gl_incomplete glf t_glf "unsupported include form in .gitlab-ci.yml" \
  "ci: a quoted include key with a multiline flow list asks on .gitlab-ci.yml"
gl_incomplete glc t_glc "cap 150 reached in base" "ci: the include cap asks on .gitlab-ci.yml"
t_glj() {
  printf '%s\n' '{' '  "include": ["ci/a.yml"],' '  "job": {"script": "echo"}' '}' > .gitlab-ci.yml \
    && mkdir -p ci && printf 'k: a\n' > ci/a.yml
}
gl_incomplete glj t_glj "unsupported include form in .gitlab-ci.yml" \
  "ci: a flow-style (JSON) .gitlab-ci.yml asks on .gitlab-ci.yml"
t_glm() {
  printf '%s\n' '.t: &t' '  include: ci/c.yml' 'child:' '  trigger:' '    <<: *t' > .gitlab-ci.yml \
    && mkdir -p ci && printf 'k: c\n' > ci/c.yml
}
gl_incomplete glm t_glm "unsupported include form in .gitlab-ci.yml" \
  "ci: a merge key under trigger asks on .gitlab-ci.yml"
G=$EINC
fin "enforce: incomplete includes are refused at the gate"

# 1, 2, 3 — the gate refuses an ask with one card; the typed approve passes; any change expires it
efx e1; set_policy '{"mode":"enforce"}'
case_branch guards e_guards
mp
chk '[ "$RC" = 0 ] && [ "$(l1)" = "MERGE-POLICY: enforce · ask" ] && has "decision: open — card: merge-1 (unsent)"'
gi
chk '[ "$RC" = 1 ] && case "$OUT" in "merge policy: refused — ask — "*merge-1*) true ;; *) false ;; esac'
mp
chk '[ "$(card_id)" = merge-1 ] && [ "$(rj ".cards | length")" = 1 ] && lacks "merge-2"'
fin "enforce: gate refuses an ask and issues one unsent card"
say u1 "alfa merge-1 approve"; ans "alfa merge-1 approve"
chk '[ "$RC" = 0 ]'
gi
chk '[ "$RC" = 0 ] && case "$OUT" in "merge policy: approved by the Operator (merge-1,"*) true ;; *) false ;; esac'
chk '[ "$(rj ".answers[0].via")" = supervisor-window ] && [ "$(rj ".answers[0].uuid")" = u1 ] && [ "$(rj .pr)" = 7 ]'
set_mode cli; mp
chk '[ "$(rj .pr)" = 7 ]'
set_mode brainstorm
fin "enforce: approve from the typed line passes the gate"
tpush doc1 t_doc; mp
chk 'has "decision: open — card: merge-2 (unsent)"'
gi; chk '[ "$RC" = 1 ]'
say u2 "alfa merge-2 approve"; ans "alfa merge-2 approve"; chk '[ "$RC" = 0 ]'
gi; chk '[ "$RC" = 0 ]'
set_policy '{"mode":"enforce","rules":{"ci":false}}'
gi; chk '[ "$RC" = 1 ] && [ "$(card_id)" = merge-3 ]'
printf 'again\n' >> "$CL/docs/a.md"; git -C "$CL" commit -qam again && git -C "$CL" push -q origin feat/7-guards || die "e1 moved"
gi; chk '[ "$RC" = 1 ] && outhas "blocked — source moved"'
fin "enforce: moved target, changed digest and moved source expire the approve"

# 4 — duplicates, the newest typed line, a uuid of another card
efx e4; set_policy '{"mode":"enforce"}'; case_branch guards e_guards; mp
say u1 "alfa merge-1 approve"; ans "alfa merge-1 approve"
ans "alfa merge-1 approve"
chk '[ "$RC" = 0 ] && outhas "already recorded" && [ "$(nans)" = 1 ]'
tpush doc1 t_doc; mp
chk '[ "$(card_id)" = merge-2 ]'
ans "alfa merge-2 approve"; chk '[ "$RC" = 7 ]'
say uA "alfa merge-2 approve"; say uB "alfa merge-2 hold"
ans "alfa merge-2 hold"; chk '[ "$RC" = 0 ]'
ans "alfa merge-2 approve"; chk '[ "$RC" = 7 ]'
gi; chk '[ "$RC" = 1 ] && outhas "held by the Operator"'
jput "$REC" '.answers += [{card: "merge-1", answer: "approve", words: "alfa merge-1 approve", uuid: "uX",
  typed_at: "2099-01-01T00:00:00Z", recorded_at: "2099-01-01T00:00:00Z", via: "supervisor-window"}]'
say uX "alfa merge-2 approve"; ans "alfa merge-2 approve"
chk '[ "$RC" = 4 ]'
fin "enforce: duplicate answer recorded once, uuid of another card refused"

# 5 — hold, approve, close after a pass, close as the end of the run
efx e5; set_policy '{"mode":"enforce"}'; case_branch guards e_guards; mp
say h1 "alfa merge-1 hold"; ans "alfa merge-1 hold"; chk '[ "$RC" = 0 ]'
gi; chk '[ "$RC" = 1 ] && outhas "held by the Operator"'
say a1 "alfa merge-1 approve"; ans "alfa merge-1 approve"; chk '[ "$RC" = 0 ]'
gi; chk '[ "$RC" = 0 ]'
say c0 "alfa merge-1 close"; ans "alfa merge-1 close"
chk '[ "$RC" = 4 ] && outhas "already cleared for publication"'
tpush doc1 t_doc; mp
chk '[ "$(card_id)" = merge-2 ]'
say c1 "alfa merge-2 close"; ans "alfa merge-2 close"; chk '[ "$RC" = 0 ]'
gi; chk '[ "$RC" = 1 ] && outhas "closed by the Operator"'
tpush doc2 t_doc; mp
chk '[ "$(card_id)" = merge-2 ]'
say a2 "alfa merge-2 approve"; ans "alfa merge-2 approve"; chk '[ "$RC" = 4 ]'
fin "enforce: hold refuses until approve; close is terminal"

# 6 — the answer needs the Operator's typed line, after the card, in a whole transcript
efx e6; set_policy '{"mode":"enforce"}'; case_branch guards e_guards; mp
ans "alfa merge-1 approve"
chk '[ "$RC" = 7 ] && outhas "alfa merge-1 approve"'
say o1 "alfa merge-1 approve" 2000-01-01T00:00:00Z; ans "alfa merge-1 approve"
chk '[ "$RC" = 7 ]'
say v1 "alfa merge-1 approve"; printf '{"type": "user", "uuid": "cut", "message": {"content": "x"' >> "$SUPT"
ans "alfa merge-1 approve"
chk '[ "$RC" = 7 ] && [ "$(nans)" = 0 ]'
: > "$SUPT"; say v2 "alfa merge-1 approve"
jq -nc '{type: "user", uuid: "nt", message: {role: "user", content: "alfa merge-1 hold"}}' >> "$SUPT"
ans "alfa merge-1 approve"
chk '[ "$RC" = 7 ] && [ "$(nans)" = 0 ]'
OUT="$(cd "$M" && env -u TEAM_SESSION_ROLE HOME="$T/home" TMPDIR="$T/tmp" bash "$WRAP" alfa answer --text "alfa merge-1 approve" 2>&1)"; RC=$?
chk '[ "$RC" = 3 ]'
OLDR=alfa-20261101-000002
jq -n --arg r "$OLDR" '{schema: 2, team: "alfa", run: $r, cards: [{id: "merge-9"}], answers: []}' \
  > "$M/.agents/team/merge-policy/alfa-$OLDR.json"
: > "$SUPT"; say p9 "alfa merge-9 approve"; ans "alfa merge-9 approve"
chk '[ "$RC" = 4 ]'
fin "enforce: answer needs the typed line in a whole transcript, current card only"

# ==== #578 — the Supervisor's delegated answer under the Operator's no-human-needed grant. The grant
# is the Operator's typed /delegate line (team-delegate.sh grant); the answer is the Supervisor's own
# standalone call (answer --delegated), counted only while that grant covers merge-policy.
# dlibs → the main checkout's real mandate libraries and hooks (uncommitted), a session-host stub
# whose Supervisor is alive while $M/.sup-alive exists, and the anchor's clone path.
dlibs() {
  local x
  for x in "$SRC"/.claude/lib/*; do [ "$(basename "$x")" = tests ] || cp -R "$x" "$M/.claude/lib/" || die "libs"; done
  cp -R "$SRC/.claude/hooks/." "$M/.claude/hooks/" || die "hooks"
  printf '%s\n' 'SH_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"' 'sh_main_root() { echo "$STUB_MAIN"; }' \
    'sh_send() { :; }' 'sh_kill() { :; }' 'sh_hint() { echo "hint $1"; }' 'sh_record_get() { :; }' \
    'sh_reg_dir() { echo "$STUB_MAIN/.agents/team/registry"; }' 'sh_alive() { [ -e "$STUB_MAIN/.sup-alive" ]; }' \
    > "$M/.claude/lib/session-host-lib.sh" || die "session-host stub"
  export STUB_MAIN="$M"; touch "$M/.sup-alive"
  jput "$M/.agents/team/anchors/alfa.json" '.clone = $c' --arg c "$(cd "$CL" && pwd -P)"
}
GNN=0
grant_nhn() {  # grant_nhn <line> [timestamp] — the Operator types the /delegate line, the Supervisor records it → DGRC
  GNN=$((GNN + 1)); say "g$GNN" "$1" "${2:-2099-01-01T00:00:00Z}"
  (cd "$M" && env TEAM_SESSION_ROLE=Supervisor CLAUDE_CODE_SESSION_ID=sup-1 HOME="$T/home" TMPDIR="$T/tmp" \
    bash "$M/.claude/lib/team-delegate.sh" grant) > "$T/dg.out" 2>&1; DGRC=$?
}
DCN=0
dcall() {  # dcall <command> — a Bash tool call of the Supervisor session itself, from the main checkout
  DCN=$((DCN + 1)); jq -nc --arg u "dc$DCN" --arg c "$1" --arg w "$M" '{type: "assistant", uuid: $u,
    timestamp: "2099-06-01T00:00:00Z", cwd: $w, message: {role: "assistant", content: [{type: "tool_use", id: "t", name: "Bash", input: {command: $c}}]}}' >> "$SUPT"
}
dans() {  # dans <text> <why> → RC OUT ERR of the delegated answer, after its call in the transcript (DNOCALL: none)
  [ -n "${DNOCALL:-}" ] || dcall "bash .claude/lib/team-merge-policy.sh alfa answer --delegated --mandate m-g$GNN --text \"$1\" --why \"$2\""
  OUT="$(cd "$M" && env TEAM_SESSION_ROLE=Supervisor CLAUDE_CODE_SESSION_ID=sup-1 TEAM_DELEGATE_WAIT_SECS=0 HOME="$T/home" \
    TMPDIR="$T/tmp" bash "$WRAP" alfa answer --delegated --mandate "m-g$GNN" --text "$1" --why "$2" 2>"$T/err")"; RC=$?
  ERR="$(cat "$T/err")"
}
lrows() { jq -s --arg c "$1" '[.[] | select(.type == "decision" and .ref == $c)] | length' "$M/.agents/team/delegated/alfa-$RUN.ledger.jsonl" 2>/dev/null || echo 0; }

# ==== #639 — the personal trust level: a level of 3 or lower in the main checkout's
# .claude/personal.local.json makes every team merge on this machine stop on the card, and one typed
# word answers it. The groups share nothing (each has its own $T), so they run beside the cases below;
# groups_report at the end of this file prints them.
LVF=.claude/personal.local.json
plevel() {  # plevel <json> — the main checkout's level file, ignored per clone
  printf '%s\n' "$1" > "$M/$LVF"
  grep -qxF "$LVF" "$M/.git/info/exclude" || printf '%s\n' "$LVF" >> "$M/.git/info/exclude"
}
hsay() {  # hsay <uuid> <text> <timestamp|-> — a row a person typed at the terminal (-: without a time)
  jq -nc --arg u "$1" --arg t "$2" --arg ts "$3" '{type: "user", uuid: $u, timestamp: $ts, origin: {kind: "human"},
    promptSource: "typed", message: {role: "user", content: $t}} | if $ts == "-" then del(.timestamp) else . end' >> "$SUPT"
}
# gates → the three publication gates with the pins their callers pass: GRC (exit codes), GOUT (lines)
gates() {
  GRC=""; GOUT=""
  gate land ${W:+--pin "starter=$(git -C "$W" rev-parse HEAD):$(smain)"}; GRC="$GRC$RC"; GOUT="$GOUT$OUT
"
  gi; GRC="$GRC$RC"; GOUT="$GOUT$OUT
"
  gate recheck --pr 7 --pin "project=$(ptip):$(ltip)"; GRC="$GRC$RC"; GOUT="$GOUT$OUT
"
}
every() { [ "$(grep -cF -- "$1" <<<"$GOUT")" = 3 ]; }
norm() { sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z/<at>/g; s/merge-[0-9]+/merge-N/g'; }
# wfx <name> — level 3 without a trunk policy, a docs change, its card issued and sent
wfx() { efx "$1"; plevel '{"level":3}'; case_branch docs e_docs; mp; sent merge-1; chk '[ "$RC" = 0 ]'; }
wno() {  # wno <option> — the answer was refused, nothing recorded, the full line printed
  chk '[ "$RC" != 0 ] && [ "$(nans)" = 0 ]'; chk "outhas 'type exactly: alfa merge-1 $1'"
}

grp_overlay() {
  efx p1; case_branch docs e_docs; plevel '{"level":3}'; mp
  chk '[ "$(l1)" = "MERGE-POLICY: enforce · ask" ] && has "ask — always-ask: personal level 3" && has "decision: open — card: merge-1 (unsent)"'
  chk '[ "$(jq -c .obligations "$REC")" = "[\"always-ask@project\"]" ]'
  gates; chk '[ "$GRC" = 111 ] && every "merge policy: refused — ask — always-ask (card merge-1, unanswered)"'
  plevel '{"level":0}'; gi; chk '[ "$RC" = 1 ] && outhas "always-ask"'
  fin "personal level 3: no trunk policy stops every gate on a card"

  plevel '{"level":3}'
  jput "$M/.agents/team/anchors/alfa.json" '.clone = $c' --arg c "$(cd "$CL" && pwd -P)"
  jq -n --arg m "$M" '{main_root: $m}' > "$CL/.agents/team/teamlead.json"
  git -C "$M" worktree add -q "$D/main-wt" -b wt || die "p1 worktree"
  for x in "$CL" "$D/main-wt"; do
    OUT="$(cd "$x" && HOME="$T/home" TMPDIR="$T/tmp" bash "$WRAP" --policy-mode 2>"$T/err")"; RC=$?; ERR="$(cat "$T/err")"
    chk '[ "$RC" = 0 ] && [ "$OUT" = enforce ]'
  done
  fin "personal level 3: policy mode in a team clone and a linked worktree"

  set_policy '{"mode":"observe","rules":{"zz":{"paths":["docs/**"]}}}'; mp
  chk '[ "$(l1)" = "MERGE-POLICY: enforce · ask" ] && has "ask — always-ask: personal level 3" && has "ask — zz: docs/a.md"'
  gates; chk '[ "$GRC" = 111 ] && every "ask — always-ask, zz (card "'
  fin "personal level 3: observe keeps the trunk rules and asks"

  for pol in - '{"mode":"off"}' '{"mode":"observe"}'; do
    [ "$pol" = - ] && jput "$M/.claude/project-profile.json" '.teams.note = "x"'
    set_policy "$pol"; plevel '{"level":9}'
    gates; chk '[ "$GRC" = 111 ] && every "merge policy: refused — error — personal settings: " && every personal.local.json && every repair'
  done
  fin "personal level 3: a malformed file refuses every gate"
}

grp_invalid() {
  local m r
  efx pi; case_branch docs e_docs; plevel '{"level":3}'
  for m in off observe enforce bogus; do for r in '{"gate":false}' '[]' '{"always-ask":"yes"}'; do
    set_policy "{\"mode\":\"$m\",\"rules\":$r}"
    gates; chk '[ "$GRC" = 111 ] && every "merge policy: refused — error — policy invalid: "'
  done; done
  chk 'every "mode must be off, observe or enforce"'
  jput "$M/.claude/project-profile.json" '.teams.policy.merge = null'
  git -C "$M" commit -qam null && git -C "$M" push -q origin main || die "pi null"
  gates; chk '[ "$GRC" = 111 ] && every "policy invalid: "'
  fin "personal level 3: an invalid trunk policy of any mode refuses every gate"
}

grp_same() {
  local pol lv
  efx ps; case_branch guards e_guards
  snap() {  # snap <file> — the plain step, a gate, the policy JSON and the record, times and card numbers dropped
    mp; { echo "$RC $OUT $ERR"; gi; echo "$RC $OUT $ERR"; (cd "$M" && python3 -I "$CORE" policy "$M"); cat "$REC" 2>/dev/null; } | norm > "$1"
  }
  jput "$M/.claude/project-profile.json" '.teams.note = "x"'
  for pol in - '{"mode":"off"}' '{"mode":"observe"}' '{"mode":"enforce"}'; do
    set_policy "$pol"
    rm -f "$M/$LVF" "$REC"; snap "$T/no-file"
    plevel '{"level":4}'; rm -f "$REC"; snap "$T/level-4"
    chk 'cmp "$T/no-file" "$T/level-4" && [ -s "$T/no-file" ] && ! grep -q "always.ask" "$T/no-file"'
  done
  fin "personal level 4 or no file leaves every policy mode unchanged"

  rm -f "$M/$LVF"; set_policy '{"mode":"enforce","rules":{"always-ask":true}}'
  case_branch docs e_docs; mp
  chk '[ "$(l1)" = "MERGE-POLICY: enforce · ask" ] && has "ask — always-ask: repo minimum" && [ "$(rj ".hits[0].detail")" = "repo minimum" ]'
  plevel '{"level":4}'; mp; chk 'has "ask — always-ask: repo minimum"'
  set_policy '{"mode":"enforce","rules":{"always-ask":"yes"}}'; mp
  chk 'outhas "always-ask must be true or false"'
  set_policy '{"mode":"enforce","rules":{"always-ask":false}}'; mp
  chk '[ "$(l1)" = "MERGE-POLICY: enforce · proceed" ]'
  fin "repo minimum: always-ask on the trunk asks for everyone"
}

grp_delegated() {
  efx pd; case_branch gate e_gate; plevel '{"level":3}'; mp; dlibs
  grant_nhn "delegate no-human-needed for 7d team all"; chk '[ "$DGRC" = 0 ]'
  dans "alfa merge-1 approve" "rules read"
  chk '[ "$RC" = 7 ] && outhas "lands only on the Operator" && [ "$(nans)" = 0 ]'
  fin "personal level 3: a delegated answer is refused for a gate change"
  efx pd2; case_branch docs e_docs; plevel '{"level":3}'; mp; dlibs
  grant_nhn "delegate no-human-needed for 7d team all"
  dans "alfa merge-1 approve" "rules read"
  chk '[ "$RC" = 0 ] && [ "$(rj ".answers[-1].via")" = supervisor-delegated ]'
  gi; chk '[ "$RC" = 0 ] && outhas "approved by the Supervisor (delegated m-g$GNN, merge-1, "'
  fin "personal level 3: a delegated answer is accepted for always-ask only"
}

grp_probe() {
  local refs before P
  probe() { OUT="$(cd "${1:-$M}" && HOME="$T/home" TMPDIR="$T/tmp" bash "$WRAP" --always-ask 2>"$T/err")"; RC=$?; ERR="$(cat "$T/err")"; }
  efx pp; mv "$O" "$O.away"; refs="$(git -C "$M" for-each-ref)"
  probe; chk '[ "$RC" = 0 ] && [ "$OUT" = no ]'
  plevel '{"level":3}'; probe; chk '[ "$RC" = 0 ] && [ "$OUT" = "yes — personal level 3" ]'
  plevel '{"level":4}'; probe; chk '[ "$OUT" = no ]'
  plevel '{"level":true}'; probe; chk '[ "$RC" = 0 ] && case "$OUT" in "error — personal settings: "*) true ;; *) false ;; esac'
  chk '[ "$(git -C "$M" for-each-ref)" = "$refs" ]'
  rm "$M/$LVF"; mv "$O.away" "$O"; set_policy '{"mode":"enforce","rules":{"always-ask":true}}'
  mv "$O" "$O.away"; probe; chk '[ "$OUT" = "yes — repo minimum" ]'
  mkdir -p "$T/nopy" && printf '#!/bin/sh\nexit 1\n' > "$T/nopy/python3" && chmod +x "$T/nopy/python3" || die "pp nopy"
  OUT="$(cd "$M" && PATH="$T/nopy:$PATH" bash "$WRAP" --always-ask 2>/dev/null)"; RC=$?
  chk '[ "$RC" = 0 ] && [ "$OUT" = "error — policy step failed" ]'
  OUT="$(cd "$M" && bash "$WRAP" --always-ask x 2>/dev/null)"; RC=$?; chk '[ "$RC" = 2 ]'
  efx ppl legacy; plevel '{"level":3}'; probe; chk '[ "$OUT" = "yes — personal level 3" ]'
  set_policy '{"mode":"enforce"}'; probe; chk '[ "$OUT" = "yes — personal level 3" ]'
  # A partial clone: a blob that is not there is an error, never a fetch and never the legacy layout.
  efx ppc; P="$D/partial"; mkdir -p "$D/stub"
  printf '%s\n' '#!/bin/sh' "echo \"\$*\" >> '$D/transport.log'" \
    'while [ $# -gt 0 ]; do case "$1" in -o|-p) shift 2 ;; -*) shift ;; *) break ;; esac; done' 'shift' 'exec sh -c "$*"' > "$D/stub/ssh"
  chmod +x "$D/stub/ssh"; git --git-dir="$O" config uploadpack.allowFilter true
  git clone -q -c core.sshCommand="$D/stub/ssh" --filter=blob:none --no-checkout "ssh://stub.example.invalid$O" "$P" 2>/dev/null || die "partial clone"
  mkdir -p "$P/.claude"; printf '{"level":3}\n' > "$P/$LVF"; printf '%s\n' "$LVF" >> "$P/.git/info/exclude"
  before="$(cat "$D/transport.log")"; chk '[ -n "$before" ]'
  probe "$P"; chk '[ "$RC" = 0 ] && case "$OUT" in "error — "*) true ;; *) false ;; esac && [ "$(cat "$D/transport.log")" = "$before" ]'
  for x in CLAUDE.md .claude/lib/branch-model.sh; do git -C "$P" cat-file -p "origin/main:$x" >/dev/null || die "blob $x"; done
  before="$(cat "$D/transport.log")"
  probe "$P"; chk 'case "$OUT" in "error — "*) true ;; *) false ;; esac && [ "$(cat "$D/transport.log")" = "$before" ]'
  git -C "$P" cat-file -p origin/main:.claude/project-profile.json >/dev/null || die "blob profile"
  before="$(cat "$D/transport.log")"
  probe "$P"; chk '[ "$OUT" = "yes — personal level 3" ] && [ "$(cat "$D/transport.log")" = "$before" ]'
  fin "always-ask probe answers yes, no and error"
}

grp_word() {
  wfx w1; hsay w1 merge 2099-01-01T00:00:00Z; ans merge
  chk '[ "$RC" = 0 ] && [ "$(rj ".answers[0].answer")" = approve ] && [ "$(rj ".answers[0].words")" = merge ] && [ "$(rj ".answers[0].uuid")" = w1 ]'
  gates; chk '[ "$GRC" = 000 ] && every "merge policy: approved by the Operator (merge-1, "'
  fin "one word: merge approves the sent card and every gate passes"

  efx w2; plevel '{"level":3}'; case_branch docs e_docs; ans merge; chk '[ "$RC" = 4 ]'
  mp; hsay w0 merge 2099-01-01T00:00:00Z; ans merge; wno approve
  : > "$SUPT"; sent merge-1; hsay w1 merge 2020-01-01T00:00:00Z; ans merge; wno approve
  hsay w2 merge 2099-01-01T00:00:00Z; jput "$REC" '.cards[0].sent_at = "2099-01-01T00:00:00Z"'; ans merge; wno approve
  fin "one word: typed before the card was sent is refused"

  wfx w3; hsay w1 merge 2099-01-01T00:00:00Z; hsay w2 "and what about the docs" 2099-01-01T00:01:00Z
  ans merge; wno approve; ans hold; wno hold
  fin "one word: not the newest typed message is refused"

  wfx w5; ans merge; wno approve
  say s1 merge; ans merge; wno approve
  hsay m1 "[peer] merge" 2099-01-01T00:00:00Z; ans merge; wno approve
  jq -nc '{type: "user", uuid: "q1", timestamp: "2099-01-01T00:00:00Z", origin: {kind: "human"}, promptSource: "typed",
    isSidechain: true, message: {role: "user", content: "merge"}}' >> "$SUPT"; ans merge; wno approve
  fin "one word: a row no person typed is refused"

  efx w6; set_policy '{"mode":"enforce"}'; case_branch guards e_guards; mp; sent merge-1
  hsay w1 merge 2099-01-01T00:00:00Z; ans merge; chk '[ "$RC" = 7 ]'; wno approve
  hsay w2 "alfa merge-1 approve" 2099-01-01T00:01:00Z; ans "alfa merge-1 approve"; chk '[ "$RC" = 0 ]'
  fin "one word: a card without always-ask is refused"

  wfx w8; hsay h1 Hold 2099-01-01T00:00:00Z; ans hold; chk '[ "$RC" = 0 ] && [ "$(rj .decision)" = held ]'
  gi; chk '[ "$RC" = 1 ] && outhas "held by the Operator"'
  hsay h2 merge 2099-01-01T00:01:00Z; ans MERGE; chk '[ "$RC" = 0 ] && [ "$(rj .decision)" = approved ]'
  gi; chk '[ "$RC" = 0 ]'
  fin "one word: hold and then merge on the same card approves"
}

grp_wait() {
  local t=2099-01-01T00:00:00Z L v
  wfx w4; L="$M/.agents/team/merge-policy"; hsay w1 merge "$t"; cp "$REC" "$T/rec.keep"
  # beta <answers json> [extra cards json] [anchor filter] — another team's run with a card sent in 2098
  beta() {
    jq -n --argjson a "$1" --argjson c "${2:-[]}" '{schema: 2, team: "beta", run: "beta-1", answers: $a,
      cards: ([{id: "merge-1", issued_at: "2098-01-01T00:00:00Z", sent_at: "2098-01-01T00:00:05Z"}] + $c)}' > "$L/beta-beta-1.json"
    jq -n '{team: "beta", run: "beta-1", written_at: "2098-01-01T00:00:00Z", launched_at: "2098-01-01T00:00:00Z"}' > "$M/.agents/team/anchors/beta.json"
    [ -z "${3:-}" ] || jput "$M/.agents/team/anchors/beta.json" "$3"
  }
  op() { printf '{"card":"merge-1","answer":"%s","typed_at":"%s","via":"%s","uuid":"b"}' "$1" "$2" "${3:-supervisor-window}"; }
  waits() { ans merge; wno approve; chk 'outhas beta'; }
  beta '[]'; waits
  beta "[$(op approve 2099-06-01T00:00:00Z)]"; waits
  beta "[$(op approve "$t")]"; waits
  beta "[$(op approve 2098-02-01T00:00:00Z),$(op hold 2098-03-01T00:00:00Z)]"; waits
  beta "[$(op approve 2098-02-01T00:00:00Z supervisor-delegated)]"; waits
  beta '[]' "[{\"id\":\"merge-2\",\"issued_at\":\"$t\",\"sent_at\":null}]"; waits
  beta '[]' '[]' 'del(.run, .launched_at) | .written_at = "2099-02-01T00:00:00Z"'; waits
  beta '[]' '[]' '.run = "beta-2" | .launched_at = "2099-02-01T00:00:00Z"'; waits
  beta '[]'; printf 'not json\n' > "$L/beta-beta-1.json"; ans merge; wno approve; chk 'outhas beta-beta-1.json'
  # … and what does not wait: answered or replaced before the word, relaunched before it, no team left
  clears() { ans merge; chk '[ "$RC" = 0 ] && [ "$(nans)" = 1 ]'; cp "$T/rec.keep" "$REC"; }
  beta "[$(op approve 2098-02-01T00:00:00Z)]"; clears
  beta "[$(op close 2098-02-01T00:00:00Z)]"; clears
  beta '[]' '[{"id":"merge-2","issued_at":"2098-02-01T00:00:00Z","sent_at":null}]'; clears
  beta '[]' '[]' '.run = "beta-2" | .launched_at = "2098-06-01T00:00:00Z"'; clears
  beta '[]'; rm "$M/.agents/team/anchors/beta.json"; clears
  fin "one word: typed while another sent card waited is refused"

  beta '[{"card":"merge-1","answer":"approve","typed_at":"2098-02-01T00:00:00Z","via":"supervisor-window","uuid":"w1"}]'
  ans merge; wno approve; chk 'outhas "already answered another card"'
  fin "one word: a message that answered another team is refused"
}

grp_later() {
  local late full
  wfx wl
  for full in "alfa merge-1 " ""; do
    for late in 2099-01-01T00:01:00Z - 2020-01-01T00:00:00Z; do
      : > "$SUPT"; v="${full:+approve}"; v="$full${v:-merge}"
      hsay a1 "$v" 2099-01-01T00:00:00Z; hsay a2 "${full}hold" "$late"
      ans "$v"; wno approve
    done
  done
  : > "$SUPT"; hsay a1 "alfa merge-1 approve" 2099-01-01T00:00:00Z; hsay a2 hold 2099-01-01T00:01:00Z
  ans "alfa merge-1 approve"; wno approve
  hsay a3 "alfa merge-1 approve" 2099-01-01T00:02:00Z; ans "alfa merge-1 approve"; chk '[ "$RC" = 0 ] && [ "$(nans)" = 1 ]'
  fin "always-ask: a later hold beats an earlier approve in the full form"
}

grp_landing() {
  local not="merge policy: refused — starter half not landed — run team-starter-land.sh alfa, then retry"
  lfx() { efx "$1"; starter; }
  word() { mp; sent "$(card_id)"; hsay "$1" merge 2099-01-01T00:00:00Z; ans merge; chk '[ "$RC" = 0 ]'; }
  waitland() { gates; chk '[ "$GRC" = 011 ] && [ "$(grep -cxF -- "$not" <<<"$GOUT")" = 2 ]'; }
  lfx wa; plevel '{"level":3}'; case_branch docs e_docs; printf 'n\n' > "$W/n.md"; wcommit n
  word w1; waitland
  land; chk '[ "$RC" = 0 ] && [ -f "$(RCPT)" ]'
  gi; chk '[ "$RC" = 0 ] && [ "$(card_id)" = merge-1 ]'
  gate recheck --pr 7 --pin "project=$(ptip):$(ltip)"; chk '[ "$RC" = 0 ] && [ "$(rj ".cards | length")" = 1 ]'
  lfx wb; plevel '{"level":3}'; case_branch docs e_docs; printf 'n\n' > "$W/n.md"; wcommit n; word w1
  printf '#!/bin/sh\necho "remote: refused" >&2\nexit 1\n' > "$SO/hooks/pre-receive" && chmod +x "$SO/hooks/pre-receive" || die "wb hook"
  land; chk '[ "$RC" = 4 ] && [ ! -e "$(RCPT)" ]'
  gi; chk '[ "$RC" = 1 ] && [ "$OUT" = "$not" ]'
  lfx wc; plevel '{"level":3}'; case_branch docs e_docs; word w1; waitland
  land; chk '[ "$RC" = 0 ] && [ -f "$(RCPT)" ]'
  gi; chk '[ "$RC" = 0 ] && [ "$(card_id)" = merge-1 ]'
  lfx wd; set_policy '{"mode":"enforce"}'; case_branch docs e_docs; whook; mp; approve s1
  gi; chk '[ "$RC" = 0 ]'
  fin "always-ask: integrate and recheck wait for the starter landing"
}

GROUPS_639="overlay invalid same delegated probe word wait later landing"
GTOP="$T"
for g in $GROUPS_639; do
  ( T="$GTOP/g-$g"; mkdir -p "$T/home" "$T/tmp"; n=0; fail=0; W=""; "grp_$g"; echo "END $g $n $fail" ) > "$GTOP/g-$g.log" 2>&1 &
done
# groups_report — waits for the groups, prints them and adds their counts; one that stopped early fails
groups_report() {
  local g e
  wait
  for g in $GROUPS_639; do
    grep -v '^END ' "$GTOP/g-$g.log"
    e="$(sed -n "s/^END $g //p" "$GTOP/g-$g.log")"
    if [ -n "$e" ]; then n=$((n + ${e% *})); [ "${e#* }" = 0 ] || fail=1
    else echo "FAIL [group $g stopped early]"; fail=1; fi
  done
}

efx d1; set_policy '{"mode":"enforce"}'; case_branch ci e_ci; mp
chk 'has "decision: open — card: merge-1 (unsent)"'
dlibs; grant_nhn "delegate no-human-needed for 7d team all"; chk '[ "$DGRC" = 0 ]'
dans "alfa merge-1 approve" "rules read, the change is CI only"
chk '[ "$RC" = 0 ] && [ "$(rj ".answers[-1].via")" = supervisor-delegated ] && [ "$(rj ".answers[-1].mandate")" = "m-g$GNN" ] && [ "$(rj ".answers[-1].uuid")" = "dc$DCN" ]'
gi
chk '[ "$RC" = 0 ] && case "$OUT" in "merge policy: approved by the Supervisor (delegated m-g$GNN, merge-1, "*) true ;; *) false ;; esac'
chk '[ "$(lrows merge-1)" = 1 ] && jq -se ".[] | select(.ref == \"merge-1\") | .chosen == \"approve\" and .options == \"approve|close|hold\" and .tier == \"merge-policy — ci\"" "$M/.agents/team/delegated/alfa-$RUN.ledger.jsonl" >/dev/null'
fin "#578 delegated approve passes gate"
chk '[ "$(rj ".answers | length")" = 1 ] && [ "$(rj ".answers[0].via")" = supervisor-delegated ] && [ "$(rj .decision)" = approved ]'
say rv1 "revoke delegation" 2099-01-02T00:00:00Z
gi
chk '[ "$RC" = 1 ] && outhas "unanswered" && [ "$(rj ".answers[0].via")" = supervisor-delegated ] && [ "$(rj .decision)" = open ]'
OUT="$(cd "$M" && HOME="$T/home" TMPDIR="$T/tmp" bash "$SRC/.claude/lib/team-card.sh" merge-policy alfa 2>&1)"; RC=$?
chk '[ "$RC" = 0 ]'
approve uop; chk '[ "$RC" = 0 ]'
gi
chk '[ "$RC" = 0 ] && case "$OUT" in "merge policy: approved by the Operator (merge-1,"*) true ;; *) false ;; esac'
fin "#578 revoke reopens card"

efx d2; set_policy '{"mode":"enforce"}'; case_branch ci e_ci; mp; dlibs
grant_nhn "delegate everything for 7d team all"
dans "alfa merge-1 approve" "rules read"; chk '[ "$RC" = 7 ] && [ "$(nans)" = 0 ]'
grant_nhn "delegate no-human-needed for 7d team all"
DNOCALL=1 dans "alfa merge-1 approve" "rules read"; chk '[ "$RC" = 7 ] && [ "$(nans)" = 0 ]'
# The core reads the call itself: an evaluator input whose answer differs from the call refuses.
sed '/^trap .rm -rf "\$W". EXIT$/d' "$M/.claude/lib/team-merge-policy.sh" > "$M/.claude/lib/mp-keep.sh" || die "keep wrapper"
mkdir -p "$T/keep"
dcall "bash .claude/lib/team-merge-policy.sh alfa answer --delegated --mandate m-g$GNN --text \"alfa merge-1 approve\" --why \"rules read\""
OUT="$(cd "$M" && env TEAM_SESSION_ROLE=Supervisor CLAUDE_CODE_SESSION_ID=sup-1 TEAM_DELEGATE_WAIT_SECS=0 HOME="$T/home" TMPDIR="$T/keep" \
  bash "$M/.claude/lib/mp-keep.sh" alfa answer --delegated --mandate "m-g$GNN" --text "alfa merge-1 approve" --why "rules read" 2>&1)"; RC=$?
chk '[ "$RC" = 0 ] && [ "$(nans)" = 1 ] && [ "$(lrows merge-1)" = 1 ]'
KIN="$(find "$T/keep" -name in.json | tail -n 1)"
jq '.answer.option = "hold" | .answer.text = "alfa merge-1 hold"' "$KIN" > "$T/in-hold.json" || die "in-hold"
OUT="$(cd "$M" && env CLAUDE_CODE_SESSION_ID=sup-1 HOME="$T/home" TMPDIR="$T/tmp" python3 -I "$CORE" evaluate "$T/in-hold.json" "$REC" 2>&1)"; RC=$?
chk '[ "$RC" = 7 ] && [ "$(nans)" = 1 ] && [ "$(rj ".answers[-1].answer")" = approve ] && [ "$(lrows merge-1)" = 1 ]'
approve uo2; chk '[ "$RC" = 0 ]'
dans "alfa merge-1 hold" "a second look first"; chk '[ "$RC" = 0 ] && [ "$(rj ".answers[-1].answer")" = hold ]'
gi; chk '[ "$RC" = 1 ] && outhas "held by the Supervisor (delegated m-g$GNN)"'
cp "$SUPT" "$T/supt.keep"; printf '%s' '{"type": "user", "uuid": "cut"' >> "$SUPT"
gi; chk '[ "$RC" = 1 ] && outhas "delegated answer of merge-1 cannot be verified now"'
cp "$T/supt.keep" "$SUPT"
dans "alfa merge-1 approve" "the review is done"; chk '[ "$RC" = 0 ]'
gi; chk '[ "$RC" = 0 ] && outhas "approved by the Supervisor (delegated m-g$GNN, merge-1, "'
chk '[ "$(lrows merge-1)" = 3 ]'
efx d3; set_policy '{"mode":"enforce"}'; case_branch settings e_settings; mp; dlibs
grant_nhn "delegate no-human-needed for 7d team all"
dans "alfa merge-1 approve" "rules read"
chk '[ "$RC" = 7 ] && outhas "lands only on the Operator" && [ "$(nans)" = 0 ]'
fin "#578 delegated answer refusals"

# The Operator's own hold is a decision taken: a delegated answer after it is refused, nothing recorded.
efx d4; set_policy '{"mode":"enforce"}'; case_branch ci e_ci; mp; dlibs
grant_nhn "delegate no-human-needed for 7d team all"
say oh1 "alfa merge-1 hold"; ans "alfa merge-1 hold"; chk '[ "$RC" = 0 ]'
dans "alfa merge-1 approve" "rules read"
chk '[ "$RC" = 7 ] && outhas "record it not-done" && [ "$(nans)" = 1 ] && [ "$(rj ".answers[-1].answer")" = hold ]'
gi; chk '[ "$RC" = 1 ] && outhas "held by the Operator"'
approve uo4; chk '[ "$RC" = 0 ]'
dans "alfa merge-1 hold" "a second look first"; chk '[ "$RC" = 0 ] && [ "$(rj ".answers[-1].via")" = supervisor-delegated ]'
fin "#578 delegated answer after the Operator's hold is refused"

# A delegated hold or close that stops counting hands the card back to the Operator: the earlier
# Operator approve does not pass, after a failed coverage read or a revoke.
efx d5; set_policy '{"mode":"enforce"}'; case_branch ci e_ci; mp; dlibs
grant_nhn "delegate no-human-needed for 7d team all"
approve uo5; chk '[ "$RC" = 0 ]'
dans "alfa merge-1 hold" "a second look first"; chk '[ "$RC" = 0 ]'
gi; chk '[ "$RC" = 1 ] && outhas "held by the Supervisor (delegated m-g$GNN)"'
cp "$M/.claude/lib/team-mandate.sh" "$T/mandate.keep" && printf 'return 1\n' > "$M/.claude/lib/team-mandate.sh" || die "break mandate lib"
gi; chk '[ "$RC" = 1 ] && outhas "delegated answer of merge-1 cannot be verified now"'
cp "$T/mandate.keep" "$M/.claude/lib/team-mandate.sh" || die "restore mandate lib"
say rv5 "revoke delegation" 2099-01-02T00:00:00Z
gi; chk '[ "$RC" = 1 ] && outhas "unanswered" && [ "$(rj .decision)" = open ]'
grant_nhn "delegate no-human-needed for 7d team all" 2099-01-03T00:00:00Z
approve uo6; chk '[ "$RC" = 0 ]'
dans "alfa merge-1 close" "the run is not wanted"; chk '[ "$RC" = 0 ] && [ "$(rj .decision)" = closed ]'
say rv6 "revoke delegation" 2099-01-04T00:00:00Z
gi; chk '[ "$RC" = 1 ] && outhas "unanswered" && [ "$(rj .decision)" = open ]'
fin "#578 a lapsed delegated hold or close does not pass the earlier approve"

# 7 — one card per revision; sent is recorded and survives a restart
efx e7; set_policy '{"mode":"enforce"}'; case_branch guards e_guards
mp; C7="$(card_id)"; mp
chk '[ "$(card_id)" = "$C7" ] && [ "$C7" = merge-1 ] && has "decision: open — card: merge-1 (unsent)"'
sent merge-1; chk '[ "$RC" = 0 ]'
mp; chk 'printf "%s\n" "$OUT" | grep -Eq "^decision: open — card: merge-1 \(sent [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z\)$"'
sent merge-1; chk '[ "$RC" = 0 ]'
tpush doc1 t_doc; mp
chk '[ "$(card_id)" = merge-2 ] && has "decision: open — card: merge-2 (unsent)"'
chk '[ -f "$M/.agents/team/merge-policy/alfa.seq" ]'
fin "enforce: same binding reuses the card, a change issues a new id; sent survives a restart"

# 8 — hits on both halves: the landing keeps the card; a partial landing asks the project half only
efx e8; starter; set_policy '{"mode":"enforce"}'
case_branch guards e_guards; whook
mp; approve s1
chk '[ "$RC" = 0 ] && [ "$(jq -c .obligations "$REC")" = "[\"guards@project\",\"guards@starter\"]" ]'
land; chk '[ "$RC" = 0 ] && [ -f "$(RCPT)" ]'
gi; chk '[ "$RC" = 0 ] && [ "$(card_id)" = merge-1 ]'
efx e8b; starter; set_policy '{"mode":"enforce"}'
case_branch guards e_guards; whook
mp; approve s1; land
chk '[ "$RC" = 0 ] && [ -f "$(RCPT)" ]'
cp "$(RCPT)" "$T/rcpt.keep"; SLAND="$(smain)"
tpush doc1 t_doc
gi
chk '[ "$RC" = 1 ] && outhas "starter published, project pending" && [ "$(card_id)" = merge-2 ]'
chk '[ "$(jq -r ".cards[-1].obligations | all(endswith(\"@project\"))" "$REC")" = true ]'
mp; chk 'has "starter: published (landing receipt) — project pending"'
approve s2; chk '[ "$RC" = 0 ]'
gi; chk '[ "$RC" = 0 ]'
chk 'cmp -s "$T/rcpt.keep" "$(RCPT)" && [ "$(smain)" = "$SLAND" ]'
fin "enforce: partial landing asks the project half only"

# 9, 10 — the lander refuses an unanswered ask and lands an approved revision (also a renamed worktree)
efx e9; starter; set_policy '{"mode":"enforce"}'; case_branch docs e_docs; whook
SM0="$(smain)"
land
chk '[ "$RC" = 3 ] && outhas "merge policy: refused" && [ "$(smain)" = "$SM0" ] && [ -d "$W" ]'
fin "enforce: lander refuses an unanswered ask, nothing merged"
approve s1; chk '[ "$RC" = 0 ]'
land
chk '[ "$RC" = 0 ] && outhas "landed:" && [ -f "$(RCPT)" ]'
efx e10; starter; set_policy '{"mode":"enforce"}'; case_branch docs e_docs
git -C "$ST" worktree move "$W" "$D/wt-other" || die "e10 move"; W="$D/wt-other"; whook
land --worktree "$W"; chk '[ "$RC" = 3 ] && outhas "merge policy: refused"'
approve s1; chk '[ "$RC" = 0 ]'
land --worktree "$W"; chk '[ "$RC" = 0 ] && outhas "landed:"'
fin "enforce: lander lands an approved revision"

# 11 — a merge tree that differs from the evaluated one is never pushed (a merge driver of the checkout)
efx e11; starter; set_policy '{"mode":"enforce"}'; case_branch docs e_docs
printf '1\n2\n3\n4\n5\n' > "$ST/s.txt"; printf 's.txt merge=weird\n' > "$ST/.gitattributes"
git -C "$ST" add -A && git -C "$ST" commit -qm attr && git -C "$ST" push -q origin main || die "e11 attr"
git -C "$W" merge -q --ff-only main || die "e11 ff"
printf 'one\n2\n3\n4\n5\n' > "$W/s.txt"; whook
printf '1\n2\n3\n4\nfive\n' > "$ST/s.txt"; git -C "$ST" commit -qam five && git -C "$ST" push -q origin main || die "e11 main"
git -C "$ST" config merge.weird.driver 'printf custom > %A'
SM0="$(smain)"
mp; approve s1
land
chk '[ "$RC" = 4 ] && outhas "not pushed" && [ "$(smain)" = "$SM0" ]'
fin "enforce: lander does not push a merge tree that differs from the evaluated one"

# 12 — a conflict stops before the merge; the hand-resolved merge passes only through the gate
efx e12; starter; set_policy '{"mode":"enforce"}'; case_branch docs e_docs
printf 'wt\n' > "$W/s.txt"; wcommit wt
printf 'main\n' > "$ST/s.txt"; git -C "$ST" commit -qam main && git -C "$ST" push -q origin main || die "e12 main"
SM0="$(smain)"
land
chk '[ "$RC" = 3 ] && outhas "blocked — merge conflict (starter)" && [ "$(smain)" = "$SM0" ] && [ "$(git -C "$ST" rev-parse main)" = "$SM0" ]'
# Nothing was merged, so the refusal itself names the way: merge by hand, then rerun with --resolved.
chk 'outhas "resolve by hand: git -C $ST merge --no-ff" && outhas "--resolved <the merge commit>"'
chk 'lacks "push origin"'
git -C "$ST" merge -q --no-ff -m land feat/x >/dev/null 2>&1
printf 'resolved\n' > "$ST/s.txt"; printf 'exit 2\n' >> "$ST/.claude/hooks/guard-push.sh"
git -C "$ST" add -A && git -C "$ST" commit -q --no-edit || die "e12 resolve"
MM="$(git -C "$ST" rev-parse HEAD)"
gate land --starter-merge "$MM"
chk '[ "$RC" = 1 ] && outhas "guards" && outhas "(card merge-1, unanswered)"'
approve s1; chk '[ "$RC" = 0 ]'
gate land --starter-merge "$MM"
chk '[ "$RC" = 0 ] && case "$OUT" in "merge policy: approved by the Operator (merge-1,"*) true ;; *) false ;; esac'
# The lander's --resolved mode refuses this merge: guard-push.sh is outside the conflicted s.txt.
land --resolved "$MM"
chk '[ "$RC" = 3 ] && outhas "only conflicted paths" && [ "$(smain)" != "$MM" ]'
# Without --starter-base the merge's first parent must still be the starter's origin/main.
spush so12
gate land --starter-merge "$MM"
chk '[ "$RC" = 1 ] && outhas "moved — starter"'
fin "enforce: recovery gate evaluates a hand-resolved merge"

# 12b — --resolved lands a hand-resolved conflict in the guards file once the Operator approved it
# lrec [land args…] → land; a review due is recorded once (the printed command) and the land rerun.
lrec() {
  local cmd rout
  land "$@"
  outhas "review due" || return 0
  cmd="$(sed -n 's/^  bash \.claude\/lib\/team-overlap\.sh record //p' <<<"$OUT" | sed 's/ --by <who>.*$//')"
  rout="$(cd "$M" && eval "HOME=\"\$T/home\" TMPDIR=\"\$T/tmp\" bash \"\$SRC/.claude/lib/team-overlap.sh\" record $cmd --by op --note \"read both\"" 2>&1)" \
    || { G=0; echo "  check failed: record: $rout"; }
  land "$@"
}
efx e12b; starter; set_policy '{"mode":"enforce"}'; case_branch docs e_docs
jput "$M/.claude/project-profile.json" '.teams.pr_provider = "github" | .teams.github = {repo: "acme/widgets"}'
git -C "$M" add -A && git -C "$M" commit -qm github && git -C "$M" push -q origin main || die "e12b github"
whook
printf 'exit 3\n' >> "$ST/.claude/hooks/guard-push.sh"; git -C "$ST" commit -qam three && git -C "$ST" push -q origin main \
  || die "e12b main"
SM0="$(smain)"
lrec
chk '[ "$RC" = 3 ] && outhas "merge conflict (starter)" && [ "$(smain)" = "$SM0" ]'
git -C "$ST" merge -q --no-ff -m land feat/x >/dev/null 2>&1
printf '#!/bin/bash\nexit 0\nexit 1\nexit 3\n' > "$ST/.claude/hooks/guard-push.sh"
git -C "$ST" add -A && git -C "$ST" commit -q --no-edit || die "e12b resolve"
MM="$(git -C "$ST" rev-parse HEAD)"
lrec --resolved "$MM"
chk '[ "$RC" = 3 ] && outhas "merge policy: refused" && outhas "(card merge-1, unanswered)" && [ "$(smain)" = "$SM0" ] && [ ! -e "$(RCPT)" ]'
approve s1; chk '[ "$RC" = 0 ]'
land --resolved "$MM"
chk '[ "$RC" = 0 ] && outhas "landed:" && [ "$(smain)" = "$MM" ]'
fin "enforce: --resolved lands a hand-resolved merge after the Operator's approve"

# 13 — the gate's policy read: an unverifiable trunk refuses; the legacy layout reads the default branch
efx e13; set_policy '{"mode":"enforce"}'; case_branch guards e_guards
git -C "$M" checkout -q -b side && printf 'side\n' > "$M/side.txt" && git -C "$M" add side.txt \
  && git -C "$M" commit -qm side && git -C "$M" update-ref refs/remotes/origin/main side \
  && git -C "$M" checkout -q main || die "e13 side"
gi
chk '[ "$RC" = 1 ] && case "$OUT" in "merge policy: refused — error — trunk unreadable"*) true ;; *) false ;; esac'
efx e13l legacy; set_policy '{"mode":"enforce"}'; case_branch guards e_guards
gi
chk '[ "$RC" = 1 ] && case "$OUT" in "merge policy: refused — ask — "*) true ;; *) false ;; esac'
approve s1; chk '[ "$RC" = 0 ]'
gi; chk '[ "$RC" = 0 ]'
efx e13n legacy; case_branch guards e_guards
gi
chk '[ "$RC" = 0 ] && [ -z "$OUT" ] && [ -z "$ERR" ]'
fin "enforce gate: unverifiable trunk refuses, legacy layout reads the default branch"

# 14 — absent, off and observe: the gate is silent; observe keeps #452's output
efx e14; case_branch guards e_guards
gi; chk '[ "$RC" = 0 ] && [ -z "$OUT" ] && [ -z "$ERR" ]'
for pol in '{"mode":"off"}' '{"mode":"observe"}'; do
  set_policy "$pol"; gi
  chk '[ "$RC" = 0 ] && [ -z "$OUT" ] && [ -z "$ERR" ]'
done
mp
chk '[ "$(l1)" = "MERGE-POLICY: observe · ask" ] && lacks "decision:"'
fin "enforce gate: absent, off and observe policies are silent"

# 15 — run-mode reads the mode the runner launched with (the anchor), never the clone's team.json
efx e15; set_policy '{"mode":"enforce","rules":{"run-mode":{"modes":["cli"]}}}'; case_branch docs e_docs
jput "$M/.agents/team/anchors/alfa.json" '.mode = "cli"'; mp
chk '[ "$(l1)" = "MERGE-POLICY: enforce · blocked — run mode unbound" ]'
jput "$M/.agents/team/anchors/alfa.json" 'del(.mode)'; mp
chk '[ "$(l1)" = "MERGE-POLICY: enforce · blocked — run mode unbound" ]'
set_mode cli; jput "$M/.agents/team/anchors/alfa.json" '.mode = "cli"'; mp
chk '[ "$(l1)" = "MERGE-POLICY: enforce · ask" ] && has "ask — run-mode: mode cli"'
fin "enforce gate: run-mode reads the anchor's mode"

# 16 — the files that recognise an Operator answer are inside the gate rule
efx e16; set_policy '{"mode":"observe","rules":{"guards":false}}'
e_ap() { printf 'more\n' >> "$APF"; }
i=0
for APF in .claude/lib/team-evidence.sh .claude/lib/team-mandate.sh .claude/lib/team-lead-lib.sh \
  .claude/lib/team-profile.sh .claude/claude-profile .claude/commands/pr-merge.md; do
  i=$((i + 1)); case_branch "ap$i" e_ap; mp
  chk '[ "$(nask)" = 1 ] && has "ask — gate: $APF"'
done
fin "enforce gate: answer-path files hit the gate rule"

# 17 — identity and pins
efx e17; set_policy '{"mode":"enforce"}'; case_branch docs e_docs
gate integrate --pin "project=0000000000000000000000000000000000000000:$(ltip)"
chk '[ "$RC" = 1 ] && outhas "moved — project"'
GRUN=other-run; gi; GRUN=""
chk '[ "$RC" = 1 ] && outhas "identity — run"'
gi --pr 99
chk '[ "$RC" = 1 ] && outhas "identity — pr"'
gate land --pin "starter=aaaa:bbbb"
chk '[ "$RC" = 1 ] && outhas "not evaluated — starter"'
gi; chk '[ "$RC" = 0 ] && case "$OUT" in "merge policy: proceed · project-tree "*" · starter-tree -") true ;; *) false ;; esac'
fin "enforce gate: identity and pin mismatch refuse"

# 18 — a moved starter target alone expires the approve
efx e18; starter; set_policy '{"mode":"enforce"}'; case_branch docs e_docs; whook
mp; C18="$(card_id)"; approve s1
gate land --pin "starter=$(git -C "$W" rev-parse HEAD):$(smain)"; chk '[ "$RC" = 0 ]'
spush so18
gate land --pin "starter=$(git -C "$W" rev-parse HEAD):$(smain)"
chk '[ "$RC" = 1 ] && [ "$(card_id)" != "$C18" ]'
fin "enforce gate: a moved starter target alone expires the approve"

# 19 — a changed policy digest alone expires the approve (the team's line is not the trunk)
efx e19; set_policy '{"mode":"enforce"}'
git -C "$M" push -q origin main:refs/heads/rel || die "e19 rel"
jput "$CL/.agents/team/team.json" '.line = "rel"'; jput "$M/.agents/team/anchors/alfa.json" '.line = "rel"'
case_branch guards e_guards
mp; approve s1; gi; chk '[ "$RC" = 0 ]'
TGT19="$(rj .binding.project.target)"
set_policy '{"mode":"enforce","rules":{"zz":{"paths":["nothing/**"]}}}'
gi
chk '[ "$RC" = 1 ] && [ "$(card_id)" = merge-2 ] && [ "$(rj .binding.project.target)" = "$TGT19" ]'
fin "enforce gate: a changed digest alone expires the approve"

# 20 — a new run gets a new card id; a reply to the old run's card is refused
efx e20; set_policy '{"mode":"enforce"}'; case_branch guards e_guards
mp; approve s1
RUNB=alfa-20261202-000002
mkdir -p "$CL/.agents/team/runs/$RUNB" && cp "$CL/.agents/team/runs/$RUN/"* "$CL/.agents/team/runs/$RUNB/" || die "e20 run"
echo "$RUNB" > "$CL/.agents/team/run"; jput "$M/.agents/team/anchors/alfa.json" '.run = $r' --arg r "$RUNB"
RECA="$REC"; REC="$M/.agents/team/merge-policy/alfa-$RUNB.json"
mp; chk '[ "$(card_id)" = merge-2 ]'
say s2 "alfa merge-1 approve"; ans "alfa merge-1 approve"
chk '[ "$RC" = 4 ]'
REC="$RECA"
fin "enforce gate: a new run gets a new card id and the old reply is refused"

# 21 — close on an expired card is refused; no enforce policy, no answer
efx e21; set_policy '{"mode":"enforce"}'; case_branch guards e_guards; mp; C21="$(card_id)"
tpush doc1 t_doc
say c1 "alfa $C21 close"; ans "alfa $C21 close"
chk '[ "$RC" = 4 ] && [ "$(nans)" = 0 ]'
# A policy change that leaves the revision asking nothing retires the current card: a late close is refused.
mp; C21b="$(card_id)"; chk '[ "$C21b" != "$C21" ]'
set_policy '{"mode":"enforce","rules":{"guards":false}}'
say c3 "alfa $C21b close"; ans "alfa $C21b close"
chk '[ "$RC" = 4 ] && [ "$(nans)" = 0 ]'
mp; chk 'has "decision: none"'
set_policy '{"mode":"observe"}'
say c2 "alfa $C21 close"; ans "alfa $C21 close"
chk '[ "$RC" = 3 ]'
fin "enforce gate: close on an expired card is refused"

# 22 — hits on both halves: a clean landing, then the integrator with the same card (also size)
efx e22; starter; set_policy '{"mode":"enforce"}'; case_branch guards e_guards; whook
mp; approve s1; C22="$(card_id)"
land; chk '[ "$RC" = 0 ]'
gi; chk '[ "$RC" = 0 ] && [ "$(card_id)" = "$C22" ] && [ "$(nans)" = 1 ]'
efx e22s; starter; set_policy '{"mode":"enforce","rules":{"size":{"max_changed_lines":10}}}'
e_big22() { e_guards && seq 1 30 > docs/b.md; }
case_branch big e_big22; seq 1 30 > "$W/w.md"; whook
mp; chk 'jq -e ".obligations | index(\"size@both\")" "$REC" >/dev/null'
approve s1; C22="$(card_id)"; land; chk '[ "$RC" = 0 ]'
gi
chk '[ "$RC" = 0 ] && [ "$(card_id)" = "$C22" ] && jq -e ".obligations | index(\"size@project\")" "$REC" >/dev/null'
fin "enforce gate: hits on both halves pass the integrator after a clean landing with the same card"

# 23 — a refused starter push: the rebuilt merge is gated against origin, pushed by sha, then integrated
efx e23; starter; set_policy '{"mode":"enforce"}'; case_branch docs e_docs; whook
mp; approve s1
printf '#!/bin/sh\n[ ! -e "%s" ] || exit 0\n: > "%s"\necho "remote: refused once" >&2\nexit 1\n' "$D/refused" "$D/refused" \
  > "$SO/hooks/pre-receive" && chmod +x "$SO/hooks/pre-receive" || die "e23 hook"
land; chk '[ "$RC" = 4 ]'
spush so23
git -C "$ST" pull -q --no-rebase --no-edit origin main >/dev/null 2>&1 || die "e23 pull"
M2="$(git -C "$ST" rev-parse HEAD)"; OM2="$(smain)"
gate land --starter-merge "$M2" --starter-base "$(git -C "$SO" rev-parse main^)"
chk '[ "$RC" = 1 ] && outhas "moved — starter"'
gate land --starter-merge "$M2" --starter-base "$OM2"
chk '[ "$RC" = 1 ] && outhas "(card merge-2, unanswered)"'
approve s2; chk '[ "$RC" = 0 ]'
gate land --starter-merge "$M2" --starter-base "$OM2"; chk '[ "$RC" = 0 ]'
# The recovery text asks for shas; the short form `git log --oneline` shows is the same commit.
gate land --starter-merge "${M2:0:12}" --starter-base "${OM2:0:12}"; chk '[ "$RC" = 0 ]'
git -C "$ST" push -q origin "$M2:refs/heads/main" || die "e23 push"
land; chk '[ "$RC" = 0 ] && [ -f "$(RCPT)" ]'
gi
chk '[ "$RC" = 0 ] && [ "$(jq -c .binding.starter "$REC")" = "$(jq -c ".cards[] | select(.id == \"merge-2\") | .binding.starter" "$REC")" ]'
fin "enforce gate: refused-push recovery evaluates the rebuilt merge against origin"

# 8b (enforce) — every GitLab and Bitbucket CI file change of #488 is refused at the gate
efx gle; set_policy '{"mode":"enforce"}'; tpush gl t_gl
GLE=0  # a counter names the branches: paths such as ci/build[1].yml are no valid branch names
for GP in .gitlab-ci.yml bitbucket-pipelines.yml 'ci/build[1].yml' 'ci/a #1.yml' ci/jobs/x.yml \
  ci/wild-child.yml ci/child.yml ci/qlocal.yml ci/env-prod.yml ci/inputs.yml ci/deep.yml \
  .bitbucket/shared-pipelines.yml; do
  GLE=$((GLE + 1)); case_branch "gle$GLE" g_touch; mp; gi
  chk '[ "$RC" = 1 ] && case "$OUT" in "merge policy: refused — ask — ci (card "*) true ;; *) false ;; esac'
done
fin "enforce: every CI file change is refused at the gate"

# 24 — a wrapper failure after an enforce policy was read refuses; observe stays silent
efx e24; set_policy '{"mode":"enforce"}'; case_branch guards e_guards
mkdir -p "$T/ro" && chmod 555 "$T/ro"
MPTMP="$T/ro"; gi; MPTMP=""
chk '[ "$RC" = 1 ] && case "$OUT" in "merge policy: refused — error"*) true ;; *) false ;; esac'
set_policy '{"mode":"observe"}'
MPTMP="$T/ro"; gi; MPTMP=""
chk '[ "$RC" = 0 ] && [ -z "$OUT" ]'
chmod 755 "$T/ro"
# --policy-mode (the ADO probe): the mode on the trunk; a policy read that fails answers error, never nothing.
mp --policy-mode; chk '[ "$RC" = 0 ] && [ "$OUT" = observe ]'
mkdir -p "$T/nopy" && printf '#!/bin/sh\nexit 1\n' > "$T/nopy/python3" && chmod +x "$T/nopy/python3" || die "e24 nopy"
PATH="$T/nopy:$PATH" mp --policy-mode; chk '[ "$RC" = 0 ] && [ "$OUT" = "error — policy step failed" ]'
fin "enforce gate: a wrapper failure after the policy read refuses"

# 25 — an unreadable record or card counter is an error, never overwritten
efx e25; set_policy '{"mode":"enforce"}'; case_branch guards e_guards; mp
printf 'not json\n' > "$REC"; cp "$REC" "$T/rec.keep"
mp
chk '[ "$(l1)" = "MERGE-POLICY: enforce · error — record unreadable" ] && cmp -s "$T/rec.keep" "$REC"'
gi; chk '[ "$RC" = 1 ] && cmp -s "$T/rec.keep" "$REC"'
rm -f "$REC"; SEQ="$M/.agents/team/merge-policy/alfa.seq"
printf 'x\n' > "$SEQ"; cp "$SEQ" "$T/seq.keep"
mp
chk '[ "$(l1)" = "MERGE-POLICY: enforce · error — card counter unreadable" ] && cmp -s "$T/seq.keep" "$SEQ"'
fin "enforce gate: an unreadable record or counter refuses without overwriting"

# ================================================================================================
# Task 7 — the ledger is the Supervisor's: the stage hook and the memory guard refuse an edit.
fx ledger
jq -n --arg r "$RUN" '{team: "alfa", role: "coder", run: $r}' > "$CL/.agents/team/session.json"
payload() { jq -n --arg f "$1" '{hook_event_name: "PreToolUse", tool_name: "Write", session_id: "s",
  tool_input: {file_path: $f, content: "{}"}}'; }
OUT="$(payload "$M/.agents/team/merge-policy/x.json" | CLAUDE_PROJECT_DIR="$CL" bash "$SRC/.claude/hooks/team-ask-hook.sh" 2>&1)"; RC=$?; ERR=""
chk '[ "$RC" = 0 ] && grep -qF "\"permissionDecision\": \"deny\"" <<<"$OUT"'
fin "ledger: ask hook denies a ledger edit"
for f in "$M/.agents/team/merge-policy/x.json" "$M/.agents/team/../team/MERGE-POLICY/x.json"; do
  OUT="$(cd "$CL" && payload "$f" | CLAUDE_PROJECT_DIR="$CL" bash "$SRC/.claude/hooks/guard-team-memory.sh" 2>&1)"; RC=$?
  chk '[ "$RC" = 2 ] && grep -qF "merge-policy ledger is the Supervisor" <<<"$OUT"'
done
OUT="$(payload "$CL/notes.md" | CLAUDE_PROJECT_DIR="$CL" bash "$SRC/.claude/hooks/guard-team-memory.sh" 2>&1)"; RC=$?
chk '[ "$RC" = 0 ]'
fin "ledger: memory guard denies a ledger edit"
# #639: the personal level is the developer's — for every session of a clone, between stages too.
mv "$CL/.agents/team/session.json" "$T/ledger-session.json"
for s in between role; do
  [ "$s" = between ] || mv "$T/ledger-session.json" "$CL/.agents/team/session.json"
  for f in "$M/.claude/personal.local.json" "$M/.claude/lib/../personal.local.json" "$M/.CLAUDE/Personal.Local.json" \
    "$CL/.claude/personal.local.json" .claude/personal.local.json; do
    OUT="$(cd "$CL" && payload "$f" | CLAUDE_PROJECT_DIR="$CL" bash "$SRC/.claude/hooks/guard-team-memory.sh" 2>&1)"; RC=$?
    chk '[ "$RC" = 2 ] && grep -qF "the personal level is the developer" <<<"$OUT"'
  done
  OUT="$(payload "$CL/notes.md" | CLAUDE_PROJECT_DIR="$CL" bash "$SRC/.claude/hooks/guard-team-memory.sh" 2>&1)"; RC=$?
  chk '[ "$RC" = 0 ]'
done
OUT="$(payload "$M/.claude/personal.local.json" | CLAUDE_PROJECT_DIR="$M" bash "$SRC/.claude/hooks/guard-team-memory.sh" 2>&1)"; RC=$?
chk '[ "$RC" = 0 ]'
fin "personal level: memory guard denies an edit of the level file"

groups_report
echo "checks=$n"
if [ "$fail" = 0 ]; then echo "team-merge-policy-test: OK"; else echo "team-merge-policy-test: FAILED"; exit 1; fi
