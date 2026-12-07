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

# Usage: team_ie_merges <clone> <from> <to> → the merge commits of <from>..<to>, one per line, read
#   like team_ie_parents; rc 3 with `error: …` on any failure.
team_ie_merges() {
  local d out rc=0
  d="$(team_ie_scratch "$1")" || { echo "error: cannot read the commits $2..$3" >&2; return 3; }
  out="$(team_ie_hgit_env -C "$d/r.git" rev-list --min-parents=2 "$2..$3" 2>/dev/null)" || rc=$?
  rm -rf "$d"
  [ "$rc" = 0 ] || { echo "error: cannot read the commits $2..$3" >&2; return 3; }
  printf '%s' "$out"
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

# Usage: team_lm_union_guard <pr> <line> <T> < paths → rc 3 with the reason on stderr when a
#   path on stdin is union-merged by T's attributes (or they cannot be read); rc 0 otherwise.
# Union merge would splice overlapping memory edits silently, while the provider's merge reports
# them as conflicting (team-pipeline.md): refuse instead of testing a merge GitHub would not make.
team_lm_union_guard() {
  local pr="$1" line="$2" t="$3" paths attrs union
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
  printf '%s\n' "$both" | team_lm_union_guard "$pr" "$line" "$t" || return 3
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
    | team_lm_union_guard "$pr" "$line" "$t" || return 3
  have="$(git -C "$clone" rev-parse -q --verify "$ref^{commit}" 2>/dev/null || true)"
  if [ -n "$have" ] \
    && [ "$(team_lm_git rev-list --parents -n 1 "$have^{commit}" 2>/dev/null)" = "$have $t $s" ] \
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

# ---- the resolution merge (#502): `team-merge-check.sh --resolution-reviewed` -------------------
# A mechanical conflict outside memory is resolved by the Supervisor's one merge R of the line into
# the team branch at the final revision W. Every read that decides runs in a scratch ref-less
# repository whose objects are the clone's (team_ie_scratch, #487): clone config, attributes,
# replace refs and grafts are role-writable. The binding mirrors team-starter-land.sh --resolved.
RES_L=""; RES_DIR=""; RES_SDIR=""; RES_PATHS_FILE=""; RES_COMPARED_FILE=""; RES_UNION=""
RES_STARTER_TREE=""; RES_STARTER_LINES=""; RES_STEPS=""
team_resolution_cleanup() {
  [ -z "$RES_DIR" ] || rm -rf "$RES_DIR"; [ -z "$RES_SDIR" ] || rm -rf "$RES_SDIR"
  RES_DIR=""; RES_SDIR=""
}
team_res_git() { team_ie_hgit_env -C "$RES_DIR/r.git" "$@"; }
# team_res_entry <git fn> <rev> <path> → `<type> <object>` of <path> at <rev>, or `absent`; rc 1 on a
#   failed read. The mode is not compared: a resolution binds bytes and presence.
team_res_entry() {
  local e
  e="$(GIT_LITERAL_PATHSPECS=1 "$1" ls-tree --format='%(objecttype) %(objectname)' "$2" -- "$3")" || return 1
  printf '%s\n' "${e:-absent}"
}

# Usage: team_resolution_check <clone> <W> <R> <T> <starter root|""> <receipt path|""> <team>
#                              <ticket> <run> <pr branch> → rc 0 · 3 refusal (`error: …` on stderr)
#   R must be one merge whose first parent is W and whose second parent L is on the line (T); it may
#   change only the paths git's own replay of W + L leaves conflicted (none on a clean replay), never
#   take the line's version of a path the run changed, and must carry the landed starter half's
#   bytes on every conflicted path that half carries. Sets RES_L, RES_DIR (team_resolution_cleanup
#   removes it), RES_PATHS_FILE (NUL list: the resolved set), RES_COMPARED_FILE
#   (NUL pairs <path> <landed entry>), RES_UNION (union-merged logs both parents changed, or a rename
#   brought into one), RES_STARTER_TREE, RES_STARTER_LINES (`resolution starter: …` lines).
team_resolution_check() {
  local clone="$1" w="$2" r="$3" t="$4" sroot="$5" rcpt="$6" team="$7" ticket="$8" run="$9" prb="${10}"
  local d p n p1 rc conflict rt mb dw dl both amp cand attrs er el ew
  RES_L=""; RES_UNION=""; RES_STARTER_TREE=""; RES_STARTER_LINES=""
  team_resolution_cleanup
  d="$(team_ie_scratch "$clone")" || { team_ie_no "cannot create the isolated resolution repository"; return 3; }
  RES_DIR="$d"; RES_PATHS_FILE="$d/resolved"; RES_COMPARED_FILE="$d/compared"
  : > "$RES_PATHS_FILE"; : > "$RES_COMPARED_FILE"
  # 1. Shape: exactly two parents, W first, the second on the line.
  p="$(team_ie_parents "$clone" "$r")" || return 3
  n="$(awk '{ print NF }' <<<"$p")"; p1="$(awk '{ print $2 }' <<<"$p")"
  [ "$n" = 3 ] && [ "$p1" = "$w" ] \
    || { team_ie_no "the source $r is not one merge on the final revision $w — --resolution-reviewed accepts only that"; return 3; }
  RES_L="$(awk '{ print $3 }' <<<"$p")"
  rc=0; team_res_git merge-base --is-ancestor "$RES_L" "$t" 2>/dev/null || rc=$?
  case "$rc" in
    0) ;;
    1) team_ie_no "second parent $RES_L of $r is not on the line ($t)"; return 3 ;;
    *) team_ie_no "cannot compare $RES_L with the line tip $t (git exit $rc)"; return 3 ;;
  esac
  # 2. The replay of W + L with L's attributes (the line's, as the provider's merge reads them).
  rc=0
  team_res_git --attr-source "$RES_L" merge-tree --write-tree --name-only --no-messages -z "$w" "$RES_L" \
    > "$d/replay.out" 2> "$d/replay.err" || rc=$?
  case "$rc" in
    0) conflict=0 ;;
    1) conflict=1 ;;
    *) team_ie_no "conflict replay of $w and $RES_L failed (git exit $rc): $(head -n 1 "$d/replay.err")"; return 3 ;;
  esac
  rt=""; IFS= read -r -d '' rt < "$d/replay.out" || true
  [[ "$rt" =~ ^[0-9a-f]{40,64}$ ]] || { team_ie_no "the conflict replay of $w and $RES_L printed no tree"; return 3; }
  team_res_git diff-tree -r --no-renames --name-only -z "$rt" "$r^{tree}" > "$d/changed" 2>/dev/null \
    || { team_ie_no "cannot diff $r against the replayed merge"; return 3; }
  # 3. The binding — byte strings, NUL-delimited: a path may hold a newline. (A file, never a here-doc
  #    inside $(…): bash 3.2 misparses one holding parentheses.)
  rc=0
  python3 -I - "$conflict" "$d/replay.out" "$d/changed" "$RES_PATHS_FILE" "$w" "$RES_L" "$r" \
    > "$d/msg" 2>/dev/null <<'PY' || rc=$?
import sys
conflict, replay, changed_f, out, w, l, r = sys.argv[1:8]
try:
    with open(replay, "rb") as fh:
        conflicted = set(f for f in fh.read().split(b"\0")[1:] if f)
    with open(changed_f, "rb") as fh:
        changed = set(f for f in fh.read().split(b"\0") if f)
except OSError:
    sys.exit(2)
def show(ps):
    return " ".join(repr(p.decode("utf-8", "surrogateescape")) for p in sorted(ps))
if conflict != "1":
    if changed:
        print("no conflict between %s and %s, but %s changes: %s — a resolution merge resolves a conflict" % (w, l, r, show(changed)))
        sys.exit(1)
    resolved = set()
else:
    extra = changed - conflicted
    if extra:
        print("%s changes paths outside the conflict: %s — a resolution edits only conflicted paths" % (r, show(extra)))
        sys.exit(1)
    resolved = conflicted
with open(out, "wb") as fh:
    fh.write(b"".join(p + b"\0" for p in sorted(resolved)))
PY
  case "$rc" in
    0) ;;
    1) team_ie_no "$(cat "$d/msg")"; return 3 ;;
    *) team_ie_no "the conflict binding comparison failed (exit $rc)"; return 3 ;;
  esac
  # 4. Union-merged logs: changed on both parents, or a content merge into one (a rename escapes the
  #    path intersection — team_lm_build reads the same `Auto-merging` records).
  mb="$(team_res_git merge-base "$w" "$RES_L")" || { team_ie_no "no merge base of $w and $RES_L"; return 3; }
  dw="$(team_res_git diff --no-renames --name-only "$mb" "$w")" \
    && dl="$(team_res_git diff --no-renames --name-only "$mb" "$RES_L")" \
    || { team_ie_no "cannot diff against the merge base $mb"; return 3; }
  both="$(LC_ALL=C comm -12 <(printf '%s\n' "$dw" | LC_ALL=C sort) <(printf '%s\n' "$dl" | LC_ALL=C sort) \
    | grep -v '^$' || true)"
  # -z: `<tree>NUL`, the conflicted entries, an empty field, then per message `<n>NUL<path>…NUL<type>
  # NUL<message>NUL`; NULs become newlines and newlines \002, so each field is one line.
  rc=0
  team_res_git --attr-source "$RES_L" merge-tree --write-tree --messages -z "$w" "$RES_L" \
    > "$d/messages" 2>/dev/null || rc=$?
  case "$rc" in 0|1) ;; *) team_ie_no "the message replay of $w and $RES_L failed (exit $rc)"; return 3 ;; esac
  LC_ALL=C tr '\n\0' '\002\n' < "$d/messages" | LC_ALL=C awk 'NR == 1 { next }
      hdr == 0 { if ($0 == "") hdr = 1; next }
      st == 0 { n = $0 + 0; st = 1; k = 0; p = ""; next }
      st == 1 && k < n { p = p $0 "\n"; k++; next }
      st == 1 { ty = $0; st = 2; next }
      st == 2 { if (ty == "Auto-merging") printf "%s", p; st = 0 }' > "$d/automerged"
  amp="$(cat "$d/automerged")"
  cand="$(printf '%s\n%s\n' "$both" "$amp" | grep -v '^$' | LC_ALL=C sort -u || true)"
  if [ -n "$cand" ]; then
    attrs="$(printf '%s\n' "$cand" | team_res_git check-attr --stdin --source "$RES_L" merge)" \
      || { team_ie_no "cannot read the merge attributes of $RES_L"; return 3; }
    RES_UNION="$(printf '%s\n' "$attrs" | sed -n 's/: merge: union$//p' | tr '\n' ' ' | sed 's/ $//')"
  fi
  # 5. The line's version of a path the run changed drops the run's change: a decision, not a fix.
  while IFS= read -r -d '' p; do
    er="$(team_res_entry team_res_git "$r" "$p")" && el="$(team_res_entry team_res_git "$RES_L" "$p")" \
      && ew="$(team_res_entry team_res_git "$w" "$p")" \
      || { team_ie_no "cannot read $(printf '%q' "$p") at $r, $RES_L or $w"; return 3; }
    if [ "$er" = "$el" ] && [ "$ew" != "$el" ]; then
      team_ie_no "$(printf '%q' "$p"): $r takes the line's version — the run's change there is dropped; that is a decision, bring it to the Operator"
      return 3
    fi
  done < "$RES_PATHS_FILE"
  # 6. The starter half.
  [ -z "$sroot" ] || team_res_starter "$sroot" "$rcpt" "$team" "$ticket" "$run" "$prb" "$r" || return 3
  return 0
}

# team_res_starter <starter root> <receipt> <team> <ticket> <run> <pr branch> <R> — step 6 above.
team_res_starter() {
  local sroot="$1" rcpt="$2" team="$3" ticket="$4" run="$5" prb="$6" r="$7" d="$RES_DIR"
  local rrun base tip m at landed p er es wl target hit c
  sg() { team_ie_hgit_env -C "$RES_SDIR/r.git" "$@"; }
  if [ -z "$rcpt" ] || [ ! -f "$rcpt" ]; then
    # No receipt: a starter half still in a worktree (by the lander's name or on the PR's branch), or
    # on a local branch of that name the published main does not contain, is not landed.
    wl="$(git -C "$sroot" worktree list --porcelain -z 2>/dev/null | tr '\0' '\n')" \
      || { team_ie_no "cannot read the worktree registry of $sroot"; return 3; }
    target="$(basename "$sroot")-$team-$ticket"
    hit="$(printf '%s\n' "$wl" | awk -v t="$target" -v b="refs/heads/$prb" '
      /^worktree / { p = substr($0, 10); k = split(p, a, "/"); if (a[k] == t) h = 1 }
      $0 == "branch " b { h = 1 }
      END { if (h) print "hit" }')"
    if [ -z "$hit" ] && c="$(git -C "$sroot" rev-parse -q --verify "refs/heads/$prb^{commit}" 2>/dev/null)"; then
      git -C "$sroot" merge-base --is-ancestor "$c" refs/remotes/origin/main 2>/dev/null || hit=branch
    fi
    [ -z "$hit" ] || { team_ie_no "the starter half is not landed — land it first (team-pipeline.md §6 step 3)"; return 3; }
    RES_STARTER_LINES="resolution starter: no starter half"
    return 0
  fi
  rrun="$(jq -r '.run // ""' "$rcpt" 2>/dev/null)" || { team_ie_no "the starter receipt $rcpt is unreadable"; return 3; }
  [ "$rrun" = "$run" ] || { team_ie_no "the starter receipt belongs to run '$rrun', not $run"; return 3; }
  base="$(jq -r '.base // ""' "$rcpt")"; tip="$(jq -r '.tip // ""' "$rcpt")"
  m="$(jq -r '.M // ""' "$rcpt")"; at="$(jq -r '.main_at // ""' "$rcpt")"
  landed="${m:-$tip}"
  RES_SDIR="$(team_ie_scratch "$sroot")" || { team_ie_no "cannot create the isolated starter repository"; return 3; }
  for c in "$landed" "$base" "$tip" ${m:+"$m"}; do
    [ -n "$c" ] && sg cat-file -e "$c^{commit}" 2>/dev/null \
      || { team_ie_no "cannot read the landed starter merge ${c:-<none>} (receipt $rcpt)"; return 3; }
  done
  RES_STARTER_TREE="$(sg rev-parse "$landed^{tree}")" || { team_ie_no "cannot read the tree of $landed"; return 3; }
  # Carried: what the half changed (base..tip) and what its landing merge changed (M^1..M) — a
  # resolution that kept main's version of a path is still bound to it.
  { sg diff --no-renames --name-only -z "$base" "$tip" \
      && if [ -n "$m" ]; then sg diff --no-renames --name-only -z "$m^1" "$m"; fi; } > "$d/carried" 2>/dev/null \
    || { team_ie_no "cannot list what the starter half carries ($base..$tip${m:+, $m^1..$m})"; return 3; }
  : > "$d/after"
  if [ -n "$at" ] && [ "$at" != "$landed" ]; then
    sg cat-file -e "$at^{commit}" 2>/dev/null && sg diff-tree -r --no-renames --name-only -z "$landed" "$at" > "$d/after" 2>/dev/null \
      || { team_ie_no "cannot read the starter's main_at $at (receipt $rcpt)"; return 3; }
  fi
  python3 -I - "$RES_PATHS_FILE" "$d/carried" > "$d/both" <<'PY' || { team_ie_no "the starter path comparison failed"; return 3; }
import sys
with open(sys.argv[1], "rb") as fh:
    resolved = [f for f in fh.read().split(b"\0") if f]
with open(sys.argv[2], "rb") as fh:
    carried = set(f for f in fh.read().split(b"\0") if f)
sys.stdout.buffer.write(b"".join(p + b"\0" for p in resolved if p in carried))
PY
  while IFS= read -r -d '' p; do
    er="$(team_res_entry team_res_git "$r" "$p")" && es="$(team_res_entry sg "$landed" "$p")" \
      || { team_ie_no "cannot read $(printf '%q' "$p") at $r or $landed"; return 3; }
    [ "$er" = "$es" ] \
      || { team_ie_no "$(printf '%q' "$p") differs from the landed starter tree $landed — the PR must carry the starter's resolution"; return 3; }
    if tr '\0' '\n' < "$d/after" | grep -qxF -- "$p"; then
      team_ie_no "$(printf '%q' "$p"): the starter path changed after the landing merge (main_at $at) — the Operator compares by hand"
      return 3
    fi
    printf '%s\0%s\0' "$p" "$es" >> "$RES_COMPARED_FILE"
    RES_STARTER_LINES="${RES_STARTER_LINES:+$RES_STARTER_LINES
}resolution starter: $p = $landed"
  done < "$d/both"
  [ -n "$RES_STARTER_LINES" ] || RES_STARTER_LINES="resolution starter: no resolved path is the starter's ($landed)"
  return 0
}

# Usage: team_resolution_paths_json → the resolved set as a JSON array of strings.
team_resolution_paths_json() {
  python3 -I - "$RES_PATHS_FILE" <<'PY'
import json, sys
with open(sys.argv[1], "rb") as fh:
    print(json.dumps([p.decode("utf-8", "surrogateescape") for p in fh.read().split(b"\0") if p]))
PY
}

# Usage: team_resolution_merge_keeps <M> → rc 0 · 3 (`error: …`): every starter-compared path keeps
#   its landed entry in the tested merge M (a line move after the resolution may change it).
team_resolution_merge_keeps() {
  local m="$1" p e em
  while IFS= read -r -d '' p && IFS= read -r -d '' e; do
    em="$(team_res_entry team_res_git "$m" "$p")" || { team_ie_no "cannot read $(printf '%q' "$p") at $m"; return 3; }
    [ "$em" = "$e" ] \
      || { team_ie_no "$(printf '%q' "$p"): the tested merge changes a starter-resolved path (the line moved after the resolution) — bring it to the Operator"; return 3; }
  done < "$RES_COMPARED_FILE"
}

# Usage: team_resolution_review <ledger file> <run> <R> <T> → rc 0 · 4 no entry for R on T ·
#   3 an entry lists no project place for a resolved path (that path, quoted, on stdout).
team_resolution_review() {
  python3 -I - "$1" "$2" "$3" "$4" "$RES_PATHS_FILE" <<'PY'
import json, re, sys
led, run, r, t, paths = sys.argv[1:6]
try:
    with open(led, encoding="utf-8") as fh:
        v = json.load(fh)
except (OSError, ValueError):
    v = {}
reviews = v.get("reviews") if isinstance(v, dict) else None
reviews = reviews if isinstance(reviews, list) else []
with open(paths, "rb") as fh:
    want = [p.decode("utf-8", "surrogateescape") for p in fh.read().split(b"\0") if p]
def objs(e, k):
    x = e.get(k)
    return [o for o in x if isinstance(o, dict)] if isinstance(x, list) else []
hits = [e for e in reviews if isinstance(e, dict) and e.get("run") == run
        and any(s.get("id") == "project:cand" and s.get("sha") == r for s in objs(e, "sides"))
        and any(x.get("repo") == "project" and x.get("sha") == t for x in objs(e, "targets"))]
if not hits:
    sys.exit(4)
missing = None
for e in reversed(hits):
    listed = set()
    for pl in objs(e, "places"):
        for loc in pl.get("locations") if isinstance(pl.get("locations"), list) else []:
            sid, _sep, where = str(loc).partition(": ")
            if sid.startswith("project:"):
                listed.add(re.sub(r":[0-9]+$", "", where))
    gone = [p for p in want if p not in listed]
    if not gone:
        sys.exit(0)
    missing = missing or gone[0]
print(repr(missing))
sys.exit(3)
PY
}

# Usage: team_resolution_steps <main root> <clone> <W> <L> <M> → rc 0 ok · 1 a named step failed or
#   never reported ok · 3 refusal (`error: …` on stderr). Prints `resolution steps: …` lines and
#   sets RES_STEPS (the steps it ran); run detached on M under the merge check's locks, from the clone. The trusted selector and runner are the main
#   checkout's team-suite.sh; the registrations are read from the four trees as data, and the steps
#   it runs are M's. No inherited selection, the session's identity or the real HOME reaches them.
team_resolution_steps() {
  local root="$1" clone="$2" w="$3" l="$4" m="$5" d="$RES_DIR" suite=.claude/lib/tests/team-suite.sh
  local hw=0 hl=0 hm=0 mb tag rev e meta path rel v un exp skip s rc lg paths=() ENVU SH STT tab=$'\t'
  team_res_git cat-file -e "$w:$suite" 2>/dev/null && hw=1
  team_res_git cat-file -e "$l:$suite" 2>/dev/null && hl=1
  team_res_git cat-file -e "$m:$suite" 2>/dev/null && hm=1
  if [ "$hw$hl" = 00 ]; then
    echo "resolution steps: no team suite — the build check and the test gate cover the merge"; return 0
  fi
  [ "$hm" = 1 ] || { team_ie_no "the resolution removes the team suite ($suite)"; return 3; }
  mb="$(team_res_git merge-base "$w" "$l")" || { team_ie_no "no merge base of $w and $l"; return 3; }
  # The registrations, as data: each tree's STANDALONE array and its smoke parts list.
  for tag in B W L M; do
    case "$tag" in B) rev="$mb" ;; W) rev="$w" ;; L) rev="$l" ;; M) rev="$m" ;; esac
    team_res_git cat-file blob "$rev:$suite" > "$d/reg-$tag" 2>/dev/null || : > "$d/reg-$tag"
    team_res_git cat-file blob "$rev:.claude/lib/tests/team-smoke.sh" > "$d/smk-$tag" 2>/dev/null || : > "$d/smk-$tag"
  done
  rc=0
  python3 -I - "$d" > "$d/names" 2>/dev/null <<'PY' || rc=$?
import os, re, sys
d = sys.argv[1]
def read(n):
    with open(os.path.join(d, n), "rb") as fh:
        return fh.read().decode("utf-8", "surrogateescape")
def standalone(t):
    i = t.find("STANDALONE=(")
    if i < 0:
        return []
    j = t.find(")", i + 12)
    return t[i + 12:j if j >= 0 else len(t)].split()
def parts(t):
    m = re.search(r"^ *all\) parts=\((.*)\) ;;$", t, re.M)
    return ["smoke-" + p for p in m.group(1).split()] if m else []
names = {k: standalone(read("reg-" + k)) + parts(read("smk-" + k)) for k in "BWLM"}
b, w, l, m = (set(names[k]) for k in "BWLM")
required = (w - b) | (l - b) | (b - (b - w) - (b - l))
for n in sorted(required - m):
    print("%s registered on %s is missing from the resolved suite" % (n, "W" if n in w else "L"))
    sys.exit(1)
seen, out = set(), []
for k in "MWL":
    for n in standalone(read("reg-" + k)):
        if n not in seen:
            seen.add(n); out.append(n)
print(" ".join(out))
PY
  un="$(cat "$d/names")"
  case "$rc" in
    0) ;;
    1) team_ie_no "resolution steps: $un"; return 3 ;;
    *) team_ie_no "cannot read the suite registrations (exit $rc)"; return 3 ;;
  esac
  # Each parent's and M's tests tree, blob by blob (never git archive: export-ignore would hide a file).
  for tag in W L M; do
    case "$tag" in W) rev="$w" ;; L) rev="$l" ;; M) rev="$m" ;; esac
    mkdir -p "$d/t-$tag"
    team_res_git ls-tree -r -z "$rev" -- .claude/lib/tests/ > "$d/ls-$tag" 2>/dev/null \
      || { team_ie_no "cannot read the tests tree of $rev"; return 3; }
    while IFS= read -r -d '' e; do
      meta="${e%%"$tab"*}"; path="${e#*"$tab"}"
      case "$meta" in *" blob "*) ;; *) continue ;; esac
      rel="${path#.claude/lib/tests/}"
      mkdir -p "$d/t-$tag/$(dirname -- "$rel")" \
        && team_res_git cat-file blob "${meta##* }" > "$d/t-$tag/$rel" \
        || { team_ie_no "cannot write the tests tree of $rev"; return 3; }
    done < "$d/ls-$tag"
  done
  while IFS= read -r -d '' e; do paths+=("$e"); done < "$RES_PATHS_FILE"
  ENVU=()
  for v in $(compgen -v); do case "$v" in TEAM_*) ENVU+=(-u "$v") ;; esac; done
  SH="$d/home"; STT="$d/tmp"
  mkdir "$SH" "$STT" || { team_ie_no "cannot create the steps' scratch HOME/TMPDIR"; return 3; }
  exp=""
  for tag in W L M; do
    rc=0
    lg="$(env ${ENVU[@]+"${ENVU[@]}"} HOME="$SH" TMPDIR="$STT/" TEAM_SUITE_TESTS="$d/t-$tag" \
      bash "$root/.claude/lib/tests/team-suite.sh" --steps-naming --standalone "$un" ${paths[@]+"${paths[@]}"} 2>/dev/null)" || rc=$?
    [ "$rc" = 0 ] || { team_ie_no "cannot list the steps naming the resolved paths (exit $rc) — update the main checkout"; return 3; }
    for s in $lg; do case " $exp " in *" $s "*) ;; *) exp="${exp:+$exp }$s" ;; esac; done
  done
  # A step only the starter gate runs is bound through the landed starter half, not run here.
  skip="$(jq -r '(.teams.batch_gate.gates.here.skip // [])[]' "$root/.claude/project-profile.json" 2>/dev/null || true)"
  v=""
  for s in $exp; do
    if printf '%s\n' "$skip" | grep -qxF -- "$s"; then echo "resolution steps: $s — starter gate only"
    else v="${v:+$v }$s"; fi
  done
  exp="$v"; RES_STEPS="$exp"
  if [ -z "$exp" ]; then
    echo "resolution steps: none — no suite step names $(tr '\0' ' ' < "$RES_PATHS_FILE")"; return 0
  fi
  rc=0
  ( cd "$clone" && env ${ENVU[@]+"${ENVU[@]}"} HOME="$SH" TMPDIR="$STT/" TEAM_SUITE_ONLY="$exp" \
      TEAM_SUITE_ROOT="$clone" TEAM_SUITE_TESTS="$clone/.claude/lib/tests" bash "$root/.claude/lib/tests/team-suite.sh" \
      --standalone "$un" --out "$STT/out" ) > "$d/steps.out" 2>&1 || rc=$?
  for s in $exp; do
    cat "$STT"/out/suite-*.log 2>/dev/null | grep -q "^ok $s " || rc=1
  done
  if [ "$rc" = 0 ]; then echo "resolution steps: $exp — ok"; return 0; fi
  echo "resolution steps: $exp — FAIL"
  # The scratch directory goes with the check: show the runner's error or each failed step's own
  # output here, not a path to it.
  if grep -qE '^(ok|FAIL|skip) ' "$STT"/out/suite-*.log 2>/dev/null; then
    grep -E '^(ok|FAIL|skip) ' "$STT"/out/suite-*.log | sed 's/^/  /'
  else
    tail -n 20 "$d/steps.out" | sed 's/^/  /'
  fi
  for s in $exp; do
    [ ! -f "$STT/out/$s.out" ] || grep -q "^ok $s " "$STT"/out/suite-*.log 2>/dev/null \
      || { echo "  --- $s (last 20 lines)"; tail -n 20 "$STT/out/$s.out" | sed 's/^/  /'; }
  done
  return 1
}

# Usage: team_merge_commit_now <clone> <pr> <line> <branch>
#   rc 0 · 3 refusal (conflict, incomplete readiness, local merge refused) · 4 recomputing
#   The commit the integrator would push right now, from the main dispatcher's `readiness`, by its
#   three answers: `ok` — the host's merge under `refs/team-pr/<pr>/merge` in the clone; `pending`
#   with reason `stale-base` — the local merge under `refs/team-pr/<pr>/local-merge` (any other
#   pending is rc 4); `local` (reason `no-merge-ref`, a host with no merge ref) — the local merge of
#   the answered tips. Resets, then sets IE_SRC / IE_TGT / IE_MERGE / IE_MERGE_REF.
team_merge_commit_now() {
  local clone="$1" pr="$2" line="$3" branch="$4" out rc=0 merge how=host
  IE_SRC=""; IE_TGT=""; IE_MERGE=""; IE_MERGE_REF=""
  out="$(team_ie_pr "$clone" readiness "$pr")" || rc=$?
  # A refusal before any ref is read (fork, closed PR) prints to stderr only — no JSON to parse.
  merge=unknown
  [ -z "$out" ] || merge="$(jq -r '.merge // "unknown"' <<<"$out" 2>/dev/null || echo unknown)"
  # readiness reports `conflict` only with a non-zero exit.
  [ "$merge" != conflict ] \
    || { echo "error: PR #$pr conflicts with $line — resolve it on the PR" >&2; return 3; }
  # Which commit: host (ok), local (no host merge ref), stale (a merge ref built on an older base).
  if [ "$merge" = local ]; then
    how=local
  elif [ "$rc" != 0 ]; then
    [ "$(jq -r '.reason // ""' <<<"$out" 2>/dev/null)" = stale-base ] \
      || { echo "error: PR #$pr merge ref is $merge — the host is still recomputing, rerun later" >&2
           return 4; }
    how=stale
  fi
  IE_TGT="$(jq -r '.target_sha // ""' <<<"$out")"
  IE_SRC="$(jq -r '.source_sha // ""' <<<"$out")"
  [ -n "$IE_SRC" ] && [ -n "$IE_TGT" ] && { [ "$how" != local ] || [ "$rc" = 0 ]; } \
    || { echo "error: readiness of PR #$pr is incomplete: $out" >&2; return 3; }
  if [ "$how" = host ]; then
    IE_MERGE="$(jq -r '.merge_sha // ""' <<<"$out")"; IE_MERGE_REF="refs/team-pr/$pr/merge"
    [ -n "$IE_MERGE" ] || { echo "error: readiness of PR #$pr is incomplete: $out" >&2; return 3; }
    return 0
  fi
  IE_MERGE="$(team_local_merge "$clone" "$pr" "$line" "$branch" "$IE_TGT" "$IE_SRC")" || return 3
  IE_MERGE_REF="refs/team-pr/$pr/local-merge"
  if [ "$how" = local ]; then
    echo "PR #$pr: no host merge ref — testing the local merge $IE_MERGE of $line $IE_TGT and $IE_SRC" >&2
  else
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
  local st_out st_rc=0
  st_out="$(git -C "$clone" status --porcelain 2>/dev/null)" || st_rc=$?
  [ "$st_rc" = 0 ] || {
    team_ie_no "cannot read the status of $clone (git exit $st_rc): $(git -C "$clone" status --porcelain 2>&1 >/dev/null)"
    return 3
  }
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
#                              [<resolution: compact JSON object>]
# tmp + `mv`: a reader (integrate) must never see half a verdict.
team_merge_check_write() {
  local f="$1"
  mkdir -p "$(dirname "$f")"
  jq -n --arg run "$2" --arg pr "$3" --arg repo "$4" --arg head "$5" --arg base "$6" \
    --arg src "$7" --arg tgt "$8" --arg merge "$9" --arg dig "${10}" --arg v "${11}" \
    --arg url "${12}" --arg res "${13:-}" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{run: $run, pr: $pr, repo: $repo, repo_url: $url, head_ref: $head, base_ref: $base, source_sha: $src,
      target_sha: $tgt, merge_sha: $merge, records_digest: $dig, verdict: $v, at: $at}
     + (if $res == "" then {} else {resolution: ($res | fromjson)} end)' \
    > "$f.tmp" && mv "$f.tmp" "$f"
}
