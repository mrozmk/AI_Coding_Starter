#!/usr/bin/env bash
# Offline contract test of the plan-owner routing (.agents/reference/plan-owner.md): the backlog write
# scripts refuse under a non-local owner and write as before under a local one, a missing or older
# resolver fails safe, prime-ba follows the owner, and every command, skill and team prompt naming
# .agents/backlog.md carries the gate paragraph (or is exempt with a reason). Each case runs on a
# fixture git repo holding copies of the libs; nothing touches this checkout.
#
# Usage: bash .claude/lib/tests/plan-owner-contract-test.sh [--list] [root]   (default: this checkout)
#   --list  print one line per inventory file (`<path>\tgate` or `<path>\texempt — <reason>`), run nothing
set -u
LIST=0
if [ "${1:-}" = "--list" ]; then LIST=1; shift; fi
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
GATE='bash .claude/lib/backlog-source.sh owner'

EXEMPT=(
  '.claude/skills/architect/infrastructure.md|a pointer read inside /architect, which carries the gate'
  '.claude/skills/architect/system-schema.md|definition text — the map never reads the backlog'
  '.claude/skills/backlog/backlog-rubric.md|the rubric graded by /check-backlog and /setup:create-backlog, which carry the gate'
  '.claude/skills/discover/prd-template.md|template prose, read by gated /discover'
)
exempt_reason() {  # exempt_reason <path> → the reason, exit 1 when not exempt
  local e
  for e in "${EXEMPT[@]}"; do
    [ "${e%%|*}" = "$1" ] && { printf '%s' "${e#*|}"; return 0; }
  done
  return 1
}
inventory() { (cd "$ROOT" && grep -rlF '.agents/backlog.md' .claude/commands .claude/skills .claude/team/prompts | sort); }

if [ "$LIST" -eq 1 ]; then
  inventory | while IFS= read -r f; do
    if grep -qF -- "$GATE" "$ROOT/$f"; then printf '%s\tgate\n' "$f"
    elif r="$(exempt_reason "$f")"; then printf '%s\texempt — %s\n' "$f" "$r"
    else printf '%s\tUNGATED\n' "$f"; fi
  done
  exit 0
fi

W="$(mktemp -d)"
trap 'chmod -R u+rwx "$W" 2>/dev/null; rm -rf "$W"' EXIT
FAILS=()
N=0
check() {  # check <rc> <case>
  N=$((N + 1))
  if [ "$1" -eq 0 ]; then echo "PASS $2"; else echo "FAIL [$2]"; FAILS+=("$2"); fi
}
TAB="$(printf '\t')"
FIX="$ROOT/.claude/lib/tests/fixtures/prd-contract/new"
LIBS=(plan-owner.mjs backlog-source.sh team-tracker.sh team-profile.sh backlog-check.mjs yaml-subset.mjs
  backlog-migrate.mjs delivery-plan.mjs github-sync.mjs prime-ba.mjs
  regression/catalog.mjs regression/config.mjs regression/guard.mjs)
P_TRACKER='{"tracker":"jira","workflow":{"backlog_source":"tracker"}}'
P_LOCAL='{"tracker":"jira","workflow":{"backlog_source":"local"}}'
P_LEGACY='{"tracker":"jira"}'

libs() {  # libs <dir> → the lib copies under <dir>/.claude/lib
  local l
  mkdir -p "$1/.claude/lib/regression"
  for l in "${LIBS[@]}"; do cp "$ROOT/.claude/lib/$l" "$1/.claude/lib/$l"; done
}
fx() {  # fx <name> <profile json | -> → a fixture git repo: libs, the prd-contract backlog, E1-1 mapped to BAK-1
  local d="$W/$1"
  mkdir -p "$d"
  cp -R "$FIX/." "$d/"
  libs "$d"
  git -C "$d" init -q
  [ "$2" = "-" ] || printf '%s\n' "$2" > "$d/.claude/project-profile.json"
  awk '/^\| E1-1 \|/ { sub(/\| TODO \| — \| — \|$/, "| TODO | BAK-1 | — |") } { print }' \
    "$d/.agents/backlog.md" > "$W/bl.tmp" && mv "$W/bl.tmp" "$d/.agents/backlog.md"
  printf '%s' "$d"
}
snap() { (cd "$1" && find . -type f -not -path './.git/*' -exec shasum {} + | sort); }
run() {  # run <dir> <cmd…> → OUT, ERR, RC (cwd = the fixture)
  local d="$1"; shift
  OUT="$(cd "$d" && "$@" 2> "$W/err")"; RC=$?
  ERR="$(cat "$W/err")"
}
refused() { printf '%s\n' "$ERR" | grep -q "^refused: plan owner $1"; }
anyrefused() { printf '%s\n%s\n' "$OUT" "$ERR" | grep -q '^refused:'; }

# The write matrix: every script write entry point, the same argument lists under every owner.
WM=(check-write record-review review-gate candidate-write snapshot-inside carry-capture carry-review migrate-write plan-write set-profile github-apply)
prep() {  # prep <fx> → the scratch inputs the matrix reads (a review snapshot, answers), the candidate's PRD
  local s="$W/s-$(basename "$1")"
  mkdir -p "$s"
  cp "$1/docs/PRD.md" "$1/.agents/PRD.md"
  (cd "$1" && node .claude/lib/backlog-check.mjs --root "$1" --review-snapshot --out "$s/snap.json" >/dev/null 2>&1)
  printf '{"machines":[{"id":"M1","teams":3}],"today":"2026-12-08"}\n' > "$s/answers.json"
  printf '{"schema":1,"files":{}}\n' > "$s/capture.json"
}
wm() {  # wm <fx> <entry> → OUT, ERR, RC
  local d="$1" s="$W/s-$(basename "$1")"
  case "$2" in
    check-write) run "$d" node .claude/lib/backlog-check.mjs --root "$d" --write ;;
    record-review) run "$d" node .claude/lib/backlog-check.mjs --root "$d" --record-review --mode detail \
      --scope all --verdict ship --design skipped --by /check-backlog --snapshot "$s/snap.json" ;;
    review-gate) run "$d" node .claude/lib/backlog-check.mjs --root "$d" --review-gate /setup:delivery-plan --unchecked ;;
    candidate-write) run "$d" node .claude/lib/backlog-check.mjs --root "$d" --candidate "$d/.agents" --write ;;
    snapshot-inside) run "$d" node .claude/lib/backlog-check.mjs --root "$d" --review-snapshot --out "$d/.agents/backlog/snap.json" ;;
    migrate-write) run "$d" node .claude/lib/backlog-migrate.mjs --root "$d" --write ;;
    plan-write) run "$d" node .claude/lib/delivery-plan.mjs --root "$d" --write ;;
    set-profile) run "$d" node .claude/lib/delivery-plan.mjs --root "$d" --set-profile "$s/answers.json" ;;
    carry-capture) run "$d" node .claude/lib/backlog-check.mjs --root "$d" --carry-capture --out "$s/carry-out.json" ;;
    carry-review) run "$d" node .claude/lib/backlog-check.mjs --root "$d" --carry-review --from "$s/capture.json" \
      --kinds status --tasks E1-1 --by /update-backlog ;;
    github-apply) run "$d" node .claude/lib/github-sync.mjs --root "$d" --epic E1 --apply --yes ;;
  esac
}
# refuse_all <fx> <owner> <extra stderr literal | ""> → 0 when every matrix entry exits 1 with the refusal, files unchanged
refuse_all() {
  local d="$1" e before ok=0
  prep "$d"
  before="$(snap "$d")"
  for e in "${WM[@]}"; do
    wm "$d" "$e"
    if [ "$RC" -ne 1 ] || ! refused "$2" || { [ -n "$3" ] && ! printf '%s\n' "$ERR" | grep -qF -- "$3"; }; then
      echo "  $e: rc=$RC err=$(printf '%s' "$ERR" | head -2)"; ok=1
    fi
  done
  [ "$before" = "$(snap "$d")" ] || { echo "  fixture changed"; ok=1; }
  return $ok
}
owner_of() {  # owner_of <fx> → `<owner>|<repair>` from the fixture's own plan-owner.mjs
  printf "import { planOwner } from '%s/.claude/lib/plan-owner.mjs';\nconst o = planOwner(process.argv[2]);\nconsole.log(o.owner + '|' + (o.repair ?? 'none'));\n" "$1" > "$W/owner.mjs"
  node "$W/owner.mjs" "$1"
}

# --- tracker -------------------------------------------------------------------------------------
d="$(fx tracker-prime "$P_TRACKER")"
run "$d" node .claude/lib/prime-ba.mjs plan --root "$d"
ok=0
printf '%s\n' "$OUT" | grep -q "^MISSING${TAB}backlog" && ok=1
printf '%s\n' "$OUT" | grep -q "^LAYER${TAB}backlog" && ok=1
printf '%s\n' "$OUT" | grep -q 'backlog-file' && ok=1
printf '%s\n' "$OUT" | grep "^OWNER${TAB}" | grep -qF '/brainstorm-ba' || ok=1
check $ok "tracker: prime-ba plan prints no MISSING backlog, no backlog layer, and names /brainstorm-ba"

d="$(fx tracker-wm "$P_TRACKER")"
refuse_all "$d" tracker ""
check $? "tracker: every script write entry point refuses and leaves the fixture unchanged"

# An empty --candidate selects the installed backlog, so its write is guarded like one without a candidate.
d="$(fx tracker-empty-candidate "$P_TRACKER")"
before="$(snap "$d")"
run "$d" node .claude/lib/backlog-check.mjs --root "$d" --candidate "" --write
[ "$RC" -eq 1 ] && refused tracker && [ "$before" = "$(snap "$d")" ]
check $? "tracker: an empty --candidate write refuses like a write without one"

d="$(fx tracker-read "$P_TRACKER")"
ok=0
run "$d" node .claude/lib/backlog-check.mjs --root "$d"; [ "$RC" -eq 0 ] && ! anyrefused || ok=1
run "$d" node .claude/lib/backlog-check.mjs --root "$d" --next-ids E1-1
{ [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q 'E1-1.AC1' && ! anyrefused; } || ok=1
mkdir -p "$W/cand"
cp "$d/docs/PRD.md" "$W/cand/PRD.md"; cp "$d/.agents/backlog.md" "$W/cand/backlog.md"; cp -R "$d/.agents/backlog" "$W/cand/backlog"
run "$d" node .claude/lib/backlog-check.mjs --root "$d" --candidate "$W/cand"; [ "$RC" -eq 0 ] && ! anyrefused || ok=1
run "$d" node .claude/lib/delivery-plan.mjs --root "$d" --print-profile
{ [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q '{' && ! anyrefused; } || ok=1
check $ok "tracker: read modes stay open"

d="$(fx tracker-catalog "$P_TRACKER")"
printf "import { currentFingerprint } from '%s/.claude/lib/regression/catalog.mjs';\nconsole.log(JSON.stringify(currentFingerprint(process.argv[2], 'E1-1.AC1')));\n" "$d" > "$W/fp.mjs"
run "$d" node "$W/fp.mjs" "$d"
printf '%s' "$OUT" | grep -q '"error":"[^"]*plan owner tracker'
check $? "tracker: catalog reports the criterion unresolvable with reason plan owner tracker"

# --- local ---------------------------------------------------------------------------------------
ok=0
for e in check-write record-review review-gate candidate-write snapshot-inside carry-capture plan-write set-profile; do
  d="$(fx "local-$e" "$P_LOCAL")"
  prep "$d"
  wm "$d" "$e"
  if [ "$RC" -ne 0 ] || anyrefused; then echo "  $e: rc=$RC err=$(printf '%s' "$ERR" | head -2)"; ok=1; continue; fi
  case "$e" in
    record-review) [ -f "$d/.agents/backlog/review-baseline.json" ] || { echo "  $e: no review-baseline.json"; ok=1; } ;;
    snapshot-inside) [ -f "$d/.agents/backlog/snap.json" ] || { echo "  $e: no snapshot"; ok=1; } ;;
    plan-write) [ -f "$d/.agents/backlog/delivery-plan.md" ] || { echo "  $e: no delivery-plan.md"; ok=1; } ;;
    set-profile) grep -q '"M1"' "$d/.claude/project-profile.json" || { echo "  $e: no M1 in the profile"; ok=1; } ;;
    carry-capture) [ -f "$W/s-$(basename "$d")/carry-out.json" ] || { echo "  $e: no capture"; ok=1; } ;;
  esac
done
d="$(fx local-migrate "$P_LOCAL")"
awk 'BEGIN { FS = OFS = "|" }
  /^\| ID \| Epic/ { sub(/ Scope \|/, " Wave | Slice |") }
  /^\|----\|------\|------\|/ { $0 = "|----|------|------|------|------|-----|------------|------|-------|------|--------|--------|------|-----|" }
  /^\| E1-[0-9]+ \|/ { if ($9 == " CORE ") $9 = " 0 | WS "; else if ($9 == " MUST ") $9 = " 1 | WS " }
  { print }' "$d/.agents/backlog.md" > "$W/pre.md"
cp "$W/pre.md" "$d/.agents/backlog.md"
wm "$d" migrate-write
if [ "$RC" -ne 0 ] || anyrefused || cmp -s "$W/pre.md" "$d/.agents/backlog.md"; then
  echo "  migrate-write: rc=$RC err=$(printf '%s' "$ERR" | head -2)"; ok=1
fi
check $ok "local: backlog-check, backlog-migrate and delivery-plan writes succeed"

d="$(fx local-github "$P_LOCAL")"
run "$d" node .claude/lib/github-sync.mjs --root "$d" --epic E1 --preview --unchecked
[ "$RC" -eq 3 ] && ! printf '%s\n' "$ERR" | grep -q '^refused: plan owner'
check $? "local: github-sync keeps its tracker refusal with tracker jira"

ok=0
for kind in absent empty malformed; do
  d="$(fx "local-$kind" "$P_LOCAL")"
  case "$kind" in
    absent) rm "$d/.agents/backlog.md" ;;
    empty) : > "$d/.agents/backlog.md" ;;
    malformed) printf '# Backlog\n\nno tables here\n' > "$d/.agents/backlog.md" ;;
  esac
  run "$d" node .claude/lib/prime-ba.mjs plan --root "$d"
  row="$(printf '%s\n' "$OUT" | grep "^MISSING${TAB}backlog${TAB}")"
  case "$kind" in
    absent|empty) printf '%s' "$row" | grep -qF '/setup:create-backlog' || { echo "  $kind: $row"; ok=1; } ;;
    malformed) [ -n "$row" ] && ! printf '%s' "$row" | grep -qF 'absent' || { echo "  $kind: $row"; ok=1; } ;;
  esac
  printf '%s\n' "$OUT" | grep -q "^LAYER${TAB}backlog" && { echo "  $kind: backlog layer"; ok=1; }
  printf '%s\n' "$OUT" | grep -qF '/jira' && { echo "  $kind: names /jira"; ok=1; }
  run "$d" node .claude/lib/prime-ba.mjs extract backlog --root "$d"
  printf '%s\n' "$OUT" | grep -q '^| E1-' && { echo "  $kind: extract printed a backlog body"; ok=1; }
  if [ "$kind" = malformed ]; then
    run "$d" node .claude/lib/backlog-check.mjs --root "$d"; [ "$RC" -ne 0 ] || { echo "  malformed: checker exit 0"; ok=1; }
  fi
done
check $ok "local: a missing, an empty and a malformed backlog stop with create or repair"

# --- resolver fail-safe --------------------------------------------------------------------------
ok=0
REPAIR='plan-owner resolver missing or older than this command — run /maintain:sync-from-starter'
for kind in missing pre460 badvalue dupline; do
  d="$(fx "res-$kind" "$P_LEGACY")"
  res="$d/.claude/lib/backlog-source.sh"
  case "$kind" in
    missing) rm "$res" ;;
    pre460) printf '#!/usr/bin/env bash\necho "error: usage: backlog-source.sh [show|recommend|effect] … — unknown op '"'"'owner'"'"'" >&2\nexit 2\n' > "$res" ;;
    badvalue) printf '#!/usr/bin/env bash\nprintf "owner=legacy\\nbacklog_file=unknown\\nrepair=none\\n"\n' > "$res" ;;
    dupline) printf '#!/usr/bin/env bash\nprintf "owner=legacy\\nowner=legacy\\nbacklog_file=present\\nrepair=none\\n"\n' > "$res" ;;
  esac
  [ "$(owner_of "$d")" = "invalid|$REPAIR" ] || { echo "  $kind: planOwner $(owner_of "$d")"; ok=1; }
  refuse_all "$d" invalid "$REPAIR" || { echo "  $kind: a write did not refuse"; ok=1; }
done
check $ok "resolver: a missing and a pre-460 resolver give invalid and every write refuses"

# --- root ----------------------------------------------------------------------------------------
p="$W/nested-parent"
mkdir -p "$p"
git -C "$p" init -q
mkdir -p "$p/.claude" "$p/child"
printf '%s\n' "$P_LEGACY" > "$p/.claude/project-profile.json"
cp -R "$FIX/." "$p/child/"
libs "$p/child"
printf '%s\n' "$P_TRACKER" > "$p/child/.claude/project-profile.json"
before="$(snap "$p/child")"
run "$p/child" node .claude/lib/backlog-check.mjs --root "$p/child" --write
[ "$RC" -eq 1 ] && refused tracker && [ "$before" = "$(snap "$p/child")" ]
check $? "root: a nested project is judged by its own profile"

# --- legacy --------------------------------------------------------------------------------------
d="$(fx legacy-prime "$P_LEGACY")"
rm "$d/.agents/backlog.md"
run "$d" node .claude/lib/prime-ba.mjs plan --root "$d"
printf '%s\n' "$OUT" | grep -qxF "MISSING${TAB}backlog${TAB}.agents/backlog.md absent — /setup:create-backlog" \
  && printf '%s\n' "$OUT" | grep "^OWNER${TAB}" | grep -qF 'plan owner: unset'
check $? "legacy: prime-ba plan still prints MISSING backlog"

# --- gates ---------------------------------------------------------------------------------------
# section <file> <anchor> → from the first line starting with <anchor> to the next heading of the same or a
# higher level (a non-heading anchor runs to the next heading); frontmatter and fenced headings ignored.
section() {
  awk -v a="$2" '
    NR == 1 && /^---$/ { fm = 1; next }
    fm { if (/^---$/) fm = 0; next }
    /^```/ { fence = !fence }
    !on && index($0, a) == 1 {
      on = 1; lvl = 7
      if (match(a, /^#+ /)) lvl = RLENGTH - 1
      print; next
    }
    on && !fence && match($0, /^#+ /) && RLENGTH - 1 <= lvl { exit }
    on { print }' "$1"
}
TR='plan owner is tracker — the tracker owns the plan; take requirement work to /brainstorm-ba'
NOW='Backlog: plan owner <owner> — no backlog write'
LOCALID='is a local backlog id; pass the tracker key or a topic'
SITES=(
  ".claude/commands/brainstorm.md|### Step 0|$LOCALID"
  ".claude/commands/brainstorm.md|   **a′. Status refresh|$NOW"
  ".claude/commands/brainstorm.md|### Step 1.5|the split-off goes to \`/create-task\`"
  ".claude/commands/recon.md|### Step 0|$LOCALID"
  ".claude/commands/quick-change.md|## Phase 0|$LOCALID"
  ".claude/commands/quick-change.md|## Phase 6|$NOW"
  ".claude/commands/qa-verify.md|## Step 0|$LOCALID"
  ".claude/commands/start-task.md|### 6b.|before the claim"
  ".claude/commands/start-task.md|### 8. Prime and brainstorm|the synced-row branch below is not read"
  ".claude/commands/plan-feature.md|## Phase 0|the backlog must be ready before the Task lookup"
  ".claude/commands/plan-feature.md|## Phase 1|the \`Relates\` rows are not read"
  ".claude/commands/plan-feature.md|## Report|$NOW"
  ".claude/commands/execute.md|### 6. Move Plan to Done|$NOW"
  ".claude/commands/execute.md|### Ready for Commit|plan owner <owner> — no backlog write"
  ".claude/team/prompts/coder.md|3. Round 1 only — backlog|$NOW"
  ".claude/commands/setup/create-backlog.md|### Phase 0|$TR"
  ".claude/commands/check-backlog.md|## 0. Preconditions|$TR"
  ".claude/commands/update-backlog.md|## Phase 0|$TR"
  ".claude/commands/setup/delivery-plan.md|## 0. Preconditions|$TR"
  ".claude/commands/github-sync.md|# /github-sync|$TR"
  ".claude/skills/jira/SKILL.md|## Flow H —|$TR"
  ".claude/skills/jira/references/sync-pattern.md|### Step 0 — Recover|$NOW"
  ".claude/skills/jira/references/send-pattern.md|## Steps (per Epic folder)|refuses as \`SKILL.md\` → Flow H states"
  ".claude/skills/jira/references/send-pattern.md|### 9. Create Tasks|$NOW"
  ".claude/skills/jira/references/draft-pattern.md|# Draft pattern|refuse as \`SKILL.md\` → Flow H states"
  ".claude/skills/jira/references/resync-pattern.md|## Steps (per Epic)|refuse as \`SKILL.md\` → Flow H states"
  ".claude/skills/jira/references/ba-create-pattern.md|## Flow|Under a local plan owner /jira create --ba-spec always stops"
  ".claude/commands/prime-ba.md|### Register & backlog|OWNER"
  ".claude/commands/prime-ba.md|### Next steps|the create / repair step is the only source-dependent cue"
  ".claude/commands/brainstorm-ba.md|### Step 0|plan owner: <owner>"
  ".claude/commands/brainstorm-ba.md|### Step 1 —|before source-dependent verification"
  ".claude/commands/brainstorm-ba.md|### Step 9|the **no** rows"
  ".claude/commands/meeting-notes.md|## Phase 8|/brainstorm-ba <note>"
  ".claude/commands/discover.md|## Phase 8 — Report|/brainstorm-ba"
  ".claude/commands/architect.md|## Phase 10|while the plan owner is not \`local\`"
  ".claude/skills/discover/prd-contract.md|## 7.|while the plan owner is not \`local\` (legacy: while no backlog exists)"
  ".claude/skills/create-task/SKILL.md|## 1. Refusals|sync cue (R2)"
  ".claude/commands/prime.md|### 7. Repo state|/start-task <KEY>"
  ".claude/commands/prime-qa.md|### Environment — facts|criteria source:"
  ".claude/commands/setup/start.md|## Phase C|\`/prime-ba\` → \`/brainstorm-ba\` → \`/jira create\`"
  ".claude/commands/setup/create-CLAUDE_MD.md|### 3.1|\`**Flow:**\`"
  ".claude/commands/tasks-status.md|## Steps|teams only"
  ".claude/commands/setup/regression.md|## Step 3|\`MODE=full\`"
)
site_ok() {  # site_ok <file> <anchor> <literal>
  local s
  s="$(section "$1" "$2")"
  [ -n "$s" ] && printf '%s' "$s" | grep -qF -- "$GATE" && printf '%s' "$s" | grep -qF -- "$3"
}
ok=0
for t in "${SITES[@]}"; do
  f="${t%%|*}"; rest="${t#*|}"; a="${rest%%|*}"; lit="${rest#*|}"
  site_ok "$ROOT/$f" "$a" "$lit" || { echo "  missing: $f @ $a"; ok=1; }
done
grep -qF 'Plan owner:' "$ROOT/.claude/commands/prime.md" || { echo "  missing: prime.md report line"; ok=1; }
# negative self-check: the Report gate removed from plan-feature.md must be reported missing
grep -vF 'run again at write time (R6): write only under `local` or `legacy`' \
  "$ROOT/.claude/commands/plan-feature.md" > "$W/plan-feature.md"
site_ok "$W/plan-feature.md" "## Report" "$NOW" && { echo "  self-check: a removed gate passed"; ok=1; }
check $ok "gates: every consumer site carries the plan-owner gate"

ok=0
inv="$(inventory)"
while IFS= read -r f; do
  [ -n "$f" ] || continue
  grep -qF -- "$GATE" "$ROOT/$f" || exempt_reason "$f" >/dev/null || { echo "  ungated: $f"; ok=1; }
done <<< "$inv"
for e in "${EXEMPT[@]}"; do
  printf '%s\n' "$inv" | grep -qxF -- "${e%%|*}" || { echo "  stale exemption: ${e%%|*}"; ok=1; }
done
check $ok "inventory: every file naming .agents/backlog.md carries the gate or is exempt"

! grep -qF '.agents/backlog.md' "$ROOT/.claude/commands/start-team.md"
check $? "start-team: reads no backlog file"

[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "plan-owner-contract-test: OK ($N checks)"
