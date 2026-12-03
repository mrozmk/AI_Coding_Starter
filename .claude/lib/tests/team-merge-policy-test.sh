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

# fx <name> → a fresh tree under $T/<name>: origin, main checkout M (cloned, so origin/HEAD exists),
# the runner anchor and the team clone CL with an accepted brainstorm run. Sets D O M CL REC.
fx() {
  D="$T/$1"; O="$D/origin.git"; M="$D/main"; CL="$D/clone-alfa"; S="$D/seed"
  REC="$M/$RECREL"
  mkdir -p "$S/.claude/lib/tests" "$S/.claude/hooks" "$S/docs" "$S/tests" "$S/src/old" || die "mkdir $1"
  git init -q --bare -b main "$O" || die "origin $1"
  printf '# P\n\n### Branch model\n\n**Preset:** trunk · **Trunk:** `main` · **Integration:** `main`\n' > "$S/CLAUDE.md"
  cp "$SRC/.claude/lib/branch-model.sh" "$S/.claude/lib/" || die "branch-model $1"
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
  for r in "$@"; do
    jq -n --arg r "$r" --arg o "$CUR_REV" '{role: $r, verdict: "done", output_rev: $o}' > "$rd/$r-1-1.json"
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
  OUT="$(cd "$M" && HOME="$T/home" TMPDIR="$T/tmp" bash "$WRAP" "$@" 2>"$T/err")"; RC=$?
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
chk '[ "$(rj .schema)" = 1 ] && [ "$(rj .team)" = alfa ] && [ "$(rj .run)" = "$RUN" ] && [ "$(rj .ticket)" = 7 ]'
chk '[ "$(rj .mode)" = observe ] && [ "$(rj .policy.trunk_sha)" = "$OTIP" ] && [ "$(rj .policy.digest)" = "$DIG" ]'
chk '[ "$(rj .halves.project.source)" = "$GATE_REV" ] && [ "$(rj .halves.project.target)" = "$OTIP" ]'
chk '[ -n "$(rj ".halves.project.tree // empty")" ] && [ "$(rj ".hits[0].rule")" = gate ] && [ "$(rj .outcome)" = ask ]'
REC22=$G; G=1

# 29 — enforce is observed
set_policy '{"mode":"enforce"}'
mp
chk '[ "$RC" = 0 ] && [ "$(l1)" = "MERGE-POLICY: enforce (not enforced before Merge policy 2/3 — observed) · ask" ]'
fin "enforce is observed"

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
rm -f "$REC"; rmdir "$M/.agents/team/merge-policy" 2>/dev/null; : > "$M/.agents/team/merge-policy"
mp
chk '[ "$RC" = 0 ] && case "$(l1)" in "MERGE-POLICY: observe · error — record not written:"*) true ;; *) false ;; esac && ! grep -q Traceback <<<"$ERR"'
rm -f "$M/.agents/team/merge-policy"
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

# 30 — no merge script names the evaluator
ok '! grep -l team-merge-policy "$SRC"/.claude/lib/team-{starter-land,automerge-check,merge-check,integrate}.sh' \
  "no merge script names the evaluator"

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
  mkdir -p "$SS/.claude/hooks" "$SS/docs" || die "sseed"
  git init -q --bare -b main "$SO" || die "starter origin"
  printf 'base\n' > "$SS/s.txt"; printf '#!/bin/bash\nexit 0\n' > "$SS/.claude/hooks/guard-push.sh"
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

echo "checks=$n"
if [ "$fail" = 0 ]; then echo "team-merge-policy-test: OK"; else echo "team-merge-policy-test: FAILED"; exit 1; fi
