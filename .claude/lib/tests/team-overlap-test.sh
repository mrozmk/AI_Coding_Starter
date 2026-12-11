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
# chk/rec/pk run for team ${TM:-alfa}: a case sets TM=<peer> for the peer's own calls.
chk() { OUT="$(cd "$M" && bash "$CLI" check "${TM:-alfa}" "$@" 2>&1)"; RC=$?; checks=$((checks + 1)); }
rec() { OUT="$(cd "$M" && bash "$CLI" record "${TM:-alfa}" "$@" 2>&1)"; RC=$?; checks=$((checks + 1)); }
dig() { printf '%s\n' "$OUT" | sed -n 's/^list: //p'; }
pk() { OUT="$(cd "$M" && bash "$CLI" pack "${TM:-alfa}" "$@" 2>&1)"; RC=$?; checks=$((checks + 1)); }
# rj <file> [jq options…] <filter> → a reader JSON fixture; the filter comes last.
rj() { local f="$1"; shift; jq -n "$@" > "$f" || die "reader fixture $f"; }
# rdr <file> [<update>] → a reader output over the pack at $P: clean by default, then <update>
# ($p is pack.json). FIND/FIND0 are findings on the first listed place.
BASE='{digest: $p.digest, evidence: $p.evidence, order: $p.order, verdict: "clean", findings: [], notes: []}'
rdr() { rj "$1" --slurpfile pk "$P/pack.json" "\$pk[0] as \$p | $BASE | ${2:-.}"; }
FIND='{question: 1, fingerprint: $p.places[0].fingerprint, tickets: ["394", "PR #9"], places: [{side: "project:cand", loc: "cmd.md:4"}, {side: "project:line:main", loc: "cmd.md:8"}], condition: "A says always", effect: "B says never"}'
FIND0='{question: 2, fingerprint: $p.places[0].fingerprint, tickets: [$p.places[0].sides[] | .id as $i | ($p.sides[] | select(.id == $i) | .ticket) // "PR #1"], places: [$p.places[0].sides[] | {side: .id, loc: .path}], condition: "c", effect: "e"}'
jt() { jq -e "$1" "${2:-$P/pack.json}" >/dev/null 2>&1; }
led() { echo "$M/.agents/team/overlap/${1:-alfa}-${1:-alfa}-run1.json"; }
# route <team> <ticket> <entry id> → an overlap-finding of alfa's ledger in <team>'s inbox (prints its new/ path).
IB="$SRC/.claude/lib/team-inbox.sh"
route() {
  bash "$IB" --main "$M" write "$1" overlap-finding --from Supervisor --ticket "$2" --run "$1-run1" \
    --ref ".agents/team/overlap/alfa-alfa-run1.json" --message "entry $3: x" 2>/dev/null
}
# c1s <name> → case 1's tree: alfa and the line edit different sections of cmd.md.
c1s() {
  fx "$1"; clone alfa 394
  put "$(cl alfa)" cmd.md '# Cmd\n\n## A\na1 always\na2\n\n## B\nb1\nb2\n'
  line cmd.md '# Cmd\n\n## A\na1\na2\n\n## B\nb1 never\nb2\n'
  fetch
}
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

# 43 — the pack: places, sides with tickets, the merge order, the composed state, goals.
c1s c43; chk; d="$(dig)"; P="$D/pack"
pk --list "$d" --out "$P"
if ok "reader pack" 0 "pack: 1 places" "codex: not required"; then
  why=""
  jt ".digest == \"$d\"" || why="$why digest;"
  jt '.places | length == 1' || why="$why place count;"
  jt '.places[0].sides | map(.id) | (index("project:cand") != null and index("project:line:main") != null)' \
    || why="$why place sides;"
  jt '(.sides[] | select(.id == "project:cand") | .ticket) == "394"' || why="$why cand ticket;"
  jt '(.sides[] | select(.id == "project:line:main") | .ticket) == null' || why="$why line ticket;"
  jt '.order == ["project:line:main", "project:cand"]' || why="$why order;"
  jt '.places[0].states | (length == 1 and .[0].after == "project:cand")' || why="$why states;"
  sf="$P/$(jq -r '.places[0].states[0].files[0].file' "$P/pack.json")"
  grep -q 'a1 always' "$sf" 2>/dev/null && grep -q 'b1 never' "$sf" || why="$why composed file;"
  [ -f "$P/$(jq -r '.places[0].sides[] | select(.id == "project:cand") | .file' "$P/pack.json")" ] \
    || why="$why cand file;"
  grep -q 'line cmd.md' "$P/$(jq -r '.sides[] | select(.id == "project:line:main") | .goal' "$P/pack.json")" \
    2>/dev/null || why="$why line goal;"
  [ -z "$why" ] || bad "reader pack" "$why"
  pk --list "$d" --out "$P"; ok "reader pack" 2 "exists" || why=x
  pk --list wrong --out "$D/p2"; ok "reader pack" 3 "digest" || why=x
  [ -n "$why" ] || pass "reader pack"
fi

# 44 — a clean read clears the listed places; a second read of the same list is refused.
c1s c44; chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
rdr "$D/r.json"
rec --list "$d" --by op --note reader --reader "$D/r.json"
if ok "reader clean clears" 0 "recorded: reader clean r1"; then
  jt '.reviews[-1].reader.outcome == "clean" and (.reviews[-1].fingerprints | length == 1)' "$(led)" \
    || bad "reader clean clears" "ledger: $(cat "$(led)")"
  chk; ok "reader clean clears" 0 "overlap: reviewed — 1 places" || true
  rec --list "$d" --by op --note reader --reader "$D/r.json"
  ok "reader clean clears" 3 "nothing due" && pass "reader clean clears"
fi

# 45 — a valid finding is recorded, clears nothing, and the check names it.
c1s c45; chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
rdr "$D/r.json" ".verdict = \"findings\" | .findings = [$FIND]"
rec --list "$d" --by op --note reader --reader "$D/r.json"
if ok "reader findings" 3 "finding: 394 × PR #9" "recorded: reader findings r1"; then
  jt '.reviews[-1].reader.outcome == "findings" and .reviews[-1].fingerprints == []' "$(led)" \
    || bad "reader findings" "ledger: $(cat "$(led)")"
  chk; ok "reader findings" 3 "reader findings 1" "review due — 1 places" && pass "reader findings"
fi

# 46 — a finding without two tickets and two places of the listed pair is rejected, kept, not routed.
c1s c46; chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
rdr "$D/r.json" ".verdict = \"findings\" | .findings = [$FIND, ($FIND | .tickets = [\"394\"]),
  ($FIND | .tickets = [\"394\", \"#394\"]), ($FIND | .places = [.places[0]]),
  ($FIND | .places[1].side = \"project:cand\"), ($FIND | .tickets[0] = \"999\"),
  ($FIND | .places[0].loc = \"other.md:1\")]"
rec --list "$d" --by op --note reader --reader "$D/r.json"
if ok "finding without two tickets rejected" 3 "rejected: claude finding 2 — " "rejected: claude finding 3 — " \
  "rejected: claude finding 4 — " "rejected: claude finding 5 — " "rejected: claude finding 6 — " \
  "rejected: claude finding 7 — " "finding: 394 × PR #9"; then
  jt '(.reviews[-1].reader.findings | length == 1) and (.reviews[-1].reader.rejected | length == 6)' "$(led)" \
    && pass "finding without two tickets rejected" \
    || bad "finding without two tickets rejected" "ledger: $(cat "$(led)")"
fi

# 47 — a findings verdict whose every finding is rejected is no verdict.
c1s c47; chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
rdr "$D/r.json" ".verdict = \"findings\" | .findings = [($FIND | .tickets = [\"394\"])]"
rec --list "$d" --by op --note reader --reader "$D/r.json"
if ok "every finding rejected" 4 "every finding rejected"; then
  chk; ok "every finding rejected" 4 "overlap: unresolved — reader: every finding rejected" \
    && pass "every finding rejected"
fi

# 48 — two places that are not the side pair of the place the finding names are rejected.
fx c48; clone alfa 394; clone beta 395; clone gamma 396
put "$(cl alfa)" x.txt 'a\n'; put "$(cl beta)" x.txt 'b\n'; put "$(cl gamma)" x.txt 'g\n'
chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
rdr "$D/r.json" '.verdict = "findings" | .findings = [{question: 1,
  fingerprint: ($p.places[] | select(.sides | map(.id) | index("project:peer:beta") != null) | .fingerprint),
  tickets: ["395", "396"], places: [{side: "project:peer:beta", loc: "x.txt:1"},
  {side: "project:peer:gamma", loc: "x.txt:1"}], condition: "c", effect: "e"}]'
rec --list "$d" --by op --note reader --reader "$D/r.json"
ok "finding pair check" 4 "rejected: claude finding 1 — " "not the place's pair" "every finding rejected" \
  && pass "finding pair check"

# 49 — no verdict (a failed reader, unreadable output, a stale digest or order, an incomplete read)
# is recorded unresolved and keeps the merge refused; a valid clean read then clears.
c1s c49; chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
r49=0
rec --list "$d" --by op --note reader --reader-failed "rate limit"
ok "reader failed unresolved" 4 "recorded: reader unresolved r1 — rate limit" || r49=1
chk; ok "reader failed unresolved" 4 "overlap: unresolved — reader: rate limit" || r49=1
printf 'not json\n' > "$D/r.json"
rec --list "$d" --by op --note reader --reader "$D/r.json"; ok "reader failed unresolved" 4 "unreadable" || r49=1
rdr "$D/r.json" '.digest = "x"'
rec --list "$d" --by op --note reader --reader "$D/r.json"; ok "reader failed unresolved" 4 "digest" || r49=1
rdr "$D/r.json" 'del(.notes)'
rec --list "$d" --by op --note reader --reader "$D/r.json"; ok "reader failed unresolved" 4 "unreadable" || r49=1
rdr "$D/r.json" '.order |= reverse'
rec --list "$d" --by op --note reader --reader "$D/r.json"; ok "reader failed unresolved" 4 "order" || r49=1
rdr "$D/r.json" '.verdict = "incomplete" | .notes = ["question 4: no ticket.md for project:cand"]'
rec --list "$d" --by op --note reader --reader "$D/r.json"
ok "reader failed unresolved" 4 "reader incomplete: question 4" || r49=1
chk; ok "reader failed unresolved" 4 "overlap: unresolved — reader: reader incomplete" || r49=1
rdr "$D/r.json"
rec --list "$d" --by op --note reader --reader "$D/r.json"; ok "reader failed unresolved" 0 || r49=1
chk; ok "reader failed unresolved" 0 || r49=1
[ "$r49" = 1 ] || pass "reader failed unresolved"

# c50t <name> → alfa and the line both edit a hook, a settings template, the regression runner, a
# plugin hook module and the wcag runner; packed at $P with digest $d.
C50="$(printf '%s\n' .claude/hooks/guard-x.sh .claude/team/sessions/x.settings.json.tmpl \
  .claude/lib/regression/run.mjs .claude/skills/x/hooks/register.tsx .claude/skills/wcag-audit/runner/audit.mjs)"
c50t() {
  local f
  fx "$1"; clone alfa 394
  for f in $C50; do put "$(cl alfa)" "$f" 'alfa\n'; line "$f" 'line\n'; done
  fetch; chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
}

# 50 — a shared hook, settings file or runner requires the Codex reader; a shared document does not.
c50t c50
# shellcheck disable=SC2086
if ok "codex trigger" 0 "codex: required — " $C50; then
  rdr "$D/r.json"
  rec --list "$d" --by op --note reader --reader "$D/r.json"
  if ok "codex trigger" 2 "codex reader required" && [ ! -f "$(led)" ]; then
    fx c50b; clone alfa 394
    put "$(cl alfa)" docs/guarded-writes.md 'alfa\n'; line docs/guarded-writes.md 'line\n'
    fetch; chk; P="$D/pack"; pk --list "$(dig)" --out "$P"
    ok "codex trigger" 0 "codex: not required" && pass "codex trigger"
  else
    bad "codex trigger" "refusal wrote a ledger"
  fi
fi

# 51 — the Codex reader's absence is recorded and shown; its finding counts; its gap is unresolved.
c50t c51; r51=0
rdr "$D/r.json"
rec --list "$d" --by op --note reader --reader "$D/r.json" --codex-absent "codex not on PATH"
ok "codex absent recorded" 0 "codex absent — codex not on PATH" || r51=1
chk; ok "codex absent recorded" 0 "overlap: reviewed — " "· codex absent — codex not on PATH" || r51=1
c50t c51b
rdr "$D/r.json"; rdr "$D/cx.json" ".verdict = \"findings\" | .findings = [$FIND0]"
rec --list "$d" --by op --note reader --reader "$D/r.json" --codex "$D/cx.json"
ok "codex absent recorded" 3 "finding: " "(codex)" || r51=1
printf '{}\n' > "$D/cx.json"
rec --list "$d" --by op --note reader --reader "$D/r.json" --codex "$D/cx.json"
ok "codex absent recorded" 0 "codex absent — codex output invalid" || r51=1
c50t c51c
rdr "$D/r.json"; rdr "$D/cx.json" '.verdict = "incomplete" | .notes = ["question 3: no merge order for the hook"]'
rec --list "$d" --by op --note reader --reader "$D/r.json" --codex "$D/cx.json"
ok "codex absent recorded" 4 "codex incomplete: question 3" || r51=1
chk; ok "codex absent recorded" 4 || r51=1
c50t c51d
rdr "$D/r.json"; rdr "$D/cx.json" '.verdict = "incomplete" | .notes = [""]'
rec --list "$d" --by op --note reader --reader "$D/r.json" --codex "$D/cx.json"
ok "codex absent recorded" 4 "codex incomplete: no reason given" || r51=1
[ "$r51" = 1 ] || pass "codex absent recorded"

# 53 — a clean read clears only the places: the list's unreadable side keeps the check unresolved.
fx c53; clone alfa 394; clone beta 395; clone gamma 396
rm "$M/.agents/team/anchors/gamma.json"
jq -n --arg c "$D/main-delta" '{team: "delta", ticket: "397", branch: "feat/397-x", line: "main", clone: $c}' \
  > "$M/.agents/team/anchors/delta.json"
put "$(cl alfa)" x.txt 'x\n'; put "$(cl beta)" x.txt 'b\n'
chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
if ok "unresolved side kept" 0 && jt '.unresolved | length == 2'; then
  rdr "$D/r.json"
  rec --list "$d" --by op --note reader --reader "$D/r.json"
  if ok "unresolved side kept" 0 "unresolved entries remain: 2"; then
    chk
    ok "unresolved side kept" 4 "overlap: unresolved — peer" \
      && { printf '%s\n' "$OUT" | grep -q '^file: x\.txt.*\[reviewed\]$' \
      || bad "unresolved side kept" "x.txt not reviewed; out: $OUT"; } && pass "unresolved side kept"
  fi
else
  bad "unresolved side kept" "pack unresolved; out: $OUT"
fi

# 54 — a landed starter half before the push: the pack reads M (the hand resolution), its delta
# M^1..M, and the composed state starts from M.
fx c54 starter; clone alfa 394
put "$(cl alfa)" x.txt 'x\n'
WA="$D/AI_Coding_Starter-alfa-394"
git -C "$ST" worktree add -q "$WA" -b feat/394-s --no-track main && put "$WA" s.md 's1 alfa\ns2\ns3\n'
put "$ST" s.md 's1\ns2\ns3 line\n' && git -C "$ST" push -q origin main || die "c54 line"
git -C "$ST" merge -q --no-ff --no-commit "$(git -C "$WA" rev-parse HEAD)" >/dev/null 2>&1
printf 's1 alfa\ns2 resolved\ns3 line\n' > "$ST/s.md"
git -C "$ST" add s.md && git -C "$ST" commit -qm "land alfa" || die "c54 land"
MS="$(git -C "$ST" rev-parse HEAD)"; TS="$(git -C "$ST" rev-parse origin/main)"
chk --starter-merge "$MS" --starter-target "$TS"; d="$(dig)"; P="$D/pack"
if ok "landed starter pack" 3 "file: s.md — starter:cand: s.md" && [ -n "$d" ]; then
  pk --starter-merge "$MS" --starter-target "$TS" --list "$d" --out "$P"
  q='.places[] | select(.name == "s.md")'
  if ok "landed starter pack" 0; then
    why=""
    grep -q resolved "$P/$(jq -r "$q | .sides[] | select(.id == \"starter:cand\") | .file" "$P/pack.json")" \
      2>/dev/null || why="$why cand file;"
    grep -q resolved "$P/$(jq -r "$q | .states[0].files[0].file" "$P/pack.json")" 2>/dev/null \
      || why="$why composed state;"
    df="$P/$(jq -r "$q | .sides[] | select(.id == \"starter:cand\") | .diff" "$P/pack.json")"
    grep -q '^+s2 resolved' "$df" 2>/dev/null && ! grep -q '^-s3 line' "$df" || why="$why cand diff;"
    [ -z "$why" ] && pass "landed starter pack" || bad "landed starter pack" "$why"
  fi
fi

# 56 — composed states follow a rename and a deletion, side files are byte-exact, and the pack
# writes no object or ref into any repository.
snapobj() {
  local r
  for r in "$O" "$LW/.git" "$(cl alfa)/.git" "$M/.git"; do
    find "$r/objects" -type f | sort; git --git-dir="$r" for-each-ref
  done
}
r56=0
fx c56; clone alfa 394
git -C "$LW" mv cmd.md cmd2.md && git -C "$LW" commit -qm rename && git -C "$LW" push -q origin main || die "c56"
put "$(cl alfa)" cmd.md '# Cmd\n\n## A\na1 always\na2\n\n## B\nb1\nb2\n'
fetch; chk; d="$(dig)"; P="$D/pack"
before="$(snapobj)"
pk --list "$d" --out "$P"; ok "composed rename and delete" 0 || r56=1
[ "$before" = "$(snapobj)" ] || { r56=1; bad "composed rename and delete" "pack wrote an object or ref"; }
jt '.places[0].states[-1].files[0].path == "cmd2.md"' || { r56=1; bad "composed rename and delete" "rename state"; }
df="$P/$(jq -r '.places[0].sides[] | select(.id == "project:line:main") | .diff' "$P/pack.json")"
grep -q '^rename from cmd.md' "$df" 2>/dev/null && grep -q '^rename to cmd2.md' "$df" && ! grep -q '^+# Cmd' "$df" \
  || { r56=1; bad "composed rename and delete" "rename diff: $(cat "$df" 2>&1)"; }
fx c56b starter; clone alfa 394
put "$(cl alfa)" x.txt 'x\n'
WA="$D/AI_Coding_Starter-alfa-394"; sb="$(git -C "$ST" rev-parse main)"
git -C "$ST" worktree add -q "$WA" -b feat/394-s --no-track main && put "$WA" h.sh 'helper() {\n  :\n}\n'
put "$ST" s.md 's1\ns2\ns3 pre\n'
tip="$(git -C "$WA" rev-parse HEAD)"
git -C "$ST" merge -q --no-ff -m "land alfa" "$tip" && git -C "$ST" push -q origin main || die "c56b land"
mkdir -p "$M/.agents/team/overlap"
jq -n --arg t "$tip" --arg b "$sb" --arg m "$(git -C "$ST" rev-parse HEAD)" \
  '{team: "alfa", run: "alfa-run1", tip: $t, base: $b, M: $m}' > "$M/.agents/team/overlap/alfa-alfa-run1.starter.json"
git -C "$ST" rm -q h.sh && git -C "$ST" commit -qm "drop h.sh" && git -C "$ST" push -q origin main || die "c56b drop"
chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"; ok "composed rename and delete" 0 || r56=1
jt '.places[] | select(.name == "h.sh") | .states[-1].files[0] | (.state == "deleted" and .file == null)' \
  || { r56=1; bad "composed rename and delete" "deleted state: $(cat "$P/pack.json" 2>&1)"; }
fx c56c; clone alfa 394
put "$(cl alfa)" bin.dat '\xff\xfealfa\n'; line bin.dat '\xff\xfeline\n'
fetch; chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"; ok "composed rename and delete" 0 || r56=1
for i in 0 1; do
  b="$(jq -r ".places[0].sides[$i].blob" "$P/pack.json")"; f="$(jq -r ".places[0].sides[$i].file" "$P/pack.json")"
  git -C "$(cl alfa)" cat-file blob "$b" > "$D/blob.$i" 2>/dev/null
  cmp -s "$D/blob.$i" "$P/$f" || { r56=1; bad "composed rename and delete" "side $i bytes differ"; }
done
[ "$r56" = 1 ] || pass "composed rename and delete"

# 57 — the newest read of a place decides it; a changed order rereads; a manual ruling clears.
r57=0
fx c57; clone alfa 394; clone beta 395
put "$(cl alfa)" x.txt 'a\n'; put "$(cl beta)" x.txt 'b\n'
chk; d="$(dig)"; P="$D/pack"
pk --order project:cand,project:peer:beta --list "$d" --out "$P"; rdr "$D/r.json"
rec --order project:cand,project:peer:beta --list "$d" --by op --note reader --reader "$D/r.json"
ok "changed order rereads" 0 || r57=1
chk; ok "changed order rereads" 0 || r57=1
P="$D/pack2"; pk --order project:peer:beta,project:cand --list "$d" --out "$P"; ok "changed order rereads" 0 || r57=1
rdr "$D/r.json" ".verdict = \"findings\" | .findings = [$FIND0]"
rec --order project:peer:beta,project:cand --list "$d" --by op --note reader --reader "$D/r.json"
ok "changed order rereads" 3 || r57=1
chk; ok "changed order rereads" 3 "reader findings 1" || r57=1
put "$(cl alfa)" y.txt 'a\n'; put "$(cl beta)" y.txt 'b\n'
chk; ok "changed order rereads" 3 "reader findings 1" || r57=1
! printf '%s\n' "$OUT" | grep -q '^file: x\.txt.*\[reviewed\]' || { r57=1; bad "changed order rereads" "x.txt reviewed"; }
P="$D/pack3"; pk --list "$(dig)" --out "$P"; jt '.places | length == 2' || { r57=1; bad "changed order rereads" "pack3"; }
chk; rec --list "$(dig)" --by Advisor --note ruling; ok "changed order rereads" 0 || r57=1
chk; ok "changed order rereads" 0 || r57=1
pk --order project:cand --list "$(dig)" --out "$D/pack4"
ok "changed order rereads" 2 "--order must list each side once" || r57=1
line x.txt 'l\n'; fetch; chk
pk --order project:cand,project:line:main,project:peer:beta --list "$(dig)" --out "$D/pack5"
ok "changed order rereads" 2 "--order must list each side once" || r57=1
[ "$r57" = 1 ] || pass "changed order rereads"

# 58 — composed states follow the merge order with the receiving tree's attributes.
r58=0
fx c58; line x.txt 'l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\n'; clone alfa 394; clone beta 395
line x.txt 'L1 line\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\n'
put "$(cl alfa)" x.txt 'l1\nl2\nl3\nl4\nL5 alfa\nl6\nl7\nl8\nl9\n'
put "$(cl alfa)" .gitattributes '.agents/memory/errors.md merge=union\nx.txt merge=union\n'
put "$(cl beta)" x.txt 'l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nL9 beta\n'
fetch; chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
q='.places[] | select(.kind == "file" and (.sides | map(.id) | index("project:peer:beta") != null))'
if ok "composed in merge order" 0 && jt "$q | .states | (length == 2 and .[0].after == \"project:cand\" and .[1].after == \"project:peer:beta\")"; then
  s1="$P/$(jq -r "$q | .states[0].files[0].file" "$P/pack.json")"
  s2="$P/$(jq -r "$q | .states[1].files[0].file" "$P/pack.json")"
  grep -q 'L1 line' "$s1" && grep -q 'L5 alfa' "$s1" && ! grep -q 'L9 beta' "$s1" || { r58=1; bad "composed in merge order" "state 1"; }
  grep -q 'L1 line' "$s2" && grep -q 'L5 alfa' "$s2" && grep -q 'L9 beta' "$s2" || { r58=1; bad "composed in merge order" "state 2"; }
else
  r58=1; bad "composed in merge order" "states: $(cat "$P/pack.json" 2>&1)"
fi
fx c58b; line f.txt 'f\n'; clone alfa 394
line f.txt 'line\n'
put "$(cl alfa)" f.txt 'alfa\n'
put "$(cl alfa)" .gitattributes '.agents/memory/errors.md merge=union\nf.txt merge=union\n'
fetch; chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
jt '.places[] | select(.name == "f.txt") | .states[0].files[0].conflict == true' \
  || { r58=1; bad "composed in merge order" "no conflict under the target's attributes"; }
[ "$r58" = 1 ] || pass "composed in merge order"

# 59 — a run's goal: ticket.md, else the order brief's ## Ticket for that ticket, else --goal.
r59=0
c1s c59; chk; d="$(dig)"
printf 'ticket: 394\nwritten_at: x\n\n## Ticket\n\n# T\n## Problem\ncrit-xyz\n\n## Not ordered\nnone\n' \
  > "$(cl alfa)/.agents/team/order-brief.md"
P="$D/pack"; pk --list "$d" --out "$P"
grep -q crit-xyz "$P/$(jq -r '.sides[] | select(.id == "project:cand") | .goal' "$P/pack.json")" 2>/dev/null \
  || { r59=1; bad "jira goal from brief" "brief goal; out: $OUT"; }
printf 'ticket: 999\n\n## Ticket\ncrit-xyz\n' > "$(cl alfa)/.agents/team/order-brief.md"
P="$D/pack2"; pk --list "$d" --out "$P"; ok "jira goal from brief" 0 "goal: missing — project:cand" || r59=1
grep -q 'no ticket goal' "$P/$(jq -r '.sides[] | select(.id == "project:cand") | .goal' "$P/pack.json")" 2>/dev/null \
  || { r59=1; bad "jira goal from brief" "missing goal text"; }
rm "$(cl alfa)/.agents/team/order-brief.md"; printf 'crit-abc\n' > "$D/goal.md"
P="$D/pack3"; pk --goal "project:cand=$D/goal.md" --list "$d" --out "$P"
grep -q crit-abc "$P/$(jq -r '.sides[] | select(.id == "project:cand") | .goal' "$P/pack.json")" 2>/dev/null \
  || { r59=1; bad "jira goal from brief" "--goal; out: $OUT"; }
[ "$r59" = 1 ] || pass "jira goal from brief"

# 60 — a read of other composition inputs is stale; the composition never runs a clone's merge driver.
r60=0
c1s c60; chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
rdr "$D/old.json"; rdr "$D/r.json" '.evidence = "x"'
rec --list "$d" --by op --note reader --reader "$D/r.json"; ok "evidence and isolation" 4 "reader evidence is stale" || r60=1
# A glob, not the file's name: a line naming cmd.md would be a contract place of its own.
line .gitattributes '.agents/memory/errors.md merge=union\n*.md merge=union\n'; fetch; chk
[ "$(dig)" = "$d" ] || { r60=1; bad "evidence and isolation" "attribute commit changed the list"; }
rec --list "$d" --by op --note reader --reader "$D/old.json"; ok "evidence and isolation" 4 "stale" || r60=1
P="$D/pack2"; pk --list "$d" --out "$P"; rdr "$D/r.json"
line z.txt 'z\n'; fetch
rec --list "$d" --by op --note reader --reader "$D/r.json"; ok "evidence and isolation" 0 "recorded: reader clean" || r60=1
c1s c60b
git -C "$(cl alfa)" config merge.mark.driver "touch $D/driver-ran"
line .gitattributes '.agents/memory/errors.md merge=union\n*.md merge=mark\n'; fetch
chk; P="$D/pack"; pk --list "$(dig)" --out "$P"; ok "evidence and isolation" 0 || r60=1
[ ! -e "$D/driver-ran" ] || { r60=1; bad "evidence and isolation" "a clone merge driver ran"; }
[ "$r60" = 1 ] || pass "evidence and isolation"

# 61 — a contract place lists both endpoints in every composed state, in either merge order.
r61=0
fx c61; clone alfa 394; clone beta 395
put "$(cl beta)" lib/producer.sh 'do_thing() {\n  echo v2\n}\n'
put "$(cl alfa)" consumer.sh 'bash lib/producer.sh\n'
chk; d="$(dig)"
for o in project:cand,project:peer:beta project:peer:beta,project:cand; do
  P="$D/pack-$o"; pk --order "$o" --list "$d" --out "$P"; ok "contract endpoints per state" 0 || r61=1
  q='[.places[] | select(.kind == "contract") | .states[]]'
  jt "$q | length > 0 and all(.[]; (.files | map(.path) | index(\"lib/producer.sh\") != null and index(\"consumer.sh\") != null))" \
    && jt "$q | .[-1].files | all(.[]; .file != null)" || { r61=1; bad "contract endpoints per state" "$o: $(cat "$P/pack.json" 2>&1)"; }
  for f in $(jq -r "$q | .[].files[].file | select(. != null)" "$P/pack.json"); do
    [ -f "$P/$f" ] || { r61=1; bad "contract endpoints per state" "$o: missing $f"; }
  done
done
[ "$r61" = 1 ] || pass "contract endpoints per state"

# 62 — a clean read under a planned order other than the default clears the check too — unless
#      that order lands another unmerged run before the candidate.
r62=0
fx c62; clone alfa 394; clone beta 395; clone gamma 396
put "$(cl alfa)" x.txt 'a\n'; put "$(cl beta)" x.txt 'b\n'; put "$(cl gamma)" x.txt 'g\n'
chk; d="$(dig)"; pk --list "$d" --out "$D/pack0"
o="$(jq -r '[.order[0]] + (.order[1:] | reverse) | join(",")' "$D/pack0/pack.json")"
P="$D/pack"; pk --order "$o" --list "$d" --out "$P"; rdr "$D/r.json"
rec --order "$o" --list "$d" --by op --note reader --reader "$D/r.json"
ok "planned order clears" 0 "recorded: reader clean r1" || r62=1
chk; ok "planned order clears" 0 "overlap: reviewed — 2 places" || r62=1
fx c62b; clone alfa 394; clone beta 395
put "$(cl alfa)" x.txt 'a\n'; put "$(cl beta)" x.txt 'b\n'
chk; d="$(dig)"; P="$D/pack"
pk --order project:peer:beta,project:cand --list "$d" --out "$P"; rdr "$D/r.json"
rec --order project:peer:beta,project:cand --list "$d" --by op --note reader --reader "$D/r.json"
ok "planned order clears" 0 "recorded: reader clean r1" || r62=1
chk; ok "planned order clears" 3 "lands project:peer:beta first" || r62=1
[ "$r62" = 1 ] || pass "planned order clears"

# 63 — a line side with no due place gets no line history as its goal.
fx c63; clone alfa 394; clone beta 395
put "$(cl alfa)" x.txt 'a\n'; put "$(cl beta)" x.txt 'b\n'
line z.txt 'z\n'; fetch
chk; P="$D/pack"; pk --list "$(dig)" --out "$P"
g="$(jq -r '.sides[] | select(.id == "project:line:main") | .goal' "$P/pack.json" 2>/dev/null)"
if ok "line goal listed paths" 0 && [ -n "$g" ] && [ -f "$P/$g" ] && ! grep -q 'line z.txt' "$P/$g"; then
  pass "line goal listed paths"
else
  bad "line goal listed paths" "goal '$g': $(cat "$P/$g" 2>&1); out: $OUT"
fi

# 64 — a heading that starts with a slash is a symbol place the pack carries, not an unsafe path.
fx c64; clone alfa 394; clone beta 395
put "$(cl alfa)" docs/ref.md '# Ref\n\n## /x tool\nalfa\n\n## Regression cadence\nweekly\n\nusage --quiet here\nrun do_sync first\n'
put "$(cl beta)" docs/ref.md '# Ref\n\n## Regression cadence\nweekly\n\nusage --quiet here\nrun do_sync first\n\n## /x tool\nbeta\n'
chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
if ok "slash heading packed" 0 && jt '(.places | map(.name) | index("/x tool") != null) and (.notes == [])'; then
  pass "slash heading packed"
else
  bad "slash heading packed" "$(cat "$P/pack.json" 2>&1)"
fi

# 65 — a deferral to the peer that took the finding clears the candidate; the peer's check prints
#      it and stays due until its whole list is read clean (or, with no shared place left, ruled).
r65=0; L65="deferral clears the candidate"
fx c65; clone alfa 394; clone beta 395
put "$(cl alfa)" x.txt 'a\n'; put "$(cl beta)" x.txt 'b\n'
chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
rdr "$D/r.json" ".verdict = \"findings\" | .findings = [$FIND0]"
rec --list "$d" --by op --note reader --reader "$D/r.json"; ok "$L65" 3 "recorded: reader findings r1" || r65=1
f="$(route beta 395 r1)"
rec --list "$d" --by Supervisor --note "beta adds the read" --defer-to beta
ok "$L65" 3 "refused: beta has not taken finding r1" || r65=1
jt '.reviews | length == 1' "$(led)" || { r65=1; bad "$L65" "a refused deferral wrote: $(cat "$(led)")"; }
bash "$IB" --main "$M" done beta "$f" >/dev/null || die "c65 done"
rec --list "$d" --by Supervisor --note "beta adds the read" --defer-to beta
ok "$L65" 0 "recorded: deferred r2 → beta (#395) · findings 1" || r65=1
jt '.reviews[-1].deferred.ticket == "395" and (.reviews[-1].deferred.entries == ["r1"])' "$(led)" \
  || { r65=1; bad "$L65" "deferral entry: $(cat "$(led)")"; }
chk; ok "$L65" 0 "overlap: reviewed" || r65=1
TM=beta chk; ok "$L65" 3 "deferred: 394 r2 — " "deferred findings 1" && no "$L65" "[reviewed]" || r65=1
TM=beta chk; db="$(dig)"; P="$D/packb"; TM=beta pk --list "$db" --out "$P"; rdr "$D/rb.json"
TM=beta rec --list "$db" --by op --note reader --reader "$D/rb.json"
ok "$L65" 0 "settled: deferred 394 r2" || r65=1
jt '.reviews[-1].settles == ["alfa-alfa-run1.json#r2"]' "$(led beta)" \
  || { r65=1; bad "$L65" "settles: $(cat "$(led beta)" 2>&1)"; }
TM=beta chk; ok "$L65" 0 && no "$L65" "deferred:" || r65=1
fx c65b; clone alfa 394; clone beta 395
put "$(cl alfa)" x.txt 'a\n'; put "$(cl beta)" x.txt 'b\n'
chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
rdr "$D/r.json" ".verdict = \"findings\" | .findings = [$FIND0]"
rec --list "$d" --by op --note reader --reader "$D/r.json"
f="$(route beta 395 r1)"; bash "$IB" --main "$M" done beta "$f" >/dev/null || die "c65b done"
rec --list "$d" --by Supervisor --note "beta adds the read" --defer-to beta; ok "$L65" 0 "recorded: deferred r2" || r65=1
git -C "$(cl beta)" rm -q x.txt || die "c65b rm"
git -C "$(cl beta)" commit -qm drop || die "c65b commit"
TM=beta chk; ok "$L65" 3 "deferred findings 1 · no shared place left" "list: " || r65=1
TM=beta rec --list "$(dig)" --by Advisor --note "ruling: moot"; ok "$L65" 0 "settled: deferred 394 r2" || r65=1
TM=beta chk; ok "$L65" 0 || r65=1
[ "$r65" = 1 ] || pass "$L65"

# 66 — a deferral is refused when a finding names a third ticket, with a reader, or to a non-peer.
r66=0; L66="deferral refusals"
FINDS='def fs($s): ($p.places[] | select(.sides | map(.id) | index($s) != null)) as $q
  | {question: 2, fingerprint: $q.fingerprint, tickets: [$q.sides[] | .id as $i | ($p.sides[] | select(.id == $i) | .ticket)],
     places: [$q.sides[] | {side: .id, loc: .path}], condition: "c", effect: "e"};'
fx c66; clone alfa 394; clone beta 395; clone gamma 396
put "$(cl alfa)" x.txt 'a\n'; put "$(cl beta)" x.txt 'b\n'; put "$(cl gamma)" x.txt 'g\n'
chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
rdr "$D/r.json" "$FINDS .verdict = \"findings\" | .findings = [fs(\"project:peer:beta\"), fs(\"project:peer:gamma\")]"
rec --list "$d" --by op --note reader --reader "$D/r.json"; ok "$L66" 3 "recorded: reader findings r1" || r66=1
f="$(route beta 395 r1)"; bash "$IB" --main "$M" done beta "$f" >/dev/null || die "c66 done"
rec --list "$d" --by Supervisor --note n --defer-to beta; ok "$L66" 3 "refused: finding r1" "396" || r66=1
jt '.reviews | length == 1' "$(led)" || { r66=1; bad "$L66" "a refused deferral wrote"; }
rec --list "$d" --by op --note n --defer-to beta --reader "$D/r.json"; ok "$L66" 2 || r66=1
rec --list "$d" --by op --note n --defer-to zeta; ok "$L66" 3 "not a peer" || r66=1
# the third ticket's place leaves the list: its finding is moot and no longer refuses the deferral
git -C "$(cl gamma)" rm -q x.txt || die "c66 rm"
git -C "$(cl gamma)" commit -qm drop || die "c66 commit"
chk; rec --list "$(dig)" --by Supervisor --note n --defer-to beta
ok "$L66" 0 "recorded: deferred r2 → beta (#395) · findings 1" || r66=1
[ "$r66" = 1 ] || pass "$L66"

# 67 — a peer that commits to a listed place during the read: the read is reproduced from the
#      pack's pinned peers and recorded against the current list, the moved place named.
r67=0; L67="peer-only drift accepted"
fx c67; clone alfa 394; clone beta 395
put "$(cl alfa)" x.txt 'a\n'; put "$(cl beta)" x.txt 'b\n'
chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"; rdr "$P/claude.json"
put "$(cl beta)" x.txt 'b2\n'
rec --list "$d" --by op --note reader --reader "$P/claude.json"
ok "$L67" 0 "drift: file: x.txt" "project:peer:beta" "recorded: reader clean r1" || r67=1
jt '.reviews[-1].drift.read_digest == "'"$d"'"' "$(led)" || { r67=1; bad "$L67" "drift: $(cat "$(led)" 2>&1)"; }
chk; ok "$L67" 0 "overlap: reviewed" || r67=1
fx c67b; clone alfa 394; clone beta 395
put "$(cl alfa)" x.txt 'a\n'; put "$(cl beta)" x.txt 'b\n'
chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"
rdr "$P/claude.json" ".verdict = \"findings\" | .findings = [$FIND0]"
put "$(cl beta)" x.txt 'b2\n'
rec --list "$d" --by op --note reader --reader "$P/claude.json"; ok "$L67" 3 "recorded: reader findings r1" || r67=1
chk; ok "$L67" 3 "reader findings 1" || r67=1
[ "$r67" = 1 ] || pass "$L67"

# 68 — any other change during the read is still refused: a new place, the candidate's side, or a
#      reader with no pack.json beside it.
r68=0; L68="drift refusals"
fx c68; clone alfa 394; clone beta 395
put "$(cl alfa)" x.txt 'a\n'; put "$(cl alfa)" y.txt 'a\n'; put "$(cl beta)" x.txt 'b\n'
chk --save-list; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"; rdr "$P/claude.json"
put "$(cl beta)" y.txt 'b\n'
rec --list "$d" --by op --note reader --reader "$P/claude.json"
ok "$L68" 3 "refused: digest" "not a peer-only change" "new: file: y.txt" || r68=1
[ ! -f "$(led)" ] || { r68=1; bad "$L68" "new place: a ledger was written"; }
fx c68b; clone alfa 394; clone beta 395
put "$(cl alfa)" x.txt 'a\n'; put "$(cl beta)" x.txt 'b\n'
chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"; rdr "$P/claude.json"
put "$(cl alfa)" x.txt 'a2\n'
rec --list "$d" --by op --note reader --reader "$P/claude.json"
ok "$L68" 3 "refused: digest" "not a peer-only change" || r68=1
fx c68c; clone alfa 394; clone beta 395
put "$(cl alfa)" x.txt 'a\n'; put "$(cl beta)" x.txt 'b\n'
chk; d="$(dig)"; P="$D/pack"; pk --list "$d" --out "$P"; rdr "$P/claude.json"
put "$(cl beta)" x.txt 'b2\n'; cp "$P/claude.json" "$D/r.json"
rec --list "$d" --by op --note reader --reader "$D/r.json"; ok "$L68" 3 "refused: digest" || r68=1
[ "$r68" = 1 ] || pass "$L68"

# 55 — the contract text carries the reader step, its routing and the lead's reactions.
checks=$((checks + 1)); why=""
for l in '### Cross-run reader' 'team-overlap.sh pack' 'subagent_type: overlap-reader' '--reader-failed' \
  '--codex-absent' 'overlap-finding' 'nierozstrzygnięte — <why>' 'SANDBOX=read-only' 'recorded: reader findings r<n>'; do
  grep -qF -- "$l" "$SRC/.agents/reference/roles/supervisor.md" || why="$why supervisor.md lacks '$l';"
done
grep -qF 'Cross-run reader' "$SRC/.agents/reference/supervisor-sessions.md" || why="$why supervisor-sessions.md;"
grep -qF 'roles/supervisor.md → Cross-run reader' "$SRC/.agents/reference/team-pipeline.md" \
  && ! grep -qF 'by hand until then' "$SRC/.agents/reference/team-pipeline.md" || why="$why team-pipeline.md;"
for f in .agents/reference/team-lead.md .claude/team/prompts/teamlead.md; do
  grep -qF 'overlap-finding' "$SRC/$f" && grep -qF 'overlap finding disputed' "$SRC/$f" || why="$why $f;"
  # A ready run's answer: resolved (never decision close), then handed to the Supervisor.
  for l in 'team-verdict.sh decision resolved --for teamlead-notes.md --decision d-<n>' \
    'decisions/d-<n>.md --message "overlap finding answered — <answer>' 'never `decision close`'; do
    grep -qF -- "$l" "$SRC/$f" || why="$why $f lacks '$l';"
  done
done
for l in 'overlap finding answered — close' 'overlap finding answered — merge-with-follow-up' \
  'gh pr close <id>' '<KEY>' '--takeover' 'team-next.sh --abandoned' '/create-task' \
  '--by Operator --note "merge with follow-up <new key> — r<n>"' \
  'covers every outstanding finding of that list' 'peer only on the runner'"'"'s `closed.json`' \
  'before the restarted run'"'"'s merge check'; do
  grep -qF -- "$l" "$SRC/.agents/reference/roles/supervisor.md" || why="$why supervisor.md lacks '$l';"
done
[ -z "$why" ] && pass "reader contract text" || bad "reader contract text" "$why"

# 69 — the pool rule and the two record forms (deferral, peer-only drift) are in the contract.
checks=$((checks + 1)); why=""
for l in '## Pool' '## Pool decisions' '--defer-to' 'an Advisor first' 'drift: ' 'deferred: ' 'Razem'; do
  grep -qF -- "$l" "$SRC/.agents/reference/roles/supervisor.md" || why="$why supervisor.md lacks '$l';"
done
for l in '--defer-to' 'deferred: ' 'drift: '; do
  grep -qF -- "$l" "$SRC/.agents/reference/team-pipeline.md" || why="$why team-pipeline.md lacks '$l';"
done
grep -qF -- '--defer-to' "$SRC/.agents/reference/team-lead.md" || why="$why team-lead.md lacks '--defer-to';"
[ -z "$why" ] && pass "pool contract text" || bad "pool contract text" "$why"

# 52 — the reader agent is pinned, read-only, its schema closed, both files team-owned.
A="$SRC/.claude/agents/overlap-reader.md"; SCH="$SRC/.claude/team/overlap-reader.schema.json"
MF="$SRC/.claude/team/manifest.txt"
checks=$((checks + 1)); why=""
for l in 'name: overlap-reader' 'model: claude-opus-5-5' 'effort: high' 'tools: Read, Glob, Grep'; do
  grep -qx -- "$l" "$A" 2>/dev/null || why="$why missing '$l';"
done
! grep -q '^tools:.*Bash' "$A" 2>/dev/null || why="$why Bash on the tools line;"
jq -e '.required | index("findings") and index("digest") and index("order")' "$SCH" >/dev/null 2>&1 \
  || why="$why schema required keys;"
for l in 'own .claude/agents/overlap-reader.md' 'own .claude/team/overlap-reader.schema.json'; do
  grep -qx -- "$l" "$MF" || why="$why manifest lacks '$l';"
done
[ -z "$why" ] && pass "reader agent pin" || bad "reader agent pin" "$why"

# 69 — #584: every record holds the one ledger lock of the main checkout (a kernel flock): a held
# lock refuses after TEAM_OVERLAP_LOCK_SECS, a released one lets the writer through, and a holder
# killed with -9 leaves nothing to reclaim — two concurrent writers both land.
r69=0; L69="#584 record lock serializes writers"
c1s c69; chk; d="$(dig)"; LK="$M/.agents/team/overlap/.record.lock"; mkdir -p "$M/.agents/team/overlap"
hold() {  # hold <secs> <flag file> — a background holder of the lock → HP
  python3 -I -c 'import fcntl, os, sys, time
fd = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o600); fcntl.flock(fd, fcntl.LOCK_EX)
open(sys.argv[2], "w").close(); time.sleep(float(sys.argv[3]))' "$LK" "$2" "$1" & HP=$!
  local i=0; while [ ! -e "$2" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
}
hold 3 "$D/held1"
TEAM_OVERLAP_LOCK_SECS=1 rec --list "$d" --by op --note "while held"; ok "$L69" 3 "refused: the overlap ledger is locked" || r69=1
TEAM_OVERLAP_LOCK_SECS=5 rec --list "$d" --by op --note "after release"; ok "$L69" 0 "recorded:" || r69=1
wait "$HP" 2>/dev/null
hold 30 "$D/held2"; kill -9 "$HP" 2>/dev/null; wait "$HP" 2>/dev/null
( cd "$M" && bash "$CLI" record alfa --list "$d" --by op --note "writer a" ) > "$D/wa.out" 2>&1 & P1=$!
( cd "$M" && bash "$CLI" record alfa --list "$d" --by op --note "writer b" ) > "$D/wb.out" 2>&1 & P2=$!
wait "$P1"; A1=$?; wait "$P2"; A2=$?; checks=$((checks + 1))
[ "$A1" = 0 ] && [ "$A2" = 0 ] && jt '[.reviews[] | select(.note == "writer a" or .note == "writer b")] | length == 2' "$(led)" \
  && ! jt '[.reviews[] | select(.note == "while held")] | length > 0' "$(led)" \
  || { r69=1; bad "$L69" "concurrent writers: $A1 $A2 $(cat "$D/wa.out" "$D/wb.out")"; }
[ "$r69" = 1 ] || pass "$L69"

echo "team-overlap-test: $checks checks"
[ "$fail" = 0 ] || { echo "team-overlap-test: FAIL"; exit 1; }
echo "team-overlap-test: all passed"
