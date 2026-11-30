#!/usr/bin/env bash
# CLI test of .claude/lib/qa-ledger.sh — the tree-state id (worktree vs commit, invalidation, the
# post-check set, the fail-closed cases), the record path guard (`target`) and the qa-ledger:v1
# record check (every refusal reason). Each case runs in a throwaway fixture repo.
#
# Usage: bash .claude/lib/tests/qa-ledger-test.sh [root]   (default: this checkout)
set -u
# Absolute before any case changes into its fixture repo — a relative root would resolve there.
ROOT="$(cd "${1:-$(dirname "$0")/../../..}" && pwd)" || exit 1
QL="$ROOT/.claude/lib/qa-ledger.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

FAILS=()
N=0
CASE_FAILED=0
t() {  # t <name> <rc> — one assertion of the current case
  N=$((N + 1))
  if [ "$2" -ne 0 ]; then FAILS+=("$1"); CASE_FAILED=1; fi
}
begin() { CASE_FAILED=0; }
done_case() { [ "$CASE_FAILED" -eq 0 ] && echo "ok - $1"; }

newrepo() {  # newrepo <dir> — an empty repo with an identity, cwd unchanged
  mkdir -p "$1"
  git -C "$1" init -q
  git -C "$1" config user.name qa-ledger-test
  git -C "$1" config user.email qa-ledger-test@example.invalid
  git -C "$1" config commit.gpgsign false
}
commit_all() { git add -A && git commit -qm "$1"; }
ql() { bash "$QL" "$@"; }

# A fixture with a regular file, an executable file and a symlink.
base_fixture() {  # base_fixture <dir>
  newrepo "$1"
  printf 'hello\n' > "$1/a.txt"
  printf '#!/bin/sh\necho hi\n' > "$1/run.sh"; chmod +x "$1/run.sh"
  ln -s a.txt "$1/link"
}

HEX40=0123456789abcdef0123456789abcdef01234567

# record <state> [plan] [build] — a valid record body on stdout (two rows: met, deferred).
record() {
  local st="$1" plan="${2:-p.md}" build="${3:-$HEX40}"
  cat <<EOF
## QA ledger — Plan P

- Run: 2026-11-30 · solo
- Build: $build · clean · state $st
- Environment: checkout (solo) — no host
- Criteria from: .agents/plans/active/$plan (2 criteria)

### Criteria
- AC-1 [abcdef] — met — test — .claude/lib/tests/x-test.sh :: case one
- AC-2 [123456] — deferred — scenario — deferred — R1 not run on this machine

### Checks
- Runtime check: SKIPPED — not configured (no Runtime smoke paragraph in CLAUDE.md → Validation)
- Design comparison: not run — no reference design
- Code gate: APPROVE · Tests: passed=3 failed=0

qa-ledger:v1 record run=20261130T120000Z plan=$plan state=$st build=$build met=1 unconfirmed=0 deferred=1 unmet=0
EOF
}

# ---------------------------------------------------------------- state
R="$WORK/r1"; base_fixture "$R"; cd "$R" || exit 1

begin
X=$(ql state); rc=$?
t "state equal for worktree and its commit: worktree rc" $rc
printf '%s\n' "$X" | grep -qE '^[0-9a-f]{12}$'; t "state equal for worktree and its commit: id shape" $?
commit_all c1
Y=$(ql state); [ "$Y" = "$X" ]; t "state equal for worktree and its commit: after commit" $?
Z=$(ql state HEAD); [ "$Z" = "$X" ]; t "state equal for worktree and its commit: state HEAD" $?
done_case "state equal for worktree and its commit"

begin
printf 'changed\n' > a.txt
[ "$(ql state)" != "$X" ]; t "state changes on a tracked edit" $?
git checkout -q -- a.txt
[ "$(ql state)" = "$X" ]; t "state changes on a tracked edit: restored" $?
done_case "state changes on a tracked edit"

begin
printf 'new\n' > new.txt
[ "$(ql state)" != "$X" ]; t "state changes on an untracked file" $?
rm -f new.txt
done_case "state changes on an untracked file"

begin
mkdir -p .agents/qa .agents/memory docs
printf 'r\n' > .agents/qa/p.md
printf 'm\n' > .agents/memory/index.md
printf 's\n' > docs/coding-standards.md
[ "$(ql state)" = "$X" ]; t "state ignores the post-check set: untracked" $?
commit_all post
printf 'm2\n' > .agents/memory/index.md
[ "$(ql state)" = "$X" ]; t "state ignores the post-check set: tracked edit" $?
git checkout -q -- .agents/memory/index.md
[ "$(ql state HEAD)" = "$X" ]; t "state ignores the post-check set: state HEAD" $?
done_case "state ignores the post-check set"

begin
NL=$(printf 'bad\nname')
printf 'x\n' > "$NL"
out=$(ql state 2>/dev/null); rc=$?
[ "$rc" -eq 2 ] && [ -z "$out" ]; t "state refuses a newline path" $?
rm -f "$NL"
done_case "state refuses a newline path"

begin
Q="$WORK/q"; newrepo "$Q"; cd "$Q" || exit 1
printf 'one\n' > '"a.md"'
printf 'two\n' > a.md
commit_all q
QX=$(ql state); [ "$QX" = "$(ql state HEAD)" ]; t "state hashes a quote-named file as itself: equal" $?
printf 'one changed\n' > '"a.md"'
[ "$(ql state)" != "$QX" ]; t "state hashes a quote-named file as itself: changes" $?
done_case "state hashes a quote-named file as itself"

begin
F="$WORK/f"; newrepo "$F"; cd "$F" || exit 1
MARK="$WORK/filter-ran"
printf '#!/bin/sh\ntouch "%s"\ncat\n' "$MARK" > "$WORK/spy.sh"; chmod +x "$WORK/spy.sh"
printf 'plain\n' > x.f
git add x.f && git commit -qm f
printf '*.f filter=spy\n' > .gitattributes
git config filter.spy.clean "$WORK/spy.sh"
rm -f "$MARK"
out=$(ql state 2>&1); rc=$?
[ "$rc" -eq 2 ]; t "state refuses a filtered path without running the filter: rc" $?
printf '%s\n' "$out" | grep -qF 'filter driver'; t "state refuses a filtered path without running the filter: reason" $?
[ ! -e "$MARK" ]; t "state refuses a filtered path without running the filter: not run" $?
done_case "state refuses a filtered path without running the filter"

# A superproject with a registered gitlink sub/.
sub_fixture() {  # sub_fixture <dir>
  newrepo "$1"
  newrepo "$1/sub"
  printf 's\n' > "$1/sub/s.txt"
  git -C "$1/sub" add s.txt && git -C "$1/sub" commit -qm s
  printf 'top\n' > "$1/top.txt"
  git -C "$1" add top.txt
  git -C "$1" update-index --add --cacheinfo "160000,$(git -C "$1/sub" rev-parse HEAD),sub"
  git -C "$1" commit -qm top
}

begin
U="$WORK/u"; sub_fixture "$U"; cd "$U" || exit 1
out=$(ql state); rc=$?
[ "$rc" -eq 0 ] && [ "$out" = "$(ql state HEAD)" ]; t "state refuses a dirty submodule: clean equals HEAD" $?
printf 'dirt\n' > sub/untracked.txt
out=$(ql state 2>&1); rc=$?
[ "$rc" -eq 2 ]; t "state refuses a dirty submodule: rc" $?
printf '%s\n' "$out" | grep -qF 'uncommitted changes'; t "state refuses a dirty submodule: reason" $?
done_case "state refuses a dirty submodule"

begin
git -C sub config status.showUntrackedFiles no
out=$(ql state 2>&1); rc=$?
[ "$rc" -eq 2 ]; t "state sees a dirty submodule with untracked files hidden" $?
rm -f sub/untracked.txt
done_case "state sees a dirty submodule with untracked files hidden"

begin
V="$WORK/v"; sub_fixture "$V"
rm -rf "$V/sub"; mkdir "$V/sub"
cd "$V" || exit 1
out=$(ql state 2>&1); rc=$?
[ "$rc" -eq 2 ]; t "state refuses an uninitialized submodule: rc" $?
printf '%s\n' "$out" | grep -qF 'not initialized'; t "state refuses an uninitialized submodule: reason" $?
done_case "state refuses an uninitialized submodule"

begin
L1="$WORK/l1"; L2="$WORK/l2"; newrepo "$L1"; newrepo "$L2"
perl -e 'symlink("target", $ARGV[0]) or die' "$L1/ln"
perl -e 'symlink("target\n", $ARGV[0]) or die' "$L2/ln"
I1=$(cd "$L1" && ql state); I2=$(cd "$L2" && ql state)
[ -n "$I1" ] && [ -n "$I2" ] && [ "$I1" != "$I2" ]; t "state keeps a symlink target byte for byte: differ" $?
(cd "$L1" && commit_all l) && [ "$(cd "$L1" && ql state HEAD)" = "$I1" ]
t "state keeps a symlink target byte for byte: l1 HEAD" $?
(cd "$L2" && commit_all l) && [ "$(cd "$L2" && ql state HEAD)" = "$I2" ]
t "state keeps a symlink target byte for byte: l2 HEAD" $?
done_case "state keeps a symlink target byte for byte"

# ---------------------------------------------------------------- target
begin
T="$WORK/t"; newrepo "$T"; cd "$T" || exit 1
out=$(ql target p.md); rc=$?
[ "$rc" -eq 0 ] && [ "$out" = ".agents/qa/p.md" ]; t "target accepts a fresh record path" $?
done_case "target accepts a fresh record path"

begin
OUTSIDE="$WORK/outside"; mkdir -p "$OUTSIDE" "$T/.agents"
printf 'keep\n' > "$OUTSIDE/p.md"
ln -s "$OUTSIDE" "$T/.agents/qa"
out=$(ql target p.md); rc=$?
[ "$rc" -eq 1 ]; t "target refuses a symlinked record directory: rc" $?
printf '%s\n' "$out" | grep -qF 'refused'; t "target refuses a symlinked record directory: reason" $?
[ "$(cat "$OUTSIDE/p.md")" = keep ]; t "target refuses a symlinked record directory: untouched" $?
rm -f "$T/.agents/qa"
done_case "target refuses a symlinked record directory"

begin
mkdir -p "$T/.agents/qa"; printf 'my notes\n' > "$T/.agents/qa/p.md"
out=$(ql target p.md); rc=$?
[ "$rc" -eq 1 ]; t "target refuses a foreign file at the record path" $?
out=$(ql target ../p.md); rc=$?
[ "$rc" -eq 1 ]; t "target refuses a foreign file at the record path: bad name" $?
done_case "target refuses a foreign file at the record path"

# ---------------------------------------------------------------- check
C="$WORK/c"; base_fixture "$C"; cd "$C" || exit 1
commit_all c
CS=$(ql state)
mkdir -p .agents/qa
P=.agents/qa/p.md

expect_invalid() {  # expect_invalid <name> <text> — check $P (extra args after) must exit 1 with <text>
  local name="$1" text="$2"; shift 2
  local out rc
  out=$(ql check "$@"); rc=$?
  [ "$rc" -eq 1 ]; t "$name: rc" $?
  printf '%s\n' "$out" | grep -qF -- "$text"; t "$name: reason ($text)" $?
}

begin
record "$CS" > "$P"
out=$(ql check "$P"); rc=$?
[ "$rc" -eq 0 ] && [ "$out" = "valid state=$CS" ]; t "check accepts a valid record" $?
done_case "check accepts a valid record"

begin
commit_all rec
out=$(ql check "$P" --rev HEAD); rc=$?
[ "$rc" -eq 0 ] && [ "$out" = "valid state=$CS" ]; t "check accepts a valid record against --rev" $?
done_case "check accepts a valid record against --rev"

begin
record "$CS" | sed 's/^qa-ledger:v1 /qa-ledger:v2 /' > "$P"
expect_invalid "check refuses an unknown version" "unknown version" "$P"
done_case "check refuses an unknown version"

begin
record "$CS" | sed 's/^- AC-1 \[abcdef\]/- AC-1/' > "$P"
expect_invalid "check refuses a malformed row" "row" "$P"
done_case "check refuses a malformed row"

begin
record "$CS" | sed 's/^- AC-2 \[123456\] — deferred — scenario — deferred — R1 not run on this machine$/- AC-2 (2) [123456] — met — test — t.sh :: dup/' \
  | sed 's/ met=1 unconfirmed=0 deferred=1 / met=2 unconfirmed=0 deferred=0 /' > "$P"
out=$(ql check "$P"); rc=$?
[ "$rc" -eq 0 ]; t "check accepts a decorated duplicate id" $?
done_case "check accepts a decorated duplicate id"

begin
record "$CS" | grep -v '^- Code gate: ' > "$P"
expect_invalid "check refuses a record without the code gate line" "Code gate" "$P"
done_case "check refuses a record without the code gate line"

begin
record "$CS" | sed 's/ — met — test — / — met — vibes — /' > "$P"
expect_invalid "check refuses an unknown proof kind" "row" "$P"
done_case "check refuses an unknown proof kind"

begin
record "$CS" | sed 's/(2 criteria)/(3 criteria)/' > "$P"
expect_invalid "check refuses a criteria count that disagrees" "criteria" "$P"
done_case "check refuses a criteria count that disagrees"

begin
record "$CS" a.md > .agents/qa/b.md
expect_invalid "check refuses a record of another plan" "plan" .agents/qa/b.md --plan b.md
rm -f .agents/qa/b.md
done_case "check refuses a record of another plan"

begin
record "$CS" | sed 's/ — deferred — scenario — deferred — R1 not run on this machine$/ — met — scenario — green run r1/' \
  | sed 's/ met=1 unconfirmed=0 deferred=1 / met=2 unconfirmed=0 deferred=0 /' > "$P"
expect_invalid "check refuses a green run row without its source" "source" "$P"
record "$CS" | sed 's/ — deferred — scenario — deferred — R1 not run on this machine$/ — met — scenario — green run r1 — source r2 · build abc1234 · env stage/' \
  | sed 's/ met=1 unconfirmed=0 deferred=1 / met=2 unconfirmed=0 deferred=0 /' > "$P"
expect_invalid "check refuses a green run row without its source: other run" "source run differs" "$P"
record "$CS" | sed 's/ — deferred — scenario — deferred — R1 not run on this machine$/ — met — scenario — green run r1 — source r1 · build abc1234 · env stage/' \
  | sed 's/ met=1 unconfirmed=0 deferred=1 / met=2 unconfirmed=0 deferred=0 /' > "$P"
out=$(ql check "$P"); rc=$?
[ "$rc" -eq 0 ]; t "check refuses a green run row without its source: sourced row accepted" $?
done_case "check refuses a green run row without its source"

begin
record "$CS" | sed "s/^- Build: .*/- Build: $HEX40 · clean · state 000000000000/" > "$P"
expect_invalid "check refuses a build line that disagrees with the marker" "Build" "$P"
done_case "check refuses a build line that disagrees with the marker"

begin
record "$CS" | sed 's/ met=1 / met=2 /' > "$P"
expect_invalid "check refuses counts that disagree" "counts" "$P"
done_case "check refuses counts that disagree"

begin
record "$CS" > "$P"
printf 'edited\n' > a.txt
expect_invalid "check refuses a state mismatch" "state" "$P"
git checkout -q -- a.txt
done_case "check refuses a state mismatch"

begin
record "$CS" | sed 's/ — met — test — .claude\/lib\/tests\/x-test.sh :: case one$/ — met — static — .agents\/memory\/index.md:3/' > "$P"
expect_invalid "check refuses a row citing the post-check set" "outside the tree state" "$P"
done_case "check refuses a row citing the post-check set"

walk_after() {  # walk_after <anchor regex> <extra line or empty> — a ### Runtime walk section after the anchor line
  awk -v a="$1" -v x="$2" '{print} $0 ~ a {print ""; print "### Runtime walk"; print "- Walk: started — commands only"; if (x != "") print x; print "- Walk: summary — walked 1 flows · 0 screens · 0 findings"}'
}

begin
record "$CS" | walk_after '^- Code gate: ' '' > "$P"
out=$(ql check "$P"); rc=$?
[ "$rc" -eq 0 ] && [ "$out" = "valid state=$CS" ]; t "check accepts a Runtime walk section of Walk lines" $?
done_case "check accepts a Runtime walk section of Walk lines"

begin
record "$CS" | walk_after '^- Code gate: ' '- Runtime check: x' > "$P"
expect_invalid "check refuses a Runtime walk section with another line" "Runtime walk section holds a line that is not '- Walk: …'" "$P"
record "$CS" | walk_after '^- Code gate: ' 'foo' > "$P"
expect_invalid "check refuses a Runtime walk section with another line: plain text" "Runtime walk section holds a line" "$P"
done_case "check refuses a Runtime walk section with another line"

begin
record "$CS" | walk_after '^- AC-2 ' '' > "$P"
expect_invalid "check refuses a Runtime walk section before Checks" "'### Runtime walk' must come after '### Checks'" "$P"
done_case "check refuses a Runtime walk section before Checks"

TOTAL=$N
if [ "${#FAILS[@]}" -gt 0 ]; then
  for f in "${FAILS[@]}"; do echo "FAIL [$f]"; done
  echo "qa-ledger-test: ${#FAILS[@]} of $TOTAL checks failed"
  exit 1
fi
echo "qa-ledger-test: OK ($TOTAL checks)"
