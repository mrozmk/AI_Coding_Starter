#!/usr/bin/env bash
# Shared ground between `team-merge-check.sh` (which decides) and `team-integrate.sh` (which
# publishes): the record digest, the one eligibility check both run, and the `merge-check.json`
# writer; and the settings verdict both the auto-merge gate and the starter lander read.
# Every PR read goes through the main checkout's dispatcher (team_ie_pr), never the clone's.
# Sourced from the MAIN checkout (like team-modes.sh), never executed.
#
# Self-contained on purpose: a team clone may sit on a base whose `team-lib.sh` predates any of
# this, so nothing here depends on helpers from the clone.
# Bash 3.2 compatible (macOS /bin/bash).
# The session-host driver from this (main) checkout: its tmux calls go through sh_tmux.
[ -n "${SH_LIB:-}" ] || . "$(dirname "${BASH_SOURCE[0]}")/session-host-lib.sh"
# team_run_ready's mode roles; team-starter-land.sh sources this library without team-modes.sh.
declare -F team_mode_last_role >/dev/null || . "$(dirname "${BASH_SOURCE[0]}")/team-modes.sh"
# Resolved at source time: a relative BASH_SOURCE would read against whatever cwd a later call has.
TEAM_IE_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEAM_IE_MAIN="$(cd "$TEAM_IE_LIB/../.." && pwd)"

# Usage: team_ie_pr <clone> <verb> … — the MAIN checkout's dispatcher, profile and adapters; origin and
# refs are the clone's (cwd). A role can commit its own team-pr.sh in the clone: never ask that one.
team_ie_pr() { local c="$1"; shift; ( cd "$c" && TEAM_PR_PROFILE_ROOT="$TEAM_IE_MAIN" bash "$TEAM_IE_LIB/team-pr.sh" "$@" ); }

# Usage: team_ie_hgit_env [--obj <objects dir> <git dir>] <git args…> — the lander's hardened git
# (team-starter-land.sh hgit_env): no system/global/runtime config, attributes file, hook, replace
# ref, graft or commit-graph takes part. --obj runs in <git dir> with <objects dir> as its store.
team_ie_hgit_env() {
  local x=()
  if [ "${1:-}" = --obj ]; then x=(GIT_OBJECT_DIRECTORY="$2" GIT_DIR="$3"); shift 3; fi
  env -u GIT_EXTERNAL_DIFF -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
    -u GIT_OBJECT_DIRECTORY -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ATTR_NOSYSTEM=1 GIT_NO_REPLACE_OBJECTS=1 \
    GIT_GRAFT_FILE=/dev/null GIT_OPTIONAL_LOCKS=0 ${x[@]+"${x[@]}"} LC_ALL=C git --no-replace-objects -c core.fsmonitor=false \
    -c core.hooksPath=/dev/null -c core.commitGraph=false -c core.attributesFile=/dev/null "$@"
}

# Usage: team_ie_scratch <clone> → a fresh ref-less bare repository (path on stdout) whose object
#   store is reached through an alternate on the clone's; rc 1 on failure. The caller removes it.
team_ie_scratch() {
  local o d
  o="$(git -C "$1" rev-parse --path-format=absolute --git-path objects 2>/dev/null)" || return 1
  d="$(mktemp -d "${TMPDIR:-/tmp}/team-ie.XXXXXX")" || return 1
  team_ie_hgit_env init --bare -q --template= "$d/r.git" >/dev/null 2>&1 \
    && mkdir -p "$d/r.git/objects/info" && printf '%s\n' "$o" > "$d/r.git/objects/info/alternates" \
    || { rm -rf "$d"; return 1; }
  printf '%s\n' "$d"
}

# Usage: team_ie_parents <clone> <sha> → the full `rev-list --parents -n 1` line of <sha>, read in a
#   ref-less repository with clone-local overrides off; rc 3 with `error: …` on any failure.
team_ie_parents() {
  local d out rc=0
  d="$(team_ie_scratch "$1")" || { echo "error: cannot read the parents of $2" >&2; return 3; }
  out="$(team_ie_hgit_env -C "$d/r.git" rev-list --parents -n 1 "$2^{commit}" 2>/dev/null)" || rc=$?
  rm -rf "$d"
  [ "$rc" = 0 ] && [ -n "$out" ] || { echo "error: cannot read the parents of $2" >&2; return 3; }
  printf '%s\n' "$out"
}

# The roles whose records make up a run. Hardcoded rather than taken from `$TEAM_ROLES`: the digest
# must mean the same thing in the clone and in the main checkout, whatever either side's team-lib.
TEAM_RECORD_ROLES="planner coder qa wrapup cli"

# Usage: team_ie_run_ref <team dir> <run> → <run>, or <run>/r<n> in rework round n ≥ 2 — the same
# rule as team_run_ref (team-lib.sh), kept here because a clone's team-lib may predate it.
team_ie_run_ref() {
  local n; n="$(jq -r --arg r "$2" 'select(.run == $r) | .round' "$1/round" 2>/dev/null)" || n=""
  if [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -gt 1 ]; then echo "$2/r$n"; else echo "$2"; fi
}

# Usage: team_records_digest <team dir> <run> → one sha256 over the run's role records.
# The ONLY definition of `records_digest`. It covers the role records and their `.accepted` markers
# — name plus content — so a NEW record (a resumed workflow) or an edited one changes the digest,
# which is what binds a merge-check verdict to the work it was computed on. Deliberately NOT
# included: merge-check.json / integrate.json / wrapup-state.json / the summary reports, all of
# which the check itself writes or rewrites. Every rework round's records (r*/) count, named by their
# path under the run dir, so a round-1 run digests exactly as before.
team_records_digest() {  # <td> <run>
  local d="$1/runs/$2" r f s
  {
    for r in $TEAM_RECORD_ROLES; do
      for f in "$d/$r-"*.json "$d/$r-"*.json.accepted "$d"/r*/"$r-"*.json "$d"/r*/"$r-"*.json.accepted; do
        [ -f "$f" ] || continue
        s="$(shasum -a 256 < "$f")" || return 1
        printf '%s %s\n' "${f#"$d"/}" "${s%% *}"
      done
    done
  } | LC_ALL=C sort | shasum -a 256 | awk '{print $1}'
}

# Usage: team_lm_union_guard <clone> <pr> <line> <T> < paths → rc 3 with the reason on stderr when a
#   path on stdin is union-merged by T's attributes (or they cannot be read); rc 0 otherwise.
# Union merge would splice overlapping memory edits silently, while the provider's merge reports
# them as conflicting (team-pipeline.md): refuse instead of testing a merge GitHub would not make.
team_lm_union_guard() {
  local clone="$1" pr="$2" line="$3" t="$4" paths attrs union
  paths="$(grep -v '^$' || true)"
  [ -n "$paths" ] || return 0
  attrs="$(printf '%s\n' "$paths" | team_lm_git check-attr --stdin --source "$t" merge)" \
    || { echo "error: PR #$pr: cannot read the merge attributes of $t" >&2; return 3; }
  union="$(printf '%s\n' "$attrs" | sed -n 's/: merge: union$//p')"
  [ -z "$union" ] && return 0
  echo "error: PR #$pr and $line both changed union-merged memory logs: $(echo $union)" \
    "— the provider reports this as conflicting; follow team-pipeline.md → PR conflicting in memory files" >&2
  return 3
}

# Usage: team_local_merge <clone> <pr> <line> <branch> <T> <S> → prints the sha of M = merge(T, S)
#   kept under `refs/team-pr/<pr>/local-merge` in the clone; rc 3 with the reason on stderr.
# Reused while its FULL parent list is still exactly `T S` AND its tree is the merge-tree result,
# so merge-check and integrate (two calls, minutes apart) agree on one sha; a fresh commit-tree would
# carry new timestamps. The guards and merge-tree run on every call: a ref is writable by anything in
# the clone, so only a commit whose content IS merge(T, S) may be reused. Built with
# merge-tree/commit-tree, so the clone's worktree and index are never touched.
# Two union guards, both reading T's attributes — the same ones merge-tree is told to use with
# `--attr-source "$t"` (otherwise it reads the worktree's, which sits at S): the input guard refuses
# a union path both sides changed (it alone names a memory conflict merge-tree itself reports as a
# conflict, e.g. a whole-file modify/delete), the merge guard refuses a union path merge-tree
# content-merged (it alone sees a rename into a union path).
# Computed in isolation (#487): from the merge base on, every git call runs in a scratch ref-less
# repository whose object store IS the clone's (team_lm_git) — the clone's merge.default and
# merge.<x>.driver config, info/attributes, hooks, replace refs and grafts are role-writable and
# would decide conflicts. Objects still land in the clone; only the ref update runs there.
TEAM_LM_OBJ=""; TEAM_LM_DIR=""
team_lm_git() { team_ie_hgit_env --obj "$TEAM_LM_OBJ" "$TEAM_LM_DIR" "$@"; }
team_local_merge() {  # <clone> <pr> <line> <branch> <T> <S>
  local clone="$1" pr="$2" line="$3" branch="$4" t="$5" s="$6" sd rc=0
  # T is the live base tip from ls-remote and S the PR head; the clone may not have fetched them yet.
  git -C "$clone" cat-file -e "$t^{commit}" 2>/dev/null && git -C "$clone" cat-file -e "$s^{commit}" 2>/dev/null \
    || git -C "$clone" fetch --quiet origin "refs/heads/$line" "refs/heads/$branch" 2>/dev/null || true
  git -C "$clone" cat-file -e "$t^{commit}" 2>/dev/null \
    && git -C "$clone" cat-file -e "$s^{commit}" 2>/dev/null \
    || { echo "error: PR #$pr: $line tip $t or head $s is not in $clone — cannot build the local merge" >&2
         return 3; }
  TEAM_LM_OBJ="$(git -C "$clone" rev-parse --path-format=absolute --git-path objects 2>/dev/null)" \
    && sd="$(team_ie_scratch "$clone")" \
    || { echo "error: PR #$pr: cannot create the isolated merge repository" >&2; return 3; }
  TEAM_LM_DIR="$sd/r.git"
  team_lm_build "$@" || rc=$?
  rm -rf "$sd"
  return "$rc"
}
team_lm_build() {  # <clone> <pr> <line> <branch> <T> <S> — team_local_merge's body, in isolation
  local clone="$1" pr="$2" line="$3" branch="$4" t="$5" s="$6"
  local ref="refs/team-pr/$pr/local-merge" have mb dt ds both out tree m mrc=0 gn ge
  mb="$(team_lm_git merge-base "$t" "$s")" \
    || { echo "error: PR #$pr: no merge base of $t and $s" >&2; return 3; }
  # Input guard: the paths both sides changed since the merge base.
  dt="$(team_lm_git diff --no-renames --name-only "$mb" "$t")" \
    && ds="$(team_lm_git diff --no-renames --name-only "$mb" "$s")" \
    || { echo "error: PR #$pr: cannot diff against the merge base $mb" >&2; return 3; }
  # comm must collate like the sort that fed it, or it silently misses common lines.
  both="$(LC_ALL=C comm -12 <(printf '%s\n' "$dt" | LC_ALL=C sort) <(printf '%s\n' "$ds" | LC_ALL=C sort) \
    | grep -v '^$' || true)"
  printf '%s\n' "$both" | team_lm_union_guard "$clone" "$pr" "$line" "$t" || return 3
  # -z output: `<tree>NUL NUL`, then per message `<n>NUL<path>…NUL<type>NUL<message>NUL`; NULs become
  # newlines and newlines (inside messages) \002, so each field is one line.
  out="$(set -o pipefail
         team_lm_git --attr-source "$t" merge-tree --write-tree --messages -z "$t" "$s" \
           2>/dev/null | LC_ALL=C tr '\n\0' '\002\n')" || mrc=$?
  case "$mrc" in
    0) ;;
    1) echo "error: PR #$pr conflicts with $line on the current base ($t) — resolve it on the PR" >&2
       return 3 ;;
    *) echo "error: PR #$pr: git merge-tree failed (exit $mrc)" >&2; return 3 ;;
  esac
  tree="$(printf '%s\n' "$out" | sed -n 1p)"
  # The stable `Auto-merging` type names every content-merged path by its RESULT name.
  printf '%s\n' "$out" | LC_ALL=C awk 'NR <= 2 { next }
      st == 0 { n = $0 + 0; st = 1; k = 0; p = ""; next }
      st == 1 && k < n { p = p $0 "\n"; k++; next }
      st == 1 { ty = $0; st = 2; next }
      st == 2 { if (ty == "Auto-merging") printf "%s", p; st = 0 }' \
    | team_lm_union_guard "$clone" "$pr" "$line" "$t" || return 3
  have="$(git -C "$clone" rev-parse -q --verify "$ref^{commit}" 2>/dev/null || true)"
  if [ -n "$have" ] \
    && [ "$(team_ie_parents "$clone" "$have" 2>/dev/null)" = "$have $t $s" ] \
    && [ "$(team_lm_git rev-parse -q --verify "$have^{tree}" 2>/dev/null)" = "$tree" ]; then
    printf '%s\n' "$have"; return 0
  fi
  # The hardened env reads no config: the committer identity is the clone's, as strings only.
  gn="$(git -C "$clone" config user.name 2>/dev/null || true)"
  ge="$(git -C "$clone" config user.email 2>/dev/null || true)"
  gn="${gn:-team-integrate}"; ge="${ge:-team-integrate@localhost}"
  m="$(GIT_AUTHOR_NAME="$gn" GIT_AUTHOR_EMAIL="$ge" GIT_COMMITTER_NAME="$gn" GIT_COMMITTER_EMAIL="$ge" \
         team_lm_git commit-tree "$tree" -p "$t" -p "$s" -m "Merge pull request #$pr from $branch")" \
    || { echo "error: PR #$pr: cannot create the local merge commit" >&2; return 3; }
  git -C "$clone" update-ref "$ref" "$m" \
    || { echo "error: PR #$pr: cannot store $ref" >&2; return 3; }
  printf '%s\n' "$m"
}

# Usage: team_merge_commit_now <clone> <pr> <line> <branch>
#   rc 0 · 3 refusal (conflict, incomplete readiness, local merge refused) · 4 recomputing
#   The commit the integrator would push right now, from the main dispatcher's `readiness`, by its
#   three answers: `ok` — the host's merge under `refs/team-pr/<pr>/merge` in the clone; `pending`
#   with reason `stale-base` — the local merge under `refs/team-pr/<pr>/local-merge` (any other
#   pending is rc 4); `local` (reason `no-merge-ref`, a host with no merge ref) — the local merge of
#   the answered tips. Resets, then sets IE_SRC / IE_TGT / IE_MERGE / IE_MERGE_REF.
team_merge_commit_now() {
  local clone="$1" pr="$2" line="$3" branch="$4" out rc=0 merge
  IE_SRC=""; IE_TGT=""; IE_MERGE=""; IE_MERGE_REF=""
  out="$(team_ie_pr "$clone" readiness "$pr")" || rc=$?
  # A refusal before any ref is read (fork, closed PR) prints to stderr only — no JSON to parse.
  merge=unknown
  [ -z "$out" ] || merge="$(jq -r '.merge // "unknown"' <<<"$out" 2>/dev/null || echo unknown)"
  # readiness reports `conflict` only with a non-zero exit.
  [ "$merge" != conflict ] \
    || { echo "error: PR #$pr conflicts with $line — resolve it on the PR" >&2; return 3; }
  if [ "$merge" = local ]; then
    IE_TGT="$(jq -r '.target_sha // ""' <<<"$out")"
    IE_SRC="$(jq -r '.source_sha // ""' <<<"$out")"
    [ "$rc" = 0 ] && [ -n "$IE_SRC" ] && [ -n "$IE_TGT" ] \
      || { echo "error: readiness of PR #$pr is incomplete: $out" >&2; return 3; }
    IE_MERGE="$(team_local_merge "$clone" "$pr" "$line" "$branch" "$IE_TGT" "$IE_SRC")" || return 3
    IE_MERGE_REF="refs/team-pr/$pr/local-merge"
    echo "PR #$pr: no host merge ref — testing the local merge $IE_MERGE of $line $IE_TGT and $IE_SRC" >&2
    return 0
  fi
  if [ "$rc" != 0 ] && [ "$(jq -r '.reason // ""' <<<"$out" 2>/dev/null)" != stale-base ]; then
    echo "error: PR #$pr merge ref is $merge — the host is still recomputing, rerun later" >&2
    return 4
  fi
  IE_TGT="$(jq -r '.target_sha // ""' <<<"$out")"
  IE_SRC="$(jq -r '.source_sha // ""' <<<"$out")"
  [ -n "$IE_SRC" ] && [ -n "$IE_TGT" ] \
    || { echo "error: readiness of PR #$pr is incomplete: $out" >&2; return 3; }
  if [ "$rc" = 0 ]; then
    IE_MERGE="$(jq -r '.merge_sha // ""' <<<"$out")"; IE_MERGE_REF="refs/team-pr/$pr/merge"
    [ -n "$IE_MERGE" ] || { echo "error: readiness of PR #$pr is incomplete: $out" >&2; return 3; }
  else
    IE_MERGE="$(team_local_merge "$clone" "$pr" "$line" "$branch" "$IE_TGT" "$IE_SRC")" || return 3
    IE_MERGE_REF="refs/team-pr/$pr/local-merge"
    echo "PR #$pr merge ref is stale (built on $(jq -r .merge_base_sha <<<"$out"), $line is at" \
      "$IE_TGT) — testing the local merge $IE_MERGE instead" >&2
  fi
}

# Usage: team_ie_no <message> → prints `error: <message>` on stderr, rc 3 (the refusal formatter).
team_ie_no() { echo "error: $1" >&2; return 3; }

# Usage: team_settings_verdict <git dir> <main root> <target> <source> — the settings classifier on
# one revision pair, with the integrator's outcome rule. Sets TSV_KIND (pass | refuse | failed),
# TSV_TEXT (one display line: classifier output with control characters visible, or
# `settings check failed (exit <n>)`). Exit 1 alone is no refusal: a non-UTF-8 blob escapes the
# classifier with exit 1 and no verdict.
team_settings_verdict() {
  local out rc=0
  out="$(python3 -I "$TEAM_IE_LIB/team_settings_diff.py" "$1" "$2" "$3" "$4")" || rc=$?
  TSV_TEXT="$(printf '%s' "$out" | LC_ALL=C tr '\n\r\t' '   ' | LC_ALL=C tr '\001-\037\177' '?')"
  case "$rc:$out" in
    0:*) TSV_KIND=pass ;;
    1:*' — refuse: '*) TSV_KIND=refuse ;;
    *) TSV_KIND=failed; TSV_TEXT="settings check failed (exit $rc)" ;;
  esac
}

# Usage: team_run_ready <team> <clone> <run> <mode> → rc 0 ready · 3 refusal (`error: …` on stderr)
#   The ONE definition of "accepted and idle", shared by integrate (through
#   team_integration_eligible) and team-starter-land.sh: the work is accepted and nobody works on it.
team_run_ready() {  # <team> <clone> <run> <mode>
  local team="$1" clone="$2" run="$3" mode="$4"
  local td="$clone/.agents/team" rd role rec
  [ -n "$run" ] || { team_ie_no "no run id for team $team — nothing to integrate"; return 3; }
  rd="$td/runs/$(team_ie_run_ref "$td" "$run")"

  # (1) the work is accepted: the accepted done record of the mode's last role —
  # cli in cli, qa in quick, qa AND wrapup otherwise (Amendment 3; a quick clone on the pre-#296
  # qa.md keeps its wrapup).
  ie_accepted() {  # ie_accepted <role> → the record path
    local f
    f="$(ls -1 "$rd/$1-"*.json.accepted 2>/dev/null | tail -n 1)" || true
    [ -n "$f" ] || return 1
    printf '%s\n' "${f%.accepted}"
  }
  local last; last="$(team_mode_last_role "$mode" "$clone")"
  [ -n "$last" ] || { team_ie_no "the TeamLead has not chosen the mode of run '$run'"; return 3; }
  if [ "$last" != wrapup ]; then
    rec="$(ie_accepted "$last")" || { team_ie_no "no accepted $last record in run '$run'"; return 3; }
    [ "$(jq -r .verdict "$rec")" = done ] || { team_ie_no "accepted $last record is not done"; return 3; }
  else
    rec="$(ie_accepted qa)" || { team_ie_no "no accepted qa record in run '$run'"; return 3; }
    [ "$(jq -r .verdict "$rec")" = done ] || { team_ie_no "accepted qa record is not done"; return 3; }
    rec="$(ie_accepted wrapup)" || { team_ie_no "wrapup not done in run '$run'"; return 3; }
    [ "$(jq -r .verdict "$rec")" = done ] || { team_ie_no "accepted wrapup record is not done"; return 3; }
  fi

  # (2) nobody is working: no live role, no runner, no role tmux session.
  [ ! -f "$td/session.json" ] \
    || { team_ie_no "a role is still live ($(jq -r .role "$td/session.json")) — wait for it to finish"
         return 3; }
  # `$TD/lock` is the runner's authoritative state, not tmux: `team-run.sh <team>; read` leaves the
  # `<team>-runner` session alive long after the runner exited, so tmux would refuse forever.
  [ ! -e "$td/lock" ] \
    || { team_ie_no "the runner still holds $td/lock (pid $(cat "$td/lock/pid" 2>/dev/null || echo none))"
         return 3; }
  local m; m="$(sh_main_root 2>/dev/null)" || m=""
  if [ -n "$m" ]; then
    for role in ${TEAM_ROLES:-planner coder qa wrapup} cli; do
      ! sh_alive_addr "$m" "$team-$role" 2>/dev/null \
        || { team_ie_no "the $role session of $team is still alive"; return 3; }
    done
  fi
}

# Usage: team_integration_eligible <team> <clone> <run> <mode> <pr>
#   rc 0 eligible · 3 refusal · 4 recoverable (the host still recomputing its merge ref)
#   sets IE_SRC / IE_TGT / IE_MERGE from `team-pr.sh readiness`, and IE_MERGE_REF to the clone ref
#   carrying IE_MERGE. A merge ref the host has not rebuilt since the line moved (`stale-base`) is not
#   waited out, and a host with no merge ref answers `local`: in both, M = merge(T, S) is built
#   locally (team_local_merge) and that is what gets tested.
#
# Run TWICE on the same run: by merge-check before the gates, and by integrate immediately before
# the push, under the integration lock. The second call is what makes the gate verdict mean
# anything — between the two, a role could have restarted, the clone could have gone dirty, or
# the host could have rebuilt the merge ref.
IE_SRC=""; IE_TGT=""; IE_MERGE=""; IE_MERGE_REF=""
team_integration_eligible() {  # <team> <clone> <run> <mode> <pr>
  local team="$1" clone="$2" run="$3" mode="$4" pr="$5"
  local td="$clone/.agents/team" branch line out
  IE_SRC=""; IE_TGT=""; IE_MERGE=""; IE_MERGE_REF=""
  # (1)–(2) accepted and idle.
  team_run_ready "$team" "$clone" "$run" "$mode" || return 3
  branch="$(jq -r '.branch // ""' "$td/team.json")" || { team_ie_no "cannot read $td/team.json"; return 3; }
  line="$(jq -r '.line // ""' "$td/team.json")"

  # (3) the clone is clean: an uncommitted file is work that never reached the PR. The exit status
  # is read SEPARATELY from the output — a `git status` that FAILS prints nothing on stdout, so
  # testing only for empty output would read a broken or unreadable repository as a clean one.
  # Stdout only: with GIT_GRAFT_FILE exported by the callers git prints a deprecation hint on stderr,
  # which a 2>&1 capture would read as a dirty clone; stderr is shown only on a failed status.
  local st_out st_err st_rc=0
  st_err="$(mktemp "${TMPDIR:-/tmp}/team-ie-st.XXXXXX")" \
    || { team_ie_no "cannot create a scratch file for the status of $clone"; return 3; }
  st_out="$(git -C "$clone" status --porcelain 2>"$st_err")" || st_rc=$?
  if [ "$st_rc" != 0 ]; then
    st_out="$(cat "$st_err")"; rm -f "$st_err"
    team_ie_no "cannot read the status of $clone (git exit $st_rc): $st_out"; return 3
  fi
  rm -f "$st_err"
  [ -z "$st_out" ] || { team_ie_no "clone $clone is dirty"; return 3; }

  # (4) the PR is ours, active, published, and on exactly the refs team.json names.
  team_ie_pr "$clone" identity "$pr" "$branch" "$line" \
    || { team_ie_no "PR #$pr identity mismatch ($branch → $line)"; return 3; }
  out="$(team_ie_pr "$clone" state "$pr")" \
    || { team_ie_no "cannot read the state of PR #$pr"; return 3; }
  [ "$(jq -r '.draft' <<<"$out")" = false ] \
    || { team_ie_no "PR #$pr is still a draft — publish it first"; return 3; }

  # (5) readiness: the tested merge commit.
  team_merge_commit_now "$clone" "$pr" "$line" "$branch" || return $?
}

# Usage: team_merge_check_write <file> <run> <pr> <repo> <head_ref> <base_ref> <source_sha>
#                              <target_sha> <merge_sha> <records_digest> <verdict> <repo_url>
# tmp + `mv`: a reader (integrate) must never see half a verdict.
team_merge_check_write() {
  local f="$1"
  mkdir -p "$(dirname "$f")"
  jq -n --arg run "$2" --arg pr "$3" --arg repo "$4" --arg head "$5" --arg base "$6" \
    --arg src "$7" --arg tgt "$8" --arg merge "$9" --arg dig "${10}" --arg v "${11}" \
    --arg url "${12}" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{run: $run, pr: $pr, repo: $repo, repo_url: $url, head_ref: $head, base_ref: $base, source_sha: $src,
      target_sha: $tgt, merge_sha: $merge, records_digest: $dig, verdict: $v, at: $at}' \
    > "$f.tmp" && mv "$f.tmp" "$f"
}
