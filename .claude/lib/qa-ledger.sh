#!/usr/bin/env bash
# qa-ledger.sh — the tree-state id and the qa-ledger:v1 record of /check-implementation Step 3a,
# read back by team-validate.sh and /qa-verify Step 0.75.
# Contract: .agents/reference/qa-evidence-families.md §7d.
#
# Usage:
#   bash .claude/lib/qa-ledger.sh state [<rev>]
#       the 12-hex tree-state id of the working tree (tracked + untracked, not ignored) or of
#       <rev>'s tree, without the post-check set (.agents/qa/, .agents/memory/,
#       docs/coding-standards.md)
#   bash .claude/lib/qa-ledger.sh target <plan basename>
#       prints .agents/qa/<plan basename> when that path is safe to write or delete
#   bash .claude/lib/qa-ledger.sh check <file> [--rev <rev>] [--plan <plan basename>]
#       validates a record; prints `valid state=<id>`
#   exit 0 ok · 1 refusal (`invalid — <reason>` / `refused — <reason>` on stdout) · 2 could not run
#
# The same content gives the same id in a working tree and in the commit that records it: blob ids
# come from `git hash-object` (no -w — nothing is written), which applies git's own text/eol
# normalisation as `git add` would. A path with an external filter driver is refused before any
# hashing, so no driver ever runs. Every value is a checked assignment — a failed step never
# prints an id or `valid`.
set -uo pipefail
export LC_ALL=C

die() { echo "qa-ledger.sh: $*" >&2; exit 2; }
usage() { sed -n '6,16p' "$0" >&2; exit 2; }

git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "not a git work tree"
TOP=$(git rev-parse --show-toplevel) || die "no top-level directory"
TOP_P=$(cd "$TOP" && pwd -P) || die "cannot resolve $TOP"

TMP=$(mktemp -d) || die "mktemp failed"
trap 'rm -rf "$TMP"' EXIT

sha256() { if command -v shasum >/dev/null 2>&1; then shasum -a 256; else sha256sum; fi; }

post_check() {  # post_check <path> — 0 when the path may change after QA
  case "$1" in
    .agents/qa/*|.agents/memory/*|docs/coding-standards.md) return 0 ;;
  esac
  return 1
}

finish_id() {  # stdin: `<mode> <oid> <path>` lines → the 12-hex id
  local id
  id=$(sort | sha256 | cut -c1-12) || return 1
  printf '%s\n' "$id" | grep -qE '^[0-9a-f]{12}$' || return 1
  printf '%s\n' "$id"
}

# ---------------------------------------------------------------- state of a revision
state_rev() {  # state_rev <rev> → id on stdout; reason on stderr and rc 2 on failure
  local rev="$1" commit mode type oid path
  commit=$(git rev-parse --verify --quiet "$rev^{commit}") || { echo "qa-ledger.sh: not a commit: $rev" >&2; return 2; }
  git ls-tree -r -z --full-tree "$commit" > "$TMP/tree" || { echo "qa-ledger.sh: ls-tree failed" >&2; return 2; }
  : > "$TMP/lines"
  while IFS= read -r -d '' entry; do
    path=${entry#*$'\t'}
    case "$path" in *$'\n'*) echo "qa-ledger.sh: path with a newline — not supported" >&2; return 2 ;; esac
    post_check "$path" && continue
    read -r mode type oid <<< "${entry%%$'\t'*}"
    printf '%s %s %s\n' "$mode" "$oid" "$path" >> "$TMP/lines"
  done < "$TMP/tree"
  finish_id < "$TMP/lines" || { echo "qa-ledger.sh: hashing failed" >&2; return 2; }
}

# ---------------------------------------------------------------- state of the working tree
state_worktree() {
  local p mode rest oid gitlinks val attr top head st
  (cd "$TOP" && git ls-files -z --cached --others --exclude-standard) > "$TMP/raw" \
    || { echo "qa-ledger.sh: ls-files failed" >&2; return 2; }
  sort -z -u "$TMP/raw" > "$TMP/all" || { echo "qa-ledger.sh: sort failed" >&2; return 2; }
  # Gitlinks from one index pass (mode 160000), newline-framed for a membership test.
  (cd "$TOP" && git ls-files -s -z) > "$TMP/stage" || { echo "qa-ledger.sh: ls-files -s failed" >&2; return 2; }
  gitlinks=$'\n'
  while IFS= read -r -d '' p; do
    case "$p" in 160000\ *) gitlinks="$gitlinks${p#*$'\t'}"$'\n' ;; esac
  done < "$TMP/stage"

  : > "$TMP/regular"; : > "$TMP/lines"; : > "$TMP/links"; : > "$TMP/subs"
  while IFS= read -r -d '' p; do
    case "$p" in *$'\n'*) echo "qa-ledger.sh: path with a newline — not supported" >&2; return 2 ;; esac
    case "$p" in */) echo "qa-ledger.sh: nested repository $p — not supported" >&2; return 2 ;; esac
    post_check "$p" && continue
    [ -e "$TOP/$p" ] || [ -L "$TOP/$p" ] || continue
    case "$gitlinks" in *$'\n'"$p"$'\n'*) printf '%s\n' "$p" >> "$TMP/subs"; continue ;; esac
    if [ -L "$TOP/$p" ]; then printf '%s\n' "$p" >> "$TMP/links"
    elif [ -f "$TOP/$p" ]; then printf '%s\n' "$p" >> "$TMP/regular"
    fi
  done < "$TMP/all"

  # Filter drivers first, in one call, so no driver runs during hashing.
  if [ -s "$TMP/regular" ]; then
    tr '\n' '\0' < "$TMP/regular" | (cd "$TOP" && git check-attr --stdin -z filter) > "$TMP/attr" \
      || { echo "qa-ledger.sh: check-attr failed" >&2; return 2; }
    while IFS= read -r -d '' p && IFS= read -r -d '' attr && IFS= read -r -d '' val; do
      case "$val" in unspecified|unset) ;; *)
        echo "qa-ledger.sh: path $p has a filter driver — not supported" >&2; return 2 ;;
      esac
    done < "$TMP/attr"
    # `./` prefix: --stdin-paths reads a line starting with `"` as a C-quoted path.
    sed 's|^|./|' "$TMP/regular" | (cd "$TOP" && git hash-object --stdin-paths) > "$TMP/oids" \
      || { echo "qa-ledger.sh: hash-object failed" >&2; return 2; }
    [ "$(wc -l < "$TMP/oids")" -eq "$(wc -l < "$TMP/regular")" ] \
      || { echo "qa-ledger.sh: hash-object returned a short list" >&2; return 2; }
    while IFS= read -r p <&3 && IFS= read -r oid <&4; do
      if [ -x "$TOP/$p" ]; then mode=100755; else mode=100644; fi
      printf '%s %s %s\n' "$mode" "$oid" "$p" >> "$TMP/lines"
    done 3< "$TMP/regular" 4< "$TMP/oids"
  fi

  # A symlink by its exact link text — $(readlink) would strip a trailing newline.
  while IFS= read -r p; do
    oid=$(perl -e 'defined(my $t = readlink($ARGV[0])) or exit 1; print $t' -- "$TOP/$p" | git hash-object --stdin) \
      || { echo "qa-ledger.sh: cannot hash symlink $p" >&2; return 2; }
    printf '120000 %s %s\n' "$oid" "$p" >> "$TMP/lines"
  done < "$TMP/links"

  while IFS= read -r p; do
    [ -d "$TOP/$p" ] || { echo "qa-ledger.sh: submodule $p is not initialized" >&2; return 2; }
    top=$(git -C "$TOP/$p" rev-parse --show-toplevel 2>/dev/null) && top=$(cd "$top" && pwd -P) \
      && [ "$top" = "$(cd "$TOP/$p" && pwd -P)" ] \
      || { echo "qa-ledger.sh: submodule $p is not initialized" >&2; return 2; }
    st=$(git -C "$TOP/$p" status --porcelain --untracked-files=all --ignore-submodules=none) \
      || { echo "qa-ledger.sh: status failed in submodule $p" >&2; return 2; }
    [ -z "$st" ] || { echo "qa-ledger.sh: submodule $p has uncommitted changes" >&2; return 2; }
    head=$(git -C "$TOP/$p" rev-parse --verify HEAD) || { echo "qa-ledger.sh: submodule $p has no HEAD" >&2; return 2; }
    printf '160000 %s %s\n' "$head" "$p" >> "$TMP/lines"
  done < "$TMP/subs"

  finish_id < "$TMP/lines" || { echo "qa-ledger.sh: hashing failed" >&2; return 2; }
}

state_of() {  # state_of [<rev>]
  if [ $# -gt 0 ] && [ -n "$1" ]; then state_rev "$1"; else state_worktree; fi
}

# ---------------------------------------------------------------- target
cmd_target() {
  local name="${1:-}" dir leaf dir_p last
  [ -n "$name" ] || usage
  printf '%s\n' "$name" | grep -qE '^[A-Za-z0-9._-]+\.md$' \
    || { echo "refused — plan basename $name is not a plain .md name"; exit 1; }
  dir="$TOP/.agents/qa"; leaf="$dir/$name"
  [ ! -L "$TOP/.agents" ] || { echo "refused — .agents is a symlink"; exit 1; }
  [ ! -e "$TOP/.agents" ] || [ -d "$TOP/.agents" ] || { echo "refused — .agents is not a directory"; exit 1; }
  [ ! -L "$dir" ] || { echo "refused — .agents/qa is a symlink"; exit 1; }
  if [ -e "$dir" ]; then
    [ -d "$dir" ] || { echo "refused — .agents/qa is not a directory"; exit 1; }
    dir_p=$(cd "$dir" && pwd -P) || die "cannot resolve .agents/qa"
    case "$dir_p" in "$TOP_P"/*) ;; *) echo "refused — .agents/qa is outside the checkout"; exit 1 ;; esac
  fi
  [ ! -L "$leaf" ] || { echo "refused — .agents/qa/$name is a symlink"; exit 1; }
  if [ -e "$leaf" ]; then
    [ -f "$leaf" ] || { echo "refused — .agents/qa/$name is not a regular file"; exit 1; }
    last=$(grep -v '^[[:space:]]*$' "$leaf" | tail -n 1)
    case "$last" in qa-ledger:v*) ;; *) echo "refused — .agents/qa/$name is not a qa-ledger record"; exit 1 ;; esac
  fi
  printf '.agents/qa/%s\n' "$name"
}

# ---------------------------------------------------------------- check
invalid() { echo "invalid — $*"; exit 1; }

cmd_check() {
  local file="" rev="" plan=""
  [ $# -ge 1 ] || usage
  file="$1"; shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --rev) [ $# -ge 2 ] || usage; rev="$2"; shift 2 ;;
      --plan) [ $# -ge 2 ] || usage; plan="$2"; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -f "$file" ] || die "no such file: $file"
  # Strip CR so a CRLF checkout reads the same record.
  tr -d '\r' < "$file" > "$TMP/rec" || die "cannot read $file"

  local first last ver
  first=$(grep -v '^[[:space:]]*$' "$TMP/rec" | head -n 1)
  last=$(grep -v '^[[:space:]]*$' "$TMP/rec" | tail -n 1)
  case "$last" in qa-ledger:v*) ;; *) invalid "no qa-ledger marker as the last line" ;; esac
  ver=$(printf '%s\n' "$last" | sed -E 's/^qa-ledger:v([^ ]*).*/\1/')
  [ "$ver" = 1 ] || invalid "unknown version v$ver"
  local mre='^qa-ledger:v1 record run=[0-9]{8}T[0-9]{6}Z plan=([A-Za-z0-9._-]+) state=([0-9a-f]{12}) build=([0-9a-f]{40}) met=([0-9]+) unconfirmed=([0-9]+) deferred=([0-9]+) unmet=([0-9]+)$'
  [[ "$last" =~ $mre ]] || invalid "marker malformed"
  local m_plan="${BASH_REMATCH[1]}" m_state="${BASH_REMATCH[2]}" m_build="${BASH_REMATCH[3]}"
  local m_met="${BASH_REMATCH[4]}" m_unc="${BASH_REMATCH[5]}" m_def="${BASH_REMATCH[6]}" m_unmet="${BASH_REMATCH[7]}"

  case "$first" in "## QA ledger — "*) ;; *) invalid "first line is not '## QA ledger — <title>'" ;; esac
  local b
  for b in '- Run: ' '- Build: ' '- Environment: ' '- Criteria from: '; do
    grep -q "^$b" "$TMP/rec" || invalid "header bullet '${b% }' missing"
  done
  local crit_ln checks_ln
  crit_ln=$(grep -n '^### Criteria$' "$TMP/rec" | head -n 1 | cut -d: -f1)
  checks_ln=$(grep -n '^### Checks$' "$TMP/rec" | head -n 1 | cut -d: -f1)
  [ -n "$crit_ln" ] || invalid "section '### Criteria' missing"
  [ -n "$checks_ln" ] || invalid "section '### Checks' missing"
  [ "$crit_ln" -lt "$checks_ln" ] || invalid "'### Criteria' must come before '### Checks'"
  # A section runs to the next heading.
  awk -v s="$crit_ln" 'NR > s && /^#/ {exit} NR > s' "$TMP/rec" > "$TMP/crit"
  awk -v s="$checks_ln" 'NR > s && /^#/ {exit} NR > s' "$TMP/rec" > "$TMP/checks"
  grep -q '^- Runtime check: ' "$TMP/checks" || invalid "Runtime check line missing under ### Checks"
  grep -q '^- Design comparison: ' "$TMP/checks" || invalid "Design comparison line missing under ### Checks"
  grep -q '^- Code gate: ' "$TMP/checks" || invalid "Code gate line missing under ### Checks"

  # Identity: marker plan=, the Criteria from path and the record's own name agree.
  local cf_re='^- Criteria from: (.+) \(([0-9]+) criteri(a|on)\)$' cf_line cf_path cf_n
  cf_line=$(grep '^- Criteria from: ' "$TMP/rec" | head -n 1)
  [[ "$cf_line" =~ $cf_re ]] || invalid "Criteria from line malformed"
  cf_path="${BASH_REMATCH[1]}"; cf_n="${BASH_REMATCH[2]}"
  [ "${cf_path##*/}" = "$m_plan" ] || invalid "record is for plan $m_plan, but Criteria from names ${cf_path##*/}"
  case "$file" in
    .agents/qa/*|*/.agents/qa/*)
      [ "${file##*/}" = "$m_plan" ] || invalid "record is for plan $m_plan, not ${file##*/}" ;;
  esac
  [ -z "$plan" ] || [ "$plan" = "$m_plan" ] || invalid "record is for plan $m_plan, not $plan"

  local build_re='^- Build: ([0-9a-f]{40}) · (clean|uncommitted changes) · state ([0-9a-f]{12})$' build_line
  build_line=$(grep '^- Build: ' "$TMP/rec" | head -n 1)
  [[ "$build_line" =~ $build_re ]] || invalid "Build line malformed"
  [ "${BASH_REMATCH[1]}" = "$m_build" ] && [ "${BASH_REMATCH[3]}" = "$m_state" ] \
    || invalid "Build line disagrees with the marker"

  local k='(static|test|scenario|manual|none)( \(inferred\))?'
  local row_re="^- ([^ ]+)( \\([0-9]+\\))? \\[[0-9a-f]{6}\\] — (met|unconfirmed|deferred|unmet) — $k( \\+ $k)* — (.+)\$"
  local green_re='^green run ([^ ]+)'
  local source_re=' — source ([^ ]+) · build [0-9a-f]{7,40} · env [^ ].*$'
  local line id res ev rows=0 met=0 unc=0 def=0 unmet=0 run src p
  while IFS= read -r line; do
    case "$line" in -*) ;; *) continue ;; esac
    [[ "$line" =~ $row_re ]] || invalid "row does not parse: $line"
    id="${BASH_REMATCH[1]}"; res="${BASH_REMATCH[3]}"; ev="${BASH_REMATCH[${#BASH_REMATCH[@]}-1]}"
    rows=$((rows + 1))
    case "$res" in met) met=$((met + 1)) ;; unconfirmed) unc=$((unc + 1)) ;;
      deferred) def=$((def + 1)) ;; unmet) unmet=$((unmet + 1)) ;; esac
    for p in .agents/qa/ .agents/memory/ docs/coding-standards.md; do
      case "$line" in *"$p"*) invalid "row $id cites $p, outside the tree state" ;; esac
    done
    if [[ "$ev" =~ $green_re ]]; then
      run="${BASH_REMATCH[1]}"
      [[ "$ev" =~ $source_re ]] || invalid "row $id lacks its run's source"
      src="${BASH_REMATCH[1]}"
      [ "$src" = "$run" ] || invalid "row $id: source run differs ($src, not $run)"
    fi
  done < "$TMP/crit"
  [ "$cf_n" -eq "$rows" ] || invalid "criteria count $cf_n is not the $rows rows"
  [ "$m_met" -eq "$met" ] && [ "$m_unc" -eq "$unc" ] && [ "$m_def" -eq "$def" ] && [ "$m_unmet" -eq "$unmet" ] \
    || invalid "counts disagree with the rows (met=$met unconfirmed=$unc deferred=$def unmet=$unmet)"

  local st
  st=$(state_of "$rev") || exit 2
  [ "$st" = "$m_state" ] || invalid "state $m_state is not the tree's $st"
  echo "valid state=$st"
}

case "${1:-}" in
  state)
    shift; [ $# -le 1 ] || usage
    id=$(state_of "${1:-}") || exit 2
    printf '%s\n' "$id" ;;
  target) shift; cmd_target "$@" ;;
  check) shift; cmd_check "$@" ;;
  *) usage ;;
esac
