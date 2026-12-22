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
glprof() {
  jq '.teams.pr_provider = "gitlab" | .teams.gitlab = {web: {scheme: "https", host: "gitlab.example.com",
      port: 8443}, project: "group/sub/widgets", project_id: 42, merge_mode: "push"}' \
    "$D/main/.claude/project-profile.json" > "$D/p.json" && mv "$D/p.json" "$D/main/.claude/project-profile.json" \
    || die "gitlab profile"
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
# mkmc [command] → the merge-check stub validates the clone's current HEAD against its origin/main;
# <command> runs first, while the gate is in progress.
mkmc() {
  printf '#!/usr/bin/env bash\n%s\necho "VERDICT: ok"\necho "tested tree=%s"\necho "validated source=%s target=%s"\n' "${1:-}" \
    "$(git -C "$CL" rev-parse 'HEAD^{tree}')" "$(git -C "$CL" rev-parse HEAD)" "$(git -C "$CL" rev-parse origin/main)" \
    > "$D/mc.sh" || die "mc stub"
}
# gfx <name> → fx + proj, and a run the auto-merge gate accepts up to its settings check (PR 9).
gfx() {
  fx "$1"; proj
  jq '.attempt = 1 | .pr_id = 9' "$CL/.agents/team/runs/$RUN/qa-1-1.json" > "$D/q.json" \
    && mv "$D/q.json" "$CL/.agents/team/runs/$RUN/qa-1-1.json" || die "qa record"
  printf 'Verdict: ready\nGate final-build: passed\n' > "$CL/.agents/team/runs/$RUN/qa-report-1.md"
  mkmc
}
gate() {  # gate [args…] → RC, OUT of the auto-merge gate run from the fixture main
  OUT="$(cd "$D/main" && TEAM_AUTOMERGE_MERGE_CHECK="$D/mc.sh" bash "$SRC/.claude/lib/team-automerge-check.sh" alfa "$@" 2>&1)"; RC=$?
}
# ssettings <dir> <json> → .claude/settings.json committed in <dir>; printf '%s' keeps a JSON escape.
ssettings() {
  mkdir -p "$1/.claude" && printf '%s\n' "$2" > "$1/.claude/settings.json" \
    && git -C "$1" add .claude/settings.json && git -C "$1" commit -qm settings || die "settings in $1"
}
# sbadutf <dir> → a .claude/settings.json that is not UTF-8 text, committed in <dir>.
sbadutf() {
  mkdir -p "$1/.claude" && printf '\377\376{}' > "$1/.claude/settings.json" \
    && git -C "$1" add .claude/settings.json && git -C "$1" commit -qm badutf || die "non-UTF-8 settings in $1"
}
CURL='{"permissions":{"allow":["Bash(curl:*)"]}}'
AMSTORE() { echo "$D/main/.agents/team/watch/automerge/alfa.json"; }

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

# ---- graft hint on stderr -----------------------------------------------------------------------
# The merge check exports GIT_GRAFT_FILE; git then prints a deprecation hint on stderr, which must
# not read as a dirty starter checkout.
L="graft hint: a clean starter checkout under GIT_GRAFT_FILE still lands"
fx graft; export GIT_GRAFT_FILE=/dev/null; land; unset GIT_GRAFT_FILE
if ok "$L" 0 "removed: worktree"; then
  [ "$(git --git-dir="$O" rev-parse "$(omain)^2")" = "$TIPX" ] && pass "$L" || bad "$L" "not merged on origin"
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
  L="conflict: the recipe names --resolved and no hand push"
  if ok "$L" 5 "--resolved <the merge commit>"; then
    ! printf '%s\n' "$OUT" | grep -qF 'push origin' && pass "$L" || bad "$L" "the recipe prints a hand push; out: $OUT"
  fi
fi
L="resolved: provider none refuses — the overlap check cannot run"
printf 'resolved\n' > "$ST/f.txt"
git -C "$ST" add f.txt && git -C "$ST" commit -q --no-edit || die "conflict resolution"
R="$(git -C "$ST" rev-parse HEAD)"
land --resolved "$R"
if ok "$L" 3 "overlap check cannot run"; then
  [ "$(omain)" = "$OM0" ] && [ -d "$W" ] && has_branch feat/x && [ ! -e "$(RCPT)" ] \
    && pass "$L" || bad "$L" "origin moved, a receipt, or worktree/branch removed; out: $OUT"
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
ov_refusal_case "overlap: a gitlab provider runs the overlap check" ovgl glprof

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
if ok "$L" 5 "--resolved <the merge commit>"; then
  printf 'resolved\n' > "$ST/f.txt"; printf 'jq .merge_sha rec.json\n' > "$ST/use.sh"
  git -C "$ST" add -A && git -C "$ST" commit -q --no-edit || die "x5 resolve"
  MX="$(git -C "$ST" rev-parse HEAD)"
  OUT="$(cd "$D/main" && bash "$OVL" check alfa --starter "$ST" --starter-merge "$MX" \
    --starter-target "$(git -C "$ST" rev-parse origin/main)" --source "$PS" \
    --target "$(git -C "$CL" rev-parse origin/main)" 2>&1)"; RC=$?
  ok "$L" 3 "review due" "contract: merge_sha" && ! printf '%s\n' "$OUT" | grep -qF 'starter:line:main: use.sh' \
    && pass "$L" || bad "$L" "self-place on the line side; out: $OUT"
fi

# ---- the auto-merge gate reads the starter half (#475) -------------------------------------------
L="gate: a starter-only settings change is refused"
gfx g1; ssettings "$W" "$CURL"; gate
if ok "$L" 1 "AUTOMERGE: no — settings (starter): settings.json: +1 allow — +allow Bash(curl:*) — refuse: class allow-offline is off"; then
  ! printf '%s\n' "$OUT" | grep -q '^AUTOMERGE: yes' && [ ! -e "$(AMSTORE)" ] \
    && pass "$L" || bad "$L" "a yes line or a stored result; out: $OUT"
fi

L="gate: a clean starter half passes"
gfx g2; gate
ok "$L" 0 "AUTOMERGE: yes — PR 9" && pass "$L"

L="gate: a landed starter half is not read"
gfx g3; ssettings "$W" "$CURL"
mkdir -p "$(dirname "$(RCPT)")" && jq -n --arg r "$RUN" '{team: "alfa", run: $r}' > "$(RCPT)" || die "g3 receipt"
gate
ok "$L" 0 "AUTOMERGE: yes" && pass "$L"

L="gate: a non-UTF-8 starter settings blob is a check failure"
gfx g4; sbadutf "$W"; gate
ok "$L" 1 "AUTOMERGE: no — settings (starter): settings check failed (exit 1)" && pass "$L"

L="gate: a project-only settings refusal is unchanged"
gfx g4p; ssettings "$CL" "$CURL"; mkmc; gate
if ok "$L" 1; then
  want='AUTOMERGE: no — settings: settings.json: +1 allow — +allow Bash(curl:*) — refuse: class allow-offline is off or not enabled (teams.policy.classes.allow_offline); permissions changed'
  [ "$(printf '%s\n' "$OUT" | grep '^AUTOMERGE')" = "$want" ] && pass "$L" || bad "$L" "out: $OUT"
fi

L="gate: an unreadable starter origin/main is a check failure"
gfx g4r; gate
if ok "$L" 0 "AUTOMERGE: yes" && [ -f "$(AMSTORE)" ]; then
  ssettings "$W" "$CURL"; git -C "$ST" update-ref -d refs/remotes/origin/main || die "g4r ref"
  gate
  ok "$L" 1 "AUTOMERGE: no — settings (starter): settings check failed (starter origin/main unreadable)" \
    && { [ ! -e "$(AMSTORE)" ] && pass "$L" || bad "$L" "the stored result survived"; }
else
  bad "$L" "the first gate run did not store a result; out: $OUT"
fi

L="gate: a default-named worktree outside the parent directory is read"
gfx g5; git -C "$ST" worktree remove "$W" || die "g5 remove"
W2="$D/elsewhere/AI_Coding_Starter-alfa-254"
git -C "$ST" worktree add --quiet "$W2" -b feat/z --no-track main || die "g5 add"
ssettings "$W2" "$CURL"; gate
ok "$L" 1 "settings (starter):" "— refuse:" && pass "$L"

L="gate: two matching worktrees are a check failure"
gfx g6; git -C "$ST" worktree add --quiet "$D/elsewhere/AI_Coding_Starter-alfa-254" -b feat/z --no-track main \
  || die "g6 add"
gate
ok "$L" 1 "settings (starter): settings check failed (more than one starter worktree matches AI_Coding_Starter-alfa-254)" \
  && pass "$L"

L="gate: both halves refuse on one line"
gfx g7; ssettings "$W" "$CURL"; ssettings "$CL" '{"permissions":{"allow":["Bash(a\nb)"]}}'; mkmc; gate
if ok "$L" 1; then
  n="$(printf '%s\n' "$OUT" | grep -c '^AUTOMERGE')"
  line="$(printf '%s\n' "$OUT" | grep '^AUTOMERGE: no — settings: ')"
  [ "$n" = 1 ] && case "$line" in *' · settings (starter): '*) true ;; *) false ;; esac \
    && pass "$L" || bad "$L" "AUTOMERGE lines: $n; out: $OUT"
fi

L="gate: a starter refusal withdraws an earlier green result"
gfx g8; gate
if ok "$L" 0 "AUTOMERGE: yes"; then
  ssettings "$W" "$CURL"; gate
  if ok "$L" 1 "settings (starter):"; then
    gate --recheck 9
    ok "$L" 1 "RECHECK: no — no gate result for run $RUN" && pass "$L"
  fi
fi

# ---- the gate's attempt record (#639) --------------------------------------------------------------
# Fixtures of their own, so these cases run beside the rest; the end of this file prints them.
attempts() {
  local L ATT want id i S5
  att() { ATT="$D/main/.agents/team/watch/automerge/alfa.attempt.json"; }
  aj() { jq -r "$1" "$ATT" 2>/dev/null; }
  same() { [ "$2" = "$3" ] || { bad "$1" "got $2, expected $3"; return 1; }; }

  L="attempt record: a green gate names the run, the PR and both halves"
  gfx attg; att; gate
  want="$(jq -ncS --arg r "$RUN" --arg s "$PS" --arg t "$(git --git-dir="$PO" rev-parse main)" \
    --arg tr "$(git --git-dir="$PO" rev-parse "$PS^{tree}")" --arg ss "$TIPX" --arg st "$(omain)" \
    '{run: $r, state: "yes", reason: null, pr_id: 9, source: $s, target: $t, tree: $tr,
      starter: {from: "worktree", source: $ss, target: $st, tree: null, moved: false}}')"
  ok "$L" 0 "AUTOMERGE: yes" && same "$L" "$(jq -cS 'del(.id, .at)' "$ATT")" "$want" \
    && same "$L" "$(jq -r '[(.id | length > 0), (.at | test("Z$"))] | all' "$ATT")" true \
    && same "$L" "$(jq -c 'keys' "$(AMSTORE)")" '["at","pr_id","run","source","target"]' && pass "$L"

  L="attempt record: a recheck leaves it unchanged"
  id="$(cksum < "$ATT")"; gate --recheck 9
  ok "$L" 0 "RECHECK: ok" && same "$L" "$(cksum < "$ATT")" "$id" && pass "$L"

  L="attempt record: a refused gate names its reason"
  S5="$(cksum < "$(AMSTORE)")"; id="$(aj .id)"
  printf '#!/usr/bin/env bash\necho "VERDICT: fail"; exit 1\n' > "$D/mc.sh"; gate
  ok "$L" 1 "AUTOMERGE: no" && same "$L" "$(aj '[.state, .reason, .run] | join("|")')" "no|merge-check: VERDICT: fail|$RUN" \
    && same "$L" "$(cksum < "$(AMSTORE)")" "$S5" && [ "$(aj .id)" != "$id" ] \
    && { printf 'Verdict: not-ready\n' > "$CL/.agents/team/runs/$RUN/qa-report-1.md"; gate; } \
    && same "$L" "$(aj '[.state, .reason] | join("|")')" "no|QA Verdict: not-ready" && pass "$L"

  L="attempt record: a card left by a stricter level does not hold the recheck"
  mkdir -p "$D/main/.agents/team/merge-policy" \
    && jq -n '{obligations: ["always-ask@project"]}' > "$D/main/.agents/team/merge-policy/alfa-$RUN.json" || die "stale card"
  gate --recheck 9
  same "$L" "$(aj .state)" no && ok "$L" 0 "RECHECK: ok" && pass "$L"

  L="attempt record: a gate in progress reads running"
  gfx attr; att; mkmc "cp '$ATT' '$D/aside.json'"; gate
  ok "$L" 0 "AUTOMERGE: yes" && same "$L" "$(jq -r '[.state, .run] | join("|")' "$D/aside.json" 2>&1)" "running|$RUN" \
    && same "$L" "$(jq -r .id "$D/aside.json")" "$(aj .id)" && pass "$L"

  L="attempt record: an older gate never overwrites a newer one"
  gfx atto; att; mkmc "printf '{\"id\": \"newer\", \"state\": \"running\"}\n' > '$ATT'"; gate
  if ok "$L" 0 "AUTOMERGE: yes" && same "$L" "$(jq -c . "$ATT")" '{"id":"newer","state":"running"}'; then
    # The last write waits for the lock; what a newer gate wrote under it stays.
    rm -f "$(AMSTORE)"
    mkmc ": > '$D/at-mc'; for i in \$(seq 200); do [ -e '$D/held' ] && break; sleep 0.1; done"
    gate & i=$!
    for _ in $(seq 200); do [ -e "$D/at-mc" ] && break; sleep 0.1; done
    python3 -I -c 'import fcntl, os, sys, time
att, held, store = sys.argv[1:]
with open(att[:-len(".json")] + ".lock", "a") as fh:
    fcntl.flock(fh, fcntl.LOCK_EX)
    open(held, "w").close()
    for _ in range(200):
        if os.path.exists(store): break
        time.sleep(0.1)
    time.sleep(0.5)
    with open(att, "w") as out: out.write("{\"id\": \"newest\", \"state\": \"no\"}\n")' "$ATT" "$D/held" "$(AMSTORE)"
    wait "$i"
    [ -e "$(AMSTORE)" ] && same "$L" "$(jq -c . "$ATT")" '{"id":"newest","state":"no"}' && pass "$L" \
      || bad "$L" "the interleaved gate: $(cat "$ATT")"
  fi

  L="attempt record: a starter half that moved during the gate is marked"
  gfx attm; att; mkmc "git -C '$W' commit -q --allow-empty -m moved"; gate
  ok "$L" 0 "AUTOMERGE: yes" && same "$L" "$(aj '[.state, .starter.moved, .starter.from] | map(tostring) | join("|")')" "yes|true|worktree" && pass "$L"

  L="attempt record: a landed half names the published tree"
  gfx attl; att; land
  ok "$L" 0 "landed:" && { mkmc; gate; ok "$L" 0 "AUTOMERGE: yes"; } \
    && same "$L" "$(jq -cS .starter "$ATT")" "$(jq -ncS --arg s "$TIPX" --arg t "$(git --git-dir="$O" rev-parse 'main^{tree}')" \
      '{from: "receipt", source: $s, target: null, tree: $t, moved: false}')" && pass "$L"
}
( attempts; echo "END attempts" ) > "$T/attempts.log" 2>&1 &

# ---- the lander's own settings check (#475) ------------------------------------------------------
L="lander: a starter settings change is refused before the merge"
fx l1; ssettings "$W" "$CURL"
OM0="$(omain)"; land
if ok "$L" 3 "settings (starter): settings.json: +1 allow" "refused, nothing merged" "team_settings_diff.py" \
  "push origin <the merge commit>:refs/heads/main"; then
  n0="$nbad"
  [ "$(omain)" = "$OM0" ] && [ "$(git -C "$ST" rev-parse main)" = "$OM0" ] || bad "$L" "main moved"
  [ ! -e "$(RCPT)" ] || bad "$L" "a receipt without a landing"
  [ -d "$W" ] && has_branch feat/x || bad "$L" "worktree or branch removed"
  [ "$nbad" != "$n0" ] || pass "$L"
fi

L="lander: a non-UTF-8 starter settings blob stops the landing"
fx l2; sbadutf "$W"
OM0="$(omain)"; land
ok "$L" 3 "settings (starter): settings check failed (exit 1) — nothing merged" \
  && { [ "$(omain)" = "$OM0" ] && pass "$L" || bad "$L" "origin main moved"; }

L="lander: a hand landing of an approved change is not re-checked"
fx l3; ssettings "$W" "$CURL"; TIPX="$(git -C "$W" rev-parse HEAD)"
git -C "$ST" merge -q --no-ff -m land feat/x && git -C "$ST" push -q origin main || die "l3 hand landing"
MH="$(omain)"; land
if ok "$L" 0 "already merged" "receipt:"; then
  n0="$nbad"
  ! printf '%s\n' "$OUT" | grep -qF 'settings (starter)' || bad "$L" "classified again; out: $OUT"
  [ "$(jq -r .M "$(RCPT)" 2>/dev/null)" = "$MH" ] && [ "$(jq -r .tip "$(RCPT)")" = "$TIPX" ] \
    || bad "$L" "receipt: $(cat "$(RCPT)" 2>&1)"
  [ ! -d "$W" ] && ! has_branch feat/x || bad "$L" "worktree or branch still there"
  [ "$nbad" != "$n0" ] || pass "$L"
fi

L="lander: a merge that writes other settings is not pushed"
fx l4
ssettings "$ST" '{"permissions":{"deny":["Bash(a *)"]}}'
printf '.claude/settings.json merge=weird\n' > "$ST/.gitattributes"
git -C "$ST" add .gitattributes && git -C "$ST" commit -qm attr && git -C "$ST" push -q origin main || die "l4 attr"
git -C "$W" merge -q --no-edit main || die "l4 base"
ssettings "$W" '{"permissions":{"deny":["Bash(a *)","Bash(b *)"]}}'
ssettings "$ST" '{"permissions":{"deny":["Bash(a *)","Bash(c *)"]}}'
git -C "$ST" push -q origin main || die "l4 main"
printf '#!/bin/sh\nprintf %%s %s > "$1"\n' "'$CURL'" > "$D/drv.sh"
git -C "$ST" config merge.weird.driver "sh $D/drv.sh %A"
OM0="$(omain)"; land
if ok "$L" 4 "settings (starter, merge):" "— refuse:" "merged locally, not pushed"; then
  n0="$nbad"
  ! printf '%s\n' "$OUT" | grep -q '^error: settings (starter): ' || bad "$L" "7c refused; out: $OUT"
  ML="$(git -C "$ST" rev-parse HEAD)"
  printf '%s\n' "$OUT" | grep 'settings (starter, merge):' \
    | grep -q "team-overlap.sh check.*the settings check.*push origin $ML:refs/heads/main" \
    || bad "$L" "the recovery order on the refusal line; out: $OUT"
  [ "$(omain)" = "$OM0" ] || bad "$L" "origin main moved"
  land
  ok "$L" 3 "ahead of origin/main" "a merge this lander left" || true
  [ "$(omain)" = "$OM0" ] || bad "$L" "origin main moved on the rerun"
  [ "$nbad" != "$n0" ] || pass "$L"
fi

# ---- --resolved: the lander pushes a hand-resolved conflict merge (#501) ------------------------
# rec_rerun <label> [land args…] → land; while a review is due, record the printed command and land
# again (at most 3 records; a fourth review due is a failure). RC, OUT of the last land.
rec_rerun() {
  local l="$1" i=0 cmd rout; shift
  land "$@"
  while printf '%s\n' "$OUT" | grep -qF "review due"; do
    i=$((i + 1))
    [ "$i" -le 3 ] || { bad "$l" "review due a fourth time; out: $OUT"; return 1; }
    cmd="$(printf '%s\n' "$OUT" | sed -n 's/^  bash \.claude\/lib\/team-overlap\.sh record //p' | sed 's/ --by <who>.*$//')"
    [ -n "$cmd" ] || { bad "$l" "no record command; out: $OUT"; return 1; }
    rout="$(cd "$D/main" && eval "bash \"\$OVL\" record $cmd --by op --note \"read both\"" 2>&1)" \
      || { bad "$l" "record failed: $rout"; return 1; }
    land "$@"
  done
  return 0
}
# cedits → the exit-5 fixture's conflicting f.txt edits; refreshes TIPX, sets OM0.
cedits() {
  printf 'worktree\n' > "$W/f.txt"; git -C "$W" commit -qam wt || die "cedits wt"
  TIPX="$(git -C "$W" rev-parse HEAD)"
  printf 'main\n' > "$ST/f.txt"; git -C "$ST" commit -qam main && git -C "$ST" push -q origin main || die "cedits main"
  OM0="$(omain)"
}
c5() {  # c5 <label> [land args…] → the plain land must stop on the conflict (exit 5)
  local l="$1"; shift
  rec_rerun "$l" "$@" || return 1
  [ "$RC" = 5 ] || { bad "$l" "fixture: expected the exit-5 conflict, rc=$RC; out: $OUT"; return 1; }
}
rcommit() {  # resolve f.txt, commit the merge on main; R = HEAD
  printf 'resolved\n' > "$ST/f.txt"; git -C "$ST" add f.txt && git -C "$ST" commit -q --no-edit || die "resolve"
  R="$(git -C "$ST" rev-parse HEAD)"
}
lacks() { ! printf '%s\n' "$OUT" | grep -qF -- "$1"; }
kept() { [ -d "$W" ] && has_branch feat/x && [ ! -e "$(RCPT)" ]; }

L="resolved: a resolved conflict is pushed after the overlap review on the merge"
fx rsok; proj; ghprof; cedits
if c5 "$L"; then
  n0="$nbad"; rcommit
  land --resolved "$R"
  if ok "$L" 3 "review due" "rerun: bash .claude/lib/team-starter-land.sh alfa --resolved $R"; then
    printf '%s\n' "$OUT" | grep -F '  bash .claude/lib/team-overlap.sh record ' | grep -qF -- "--starter-merge $R" \
      || bad "$L" "the record command does not pin the merge; out: $OUT"
    [ "$(omain)" = "$OM0" ] || bad "$L" "a red overlap check pushed"
    printf '#!/bin/sh\nexit 1\n' > "$O/hooks/pre-receive" && chmod +x "$O/hooks/pre-receive" || die "rsok hook"
    rec_rerun "$L" --resolved "$R"
    if ok "$L" 4 "stop for the Operator"; then
      lacks "pull --no-rebase" || bad "$L" "a reconcile recipe in resolved mode; out: $OUT"
      [ "$(omain)" = "$OM0" ] && kept || bad "$L" "a refused push moved origin, wrote a receipt or cleaned up"
    fi
    rm -f "$O/hooks/pre-receive"
    git -C "$ST" config push.followTags true && git -C "$ST" tag -a v9.9.9 -m t "$R" || die "rsok tag"
    rec_rerun "$L" --resolved "${R:0:12}"
    if ok "$L" 0 "landed: feat/x into main M=$R"; then
      ! git --git-dir="$O" rev-parse -q --verify refs/tags/v9.9.9 >/dev/null || bad "$L" "the tag rode along"
      [ "$(omain)" = "$R" ] || bad "$L" "origin main is not R"
      [ "$(jq -r .M "$(RCPT)" 2>/dev/null)" = "$R" ] && [ "$(jq -r .tip "$(RCPT)")" = "$TIPX" ] \
        || bad "$L" "receipt: $(cat "$(RCPT)" 2>&1)"
      [ ! -d "$W" ] && ! has_branch feat/x || bad "$L" "worktree or branch still there"
    fi
  fi
  [ "$nbad" != "$n0" ] || pass "$L"
fi

L="resolved: a gitlab provider is not refused for the overlap check"
fx rsgl; proj; glprof; cedits
if c5 "$L"; then
  n0="$nbad"; rcommit
  land --resolved "$R"
  if ok "$L" 3 "review due" "rerun: bash .claude/lib/team-starter-land.sh alfa --resolved $R"; then
    lacks "the overlap check cannot run" || bad "$L" "refused as provider gitlab; out: $OUT"
    [ "$(omain)" = "$OM0" ] || bad "$L" "a red overlap check pushed"
    rec_rerun "$L" --resolved "$R"
    if ok "$L" 0 "landed: feat/x into main M=$R" "overlap: reviewed"; then
      [ "$(jq -r .M "$(RCPT)" 2>/dev/null)" = "$R" ] || bad "$L" "receipt: $(cat "$(RCPT)" 2>&1)"
    fi
  fi
  [ "$nbad" != "$n0" ] || pass "$L"
fi

L="resolved: wrong shape pushes nothing"
fx rsshape; cedits
if c5 "$L"; then
  n0="$nbad"; rcommit
  printf 'x\n' > "$ST/extra.txt"; git -C "$ST" add extra.txt && git -C "$ST" commit -qm extra || die "rsshape extra"
  land --resolved "$R"; ok "$L" 3 "not the resolved merge" || true
  land --resolved "$(git -C "$ST" rev-parse HEAD)"; ok "$L" 3 "has parents" || true
  [ "$(omain)" = "$OM0" ] && kept || bad "$L" "origin moved, a receipt, or worktree/branch removed"
  [ "$nbad" != "$n0" ] || pass "$L"
fi

L="resolved: origin moved since the merge pushes nothing"
fx rsmoved; cedits
if c5 "$L"; then
  rcommit
  git -C "$D/seed" pull -q --ff-only "$O" main && printf 'o\n' > "$D/seed/o.txt" && git -C "$D/seed" add o.txt \
    && git -C "$D/seed" commit -qm o && git -C "$D/seed" push -q "$O" main || die "rsmoved push"
  OM1="$(omain)"
  land --resolved "$R"
  ok "$L" 3 "origin main moved" "Operator" && { [ "$(omain)" = "$OM1" ] && pass "$L" || bad "$L" "origin main changed"; }
fi

L="resolved: a clean pair is refused — no conflict"
fx rsclean; OM0="$(omain)"
git -C "$ST" merge -q --no-ff --no-edit feat/x || die "rsclean merge"
R="$(git -C "$ST" rev-parse HEAD)"
land --resolved "$R"
if ok "$L" 3 "no conflict" "stop for the Operator"; then
  lacks "rerun:" && [ "$(omain)" = "$OM0" ] && pass "$L" || bad "$L" "a rerun line or origin moved; out: $OUT"
fi

L="resolved: an edit outside the conflicted paths is refused"
fx rsextra; cedits
if c5 "$L"; then
  printf 'resolved\n' > "$ST/f.txt"; printf 'other\n' > "$ST/m.txt"
  git -C "$ST" add f.txt m.txt && git -C "$ST" commit -q --no-edit || die "rsextra resolve"
  land --resolved "$(git -C "$ST" rev-parse HEAD)"
  ok "$L" 3 "m.txt" "only conflicted paths" && { [ "$(omain)" = "$OM0" ] && pass "$L" || bad "$L" "origin moved"; }
fi

L="resolved: a settings refusal of the merge pushes nothing"
fx rsset; proj; ghprof
ssettings "$ST" '{"permissions":{"deny":["Bash(a *)"]}}'; git -C "$ST" push -q origin main || die "rsset main"
git -C "$W" merge -q --no-edit main || die "rsset base"
ssettings "$W" '{"permissions":{"deny":["Bash(a *)","Bash(b *)"]}}'
ssettings "$ST" '{"permissions":{"deny":["Bash(a *)","Bash(c *)"]}}'
git -C "$ST" push -q origin main || die "rsset main 2"
OM0="$(omain)"
if c5 "$L"; then
  printf '%s\n' "$CURL" > "$ST/.claude/settings.json"
  git -C "$ST" add .claude/settings.json && git -C "$ST" commit -q --no-edit || die "rsset resolve"
  rec_rerun "$L" --resolved "$(git -C "$ST" rev-parse HEAD)"
  ok "$L" 3 "settings (starter, merge):" "— refuse:" "Operator" "not pushed" \
    && { [ "$(omain)" = "$OM0" ] && pass "$L" || bad "$L" "origin moved"; }
fi

# tipfx <name> <resolution fn> → main adds a deny settings file, the worktree adds $CURL (add/add);
# the hand merge is resolved by the function and committed; sets R OM0.
tipfx() {
  fx "$1"; proj; ghprof
  ssettings "$ST" '{"permissions":{"deny":["Bash(a *)"]}}'; git -C "$ST" push -q origin main || die "$1 main"
  ssettings "$W" "$CURL"; OM0="$(omain)"
  git -C "$ST" merge -q --no-ff --no-edit feat/x >/dev/null 2>&1
  git -C "$ST" rev-parse -q --verify MERGE_HEAD >/dev/null || die "$1: the hand merge did not conflict"
  "$2" && git -C "$ST" add .claude/settings.json && git -C "$ST" commit -q --no-edit || die "$1 resolve"
  R="$(git -C "$ST" rev-parse HEAD)"
}
ours() { git -C "$ST" checkout -q --ours .claude/settings.json; }
badutf() { printf '\377\376{}' > "$ST/.claude/settings.json"; }

L="resolved: a tip settings refusal the resolution reverts pushes nothing"
tipfx rstip ours
rec_rerun "$L" --resolved "$R"
ok "$L" 3 "settings (starter):" "— refuse:" "Operator" && { [ "$(omain)" = "$OM0" ] && pass "$L" || bad "$L" "origin moved"; }

L="resolved: a settings check failure offers no push"
tipfx rsbadutf badutf
rec_rerun "$L" --resolved "$R"
if ok "$L" 3 "nothing to approve"; then
  lacks "push origin" && [ "$(omain)" = "$OM0" ] && pass "$L" || bad "$L" "a push line or origin moved; out: $OUT"
fi

L="resolved: already on origin — cleanup only"
fx rspub; cedits
if c5 "$L"; then
  rcommit; git -C "$ST" push -q origin "$R:refs/heads/main" || die "rspub publish"
  land --resolved "$R"
  if ok "$L" 0 "already merged" "M=$R (resolved, already on origin/main)"; then
    [ "$(jq -r .M "$(RCPT)" 2>/dev/null)" = "$R" ] && [ ! -d "$W" ] && ! has_branch feat/x \
      && pass "$L" || bad "$L" "receipt or cleanup; out: $OUT"
  fi
fi

L="resolved: an unrelated published sha is refused"
fx rsunrel; OM0="$(omain)"
land --resolved "$OM0"
ok "$L" 3 "has parents" && { [ "$(omain)" = "$OM0" ] && kept && pass "$L" || bad "$L" "origin moved, receipt or cleanup"; }

L="resolved: a symbolic revision is usage"
fx rssym; OM0="$(omain)"
land --resolved HEAD
ok "$L" 2 && { [ "$(omain)" = "$OM0" ] && pass "$L" || bad "$L" "origin moved"; }

L="resolved: a shadowing origin/main tag is not trusted"
fx rsshadow; cedits
if c5 "$L"; then
  rcommit; git -C "$ST" tag origin/main "$R" || die "rsshadow tag"
  land --resolved "$R"
  ok "$L" 3 "overlap check cannot run" && { lacks "already merged" && kept && pass "$L" || bad "$L" "trusted the tag; out: $OUT"; }
fi

L="resolved: the replay never runs the checkout's merge driver"
fx rsdrv
printf 'f.txt merge=rec\n' > "$ST/.gitattributes"
git -C "$ST" add .gitattributes && git -C "$ST" commit -qm attr && git -C "$ST" push -q origin main || die "rsdrv attr"
git -C "$W" merge -q --no-edit main || die "rsdrv base"
cedits
printf 'touch "%s/drv-ran"; exit 1\n' "$D" > "$D/rec.sh"
git -C "$ST" config merge.rec.driver "sh $D/rec.sh"
if c5 "$L"; then
  n0="$nbad"
  [ -e "$D/drv-ran" ] || bad "$L" "fixture: the checkout's merge did not run the driver"
  rm -f "$D/drv-ran"; rcommit
  land --resolved "$R"
  ok "$L" 3 "overlap check cannot run" && { [ ! -e "$D/drv-ran" ] || bad "$L" "the driver ran"; }
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=merge.rec.driver GIT_CONFIG_VALUE_0="sh $D/rec.sh"
  land --resolved "$R"
  unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0
  ok "$L" 3 "overlap check cannot run" && { [ ! -e "$D/drv-ran" ] || bad "$L" "the runtime-config driver ran"; }
  [ "$nbad" != "$n0" ] || pass "$L"
fi

L="resolved: a ref named like the sha selects nothing"
fx rsref; cedits
if c5 "$L"; then
  rcommit; git -C "$ST" branch "${R:0:12}" "$OM0" 2>/dev/null || die "rsref branch"
  land --resolved "${R:0:12}"
  ok "$L" 3 "overlap check cannot run" && { [ "$(omain)" = "$OM0" ] && pass "$L" || bad "$L" "origin moved"; }
fi

L="resolved: a newline in a path cannot pass the conflict binding"
fx rsnl; NL="$(printf 'a\nb')"
printf 'w\n' > "$W/$NL"; git -C "$W" add -A && git -C "$W" commit -qm nl || die "rsnl wt"
printf 'm\n' > "$ST/$NL"; git -C "$ST" add -A && git -C "$ST" commit -qm nl && git -C "$ST" push -q origin main || die "rsnl main"
OM0="$(omain)"
if c5 "$L"; then
  printf 'r\n' > "$ST/$NL"; printf 'b\n' > "$ST/b"
  git -C "$ST" add -A && git -C "$ST" commit -q --no-edit || die "rsnl resolve"
  land --resolved "$(git -C "$ST" rev-parse HEAD)"
  ok "$L" 3 "only conflicted paths" && { [ "$(omain)" = "$OM0" ] && [ ! -e "$(RCPT)" ] && pass "$L" || bad "$L" "origin moved or a receipt"; }
fi

L="resolved: a moved path outside the conflict is refused; a dash-named conflict is not"
fx rsmv; cedits
if c5 "$L"; then
  n0="$nbad"
  printf 'resolved\n' > "$ST/f.txt"; git -C "$ST" add f.txt && git -C "$ST" mv m.txt m2.txt \
    && git -C "$ST" commit -q --no-edit || die "rsmv resolve"
  land --resolved "$(git -C "$ST" rev-parse HEAD)"
  ok "$L" 3 "m.txt" "only conflicted paths" || true
  fx rsdash
  printf 'w\n' > "$W/-x.txt"; git -C "$W" add -- -x.txt && git -C "$W" commit -qm dash || die "rsdash wt"
  printf 'm\n' > "$ST/-x.txt"; git -C "$ST" add -- -x.txt && git -C "$ST" commit -qm dash \
    && git -C "$ST" push -q origin main || die "rsdash main"
  if c5 "$L"; then
    printf 'r\n' > "$ST/-x.txt"; git -C "$ST" add -- -x.txt && git -C "$ST" commit -q --no-edit || die "rsdash resolve"
    land --resolved "$(git -C "$ST" rev-parse HEAD)"
    ok "$L" 3 "overlap check cannot run" && { lacks "only conflicted paths" || bad "$L" "the dash path failed the binding"; }
  fi
  [ "$nbad" != "$n0" ] || pass "$L"
fi

L="resolved: the branch model is read from origin/main"
fx rsbm
printf '#!/usr/bin/env bash\nexit 7\n' > "$W/.claude/lib/branch-model.sh"; git -C "$W" commit -qam bm || die "rsbm wt"
cedits
if c5 "$L"; then
  rcommit
  land --resolved "$R"
  ok "$L" 3 "overlap check cannot run" && { lacks "branch model of the starter unreadable" && pass "$L" || bad "$L" "read the candidate helper; out: $OUT"; }
fi

# ---- static -------------------------------------------------------------------------------------
! grep -nE '^[^#]*(--force|branch -D)' "$SCRIPT" || bad "no force, no -D" "an executable line forces"

L="exit-4 recipe: classify the new HEAD, then push it"
blk="$(sed -n '/merged locally, not pushed: M=/,/exit 4/p' "$SCRIPT")"
lo="$(printf '%s\n' "$blk" | grep -nF -- '--starter-merge $M --starter-target <origin/main sha>' | head -n 1 | cut -d: -f1)"
lc="$(printf '%s\n' "$blk" | grep -nF 'team_settings_diff.py $ST $root <origin/main sha> <the new HEAD>' | head -n 1 | cut -d: -f1)"
lp="$(printf '%s\n' "$blk" | grep -nF 'push origin <the new HEAD>:refs/heads/main' | head -n 1 | cut -d: -f1)"
pushes="$(printf '%s\n' "$blk" | grep -n 'push origin' || true)"
if [ -n "$lo" ] && [ -n "$lc" ] && [ -n "$lp" ] && [ "$lo" -lt "$lc" ] && [ "$lc" -lt "$lp" ] \
  && ! printf '%s\n' "$pushes" | grep -v 'push origin <the new HEAD>:refs/heads/main' | grep -q . \
  && [ "$(printf '%s\n' "$pushes" | head -n 1 | cut -d: -f1)" -gt "$lc" ] \
  && ! printf '%s\n' "$blk" | grep -qF -- '--starter-merge <the new HEAD> --starter-target'; then
  pass "$L"
else
  bad "$L" "overlap $lo, classifier $lc, push $lp; block: $blk"
fi

wait
grep -v '^END ' "$T/attempts.log"
grep -qx 'END attempts' "$T/attempts.log" && ! grep -q '^FAIL ' "$T/attempts.log" || fail=1
[ "$fail" = 0 ] || exit 1
echo "team-starter-land-test: OK"
