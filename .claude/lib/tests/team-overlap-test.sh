#!/usr/bin/env bash
# Offline test of .claude/lib/team-overlap.sh / team_overlap.py on fixture repositories: a bare
# project origin, a main checkout with runner anchors, team clones beside it, a line worker that
# pushes to origin main, and — for the starter cases — a starter origin, checkout and worktrees.
# One fresh tree per case.
set -u
SRC="$(cd "$(dirname "$0")/../../.." && pwd)"
CLI="$SRC/.claude/lib/team-overlap.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/overlap.XXXXXX") || { echo "team-overlap-test: FAIL — mktemp"; exit 1; }
trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid \
  GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
unset HARNESS_MAIN HARNESS_REGISTRY TEAM_PROFILE_LOADED SH_LIB CLAUDE_PROJECT_DIR
die() { echo "team-overlap-test: FAIL — fixture setup: $1"; exit 1; }
fail=0; checks=0
bad() { echo "FAIL [$1]: $2"; fail=1; }
pass() { echo "PASS [$1]"; }

# fx <name> [starter] → a fresh tree under $T/<name>; sets D O M LW (line worker).
fx() {
  D="$T/$1"; O="$D/origin.git"; M="$D/main"; LW="$D/line"
  mkdir -p "$D/seed/lib" "$D/seed/docs" "$D/seed/.agents/memory" "$M/.claude" "$M/.agents/team/anchors" \
    || die "mkdir $1"
  git init -q --bare -b main "$O" || die "origin $1"
  printf '# Cmd\n\n## A\na1\na2\n\n## B\nb1\nb2\n' > "$D/seed/cmd.md"
  printf 'do_thing() {\n  echo v1\n}\n' > "$D/seed/lib/producer.sh"
  printf '{"merge_sha": "abc"}\n' > "$D/seed/lib/rec.json"
  printf '# Ref\n\n## Regression cadence\nweekly\n\nusage --quiet here\nrun do_sync first\n' > "$D/seed/docs/ref.md"
  printf '# Errors\n' > "$D/seed/.agents/memory/errors.md"
  printf '.agents/memory/errors.md merge=union\n' > "$D/seed/.gitattributes"
  printf 'base\n' > "$D/seed/w.txt"
  git -C "$D/seed" init -q -b main . && git -C "$D/seed" add -A && git -C "$D/seed" commit -qm base \
    && git -C "$D/seed" push -q "$O" main || die "seed $1"
  local sr=""
  [ "${2:-}" != starter ] || sr="../AI_Coding_Starter"
  jq -n --arg sr "$sr" '{teams: {tracker: "none", pr_provider: "github", gates: "auto", trunk: "main",
      build_check: "true", test_gate: "none", env_file_required: false, branch_types: ["feat"],
      required_tools: ["git", "jq"], github: {repo: "acme/widgets"}}}
    | if $sr != "" then .teams.starter_root = $sr else . end' > "$M/.claude/project-profile.json"
  git -C "$M" init -q -b main . && git -C "$M" add -A && git -C "$M" commit -qm main || die "main $1"
  git clone -q "$O" "$LW" || die "line worker $1"
  if [ "${2:-}" = starter ]; then
    SO="$D/starter.git"; ST="$D/AI_Coding_Starter"
    mkdir -p "$D/sseed"
    git init -q --bare -b main "$SO" || die "starter origin $1"
    printf 's1\ns2\ns3\n' > "$D/sseed/s.md"
    git -C "$D/sseed" init -q -b main . && git -C "$D/sseed" add -A && git -C "$D/sseed" commit -qm sbase \
      && git -C "$D/sseed" push -q "$SO" main || die "starter seed $1"
    git clone -q "$SO" "$ST" || die "starter clone $1"
    jq -n --arg r "$SO" '{starter_repo: $r}' > "$M/.claude/.starter-sync.json"
  fi
}
# clone <team> <ticket> → $D/main-<team> on feat/<ticket>-x off origin main, with team state + anchor.
clone() {
  local c="$D/main-$1" base
  git clone -q "$O" "$c" || die "clone $1"
  git -C "$c" switch -q -c "feat/$2-x" --no-track || die "branch $1"
  base="$(git -C "$c" rev-parse HEAD)"
  mkdir -p "$c/.agents/team/runs/$1-run1"
  printf '.agents/team/\n' >> "$c/.git/info/exclude"
  jq -n --arg t "$1" --arg k "$2" --arg b "$base" \
    '{team: $t, ticket: $k, branch: ("feat/" + $k + "-x"), line: "main", base_sha: $b, mode: "brainstorm"}' \
    > "$c/.agents/team/team.json"
  echo "$1-run1" > "$c/.agents/team/run"
  jq -n --arg t "$1" --arg k "$2" --arg b "$base" --arg c "$(cd "$c" && pwd -P)" \
    '{team: $t, ticket: $k, branch: ("feat/" + $k + "-x"), line: "main", base_sha: $b, clone: $c, run: ($t + "-run1")}' \
    > "$M/.agents/team/anchors/$1.json"
}
# put <repo> <file> <printf text> [msg] → write and commit in <repo>.
put() {
  mkdir -p "$(dirname "$1/$2")"
  printf "$3" > "$1/$2" && git -C "$1" add -A && git -C "$1" commit -qm "${4:-edit $2}" || die "put $2"
}
cl() { echo "$D/main-$1"; }
# line <file> <text> → a commit on origin main by the line worker (a solo push).
line() { git -C "$LW" pull -q --ff-only origin main; put "$LW" "$1" "$2" "line $1"; git -C "$LW" push -q origin main || die "push"; }
fetch() { git -C "$(cl "${1:-alfa}")" fetch -q origin || die "fetch"; }
chk() { OUT="$(cd "$M" && bash "$CLI" check alfa "$@" 2>&1)"; RC=$?; checks=$((checks + 1)); }
rec() { OUT="$(cd "$M" && bash "$CLI" record alfa "$@" 2>&1)"; RC=$?; checks=$((checks + 1)); }
dig() { printf '%s\n' "$OUT" | sed -n 's/^list: //p'; }
# ok <case> <rc> [fragment…] · no <case> <fragment…> (absent)
ok() {
  local l="$1" want="$2" f; shift 2
  [ "$RC" = "$want" ] || { bad "$l" "rc=$RC, expected $want; out: $OUT"; return 1; }
  for f in "$@"; do
    printf '%s\n' "$OUT" | grep -qF -- "$f" || { bad "$l" "output lacks '$f'; out: $OUT"; return 1; }
  done
  return 0
}
no() {
  local l="$1" f; shift
  for f in "$@"; do
    ! printf '%s\n' "$OUT" | grep -qF -- "$f" || { bad "$l" "output has '$f'; out: $OUT"; return 1; }
  done
  return 0
}

# 1 — contradicting instructions: different sections of one command text, a clean merge.
fx c1; clone alfa 394
put "$(cl alfa)" cmd.md '# Cmd\n\n## A\na1 always\na2\n\n## B\nb1\nb2\n'
line cmd.md '# Cmd\n\n## A\na1\na2\n\n## B\nb1 never\nb2\n'
fetch; chk
ok "contradicting instructions" 3 "file: cmd.md" "project:cand: cmd.md" "project:line:main: cmd.md" \
  "overlap: review due — 1 places" && pass "contradicting instructions"
printf '%s\n' "$OUT" | grep -q "sources: .*line main@$(git -C "$LW" rev-parse --short=12 HEAD)" \
  || bad "contradicting instructions" "sources line does not name the new target; out: $OUT"

# 11 — record + digest (on case 1's tree).
d="$(dig)"
rec --list wrong --by op --note n; ok "record + digest" 3 "digest" || true
rec --list "$d" --by '' --note n; ok "record + digest" 2 || true
rec --list "$d" --by '  ' --note n; ok "record + digest" 2 || true
rec --list "$d" --by op --note "read both sections"
if ok "record + digest" 0 "recorded"; then
  f="$M/.agents/team/overlap/alfa-alfa-run1.json"
  [ "$(jq '.reviews | length' "$f" 2>/dev/null)" = 1 ] && [ "$(jq '.reviews[0].fingerprints | length' "$f")" = 1 ] \
    && [ "$(jq -r '.reviews[0].by' "$f")" = op ] || bad "record + digest" "ledger: $(cat "$f" 2>&1)"
  chk; ok "record + digest" 0 "overlap: reviewed — 1 places" && pass "record + digest"
fi

# 13 — moved target recomputes (case 11's record).
line z.txt 'z\n'; fetch; chk
ok "moved target recomputes" 0 "overlap: reviewed" || true
line cmd.md '# Cmd\n\n## A\na1\na2\n\n## B\nb1 never\nb2 also\n'; fetch; chk
ok "moved target recomputes" 3 "overlap: review due — 1 places" && no "moved target recomputes" "[reviewed]" \
  && pass "moved target recomputes"

# 2 — contract across files: a script one side changes, the other side's new code runs.
fx c2; clone alfa 394; clone beta 395
put "$(cl beta)" lib/producer.sh 'do_thing() {\n  echo v2\n}\n'
put "$(cl alfa)" consumer.sh 'bash lib/producer.sh\n'
chk; ok "contract across files — script" 3 "contract: producer.sh" "project:peer:beta: lib/producer.sh" \
  "project:cand: consumer.sh:1" && pass "contract across files — script"

# 3 — contract: a removed record field.
fx c3; clone alfa 394
line lib/rec.json '{"merge_commit": "abc"}\n'
put "$(cl alfa)" read.sh 'jq -r .merge_sha "$f"\n'
fetch; chk; ok "contract — removed field" 3 "contract: merge_sha" && pass "contract — removed field"

# 4 — contract: a kept key with a changed value; a bare word gives none.
fx c4; clone alfa 394
line lib/rec.json '{"merge_sha": {"sha": "abc"}}\n'
put "$(cl alfa)" read.sh 'jq -r .merge_sha "$f"\n'
fetch; chk; ok "contract — kept key, changed value" 3 "contract: merge_sha" || true
fx c4b; clone alfa 394
line lib/rec.json '{"merge_sha": {"sha": "abc"}}\n'
put "$(cl alfa)" read.sh 'echo merge_sha done\n'
fetch; chk; ok "contract — kept key, changed value" 0 "overlap: none" \
  && no "contract — kept key, changed value" "contract:" && pass "contract — kept key, changed value"

# 5 — contract: a renamed section.
fx c5; clone alfa 394; clone beta 395
put "$(cl beta)" docs/ref.md '# Ref\n\n## Regression rhythm\nweekly\n\nusage --quiet here\nrun do_sync first\n'
put "$(cl alfa)" notes.md 'see → Regression cadence\n'
chk; ok "contract — renamed section" 3 "contract: Regression cadence" && pass "contract — renamed section"

# 6 — symbol both: a heading in one file, an option in two; --quiet is at base.
fx c6; clone alfa 394; clone beta 395
put "$(cl alfa)" docs/ref.md '# Ref\n\n## Batch cards\nalfa\n\n## Regression cadence\nweekly\n\nusage --quiet here\nrun do_sync first\n'
put "$(cl beta)" docs/ref.md '# Ref\n\n## Regression cadence\nweekly\n\nusage --quiet here\nrun do_sync first\n\n## Batch cards\nbeta\n'
put "$(cl alfa)" a.sh 'run --fresh-flag --quiet\n'
put "$(cl beta)" b.sh 'x --fresh-flag --quiet\n'
chk; ok "symbol both" 3 "symbol: Batch cards" "symbol: --fresh-flag" && no "symbol both" "symbol: --quiet" \
  && pass "symbol both"

# 7 — disjoint → none, although the two peers overlap each other. 12 — record on none refused.
fx c7; clone alfa 394; clone beta 395; clone gamma 396
put "$(cl alfa)" x.txt 'x\n'
line y.txt 'y\n'
put "$(cl beta)" cmd.md '# Cmd\nbeta\n'
put "$(cl gamma)" cmd.md '# Cmd\ngamma\n'
fetch; chk; ok "disjoint → none" 0 "overlap: none" "project peer beta" "project peer gamma" && pass "disjoint → none"
rec --list x --by op --note n; ok "record on none refused" 3 "nothing to review" && pass "record on none refused"

# 8 — not applicable: alone, nothing new on the line.
fx c8; clone alfa 394
put "$(cl alfa)" x.txt 'x\n'
chk; ok "not applicable" 0 "overlap: not applicable" && pass "not applicable"

# 9 — merge-only resolution on the line is in the tree delta; a reverted addition is not.
fx c9; clone alfa 394
git -C "$LW" switch -q -c side && put "$LW" side.txt 'side\n' && git -C "$LW" switch -q main
git -C "$LW" merge -q --no-ff --no-commit side >/dev/null 2>&1
printf 'do_thing() {\n  echo resolved\n}\n' > "$LW/lib/producer.sh"
git -C "$LW" add -A && git -C "$LW" commit -qm "merge side" && git -C "$LW" push -q origin main || die "c9 merge"
line docs/ref.md '# Ref\n\n## Z\n\n## Regression cadence\nweekly\n\nusage --quiet here\nrun do_sync first\n'
line docs/ref.md '# Ref\n\n## Regression cadence\nweekly\n\nusage --quiet here\nrun do_sync first\n'
put "$(cl alfa)" consumer.sh 'bash lib/producer.sh\n'
put "$(cl alfa)" docs/ref.md '# Ref\n\n## Z\nalfa\n\n## Regression cadence\nweekly\n\nusage --quiet here\nrun do_sync first\n'
fetch; chk; ok "merge-only resolution" 3 "contract: producer.sh" && no "merge-only resolution" "symbol: Z" "file: docs/ref.md" \
  && pass "merge-only resolution"

# 10 — a union-merged memory log takes no place.
fx c10; clone alfa 394
line .agents/memory/errors.md '# Errors\nline\n'
put "$(cl alfa)" .agents/memory/errors.md '# Errors\nalfa\n'
fetch; chk; ok "union memory excluded" 0 "overlap: none" && no "union memory excluded" "errors.md" \
  && pass "union memory excluded"

# 14 — unresolved: an anchor naming a clone that does not exist; a record clears it.
fx c14; clone alfa 394; clone beta 395
jq '.clone = "/nonexistent/main-beta"' "$M/.agents/team/anchors/beta.json" > "$D/a.json" && mv "$D/a.json" "$M/.agents/team/anchors/beta.json"
put "$(cl alfa)" x.txt 'x\n'
chk; ok "unresolved" 4 "overlap: unresolved — peer beta" || true
rec --list "$(dig)" --by op --note "beta clone moved, checked by hand"; ok "unresolved" 0 || true
chk; ok "unresolved" 0 "overlap: reviewed" && pass "unresolved"

# 27 — anchor mismatch: both files exist, different branches.
fx c27; clone alfa 394; clone beta 395
jq '.branch = "feat/other"' "$M/.agents/team/anchors/beta.json" > "$D/a.json" && mv "$D/a.json" "$M/.agents/team/anchors/beta.json"
put "$(cl alfa)" x.txt 'x\n'
chk; ok "anchor mismatch" 4 "overlap: unresolved — peer beta: clone team.json differs" && pass "anchor mismatch"

# 15 — a closed peer is no side.
fx c15; clone alfa 394; clone gamma 396
put "$(cl alfa)" x.txt 'x\n'; put "$(cl gamma)" x.txt 'g\n'
echo '{}' > "$(cl gamma)/.agents/team/runs/gamma-run1/closed.json"
chk; ok "closed peer skipped" 0 "overlap: not applicable" && no "closed peer skipped" "gamma" && pass "closed peer skipped"

# 20 — orphan clone or anchor; the readable peer is still listed.
fx c20; clone alfa 394; clone beta 395; clone gamma 396
rm "$M/.agents/team/anchors/gamma.json"
jq -n --arg c "$D/main-delta" '{team: "delta", ticket: "397", branch: "feat/397-x", line: "main", clone: $c}' \
  > "$M/.agents/team/anchors/delta.json"
put "$(cl alfa)" x.txt 'x\n'; put "$(cl beta)" x.txt 'b\n'
chk; ok "orphan clone or anchor" 4 "peer gamma: clone" "peer delta: anchor names no team clone" "file: x.txt" \
  && pass "orphan clone or anchor"

# 21 — a peer cut before the line moved and never fetched, already merged into the target.
fx c21; clone alfa 394; clone beta 395
put "$(cl beta)" b.txt 'b\n'; git -C "$(cl beta)" push -q origin feat/395-x || die "c21 push"
git -C "$LW" fetch -q origin && git -C "$LW" merge -q --no-ff -m "merge beta" origin/feat/395-x \
  && git -C "$LW" push -q origin main || die "c21 merge"
put "$(cl alfa)" b.txt 'a\n'
fetch; chk; ok "peer without the target object" 3 "file: b.txt — project:cand: b.txt" "project:line:main: b.txt" \
  && no "peer without the target object" "peer:beta" "unresolved" && pass "peer without the target object"

# 22 — a prose mention at base does not suppress a function added by both.
fx c22; clone alfa 394; clone beta 395
put "$(cl alfa)" a.sh 'do_sync() {\n  :\n}\n'; put "$(cl beta)" b.sh 'do_sync() {\n  true\n}\n'
chk; ok "prose mention at base" 3 "symbol: do_sync" && pass "prose mention at base"

# 23 — an insertion-only edit under a heading is a change of that section.
fx c23; clone alfa 394
line docs/ref.md '# Ref\n\n## Regression cadence\nmonthly now\nweekly\n\nusage --quiet here\nrun do_sync first\n'
put "$(cl alfa)" notes.md 'see → Regression cadence\n'
fetch; chk; ok "insertion-only edit consumed" 3 "contract: Regression cadence" && pass "insertion-only edit consumed"

# 24 — a head-only union attribute gives no exemption.
fx c24; clone alfa 394
put "$(cl alfa)" .gitattributes '.agents/memory/errors.md merge=union\ncmd.md merge=union\n'
put "$(cl alfa)" cmd.md '# Cmd\nalfa\n'
line cmd.md '# Cmd\nline\n'
fetch; chk; ok "head-only union attribute" 3 "file: cmd.md" && pass "head-only union attribute"

# 25 — a saved list diffs against the current one.
fx c25; clone alfa 394
put "$(cl alfa)" cmd.md '# Cmd\nalfa\n'; put "$(cl alfa)" w.txt 'alfa\n'; put "$(cl alfa)" v.txt 'alfa\n'
line cmd.md '# Cmd\nline\n'; line w.txt 'line\n'
fetch; chk --save-list; old="$(dig)"
ok "saved list diff" 3 "review due — 2 places" || true
[ -f "$M/.agents/team/overlap/alfa-alfa-run1.list-$old.json" ] || bad "saved list diff" "no saved list"
line w.txt 'base\n'; line v.txt 'line\n'
fetch; rec --list "$old" --by op --note n
ok "saved list diff" 3 "new: file: v.txt" "gone: file: w.txt" \
  && [ "$(printf '%s\n' "$OUT" | grep -c '^new: ')" = 1 ] && [ "$(printf '%s\n' "$OUT" | grep -c '^gone: ')" = 1 ] \
  && pass "saved list diff" || bad "saved list diff" "counts; out: $OUT"
rec --list nosuch --by op --note n; ok "saved list diff" 3 "no saved list for nosuch" "file: cmd.md" || true

# 28 — a branch that merged the line keeps the foreign change on the line side.
fx c28; clone alfa 394
line cmd.md '# Cmd\n\n## A\na1\na2\n\n## B\nb1 never\nb2\n'
fetch; git -C "$(cl alfa)" merge -q --no-edit origin/main || die "c28 merge"
put "$(cl alfa)" cmd.md '# Cmd\n\n## A\na1 always\na2\n\n## B\nb1 never\nb2\n'
chk; ok "branch updated from the line" 3 "file: cmd.md" && pass "branch updated from the line"

# 16 — the starter half before landing: alfa's and beta's worktrees both edit s.md.
fx c16 starter; clone alfa 394; clone beta 395
put "$(cl alfa)" x.txt 'x\n'
WA="$D/AI_Coding_Starter-alfa-394"; WB="$D/AI_Coding_Starter-beta-395"
git -C "$ST" worktree add -q "$WA" -b feat/394-s --no-track main && put "$WA" s.md 's1 alfa\ns2\ns3\n'
git -C "$ST" worktree add -q "$WB" -b feat/395-s --no-track main && put "$WB" s.md 's1\ns2\ns3 beta\n'
snap() {  # every fixture repo's refs and status, for the read-only case
  local r
  for r in "$O" "$M" "$LW" "$(cl alfa)" "$(cl beta)" "$SO" "$ST" "$WA" "$WB"; do
    echo "== $r"; git -C "$r" for-each-ref; git -C "$r" status --porcelain 2>/dev/null
  done
}
before="$(snap)"
chk --starter-source "$(git -C "$WA" rev-parse HEAD)" --starter-target "$(git -C "$ST" rev-parse origin/main)"
ok "starter half before landing" 3 "file: s.md — starter:cand: s.md" "starter:peer:beta: s.md" \
  && pass "starter half before landing"
# 18 — read-only: no ref or status changed in any fixture repo.
chk; after="$(snap)"
[ "$before" = "$after" ] && pass "read-only" || bad "read-only" "$(diff <(echo "$before") <(echo "$after"))"

# 17 — the starter half after landing, through the receipt.
fx c17 starter; clone alfa 394
put "$(cl alfa)" x.txt 'x\n'
WA="$D/AI_Coding_Starter-alfa-394"
git -C "$ST" worktree add -q "$WA" -b feat/394-s --no-track main && put "$WA" s.md 's1 alfa\ns2\ns3\n'
tip="$(git -C "$WA" rev-parse HEAD)"; sb="$(git -C "$ST" rev-parse main)"
git -C "$ST" merge -q --no-ff -m "land alfa" "$tip" && git -C "$ST" push -q origin main || die "c17 land"
mm="$(git -C "$ST" rev-parse HEAD)"
mkdir -p "$M/.agents/team/overlap"
jq -n --arg t "$tip" --arg b "$sb" --arg m "$mm" '{team: "alfa", run: "alfa-run1", tip: $t, base: $b, M: $m}' \
  > "$M/.agents/team/overlap/alfa-alfa-run1.starter.json"
chk; ok "starter half after landing" 0 "starter cand landed" && no "starter half after landing" "s.md" || true
put "$ST" s.md 's1 alfa\ns2 foreign\ns3\n' && git -C "$ST" push -q origin main || die "c17 foreign"
chk; ok "starter half after landing" 3 "file: s.md — starter:cand: s.md" "starter:line:main: s.md" || true
rm "$M/.agents/team/overlap/alfa-alfa-run1.starter.json"; git -C "$ST" worktree remove "$WA" || die "c17 rm"
chk; ok "starter half after landing" 0 "starter: none" && pass "starter half after landing"

# 19 — the stage hook denies a direct edit of the ledger. 26 — the memory guard too.
fx c19; clone alfa 394
C="$(cl alfa)"
jq -n '{team: "alfa", role: "coder", run: "alfa-run1"}' > "$C/.agents/team/session.json"
payload() { jq -n --arg f "$1" '{hook_event_name: "PreToolUse", tool_name: "Write", session_id: "s",
  tool_input: {file_path: $f, content: "{}"}}'; }
OUT="$(payload "$M/.agents/team/overlap/x.json" | CLAUDE_PROJECT_DIR="$C" bash "$SRC/.claude/hooks/team-ask-hook.sh" 2>&1)"; RC=$?
checks=$((checks + 1))
ok "ask hook denies ledger edit" 0 '"permissionDecision": "deny"' "overlap review ledger" && pass "ask hook denies ledger edit"
mg=0
for f in "$M/.agents/team/overlap/x.json" "$M/.agents/team/../team/OVERLAP/x.json" "../main/.agents/team/overlap/y.json"; do
  OUT="$(cd "$C" && payload "$f" | CLAUDE_PROJECT_DIR="$C" bash "$SRC/.claude/hooks/guard-team-memory.sh" 2>&1)"; RC=$?
  checks=$((checks + 1))
  ok "memory guard denies ledger edit" 2 "overlap review ledger is the Supervisor's" || mg=1
done
OUT="$(payload "$C/notes.md" | CLAUDE_PROJECT_DIR="$C" bash "$SRC/.claude/hooks/guard-team-memory.sh" 2>&1)"; RC=$?
checks=$((checks + 1))
ok "memory guard denies ledger edit" 0 || mg=1
[ "$mg" = 1 ] || pass "memory guard denies ledger edit"

# 29 — path segments and method calls are no record fields: both sides add the same paths and calls.
fx c29; clone alfa 394
line tool.sh 'bash .claude/lib/x.sh\nls *.md "$d/<run>.json" "${x}.json"\np=", ".join(a)\n'
put "$(cl alfa)" run.sh 'bash .claude/lib/y.sh\ncat *.md "$d/<run>.json" "${y}.json"\nq=", ".join(b)\n'
fetch; chk; ok "paths are no fields" 0 "overlap: none" && no "paths are no fields" "contract:" || true
fx c29b; clone alfa 394
line lib/rec.json '{"merge_commit": "abc"}\n'
put "$(cl alfa)" read.sh 'jq -r ".merge_sha//empty" "$f"\n'
fetch; chk; ok "paths are no fields" 3 "contract: merge_sha" && pass "paths are no fields"

# 30 — an edited function body produces no contract name (the plan's first cut line).
fx c30; clone alfa 394
line lib/producer.sh 'do_thing() {\n  echo v2\n}\n'
put "$(cl alfa)" run.sh 'do_thing now\n'
fetch; chk; ok "function edit is no contract" 0 "overlap: none" && pass "function edit is no contract"

# 32 — a quoted name is a field only as an index, key, lookup or jq argument, not a bare string.
fx c32; clone alfa 394
line lib/rec.json '{"merge_commit": "abc"}\n'
put "$(cl alfa)" read.sh 'case "$k" in "merge_sha") echo "merge_sha" ;; esac\n'
fetch; chk; ok "bare string is no field" 0 "overlap: none" || true
fx c32b; clone alfa 394
line lib/rec.json '{"merge_commit": "abc"}\n'
put "$(cl alfa)" read.py 'v = d.get("merge_sha")\n'
fetch; chk; ok "bare string is no field" 3 "contract: merge_sha" && pass "bare string is no field"

# 33 — a jq variable read in single quotes is a field, for the consumer and the producer; a shell
# "$f.json" is not.
fx c33; clone alfa 394
line lib/rec.json '{"merge_commit": "abc"}\n'
put "$(cl alfa)" read.sh "jq -n --argjson t \"\$x\" '\$t.merge_sha'\n"
fetch; chk; ok "jq variable field" 3 "contract: merge_sha" "project:cand: read.sh:1" || true
fx c33b; line sel.sh "jq -n --argjson t \"\$x\" '\$t.merge_sha'\n"; clone alfa 394
line sel.sh "jq -n --argjson t \"\$x\" '\$t.merge_commit'\n"
put "$(cl alfa)" read.sh 'jq -r .merge_sha "$f"\n'
fetch; chk; ok "jq variable field" 3 "contract: merge_sha" "project:line:main: sel.sh:1" || true
fx c33c; clone alfa 394
line lib/rec.json '{"json": "abc"}\n'
put "$(cl alfa)" read.sh 'cat "$f.json"\n'
fetch; chk; ok "jq variable field" 0 "overlap: none" && pass "jq variable field"

# 34 — a rename on one side, an edit on the other: one file place under both paths.
fx c34; clone alfa 394
git -C "$LW" mv cmd.md cmd2.md && git -C "$LW" commit -qm rename && git -C "$LW" push -q origin main || die "c34"
put "$(cl alfa)" cmd.md '# Cmd\n\n## A\na1 always\na2\n\n## B\nb1\nb2\n'
fetch; chk
ok "rename followed" 3 "file: cmd.md — project:cand: cmd.md" "project:line:main: cmd2.md" \
  && [ "$(printf '%s\n' "$OUT" | grep -c '^file: ')" = 1 ] && pass "rename followed" \
  || bad "rename followed" "file place count; out: $OUT"

# 35 — a profile key added on both sides (in two profile files) is a symbol place.
fx c35; clone alfa 394; clone beta 395
put "$(cl alfa)" .claude/project-profile.json.example '{"fresh_key": 1}\n'
put "$(cl beta)" .claude/project-profile.json '{"fresh_key": 2}\n'
chk; ok "profile key both" 3 "symbol: fresh_key — project:cand: .claude/project-profile.json.example:1" \
  "project:peer:beta: .claude/project-profile.json:1" && pass "profile key both"

# 31 — a landing merge over a moved starter line: a symbol both added stays listed (base = fork),
# and a path the line changed before and after the landing is one place.
fx c31 starter; clone alfa 394
put "$(cl alfa)" x.txt 'x\n'
WA="$D/AI_Coding_Starter-alfa-394"; sb="$(git -C "$ST" rev-parse main)"
git -C "$ST" worktree add -q "$WA" -b feat/394-s --no-track main && put "$WA" s.md 's1 alfa\ns2\ns3\n' \
  && put "$WA" a.sh 'do_x() {\n  :\n}\n'
put "$ST" s.md 's1\ns2\ns3 pre\n' && put "$ST" b.sh 'do_x() {\n  true\n}\n'
tip="$(git -C "$WA" rev-parse HEAD)"
git -C "$ST" merge -q --no-ff -m "land alfa" "$tip" && git -C "$ST" push -q origin main || die "c31 land"
mkdir -p "$M/.agents/team/overlap"
jq -n --arg t "$tip" --arg b "$sb" --arg m "$(git -C "$ST" rev-parse HEAD)" \
  '{team: "alfa", run: "alfa-run1", tip: $t, base: $b, M: $m}' > "$M/.agents/team/overlap/alfa-alfa-run1.starter.json"
objs() { find "$ST/.git/objects" -type f | sort; }
ob="$(objs)"
chk; ok "landed merge over a moved line" 3 "symbol: do_x" "file: s.md" || true
# The merge replay of a landed half writes into a temporary store, never the starter's objects.
[ "$ob" = "$(objs)" ] && pass "landed check writes no object" \
  || bad "landed check writes no object" "$(diff <(echo "$ob") <(objs))"
put "$ST" s.md 's1 alfa\ns2 post\ns3 pre\n' && git -C "$ST" push -q origin main || die "c31 foreign"
chk; ok "landed merge over a moved line" 3 "symbol: do_x" "review due — 2 places" \
  && [ "$(printf '%s\n' "$OUT" | grep -c '^file: s.md')" = 1 ] && pass "landed merge over a moved line" \
  || bad "landed merge over a moved line" "s.md count; out: $OUT"

# 36 — a symbol both added, reviewed; the line then adds it in a second file: a new place, due again.
fx c36; clone alfa 394
line b.sh 'do_y() {\n  true\n}\n'
put "$(cl alfa)" a.sh 'do_y() {\n  :\n}\n'
fetch; chk
if ok "symbol in a second file" 3 "symbol: do_y" "review due — 1 places"; then
  rec --list "$(dig)" --by op --note "read do_y both"
  ok "symbol in a second file" 0 "recorded" || true
  line c.sh 'do_y() {\n  false\n}\n'
  fetch; chk
  ok "symbol in a second file" 3 "review due — 1 places" "project:line:main: c.sh:1" \
    && pass "symbol in a second file"
fi

# 37 — a field only mentioned on a changed line is no contract: a jq read whose line changed, a
# JSON key kept with its value while another key on its line changed.
fx c37; line sel.sh 'jq -r .merge_sha "$f"\n'; clone alfa 394
line sel.sh 'jq -r .merge_sha "$g"\n'
line lib/rec.json '{"merge_sha": "abc", "n": 2}\n'
put "$(cl alfa)" read.sh 'jq -r .merge_sha "$f"\n'
fetch; chk; ok "field mention is no contract" 0 "overlap: none" && no "field mention is no contract" "contract:" \
  && pass "field mention is no contract"

# 38 — a landed starter half: a symbol the line added before the landing and reverted after it is
# no place (the line's net change, not its two parts).
fx c38 starter; clone alfa 394
put "$(cl alfa)" x.txt 'x\n'
WA="$D/AI_Coding_Starter-alfa-394"; sb="$(git -C "$ST" rev-parse main)"
git -C "$ST" worktree add -q "$WA" -b feat/394-s --no-track main && put "$WA" a.sh 'do_z() {\n  :\n}\n'
put "$ST" b.sh 'do_z() {\n  true\n}\n'
tip="$(git -C "$WA" rev-parse HEAD)"
git -C "$ST" merge -q --no-ff -m "land alfa" "$tip" || die "c38 land"
mkdir -p "$M/.agents/team/overlap"
jq -n --arg t "$tip" --arg b "$sb" --arg m "$(git -C "$ST" rev-parse HEAD)" \
  '{team: "alfa", run: "alfa-run1", tip: $t, base: $b, M: $m}' > "$M/.agents/team/overlap/alfa-alfa-run1.starter.json"
git -C "$ST" rm -q b.sh && git -C "$ST" commit -qm "revert b.sh" && put "$ST" c.txt 'c\n' \
  && git -C "$ST" push -q origin main || die "c38 revert"
chk; ok "line net change after landing" 0 && no "line net change after landing" "symbol: do_z" "b.sh" \
  && pass "line net change after landing"

# 39 — a landed starter half, reviewed after the landing: a line move that touches no listed path
# keeps the review (a path the line changed only before the landing is read where that part ended).
fx c39 starter; clone alfa 394
put "$(cl alfa)" x.txt 'x\n'
WA="$D/AI_Coding_Starter-alfa-394"; sb="$(git -C "$ST" rev-parse main)"
git -C "$ST" worktree add -q "$WA" -b feat/394-s --no-track main && put "$WA" s.md 's1 alfa\ns2\ns3\n'
put "$ST" s.md 's1\ns2\ns3 pre\n'
tip="$(git -C "$WA" rev-parse HEAD)"
git -C "$ST" merge -q --no-ff -m "land alfa" "$tip" && git -C "$ST" push -q origin main || die "c39 land"
mkdir -p "$M/.agents/team/overlap"
jq -n --arg t "$tip" --arg b "$sb" --arg m "$(git -C "$ST" rev-parse HEAD)" \
  '{team: "alfa", run: "alfa-run1", tip: $t, base: $b, M: $m}' > "$M/.agents/team/overlap/alfa-alfa-run1.starter.json"
chk
if ok "unrelated move after landing" 3 "file: s.md — starter:cand: s.md" "review due — 1 places"; then
  rec --list "$(dig)" --by op --note "read s.md both"
  ok "unrelated move after landing" 0 "recorded" || true
  put "$ST" u.txt 'u\n' && git -C "$ST" push -q origin main || die "c39 move"
  chk; ok "unrelated move after landing" 0 "overlap: reviewed — 1 places" && pass "unrelated move after landing"
fi

# 40 — an unquoted key of a jq object constructor, on a continued line, is a field producer; a
# shell `${x:-y}` default is not.
fx c40; line w.sh "jq -n --arg m x '{run: 1,\n  merge_sha: \$m}' > r.json\n"; clone alfa 394
line w.sh "jq -n --arg m x '{run: 1,\n  merge_commit: \$m}' > r.json\n"
put "$(cl alfa)" read.sh 'jq -r .merge_sha "$f"\n'
fetch; chk; ok "unquoted jq key" 3 "contract: merge_sha" "project:line:main: w.sh:2" || true
fx c40b; line d.sh 'echo "${merge_sha:-a}"\n'; clone alfa 394
line d.sh 'echo "${merge_sha:-b}"\n'
put "$(cl alfa)" read.sh 'jq -r .merge_sha "$f"\n'
fetch; chk; ok "unquoted jq key" 0 "overlap: none" && pass "unquoted jq key"

# 41 — a landed starter half whose file the line deletes after the landing, with an unrelated line
# change before it: the deletion is a place.
fx c41 starter; clone alfa 394
put "$(cl alfa)" x.txt 'x\n'
WA="$D/AI_Coding_Starter-alfa-394"; sb="$(git -C "$ST" rev-parse main)"
git -C "$ST" worktree add -q "$WA" -b feat/394-s --no-track main && put "$WA" h.sh 'helper() {\n  :\n}\n'
put "$ST" s.md 's1\ns2\ns3 pre\n'
tip="$(git -C "$WA" rev-parse HEAD)"
git -C "$ST" merge -q --no-ff -m "land alfa" "$tip" && git -C "$ST" push -q origin main || die "c41 land"
mkdir -p "$M/.agents/team/overlap"
jq -n --arg t "$tip" --arg b "$sb" --arg m "$(git -C "$ST" rev-parse HEAD)" \
  '{team: "alfa", run: "alfa-run1", tip: $t, base: $b, M: $m}' > "$M/.agents/team/overlap/alfa-alfa-run1.starter.json"
git -C "$ST" rm -q h.sh && git -C "$ST" commit -qm "drop h.sh" && git -C "$ST" push -q origin main || die "c41 drop"
chk; ok "landed work deleted after landing" 3 "file: h.sh — starter:cand: h.sh" "starter:line:main: h.sh" \
  && no "landed work deleted after landing" "s.md" && pass "landed work deleted after landing"

# 42 — a landed starter half that renamed a file the line edited before the landing, reviewed after
# the landing: an unrelated line move keeps the review.
fx c42 starter; clone alfa 394
put "$(cl alfa)" x.txt 'x\n'
WA="$D/AI_Coding_Starter-alfa-394"; sb="$(git -C "$ST" rev-parse main)"
git -C "$ST" worktree add -q "$WA" -b feat/394-s --no-track main \
  && git -C "$WA" mv s.md n.md && git -C "$WA" commit -qm "rename s.md" || die "c42 rename"
put "$ST" s.md 's1\ns2\ns3 pre\n'
tip="$(git -C "$WA" rev-parse HEAD)"
git -C "$ST" merge -q --no-ff -m "land alfa" "$tip" && git -C "$ST" push -q origin main || die "c42 land"
mkdir -p "$M/.agents/team/overlap"
jq -n --arg t "$tip" --arg b "$sb" --arg m "$(git -C "$ST" rev-parse HEAD)" \
  '{team: "alfa", run: "alfa-run1", tip: $t, base: $b, M: $m}' > "$M/.agents/team/overlap/alfa-alfa-run1.starter.json"
chk
if ok "renamed landing, unrelated move" 3 "file: s.md" "review due — 1 places"; then
  rec --list "$(dig)" --by op --note "read s.md and n.md"
  ok "renamed landing, unrelated move" 0 "recorded" || true
  put "$ST" u.txt 'u\n' && git -C "$ST" push -q origin main || die "c42 move"
  chk; ok "renamed landing, unrelated move" 0 "overlap: reviewed — 1 places" && pass "renamed landing, unrelated move"
fi

echo "team-overlap-test: $checks checks"
[ "$fail" = 0 ] || { echo "team-overlap-test: FAIL"; exit 1; }
echo "team-overlap-test: all passed"
