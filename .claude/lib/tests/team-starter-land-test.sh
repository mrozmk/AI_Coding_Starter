#!/usr/bin/env bash
# Offline test of .claude/lib/team-starter-land.sh against fixture repositories: a bare starter
# origin, the starter's main checkout with a team worktree beside it, and a minimal main checkout of
# the developing project with its team clone and an accepted run. One fresh tree per case.
set -u
SRC="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT="$SRC/.claude/lib/team-starter-land.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/starter-land.XXXXXX") || { echo "team-starter-land-test: FAIL — mktemp"; exit 1; }
trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid \
  GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# The live-session check must never see the developer's own sessions or main checkout.
unset HARNESS_MAIN HARNESS_REGISTRY TEAM_PROFILE_LOADED SH_LIB
die() { echo "team-starter-land-test: FAIL — fixture setup: $1"; exit 1; }
fail=0; nbad=0
bad() { echo "FAIL [$1]: $2"; fail=1; nbad=$((nbad + 1)); }
pass() { echo "PASS [$1]"; }

RUN=alfa-20261123-000001
# fx <name> → a fresh tree under $T/<name>; sets D ST W O CL TIPX.
fx() {
  D="$T/$1"; O="$D/origin.git"; ST="$D/AI_Coding_Starter"; W="$D/AI_Coding_Starter-alfa-254"
  CL="$D/main-alfa"
  mkdir -p "$D/seed/.claude/lib" "$D/main/.claude" "$CL/.agents/team/runs/$RUN" || die "mkdir $1"
  # With global/system config off an unborn HEAD would point at master: name main explicitly.
  git init -q --bare -b main "$O" || die "origin $1"
  cp "$SRC/.claude/lib/branch-model.sh" "$D/seed/.claude/lib/" || die "branch-model $1"
  # The starter gate's suite only has to exist: the batch-gate due line validates, never runs it.
  mkdir -p "$D/seed/.claude/lib/tests"
  printf '#!/usr/bin/env bash\ntouch "%s/suite-ran"; exit 1\n' "$D" > "$D/seed/.claude/lib/tests/team-suite.sh"
  printf '.agents/jira/\n' > "$D/seed/.gitignore"
  printf 'base\n' > "$D/seed/f.txt"
  printf 'm1\nm2\nm3\nm4\nm5\n' > "$D/seed/m.txt"
  printf '{"merge_sha": "a"}\n' > "$D/seed/rec.json"
  git -C "$D/seed" init -q -b main . && git -C "$D/seed" add -A && git -C "$D/seed" commit -qm base \
    && git -C "$D/seed" push -q "$O" main || die "seed $1"
  git clone -q "$O" "$ST" || die "starter clone $1"
  [ "$(git -C "$ST" branch --show-current)" = main ] \
    && [ "$(git -C "$ST" rev-parse HEAD)" = "$(git -C "$D/seed" rev-parse HEAD)" ] \
    || die "starter checkout $1 is not on main at the seeded commit"
  git -C "$ST" worktree add --quiet "$W" -b feat/x --no-track main || die "worktree $1"
  printf 's\n' > "$W/s.txt"
  git -C "$W" add s.txt && git -C "$W" commit -qm s || die "worktree commit $1"
  TIPX="$(git -C "$W" rev-parse HEAD)"
  # The developing project: a profile opted in by starter_root, the starter_repo it names.
  jq -n '{teams: {tracker: "none", pr_provider: "none", gates: "auto", trunk: "main",
      build_check: "true", test_gate: "none", env_file_required: false, branch_types: ["feat"],
      required_tools: ["git"], starter_root: "../AI_Coding_Starter"}}' \
    > "$D/main/.claude/project-profile.json"
  jq -n --arg r "$O" '{starter_repo: $r}' > "$D/main/.claude/.starter-sync.json"
  git -C "$D/main" init -q -b main . && git -C "$D/main" add -A && git -C "$D/main" commit -qm main \
    || die "main $1"
  # An origin that answers: the merge policy gate reads the trunk online (silent with no policy).
  git init -q --bare -b main "$D/main-origin.git" && git -C "$D/main" remote add origin "$D/main-origin.git" \
    && git -C "$D/main" push -q origin main && git -C "$D/main" remote set-head origin main \
    || die "main origin $1"
  # The team clone (default name <main>-<team> beside main): an accepted, finished run.
  jq -n '{team: "alfa", ticket: "254", branch: "feat/254-x", line: "main", mode: "brainstorm"}' \
    > "$CL/.agents/team/team.json"
  echo "$RUN" > "$CL/.agents/team/run"
  for r in qa wrapup; do
    jq -n --arg r "$r" '{role: $r, verdict: "done"}' > "$CL/.agents/team/runs/$RUN/$r-1-1.json"
    touch "$CL/.agents/team/runs/$RUN/$r-1-1.json.accepted"
  done
}
land() {  # land [args…] → RC, OUT (stdout + stderr) of the helper run from the fixture main
  OUT="$(cd "$D/main" && bash "$SCRIPT" alfa "$@" 2>&1)"; RC=$?
}
ok() {  # ok <label> <expected rc> [fragment…] → rc 0 when the run matched
  local l="$1" want="$2" f; shift 2
  [ "$RC" = "$want" ] || { bad "$l" "rc=$RC, expected $want; out: $OUT"; return 1; }
  for f in "$@"; do
    printf '%s\n' "$OUT" | grep -qF -- "$f" || { bad "$l" "output lacks '$f'; out: $OUT"; return 1; }
  done
  return 0
}
omain() { git --git-dir="$O" rev-parse refs/heads/main; }
batch_block() {  # the main checkout's profile gets a batch gate over the fixture starter
  jq '.teams.batch_gate = {line: "main", gates: {starter: {repo: "../AI_Coding_Starter"}}}' \
    "$D/main/.claude/project-profile.json" > "$D/p.json" && mv "$D/p.json" "$D/main/.claude/project-profile.json" \
    || die "batch block"
}
has_branch() { git -C "$ST" rev-parse -q --verify "refs/heads/$1" >/dev/null; }
RCPT() { echo "$D/main/.agents/team/overlap/alfa-$RUN.starter.json"; }
# proj → the clone becomes a git clone of a tiny bare project origin $PO on feat/254-x (one commit
# past main); the run's final (wrapup) record accepts that tip. Sets PO PS.
proj() {
  PO="$D/project.git"
  git init -q --bare -b main "$PO" || die "project origin"
  mkdir -p "$D/pseed" && printf 'p\n' > "$D/pseed/p.txt"
  git -C "$D/pseed" init -q -b main . && git -C "$D/pseed" add -A && git -C "$D/pseed" commit -qm p \
    && git -C "$D/pseed" push -q "$PO" main || die "project seed"
  git -C "$D/pseed" switch -q -c feat/254-x && printf 'q\n' > "$D/pseed/q.txt" \
    && git -C "$D/pseed" add -A && git -C "$D/pseed" commit -qm q && git -C "$D/pseed" push -q "$PO" feat/254-x \
    || die "project branch"
  git -C "$CL" init -q -b main . && git -C "$CL" remote add origin "$PO" && git -C "$CL" fetch -q origin \
    && printf '.agents/team/\n' >> "$CL/.git/info/exclude" \
    && git -C "$CL" checkout -q -B feat/254-x origin/feat/254-x || die "project clone"
  PS="$(git -C "$CL" rev-parse HEAD)"
  jq --arg s "$PS" '.output_rev = $s' "$CL/.agents/team/runs/$RUN/wrapup-1-1.json" > "$D/w.json" \
    && mv "$D/w.json" "$CL/.agents/team/runs/$RUN/wrapup-1-1.json" || die "output_rev"
}
ghprof() {
  jq '.teams.pr_provider = "github" | .teams.github = {repo: "acme/widgets"}' \
    "$D/main/.claude/project-profile.json" > "$D/p.json" && mv "$D/p.json" "$D/main/.claude/project-profile.json" \
    || die "github profile"
}
adoprof() {
  jq '.teams.pr_provider = "azure-devops"' \
    "$D/main/.claude/project-profile.json" > "$D/p.json" && mv "$D/p.json" "$D/main/.claude/project-profile.json" \
    || die "azure-devops profile"
}
# peer_beta → a second team: a project clone at main (no project delta), an anchor, and a starter
# worktree AI_Coding_Starter-beta-255 that also adds s.txt.
peer_beta() {
  local B="$D/main-beta" WB2="$D/AI_Coding_Starter-beta-255"
  git clone -q "$PO" "$B" && git -C "$B" switch -q -c feat/255-y --no-track || die "beta clone"
  mkdir -p "$B/.agents/team" "$D/main/.agents/team/anchors" && printf '.agents/team/\n' >> "$B/.git/info/exclude"
  jq -n '{team: "beta", ticket: "255", branch: "feat/255-y", line: "main", mode: "brainstorm"}' \
    > "$B/.agents/team/team.json"
  echo beta-run1 > "$B/.agents/team/run"
  jq -n --arg c "$(cd "$B" && pwd -P)" \
    '{team: "beta", ticket: "255", branch: "feat/255-y", line: "main", clone: $c}' \
    > "$D/main/.agents/team/anchors/beta.json"
  git -C "$ST" worktree add --quiet "$WB2" -b feat/y --no-track main && printf 'b\n' > "$WB2/s.txt" \
    && git -C "$WB2" add s.txt && git -C "$WB2" commit -qm b || die "beta worktree"
}
OVL="$SRC/.claude/lib/team-overlap.sh"

# ---- clean land ---------------------------------------------------------------------------------
L="clean land: merged, pushed, worktree and branch removed"
fx clean; batch_block; land
if ok "$L" 0 "removed: worktree" "deleted: branch feat/x" "batch due (starter):"; then
  M="$(omain)"; nc="$nbad"
  [ "$(git --git-dir="$O" rev-parse "$M^2")" = "$TIPX" ] || bad "$L" "origin main's second parent is not the tip"
  printf '%s\n' "$OUT" | grep -qF "landed: feat/x into main M=$M" || bad "$L" "no landed line naming M=$M"
  [ ! -e "$D/suite-ran" ] || bad "$L" "the batch due line ran the suite"
  [ ! -d "$W" ] || bad "$L" "the worktree is still there"
  ! has_branch feat/x || bad "$L" "the branch is still there"
  ok "$L" 0 "overlap: not checked — provider none" || true
  [ "$nbad" != "$nc" ] || pass "$L"
  L="receipt after landing"
  [ "$(jq -r .tip "$(RCPT)" 2>/dev/null)" = "$TIPX" ] && [ "$(jq -r .M "$(RCPT)")" = "$M" ] \
    && [ "$(jq -r .base "$(RCPT)")" = "$(git -C "$D/seed" rev-parse HEAD)" ] \
    && pass "$L" || bad "$L" "receipt: $(cat "$(RCPT)" 2>&1)"
fi

# ---- dirty worktree -----------------------------------------------------------------------------
L="dirty worktree: merged, worktree kept and named"
fx dirty; printf 'junk\n' > "$W/junk.txt"; land
if ok "$L" 0 "kept: worktree"; then
  printf '%s\n' "$OUT" | grep -qF "AI_Coding_Starter-alfa-254" || bad "$L" "the kept worktree is not named"
  ! printf '%s\n' "$OUT" | grep -q '^batch' || bad "$L" "a batch line without a batch_gate block"
  [ "$(git --git-dir="$O" rev-parse "$(omain)^2")" = "$TIPX" ] || bad "$L" "not merged on origin"
  [ -d "$W" ] && has_branch feat/x || bad "$L" "worktree or branch removed"
fi

# ---- ignored local work -------------------------------------------------------------------------
L="ignored local work: worktree kept"
fx ignored; mkdir -p "$W/.agents/jira"; printf 'keep me\n' > "$W/.agents/jira/draft.md"; land
if ok "$L" 0 "kept: worktree" "— ignored files"; then
  [ "$(git --git-dir="$O" rev-parse "$(omain)^2")" = "$TIPX" ] || bad "$L" "not merged on origin"
  [ "$(cat "$W/.agents/jira/draft.md" 2>/dev/null)" = "keep me" ] || bad "$L" "the ignored file is gone"
  has_branch feat/x || bad "$L" "the branch was deleted"
fi

# ---- conflict, then the documented recovery -----------------------------------------------------
L="conflict: stops, nothing pushed"
fx conflict
printf 'worktree\n' > "$W/f.txt"; git -C "$W" commit -qam wt || die "conflict wt"
TIPX="$(git -C "$W" rev-parse HEAD)"
printf 'main\n' > "$ST/f.txt"; git -C "$ST" commit -qam main && git -C "$ST" push -q origin main \
  || die "conflict main"
OM0="$(omain)"; land
if ok "$L" 5 "f.txt"; then
  [ "$(omain)" = "$OM0" ] || bad "$L" "origin main moved"
  git -C "$ST" rev-parse -q --verify MERGE_HEAD >/dev/null || bad "$L" "the merge is not left in progress"
  [ -d "$W" ] && has_branch feat/x || bad "$L" "worktree or branch removed"
fi
L="conflict recovery: resolve, push, rerun cleans up"
printf 'resolved\n' > "$ST/f.txt"
git -C "$ST" add f.txt && git -C "$ST" commit -q --no-edit && git -C "$ST" push -q origin main \
  || die "conflict resolution"
land
if ok "$L" 0 "already merged" "removed: worktree" "deleted: branch feat/x"; then
  [ ! -d "$W" ] && ! has_branch feat/x || bad "$L" "worktree or branch still there"
fi
L="conflict with --worktree: the recovery rerun names it"
fx conflictwt
printf 'worktree\n' > "$W/f.txt"; git -C "$W" commit -qam wt || die "conflictwt wt"
printf 'main\n' > "$ST/f.txt"; git -C "$ST" commit -qam main && git -C "$ST" push -q origin main \
  || die "conflictwt main"
land --worktree "$W"
ok "$L" 5 "rerun: bash .claude/lib/team-starter-land.sh alfa --worktree $(printf '%q' "$W")"

# ---- local main ahead of origin -----------------------------------------------------------------
L="local main ahead of origin: refused"
fx ahead
printf 'x\n' > "$ST/extra.txt"; git -C "$ST" add extra.txt && git -C "$ST" commit -qm extra || die "ahead"
OM0="$(omain)"; land
if ok "$L" 3 "ahead of origin/main"; then
  [ "$(omain)" = "$OM0" ] || bad "$L" "origin main moved"
  [ -d "$W" ] || bad "$L" "the worktree was removed"
fi

# ---- run not accepted ---------------------------------------------------------------------------
L="run not accepted: refused"
fx notacc; rm -f "$CL/.agents/team/runs/$RUN/wrapup-1-1.json.accepted"
OM0="$(omain)"; land
if ok "$L" 3 "wrapup not done"; then
  [ "$(omain)" = "$OM0" ] && [ "$(git -C "$ST" rev-parse main)" = "$OM0" ] || bad "$L" "main moved"
  [ -d "$W" ] && has_branch feat/x || bad "$L" "worktree or branch removed"
fi

# ---- foreign starter origin ---------------------------------------------------------------------
L="foreign starter origin: refused"
fx forigin; git init -q --bare -b main "$D/other.git" || die "other"
git -C "$ST" remote set-url origin "$D/other.git"
land; ok "$L" 2 "not the starter_repo" || true

# ---- foreign push destination -------------------------------------------------------------------
L="foreign push destination: refused"
fx fpush; git init -q --bare -b main "$D/other.git" || die "other"
git -C "$ST" config remote.origin.pushurl "$D/other.git"
OM0="$(omain)"; land
if ok "$L" 2 "not the starter_repo"; then
  [ "$(omain)" = "$OM0" ] || bad "$L" "origin main moved"
  ! git --git-dir="$D/other.git" rev-parse -q --verify refs/heads/main >/dev/null \
    || bad "$L" "the foreign repository received a push"
fi

# ---- not configured -----------------------------------------------------------------------------
L="not configured: refused"
fx nocfg
jq 'del(.teams.starter_root)' "$D/main/.claude/project-profile.json" > "$D/p.json" \
  && mv "$D/p.json" "$D/main/.claude/project-profile.json" || die "nocfg"
land; ok "$L" 2 "teams.starter_root" || true

# ---- release worktree ---------------------------------------------------------------------------
L="release worktree: refused"
fx release; git -C "$ST" worktree add --quiet "$D/rel" -b release --no-track main || die "release"
OM0="$(omain)"; land --worktree "$D/rel"
if ok "$L" 3 "long-lived branch"; then
  [ "$(omain)" = "$OM0" ] || bad "$L" "origin main moved"
  has_branch release || bad "$L" "release was deleted"
fi

# ---- no matching worktree -----------------------------------------------------------------------
L="no matching worktree: refused"
fx nomatch; git -C "$ST" worktree move "$W" "$D/AI_Coding_Starter-other" || die "move"
land; ok "$L" 3 "AI_Coding_Starter-alfa-254" "--worktree" || true

# ---- already merged: the merge with the tip as second parent is M -------------------------------
L="already merged: cleanup only"
fx merged
git -C "$ST" merge -q --no-ff --no-edit feat/x || die "merged: merge"
MM="$(git -C "$ST" rev-parse HEAD)"
git -C "$ST" switch -q -c other && printf 'o\n' > "$ST/o.txt" && git -C "$ST" add o.txt \
  && git -C "$ST" commit -qm other && git -C "$ST" switch -q main \
  && git -C "$ST" merge -q --no-ff --no-edit other && git -C "$ST" push -q origin main || die "merged: other"
batch_block; land
if ok "$L" 0 "already merged" "M=$MM" "removed: worktree" "deleted: branch feat/x" "batch due (starter):"; then
  [ "$(omain)" != "$MM" ] || bad "$L" "fixture: the later merge is missing"
  L="receipt on already merged"
  [ "$(jq -r .tip "$(RCPT)" 2>/dev/null)" = "$TIPX" ] && [ "$(jq -r .M "$(RCPT)")" = "$MM" ] \
    && pass "$L" || bad "$L" "receipt: $(cat "$(RCPT)" 2>&1)"
fi

# ---- overlap refusal before merge: beta's starter worktree also adds s.txt ----------------------
# ov_refusal_case <label> <fixture> <profile fn> — the same refusal on each PR provider (#394, #410).
ov_refusal_case() {
  L="$1"
  fx "$2"; proj; "$3"; peer_beta
  OM0="$(omain)"; land
  if ok "$L" 3 "review due" "refused, nothing merged" "file: s.txt" "starter:peer:beta"; then
    n0="$nbad"
    [ "$(omain)" = "$OM0" ] && [ "$(git -C "$ST" rev-parse main)" = "$OM0" ] || bad "$L" "main moved"
    [ -d "$W" ] && has_branch feat/x || bad "$L" "worktree or branch removed"
    [ ! -e "$(RCPT)" ] || bad "$L" "a receipt without a landing"
    [ "$nbad" != "$n0" ] || pass "$L"
  fi
}
ov_refusal_case "overlap refusal before merge" ovref ghprof
ov_refusal_case "overlap refusal before merge (azure-devops)" ovado adoprof

# ---- --worktree with the check: the printed record clears it, the rerun lands -------------------
L="--worktree with the check"
fx ovwt; proj; ghprof; peer_beta
git -C "$ST" worktree move "$W" "$D/wt custom" || die "move"; W="$D/wt custom"
land --worktree "$W"
if ok "$L" 3 "review due" "refused, nothing merged" "--worktree"; then
  cmd="$(printf '%s\n' "$OUT" | sed -n 's/^  bash \.claude\/lib\/team-overlap\.sh record //p' | sed 's/ --by <who>.*$//')"
  [ -n "$cmd" ] || bad "$L" "no record command; out: $OUT"
  rout="$(cd "$D/main" && eval "bash \"\$OVL\" record $cmd --by op --note \"read s.txt both\"" 2>&1)" \
    || bad "$L" "record failed: $rout"
  land --worktree "$W"
  ok "$L" 0 "overlap: reviewed" "landed: feat/x into main" && pass "$L"
fi

# ---- a review recorded at the landing still clears the place in the merge check ----------------
# The line changed m.txt before the landing (no conflict): before it the place is read at the tip and
# the checked target, after it through the receipt — the same blobs, so the same fingerprint.
L="landing review holds in the merge check"
fx ovrec; proj; ghprof
printf 'm1 wt\nm2\nm3\nm4\nm5\n' > "$W/m.txt" && git -C "$W" commit -qam m || die "ovrec wt"
printf 'm1\nm2\nm3\nm4\nm5 line\n' > "$ST/m.txt" && git -C "$ST" commit -qam line \
  && git -C "$ST" push -q origin main || die "ovrec line"
land
if ok "$L" 3 "review due" "file: m.txt — starter:cand: m.txt" "starter:line:main: m.txt"; then
  cmd="$(printf '%s\n' "$OUT" | sed -n 's/^  bash \.claude\/lib\/team-overlap\.sh record //p' | sed 's/ --by <who>.*$//')"
  rout="$(cd "$D/main" && eval "bash \"\$OVL\" record $cmd --by op --note \"read m.txt both\"" 2>&1)" \
    || bad "$L" "record failed: $rout"
  land
  if ok "$L" 0 "overlap: reviewed" "landed: feat/x into main"; then
    # The merge check's own call: the PR pair and the fetched starter origin/main, the half from the receipt.
    OUT="$(cd "$D/main" && bash "$OVL" check alfa --source "$PS" --target "$(git -C "$CL" rev-parse origin/main)" \
      --starter-target "$(omain)" 2>&1)"; RC=$?
    ok "$L" 0 "starter cand landed" "file: m.txt" "overlap: reviewed — 1 places" && pass "$L"
  fi
fi

# ---- a hand-resolved landing conflict is due again: the landing review read the tip, not M ---------
L="hand resolution due again"
fx ovres; proj; ghprof
printf 'worktree\n' > "$W/f.txt"; git -C "$W" commit -qam wt || die "ovres wt"
printf 'main\n' > "$ST/f.txt"; git -C "$ST" commit -qam main && git -C "$ST" push -q origin main || die "ovres main"
land
if ok "$L" 3 "review due" "file: f.txt — starter:cand: f.txt" "starter:line:main: f.txt"; then
  cmd="$(printf '%s\n' "$OUT" | sed -n 's/^  bash \.claude\/lib\/team-overlap\.sh record //p' | sed 's/ --by <who>.*$//')"
  rout="$(cd "$D/main" && eval "bash \"\$OVL\" record $cmd --by op --note \"read f.txt both\"" 2>&1)" \
    || bad "$L" "record failed: $rout"
  land
  if ok "$L" 5 "overlap: reviewed" "CONFLICT"; then
    printf 'resolved\n' > "$ST/f.txt"
    git -C "$ST" add f.txt && git -C "$ST" commit -q --no-edit || die "ovres resolve"
    # The exit-5 recipe's check on the resolved merge.
    OUT="$(cd "$D/main" && bash "$OVL" check alfa --starter "$ST" --starter-merge "$(git -C "$ST" rev-parse HEAD)" \
      --starter-target "$(git -C "$ST" rev-parse origin/main)" --source "$PS" \
      --target "$(git -C "$CL" rev-parse origin/main)" 2>&1)"; RC=$?
    ok "$L" 3 "review due — 1 places" "file: f.txt — starter:cand: f.txt" && pass "$L"
  fi
fi

# ---- a check that stopped before the core prints no record command ------------------------------
L="no list, no record command"
fx ovnolist; proj; ghprof
mkdir -p "$D/main-gamma/.agents/team" && printf 'not json\n' > "$D/main-gamma/.agents/team/team.json"
land
ok "$L" 3 "no list to review" "nothing merged" && ! printf '%s\n' "$OUT" | grep -qF -- '--list <digest>' \
  && pass "$L" || bad "$L" "a record command without a list; out: $OUT"

# ---- project tip not accepted -------------------------------------------------------------------
L="project tip not accepted"
fx ovnotacc; proj; ghprof
printf 'r\n' > "$D/pseed/r.txt" && git -C "$D/pseed" add -A && git -C "$D/pseed" commit -qm r \
  && git -C "$D/pseed" push -q "$PO" feat/254-x || die "push past"
OM0="$(omain)"; land
if ok "$L" 3 "is not the accepted wrapup revision" "nothing merged"; then
  [ "$(omain)" = "$OM0" ] && [ "$(git -C "$ST" rev-parse main)" = "$OM0" ] || bad "$L" "main moved"
fi

# ---- fast-forward landing receipt: base is the fork point, not the first commit -----------------
L="fast-forward landing receipt"
fx ovff; proj
printf 'a\n' > "$W/a.txt" && git -C "$W" add a.txt && git -C "$W" commit -qm A \
  && printf 'b\n' > "$W/b.txt" && git -C "$W" add b.txt && git -C "$W" commit -qm B || die "ff commits"
TIPX="$(git -C "$W" rev-parse HEAD)"
git -C "$ST" merge -q --ff-only feat/x && git -C "$ST" push -q origin main || die "ff"
land
if ok "$L" 0 "already in main"; then
  [ "$(jq -r .base "$(RCPT)" 2>/dev/null)" = "$(git -C "$D/seed" rev-parse HEAD)" ] && [ "$(jq -r .M "$(RCPT)")" = "" ] \
    && [ "$(jq -r .tip "$(RCPT)")" = "$TIPX" ] || bad "$L" "receipt: $(cat "$(RCPT)" 2>&1)"
  printf 'foreign\n' > "$ST/a.txt" && git -C "$ST" commit -qam foreign && git -C "$ST" push -q origin main \
    || die "ff foreign"
  OUT="$(cd "$D/main" && bash "$OVL" check alfa 2>&1)"; RC=$?
  ok "$L" 3 "file: a.txt — starter:cand: a.txt" "starter:line:main: a.txt" && pass "$L"
fi

# ---- exit-5 recovery check: the resolution alone reads a field main changed since the fork ------
# (a key kept with a changed value: an added key is no producer)
L="exit-5 recovery check"
fx ovx5; proj
printf 'worktree\n' > "$W/f.txt"; git -C "$W" commit -qam wt || die "x5 wt"
printf 'main\n' > "$ST/f.txt"; printf '{"merge_sha": "x"}\n' > "$ST/rec.json"
git -C "$ST" add -A && git -C "$ST" commit -qm main && git -C "$ST" push -q origin main || die "x5 main"
land
if ok "$L" 5 "team-overlap.sh check alfa" "--starter-merge"; then
  printf 'resolved\n' > "$ST/f.txt"; printf 'jq .merge_sha rec.json\n' > "$ST/use.sh"
  git -C "$ST" add -A && git -C "$ST" commit -q --no-edit || die "x5 resolve"
  MX="$(git -C "$ST" rev-parse HEAD)"
  OUT="$(cd "$D/main" && bash "$OVL" check alfa --starter "$ST" --starter-merge "$MX" \
    --starter-target "$(git -C "$ST" rev-parse origin/main)" --source "$PS" \
    --target "$(git -C "$CL" rev-parse origin/main)" 2>&1)"; RC=$?
  ok "$L" 3 "review due" "contract: merge_sha" && ! printf '%s\n' "$OUT" | grep -qF 'starter:line:main: use.sh' \
    && pass "$L" || bad "$L" "self-place on the line side; out: $OUT"
fi

# ---- static -------------------------------------------------------------------------------------
! grep -nE '^[^#]*(--force|branch -D)' "$SCRIPT" || bad "no force, no -D" "an executable line forces"

[ "$fail" = 0 ] || exit 1
echo "team-starter-land-test: OK"
