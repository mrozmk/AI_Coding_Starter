#!/usr/bin/env bash
# Offline test of .claude/lib/team-card.sh (#432): the decision, start and finish card skeletons
# and the `due` reminder lines, through the command itself and the Supervisor's prompt hook, on a
# fixture main checkout and fixture clones. Expected strings come from roles/supervisor.md →
# Decision cards, Batch cards — never from the renderer's own output.
set -u
LIB="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="$(cd "$LIB/../hooks" && pwd)/inbox-count.sh"
[ -f "$LIB/team-card.sh" ] || { echo "team-card-test: FAIL — $LIB/team-card.sh missing"; exit 1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/team card.XXXXXX") || { echo "team-card-test: FAIL — mktemp"; exit 1; }
trap 'rm -rf "$T"' EXIT
export TEAM_GATE_LOCK_DIR="$T/gate-lock"  # a real batch-gate lock on the machine never makes a fixture gate `running`
die() { echo "team-card-test: FAIL — fixture setup: $1"; exit 1; }
n=0; fail=0
ok() { n=$((n + 1)); if eval "$1"; then echo "PASS $2"; else echo "FAIL [$2]"; fail=1; fi; }

# ---- fixture: main checkout, two clones ---------------------------------------------------------
M="$T/main"
mkdir -p "$M/.agents/team" "$M/.claude" || die "main dirs"
PROFILE='{"teams":{"tracker":"none","pr_provider":"none","gates":"auto","trunk":"main","build_check":"none",'
PROFILE="$PROFILE"'"test_gate":"none","env_file_required":false,"clone_parent":"'"$T"'","clone_name":"clone-{team}",'
PROFILE="$PROFILE"'"branch_types":["fix"],"required_tools":["git"]}}'
printf '%s\n' "$PROFILE" > "$M/.claude/project-profile.json" || die "profile"
{ git -C "$M" init -q -b main && echo x > "$M/README" && git -C "$M" add README \
  && git -C "$M" -c user.name=t -c user.email=t@t commit -q -m init; } || die "main git"

C="$T/clone-theta/.agents/team"; R="$C/runs/theta-r1/decisions"
mkdir -p "$R" || die "theta clone"
echo '{"team":"theta","ticket":"432","mode":"brainstorm"}' > "$C/team.json"
echo theta-r1 > "$C/run"
echo '{"role":"coder"}' > "$C/session.json"
echo '{"title":"Render Operator cards"}' > "$C/ticket.json"
A="$T/clone-alfa/.agents/team"
mkdir -p "$A" && echo '{"team":"alfa","ticket":"41","mode":"brainstorm"}' > "$A/team.json" \
  && echo '{"title":"Alpha thing"}' > "$A/ticket.json" || die "alfa clone"

dec() {  # dec <n> <frontmatter extra lines> <question> <recommendation> <dialog json or ""> [<options>]
  { printf -- '---\nid: d-%s\n' "$1"
    printf '%s\n' "$2"
    printf 'source: ask a-%s\ncreated_at: 2026-12-01T10:00:00Z\n---\n## Question\n%s\n' "$1" "$3"
    [ -z "${6:-}" ] || printf '\n## Options\n%s\n' "$6"
    printf '\n## Recommendation\n%s\n' "$4"
    [ -z "$5" ] || printf '\n## Dialog\n%s\n' "$5"; } > "$R/d-$1.md" || die "d-$1"
}
DQ='{"questions":[{"question":"d-1 coder: Which store?","header":"d-1","multiSelect":false,"options":[{"label":"Redis (Recommended)","description":"fast"},{"label":"SQLite","description":"local"},{"label":"Files","description":"plain"}]}]}'
DG='{"questions":[{"question":"d-2 plan gate","header":"d-2","multiSelect":false,"options":[{"label":"approve","description":"approve the plan"},{"label":"revise","description":"send the plan back"},{"label":"close","description":"close the run"}]}]}'
PEND=$'status: pending\nstage: coder\nattempt: 1\nnotify: decision'
dec 1 "$PEND"$'\nask_kind: question' "Which store?" "Redis" "$DQ"
dec 2 "$PEND"$'\ngate: plan' "Approve the plan?" "approve" "$DG"
dec 3 "$PEND"$'\nask_kind: text' "The coder stopped." "approve" "$DG"
dec 4 $'status: pending\nstage: coder\nattempt: 1\nnotify: abandon_decision' "Abandon?" "approve" "$DG"
dec 5 $'status: answered\nstage: coder\nattempt: 1\nnotify: decision' "Old?" "approve" "$DG"
dec 6 "$PEND"$'\ndelegate: supervisor' "Delegated?" "approve" "$DG"
dec 7 "$PEND"$'\nask_kind: permission' "May the coder run it?" "allow" "" $'- allow\n- deny'

# Every card renders on the dialog route unless a case sets CSTUB (#619: the presentation-only seam,
# the whole route line); rcard computes the route itself.
card() { TEAM_DECISION_CHANNEL_STUB="${CSTUB:-dialog}" bash "$LIB/team-card.sh" --main "$M" "$@"; }
rcard() { env -u TEAM_DECISION_CHANNEL_STUB bash "$LIB/team-card.sh" --main "$M" "$@"; }
no_cmd() { ! grep -qE 'bash \.claude/|team-lead\.sh|session-host\.sh|tmux attach|hc attach' <<<"$1"; }
before_card() { sed '/^-- fill from (not part of the card) --$/,$d' <<<"$1" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'; }
snap() { (cd "$T" && find clone-theta clone-alfa main/.agents main/.claude -type f | LC_ALL=C sort | xargs shasum) | shasum; }

# ---- decision card -------------------------------------------------------------------------------
out=$(card decision theta d-1 2>"$T/err"); rc=$?
ok '[ "$rc" = 0 ] && [ "$(head -n 1 <<<"$out")" = "## 🟡 theta · #432 · decyzja d-1" ]' \
  "decision card has the yellow head"
ok 'grep -qxF -- "**Etap:** planner → \`▶ coder\` → QA → wrapup" <<<"$out"' "decision card marks the running stage"
l1=$(grep -nF '| ✅ | **1. Redis (Recommended)** | ‹' <<<"$out" | cut -d: -f1)
l2=$(grep -nF '| | 2. SQLite | ‹' <<<"$out" | cut -d: -f1)
l3=$(grep -nF '| | 3. Files | ‹' <<<"$out" | cut -d: -f1)
ok '[ -n "$l1" ] && [ -n "$l2" ] && [ -n "$l3" ] && [ "$l1" -lt "$l2" ] && [ "$l2" -lt "$l3" ] && grep -qxF "| | Opcja | Skutek |" <<<"$out"' \
  "decision card lists the dialog options in order"
body=$(before_card "$out")
ok '[ "$(tail -n 1 <<<"$body")" = "**Wybierz:** 1. Redis (Recommended)" ] && grep -q "^\*\*Polecam 1:\*\* ‹" <<<"$body"' \
  "decision card ends with the pick line"
ok 'grep -q "^\*\*Zadanie:\*\* ‹" <<<"$body" && grep -q "^> \*\*Pytanie:\*\* ‹" <<<"$body" && grep -q "^\*\*Dlaczego pyta:\*\* ‹" <<<"$body"' \
  "decision card keeps the contract's plain-language lines as placeholders"
red=1
for d in d-2 d-3 d-4; do
  o=$(card decision theta "$d" 2>/dev/null) && [[ "$(head -n 1 <<<"$o")" == "## 🔴 theta · #432 · decyzja $d" ]] || red=0
done
ok '[ "$red" = 1 ]' "gate stop and abandon decisions get the red head"
o5=$(card decision theta d-5 2>"$T/e5"); r5=$?
o6=$(card decision theta d-6 2>"$T/e6"); r6=$?
ok '[ "$r5" = 3 ] && [ -z "$o5" ] && grep -q "is answered" "$T/e5" && [ "$r6" = 3 ] && [ -z "$o6" ] && grep -q "delegated" "$T/e6"' \
  "a non-pending or delegated decision gets no card"
o7=$(card decision theta d-7 2>/dev/null); b7=$(before_card "$o7")
ok '[[ "$(tail -n 1 <<<"$b7")" == "**Wpisz:** theta d-7 ‹"* ]] && grep -qF "| ✅ | **1. allow** |" <<<"$b7" && grep -qF "| | 2. deny |" <<<"$b7" && head -n 1 <<<"$b7" | grep -q "^## 🟡"' \
  "a decision without a dialog ends with the reply line"
fl=$(grep -nxF -- "-- fill from (not part of the card) --" <<<"$out" | cut -d: -f1)
ok '[ -n "$fl" ] && [ "$fl" -gt "$l3" ] && grep -qxF "question: Which store?" <<<"$out" && grep -qxF "ticket: Render Operator cards" <<<"$out" && grep -qxF "option 2: SQLite — local" <<<"$out"' \
  "fill-from block follows the card"
card decision nosuch d-1 >/dev/null 2>&1; ra=$?
card decision theta d-99 >/dev/null 2>&1; rb=$?
ok '[ "$ra" = 1 ] && [ "$rb" = 1 ]' "unknown team or decision exits 1"
bash "$LIB/team-card.sh" --main "$M" >/dev/null 2>"$T/eu"; ru=$?
card decision theta x-1 >/dev/null 2>&1; rx=$?
ok '[ "$ru" = 2 ] && grep -q usage "$T/eu" && [ "$rx" = 2 ]' "no verb or a bad decision id is usage, exit 2"
ok 'tail -n 1 "$T/eu" | grep -q "e\.g\. bash"' "usage ends with the example line"

# ---- #619: the decision's route decides the card's ending ------------------------------------------
OKNO="Okno TeamLeada nie przyjmie tej odpowiedzi — jeśli wisi tam pytanie, zamknij je bez odpowiedzi; odpowiedź wpisz tutaj."
CAUSE="registrations changed since launch"
dec 8 "$PEND"$'\nask_kind: permission' "May the coder push?" "deny" "" $'- allow\n- deny'
r7=$(CSTUB=$'relay\t'"$CAUSE"$'\tallow\tallow | deny: <co zamiast>' card decision theta d-7 2>&1); b7=$(before_card "$r7")
r3=$(CSTUB=$'relay\t'"$CAUSE"$'\tapprove\tapprove | revise | close' card decision theta d-3 2>&1); b3=$(before_card "$r3")
r8=$(CSTUB=$'relay\t'"$CAUSE"$'\tdeny: <co zamiast>\tdeny: <co zamiast> | allow' card decision theta d-8 2>&1); b8=$(before_card "$r8")
ok '[ "$(tail -n 1 <<<"$b7")" = "**Wpisz:** theta d-7 allow" ] && [ "$(tail -n 1 <<<"$b3")" = "**Wpisz:** theta d-3 approve" ] && [ "$(tail -n 1 <<<"$b8")" = "**Wpisz:** theta d-8 deny: ‹co zamiast›" ] && [ "$(tail -n 3 <<<"$b7" | head -n 1)" = "$OKNO" ] && grep -qxF "$OKNO" <<<"$b3" && ! grep -q "^\*\*Wybierz:\*\*" <<<"$b3"' \
  "#619 a relay route ends with the Supervisor-window reply"
p1=$(CSTUB=$'pending\tthe Supervisor session is not running\t'"$CAUSE" card decision theta d-1 2>&1); bp=$(before_card "$p1")
ok '[[ "$(tail -n 1 <<<"$bp")" == "**Czeka:** the Supervisor session is not running"* ]] && ! grep -qF "$OKNO" <<<"$bp"' "#619 a pending route ends with Czeka"
ok 'no_cmd "$r7" && no_cmd "$r3" && no_cmd "$r8" && no_cmd "$p1"' "#619 no card line carries a command"
# The full request on the visible card: two permission requests that differ only after the 120th
# character, and a batch of three entries — no dialog will show them on the relay route.
LONG="ssh h.example.invalid -- cd /srv/app && git fetch origin && git log --oneline origin/main..HEAD && echo listing the remaining work now"
dperm() { dec "$1" "$PEND"$'\nask_kind: permission' "May the coder run it?" "allow" \
  "$(jq -nc --arg q "$2" '{questions: [{question: $q, header: "perm", multiSelect: false, options: [{label: "allow", description: "run it"}, {label: "deny", description: "do not"}]}]}')"; }
dperm 10 "$LONG one"; dperm 12 "$LONG two"
dec 11 "$PEND"$'\nask_kind: permission' "Run the batch?" "allow" "" $'- allow\n- deny'
jq -n '{entries: [{command: "npm ci", cwd: ".", pins: [], outputs: []}, {command: "npm run build", cwd: "web", pins: [], outputs: []}, {command: "npm test -- --runInBand", cwd: "web", pins: [], outputs: []}]}' > "$R/d-11.batch.json"
RS=$'relay\t'"$CAUSE"$'\tallow\tallow | deny: <co zamiast>'
v10=$(before_card "$(CSTUB="$RS" card decision theta d-10 2>&1)"); v12=$(before_card "$(CSTUB="$RS" card decision theta d-12 2>&1)")
v11=$(before_card "$(CSTUB="$RS" card decision theta d-11 2>&1)")
ok '[ "${#LONG}" -gt 120 ] && grep -qxF "**Wniosek (pełny):**" <<<"$v10" && grep -qF "$LONG one" <<<"$v10" && grep -qF "$LONG two" <<<"$v12" && ! grep -qF "$LONG two" <<<"$v10" && grep -qF "npm ci" <<<"$v11" && grep -qF "npm run build" <<<"$v11" && grep -qF "npm test -- --runInBand" <<<"$v11"' \
  "#619 a degraded permission card shows the full request"
# The request is shown as typed: a multi-line command keeps its lines and its double spaces.
dperm 13 $'cat <<EOF > notes.txt\necho  "two  spaces"\nEOF'
v13=$(before_card "$(CSTUB="$RS" card decision theta d-13 2>&1)")
ok 'grep -qxF "cat <<EOF > notes.txt" <<<"$v13" && grep -qxF "echo  \"two  spaces\"" <<<"$v13" && grep -qxF "EOF" <<<"$v13"' \
  "#619 the full request keeps its lines and spaces"
r14=$(CSTUB=$'relay\t'"$CAUSE"$'\tUse <cache>\tUse <cache> | revise' card decision theta d-3 2>&1)
ok '[ "$(tail -n 1 <<<"$(before_card "$r14")")" = "**Wpisz:** theta d-3 Use <cache>" ]' "#619 a label's angle brackets stay in the reply"
# Unstubbed: a real clone whose live lead id the anchor never recorded, a live Supervisor, and a
# decision bound to a multi-question ask → the relay ending, keyed from the ask's payload.
CT="$T/clone-theta"; cp "$C/session.json" "$T/sj.keep"
echo '{"role":"coder","run":"theta-r1"}' > "$C/session.json"
echo '{"team":"theta","run":"theta-r1","session_id":"lid-x"}' > "$C/teamlead.json"
echo "- **Relayed by the Supervisor.** apply it" > "$C/runs/theta-r1/lead-1.prompt.md"
mkdir -p "$M/.agents/team/anchors" "$M/.agents/team/registry" "$M/.claude/lib" "$T/cc" "$C/runs/theta-r1/asks" || die "#619 dirs"
[ ! -f "$M/.agents/team/anchors/theta.json" ] || cp "$M/.agents/team/anchors/theta.json" "$T/anc.keep"
jq -n --arg c "$(cd "$CT" && pwd -P)" '{team: "theta", ticket: "432", run: "theta-r1", clone: $c,
  lead_sessions: {run: "theta-r1", ids: ["lid-1"], current_id: "lid-1"}}' > "$M/.agents/team/anchors/theta.json"
printf '%s\n' "$T/cc" > "$M/.claude/claude-profile"
jq -n --arg c "$M" '{address: "Supervisor", session_id: "sup-1", cwd: $c}' > "$M/.agents/team/registry/Supervisor.json"
# #633: the window's generated profile and a clean launch snapshot, which a relay needs.
SUPP="$M/.agents/team/watch/profiles/Supervisor.settings.json"; SUPH="$M/.agents/team/registry/Supervisor.hooks.jsonl"
mkdir -p "$(dirname "$SUPP")"; echo '{"env":{"CLAUDE_CODE_PLUGIN_DIRS":""}}' > "$SUPP"
jq -nc --arg c "$(cd "$T/cc" && pwd -P)" '"launch snapshot not finished" as $x | {session_id: "sup-1", at: "2000-01-01T00:00:00Z", proc: "1 Sat Jan  1 00:00:00 2000",
  config_dir: $c, clean: false, digest: "", cause: $x, safe_cause: $x, foreign: false}
  | ., (. + {clean: true, digest: "d", cause: "", safe_cause: ""})' > "$SUPH"
x="$(. "$LIB/team-evidence.sh"; team_evidence_sup_hooks "$M" "$T/cc")"
[ "${x%% *}" = clean ] || die "#633 the Supervisor profile of the fixture is not clean: $x"
SUPT="$T/cc/projects/$(printf '%s' "$M" | sed 's/[^A-Za-z0-9]/-/g')/sup-1.jsonl"; mkdir -p "$(dirname "$SUPT")" && : > "$SUPT"
printf '#!/bin/sh\n[ -e "%s/.sup-alive" ]\n' "$M" > "$M/.claude/lib/session-host.sh"; touch "$M/.sup-alive"
QM='{"questions":[{"question":"Which storage?","header":"Storage","multiSelect":false,"options":[{"label":"Files","description":"plain"},{"label":"SQLite","description":"local"}]},{"question":"Which outputs?","header":"Outputs","multiSelect":true,"options":[{"label":"JSON","description":"j"},{"label":"Markdown","description":"m"}]}]}'
jq -n --argjson q "$QM" '{id: "a-9", kind: "question", payload: {tool_name: "AskUserQuestion", tool_input: $q}}' > "$C/runs/theta-r1/asks/a-9.json"
dec 9 "$PEND"$'\nask_kind: question\nbind_ask: a-9' "Which storage and outputs?" "SQLite" "$QM"
u9=$(rcard decision theta d-9 2>"$T/e9"); b9=$(before_card "$u9")
ok '[ "$(tail -n 1 <<<"$b9")" = "**Wpisz:** theta d-9 Storage: SQLite; Outputs: ‹etykieta›" ] && grep -qxF "$OKNO" <<<"$b9" && no_cmd "$u9"' \
  "#619 the card computes the route itself ($(tail -n 1 <<<"$b9") $(cat "$T/e9"))"
mkdir -p "$T/cc/skills/x/hooks"; u9=$(rcard decision theta d-9 2>"$T/e9"); b9=$(before_card "$u9"); rm -rf "$T/cc/skills"
ok '[[ "$(tail -n 1 <<<"$b9")" == "**Czeka:** the Supervisor window cannot prove a typed reply (user mod x)"* ]] && ! grep -qxF "$OKNO" <<<"$b9" && no_cmd "$u9"' \
  "#633 the card says why it waits when the Supervisor shares the cause"
rm -f "$SUPP" "$SUPH"; rmdir "$M/.agents/team/watch/profiles" "$M/.agents/team/watch" 2>/dev/null
rm -f "$M/.sup-alive" "$M/.claude/lib/session-host.sh" "$M/.claude/claude-profile" "$M/.agents/team/registry/Supervisor.json" \
  "$C/teamlead.json" "$R/d-8.md" "$R/d-9.md" "$R/d-10.md" "$R/d-11.md" "$R/d-11.batch.json" "$R/d-12.md" "$R/d-13.md"
rm -f "$C/runs/theta-r1/asks/a-9.json" "$SUPT" "$C/runs/theta-r1/lead-1.prompt.md"
rmdir "$C/runs/theta-r1/asks" "$(dirname "$SUPT")" "$T/cc/projects" "$T/cc" "$M/.agents/team/registry" "$M/.claude/lib" 2>/dev/null
if [ -f "$T/anc.keep" ]; then mv "$T/anc.keep" "$M/.agents/team/anchors/theta.json"; else rm -f "$M/.agents/team/anchors/theta.json"; fi
mv "$T/sj.keep" "$C/session.json"

# ---- merge-policy card (#453): an enforced stop, read from the anchored run's record ---------------
mkdir -p "$M/.agents/team/anchors" "$M/.agents/team/merge-policy" || die "merge-policy dirs"
echo '{"team":"theta","ticket":"432","run":"theta-r1"}' > "$M/.agents/team/anchors/theta.json"
TREC="$M/.agents/team/merge-policy/theta-theta-r1.json"
B='{"run":"theta-r1","pr":"41","digest":"sha256:d","project":{"source":"aaa","target":"bbb","tree":"ccc"},"starter":null}'
jq -n --argjson b "$B" '{schema: 2, team: "theta", run: "theta-r1", ticket: "432", mode: "enforce", outcome: "ask",
  pr: "41", halves: {project: {source: "aaa", target: "bbb", tree: "ccc"}, starter: null},
  hits: [{rule: "guards", half: "project", paths: [".claude/hooks/guard-push.sh"], detail: ""}],
  binding: $b, obligations: ["guards@project"], decision: "open", answers: [],
  cards: [{id: "merge-3", issued_at: "2026-12-03T10:00:00Z", sent_at: null, binding: $b, obligations: ["guards@project"]}]}' \
  > "$TREC" || die "merge-policy record"
out=$(card merge-policy theta 2>"$T/err"); rc=$?
mb=$(before_card "$out")
ok '[ "$rc" = 0 ] && [ "$(head -n 1 <<<"$out")" = "## 🔴 theta · #432 · scalanie czeka na Ciebie (merge-3)" ] && grep -qxF "**PR:** #41 · projekt" <<<"$mb" && grep -qF "**1. zatwierdź tę wersję**" <<<"$mb" && grep -qF "| 2. zamknij bez scalenia |" <<<"$mb" && grep -qF "| 3. wstrzymaj |" <<<"$mb" && [ "$(tail -n 1 <<<"$mb")" = "**Wpisz:** theta merge-3 approve | close | hold" ] && grep -qF "hooki i strażnicy" <<<"$mb" && ! grep -qF "guard-push.sh" <<<"$mb" && grep -qF "guard-push.sh" <<<"$out"' \
  "merge-policy card renders head, options and reply line"
# The PR's own URL (#492) comes from the dispatcher's `prs <ticket>` row whose number is the
# record's PR; every other answer leaves today's card byte for byte (compared as files, never `$(…)`).
card merge-policy theta > "$T/mp-base.out" 2>/dev/null
ok 'grep -qxF "**PR:** #41 · projekt" "$T/mp-base.out" && ! grep -q "pr url:" "$T/mp-base.out" && ! grep -q "https\{0,1\}://" "$T/mp-base.out"' \
  "merge-policy card under pr_provider none is today's card byte for byte"
FL="$T/fakelib"; cp -R "$LIB" "$FL" && rm -rf "$FL/tests" || die "fake lib"
fakepr() { printf '#!/usr/bin/env bash\n%s\n' "$1" > "$FL/team-pr.sh"; }
fcard() { bash "$FL/team-card.sh" --main "$M" "$@"; }
export MP_T="$T" MP_M="$M" MP_TREC="$TREC"
export MP_ROWS='[{"number":7,"url":"https://git.example/acme/w/pull/7"},{"number":41,"url":"https://git.example/acme/w/pull/41"}]'
fakepr 'echo "$PWD|${TEAM_PR_PROFILE_ROOT:-}" >> "$MP_T/mp-calls"
m="$(cd "$MP_M" && pwd -P)"
[ "$1 ${2:-}" = "prs 432" ] && [ "$(pwd -P)" = "$m" ] && [ "$(cd "${TEAM_PR_PROFILE_ROOT:-/nonexistent}" 2>/dev/null && pwd -P)" = "$m" ] || exit 2
printf "%s\n" "$MP_ROWS"'
rm -f "$T/mp-calls"
(cd "$(dirname "$M")" && bash "$FL/team-card.sh" --main "$(basename "$M")" merge-policy theta) > "$T/mp-url.out" 2>/dev/null; rc=$?
mu=$(before_card "$(cat "$T/mp-url.out")")
ok '[ "$rc" = 0 ] && [ "$(wc -l < "$T/mp-calls" | tr -d " ")" = 1 ] && grep -qxF "**PR:** #41 · projekt · https://git.example/acme/w/pull/41" <<<"$mu" && grep -qxF "pr url: https://git.example/acme/w/pull/41" "$T/mp-url.out"' \
  "merge-policy card: the PR's own URL from the dispatcher's prs row"
fakepr 'printf "%s\n" "[{\"number\":7,\"url\":\"https://git.example/acme/w/pull/7\"}]"'
fcard merge-policy theta > "$T/mp-f.out" 2>/dev/null
ok 'cmp -s "$T/mp-f.out" "$T/mp-base.out"' "merge-policy card: no matching prs row leaves today's card"
fakepr 'printf "%s\n" "$MP_ROWS"; exit 1'
fcard merge-policy theta > "$T/mp-f.out" 2>/dev/null
ok 'cmp -s "$T/mp-f.out" "$T/mp-base.out"' "merge-policy card: a failed prs read leaves today's card"
fakepr 'touch "$MP_T/mp-entered"; sleep 5; touch "$MP_T/mp-done"; printf "%s\n" "$MP_ROWS"'
rm -f "$T/mp-entered" "$T/mp-done"
s0=$SECONDS
TEAM_DASH_PR_SECS=1 fcard merge-policy theta > "$T/mp-f.out" 2>/dev/null
el=$((SECONDS - s0))
ok 'cmp -s "$T/mp-f.out" "$T/mp-base.out" && [ "$el" -lt 4 ] && [ -f "$T/mp-entered" ] && [ ! -f "$T/mp-done" ]' \
  "merge-policy card: a timed-out prs read leaves today's card"
cp "$TREC" "$T/mp-rec.keep"
fakepr 'jq ".pr = \"42\" | .binding.pr = \"42\"" "$MP_TREC" > "$MP_TREC.t" && mv "$MP_TREC.t" "$MP_TREC"
printf "%s\n" "$MP_ROWS"'
fcard merge-policy theta > "$T/mp-f.out" 2>/dev/null
mr=$(before_card "$(cat "$T/mp-f.out")")
ok 'grep -qxF "**PR:** #42 · projekt" <<<"$mr" && ! grep -q "pr url:" "$T/mp-f.out"' \
  "merge-policy card: a URL looked up for another PR than the record's is dropped"
cp "$T/mp-rec.keep" "$TREC"
# The card names the repos the change touches (roles/supervisor.md → Merge-policy card): the starter
# when the record has an unpublished starter half, whichever half the rule hit; never for `size@both`
# on a run without one (the evaluator's pre-landing size label).
jq '.cards[0].obligations = ["size@both"] | .obligations = ["size@both"]' "$TREC" > "$T/r" && mv "$T/r" "$TREC"
sz1=$(before_card "$(card merge-policy theta 2>/dev/null)")
jq '.halves.starter = {source: "ddd", target: "eee", tree: "fff", from: "worktree"}' "$TREC" > "$T/r" && mv "$T/r" "$TREC"
sz2=$(before_card "$(card merge-policy theta 2>/dev/null)")
jq '.cards[0].obligations = ["guards@project"] | .obligations = ["guards@project"]' "$TREC" > "$T/r" && mv "$T/r" "$TREC"
sz3=$(before_card "$(card merge-policy theta 2>/dev/null)")
ok 'grep -qxF "**PR:** #41 · projekt" <<<"$sz1" && grep -qxF "**PR:** #41 · projekt i starter" <<<"$sz2" && grep -qxF "**PR:** #41 · projekt i starter" <<<"$sz3"' \
  "merge-policy card: the repos come from the record's halves, not from the rule hits"
jq '.answers = [{card: "merge-3", answer: "approve", uuid: "u1"}] | .decision = "approved"' "$TREC" > "$T/r" && mv "$T/r" "$TREC"
card merge-policy theta >/dev/null 2>&1; rc=$?
ok '[ "$rc" = 3 ]' "merge-policy card: no card when answered"

# ---- the always-ask card (#639): every team merge on this machine asks ------------------------------
# `kontrole zielone` only when the newest gate attempt was green for exactly this run, PR and halves.
AMD="$M/.agents/team/watch/automerge"; mkdir -p "$AMD" || die "automerge dir"
AB="$(jq -c '.starter = {source: "ddd", target: "eee", tree: "fff"}' <<<"$B")"
jq --argjson b "$AB" '.decision = "open" | .answers = [] | .obligations = ["always-ask@project"] | .binding = $b
  | .halves.starter = {source: "ddd", target: "eee", tree: "fff", from: "worktree"}
  | .hits = [{rule: "always-ask", half: "project", paths: [], detail: "personal level 3"}]
  | .cards[0].binding = $b | .cards[0].obligations = ["always-ask@project"]' "$T/mp-rec.keep" > "$TREC" || die "always-ask record"
cp "$TREC" "$T/aa-rec"
jq -n '{id: "i", run: "theta-r1", state: "yes", reason: null, pr_id: 41, source: "aaa", target: "bbb", tree: "ccc",
  starter: {from: "worktree", source: "ddd", target: "eee", tree: null, moved: false}, at: "x"}' > "$T/aa-att"
jq -n '{pr_id: 41, source: "aaa", target: "bbb", run: "theta-r1", at: "x"}' > "$T/aa-store"
GREEN="> **Pytanie:** PR #41 gotowy, kontrole zielone — scalić?"
NOTGREEN="> **Pytanie:** PR #41 czeka na Twoją decyzję, kontrole nie są zielone dla tej wersji — scalić?"
# aa <attempt filter|-> [record filter] [store filter|-] → the card for that attempt (-: no such file)
aa() {
  cp "$T/aa-rec" "$TREC"; [ -z "${2:-}" ] || jq "$2" "$T/aa-rec" > "$TREC"
  rm -f "$AMD"/theta*; [ "$1" = - ] || jq "$1" "$T/aa-att" > "$AMD/theta.attempt.json"
  [ "${3:-.}" = - ] || jq "${3:-.}" "$T/aa-store" > "$AMD/theta.json"
  out=$(card merge-policy theta 2>"$T/err"); rc=$?; mb=$(before_card "$out")
}
isgreen() { [ "$rc" = 0 ] && grep -qxF "$GREEN" <<<"$mb" && ! grep -qF "**Kontrole:**" <<<"$mb"; }
LANDED='.halves.starter = {source: "ddd", target: "eee", tree: "fff", from: "receipt"}'
LATT='.starter = {from: "receipt", source: "ddd", target: null, tree: "fff", moved: false}'
aa .; g1=1; isgreen && grep -qxF "gate: yes" <<<"$out" && ! grep -qF "**Reguły:**" <<<"$mb" || g1=0
aa "$LATT" "$LANDED"; isgreen || g1=0
aa '.starter = null' '.halves.starter = null | .binding.starter = null | .cards[0].binding.starter = null'; isgreen || g1=0
ok '[ "$g1" = 1 ]' "always-ask card: green only for the matching attempt"

ng=1
notgreen() {  # notgreen <gate line of the fill block> <aa arguments…>
  local w="$1"; shift; aa "$@"
  [ "$rc" = 0 ] && grep -qxF "$NOTGREEN" <<<"$mb" && grep -qxF "**Kontrole:** ‹co nie przeszło, prostymi słowami›" <<<"$mb" \
    && ! grep -qF "kontrole zielone" <<<"$out" && ! grep -q '^gate:' <<<"$mb" && grep -qxF "$w" <<<"$out" \
    || { ng=0; echo "  not refused as green: $* → rc=$rc $(grep -E 'Pytanie|^gate:' <<<"$out")"; }
}
notgreen "gate: none" -
notgreen "gate: running — the gate has not finished" '.state = "running" | .source = null | .target = null | .tree = null | .starter = null'
notgreen "gate: no — merge-check: VERDICT: fail" '.state = "no" | .reason = "merge-check: VERDICT: fail" | .source = null | .target = null | .tree = null | .starter = null'
notgreen "gate: none" '.run = "theta-r0"'
notgreen "gate: none" '.pr_id = 42'
notgreen "gate: none" '.source = "zzz"'
notgreen "gate: none" '.tree = "zzz"'
notgreen "gate: none" '.tree = null'
notgreen "gate: none" '.starter.target = "zzz"'
notgreen "gate: none" '.starter = null'
notgreen "gate: none" "$LATT | .starter.tree = \"zzz\"" "$LANDED"
notgreen "gate: none" . "$LANDED"
notgreen "gate: none" '.starter.from = "merge"' '.halves.starter.from = "merge"'
notgreen "gate: yes — the starter half moved during the gate" '.starter.moved = true'
notgreen "gate: yes — no stored gate result of this run and PR" . . -
notgreen "gate: yes — no stored gate result of this run and PR" . . '.run = "theta-r0"'
ok '[ "$ng" = 1 ]' "always-ask card: any other attempt is not green"

aa . '.binding.project.tree = "new"'
ok '[ "$rc" = 1 ] && [ -z "$out" ] && grep -qF "error: the card is for another revision — run team-merge-policy.sh theta again" "$T/err"' \
  "always-ask card: a card bound to another revision is not rendered"
aa . '.obligations = ["always-ask@project","guards@project"] | .cards[0].obligations = ["always-ask@project","guards@project"]'
ok '[ "$rc" = 0 ] && [ "$(tail -n 1 <<<"$mb")" = "**Wpisz:** merge | hold | close — albo: theta merge-3 approve | close | hold" ] && grep -qxF "**Reguły:** hooki i strażnicy" <<<"$mb" && ! grep -qE "\b(aaa|bbb|ccc|ddd)\b" <<<"$mb" && grep -qxF "obligation: always-ask @ project — personal level 3" <<<"$out"' \
  "always-ask card: the last line prints both reply forms"
rm -rf "$M/.agents/team/watch"
rm -rf "$M/.agents/team/merge-policy" "$M/.agents/team/anchors"

# ---- batch cards ---------------------------------------------------------------------------------
P="$M/.agents/team/day-plan.md"
cat > "$P" <<'EOF' || die "day plan"
date: 2026-11-30
## Tickets
- 41 · alfa · 1 · merged here 1a2b3c4
## Batches
- b1 · ordered 13:40 · start card none · finish card none
  - 41 · alfa · started · merged
  - 42 · beta · started · waits: Operator — decyzja d-1
  - 43 · — · failed: brak klonu
- b2 · ordered 14:00 · start card none · finish card none
  - 44 · gamma · pending
- b3 · ordered 14:10 · start card 13:58 · finish card none
  - 45 · delta · started · effect: a widget appears · check: open X → see Y
EOF
cp "$P" "$T/plan.orig" || die "plan copy"
out=$(card start b1 2>"$T/err"); rc=$?
r41=$(grep -F '| alfa · #41 Alpha thing |' <<<"$out"); r43=$(grep -F '#43' <<<"$out")
ok '[ "$rc" = 0 ] && head -n 1 <<<"$out" | grep -Eq "^## ▶️ Start · 2/3 · [0-9]{2}:[0-9]{2}$" && grep -qxF "| Zespół · zadanie | Co się zmieni | Jak sprawdzisz sam (plan) |" <<<"$out" && [ "$(grep -c "^| [^|]* · #4[123] " <<<"$out")" = 3 ] && [ "$r43" = "| — · #43 ‹krótki tytuł› | nie wystartowało — brak klonu | — |" ] && [ -n "$r41" ] && grep -q "^\*\*Możliwe kolizje:\*\* " <<<"$out" && grep -q "^\*\*Od Ciebie teraz:\*\* " <<<"$out"' \
  "start card has the fixed head and one row per member"
o3=$(card start b3 2>/dev/null)
ok 'grep -qF "| delta · #45 ‹krótki tytuł› | a widget appears | open X → see Y |" <<<"$o3" && grep -qxF "note: already sent at 13:58" <<<"$o3"' \
  "start card reuses recorded cells and notes a card already sent"
out=$(card finish b1 2>"$T/err"); rc=$?
ok '[ "$rc" = 0 ] && head -n 1 <<<"$out" | grep -q "^## 🏁 Wynik · 1/3 · " && grep -qxF "| Zespół · zadanie | Wynik i różnica wobec startu | Jak sprawdzisz teraz |" <<<"$out" && grep "#41" <<<"$out" | grep -qF "scalone · ‹" && grep "#42" <<<"$out" | grep -qF "czeka na Ciebie — decyzja d-1" && grep "#43" <<<"$out" | grep -qF "nie wystartowało — brak klonu" && grep -q "^\*\*Razem:\*\* " <<<"$out" && grep -qxF "**Testy całości:** ten projekt nie ma testu całości" <<<"$out" && grep -q "^\*\*Od Ciebie:\*\* " <<<"$out"' \
  "finish card counts merged members and shows waits and failed starts"
# Merge policy (#452): the would-ask block, read from each member's exact run. The baseline fixture
# is the renderer's output before #452, saved once (its first line, the clock, dropped).
MPD="$M/.agents/team/merge-policy"
FX="$LIB/tests/fixtures/team-card/finish-b1-before.txt"
mprec() {  # mprec <run> <outcome> <rule…> → the record of alfa's run
  local run="$1" outcome="$2"; shift 2
  mkdir -p "$MPD" && jq -n --arg r "$run" --arg o "$outcome" --arg m "${MPMODE:-observe}" '{team: "alfa", run: $r,
    ticket: "41", mode: $m, outcome: $o, hits: [$ARGS.positional[] | {rule: .}]}' --args "$@" > "$MPD/alfa-$run.json" \
    || die "merge-policy record"
}
echo alfa-r1 > "$A/run"
b0=$(card finish b1 2>/dev/null | tail -n +2)
mprec alfa-r1 proceed
b1=$(card finish b1 2>/dev/null | tail -n +2)
ok '[ "$b0" = "$(cat "$FX")" ] && [ "$b1" = "$(cat "$FX")" ]' "finish card without ask records is unchanged"
mprec alfa-r1 ask guards ci
out=$(card finish b1 2>/dev/null)
h=$(grep -nxF "**Polityka scalania (obserwacja):**" <<<"$out" | cut -d: -f1); y=$(grep -n "^\*\*Od Ciebie:\*\* " <<<"$out" | cut -d: -f1)
ok '[ -n "$h" ] && [ -n "$y" ] && [ "$h" -lt "$y" ] && [ "$(sed -n "$((h + 1))p" <<<"$out")" = "- #41 · zapytałaby o: hooki i strażnicy, CI" ] && [ "$(grep -c "zapytałaby" <<<"$out")" = 1 ]' \
  "finish card shows one would-ask line per member from its exact run"
# Under enforce a stop reaches the Operator as its own card: the observe heading is not rendered.
MPMODE=enforce mprec alfa-r1 ask guards ci
out=$(card finish b1 2>/dev/null)
ok '! grep -qF "**Polityka scalania (obserwacja):**" <<<"$out" && ! grep -q "zapytałaby" <<<"$out"' \
  "finish card: no observe heading for an enforce record"
echo alfa-r2 > "$A/run"
o1=$(card finish b1 2>/dev/null)
cp "$A/team.json" "$T/alfa-team.json"
echo '{"team":"alfa","ticket":"99","mode":"brainstorm"}' > "$A/team.json"
mkdir -p "$A/archive/41-20261202T000000Z" "$A/archive/41-remode-20261201T000000Z" || die "archive"
echo alfa-r1 > "$A/archive/41-20261202T000000Z/run"
echo alfa-r0 > "$A/archive/41-remode-20261201T000000Z/run"
for d in 41-20261202T000000Z 41-remode-20261201T000000Z; do
  echo '{"team":"alfa","ticket":"41","mode":"brainstorm"}' > "$A/archive/$d/team.json"
done
mprec alfa-r0 ask ci
mprec alfa-r1 ask guards
o2=$(card finish b1 2>/dev/null)
ok '! grep -q "Polityka scalania" <<<"$o1" && grep -qxF -- "- #41 · zapytałaby o: hooki i strażnicy" <<<"$o2" && ! grep "zapytałaby" <<<"$o2" | grep -q CI' \
  "a closed and restarted ticket does not inherit the earlier run's would-ask"
cp "$T/alfa-team.json" "$A/team.json"
rm -rf "$A/archive" "$MPD"; rm -f "$A/run"
card start b2 >/dev/null 2>"$T/e2"; r2=$?
ok '[ "$r2" = 3 ] && grep -q "44" "$T/e2"' "a batch with pending members has no start card yet"
sed 's/ · waits: Operator — decyzja d-1$//' "$T/plan.orig" > "$P"
card finish b1 >/dev/null 2>"$T/e3"; r3=$?
ok '[ "$r3" = 3 ] && grep -q "42" "$T/e3"' "a batch with running members has no finish card yet"
sed 's/ · waits: Operator — decyzja d-1$/ · waits: beta — merge refused/' "$T/plan.orig" > "$P"
card finish b1 >/dev/null 2>"$T/e4"; r4=$?
dw=$(card due 2>/dev/null)
ok '[ "$r4" = 3 ] && grep -q "42" "$T/e4" && ! grep -q "finish b1" <<<"$dw"' \
  "a member waiting on someone else keeps the batch open"
cp "$T/plan.orig" "$P"
card start b9 >/dev/null 2>&1; r9=$?
sed 's/^  - 43 · — · failed: brak klonu$/  - garbage/' "$T/plan.orig" > "$P"
card start b1 >/dev/null 2>"$T/eg"; rg=$?
ok '[ "$r9" = 1 ] && [ "$rg" = 1 ] && grep -q "garbage" "$T/eg"' "an unknown batch or a broken member line exits 1"
cp "$T/plan.orig" "$P"
cp "$M/.claude/project-profile.json" "$T/profile.orig"
jq '.teams.batch_gate = {line: "main", gates: {here: {repo: "."}}}' "$T/profile.orig" > "$M/.claude/project-profile.json"
out=$(card finish b1 2>/dev/null)
ok 'grep -q "^\*\*Testy całości:\*\* here: " <<<"$out"' "testy calosci names each gate"
jq '.teams.batch_gate = {line: "main", gates: {here: {repo: "nosuch"}}}' "$T/profile.orig" > "$M/.claude/project-profile.json"
out=$(card finish b1 2>/dev/null)
ok 'grep -qxF "**Testy całości:** here: nie wiadomo — ‹dlaczego, prosto›" <<<"$out" && grep -q "^gate here: state unknown · .* · line batch gate (here): " <<<"$out"' \
  "an unknown gate leaves its reason to the fill-from block"
cp "$T/profile.orig" "$M/.claude/project-profile.json"
# Pool decisions (#435, roles/supervisor.md → Pool): the finish card's fill-from block carries the
# batch's lines and Razem names their clauses; without such a line the card renders as before.
base=$(card finish b1 2>/dev/null | tail -n +2)
{ cat "$T/plan.orig"
  printf '%s\n' '## Pool decisions' '- 14:05 · order · #42 before #41 — #41 reads the rule #42 adds' \
    '- 14:20 · defer · #41 → #42 — the finding is for #42 once #41 is on the line' \
    '- 14:30 · order · #44 before #45 — #45 reads the rule #41 added'; } > "$P"
out=$(card finish b1 2>/dev/null); rz=$(grep "^\*\*Razem:\*\* " <<<"$out")
ok 'grep -qxF "pool: 14:05 · order · #42 before #41 — #41 reads the rule #42 adds" <<<"$out" && grep -qxF "pool: 14:20 · defer · #41 → #42 — the finding is for #42 once #41 is on the line" <<<"$out" && ! grep -q "#44" <<<"$out" && grep -qF "brak wspólnych miejsc" <<<"$rz" && grep -qF "kolejność zmieniona: " <<<"$rz" && grep -qF "odroczone: " <<<"$rz" && [ "$(before_card "$out" | grep -c "^pool:")" = 0 ]' \
  "finish card carries the batch's pool decisions into Razem and the fill-from block"
# A line whose head names other tickets stays off this card even when its reason names a member.
{ cat "$T/plan.orig"; printf '%s\n' '## Pool decisions' '- 14:30 · order · #44 before #45 — #45 reads the rule #41 added'; } > "$P"
o1=$(card finish b1 2>/dev/null | tail -n +2)
cp "$T/plan.orig" "$P"
o2=$(card finish b1 2>/dev/null)
ok '[ -n "$base" ] && [ "$o1" = "$base" ] && [ "$(tail -n +2 <<<"$o2")" = "$base" ] && ! grep -q "^pool:\|kolejność zmieniona" <<<"$o2" && grep "^\*\*Razem:\*\* " <<<"$o2" | grep -q "nie sprawdzono — ‹powód››$"' \
  "finish card without a pool decision of its batch is unchanged"

# Carried batch (#445, roles/supervisor.md → Batch cards → Testy całości): a merged member with no
# merge mark in `## Tickets` makes every mark-decided gate cell `nie wiadomo`, never `nic` or `przeszły`.
mkdir -p "$M/.claude/lib/tests" && echo 'exit 0' > "$M/.claude/lib/tests/team-suite.sh" || die "fixture suite"
H7=$(git -C "$M" rev-parse --short=7 HEAD)
ONEGATE='.teams.batch_gate = {line: "main", gates: {here: {repo: "."}}}'
GREEN="- here · last green $H7 2026-11-30T10:00Z 5 min · last run $H7 2026-11-30T10:00Z green"
cplan() {  # cplan <tickets lines> <member lines> [<batch runs line, "" for no section>]
  { printf 'date: 2026-11-30\n## Tickets\n'
    [ -z "$1" ] || printf '%s\n' "$1"
    [ -z "${3-$GREEN}" ] || printf '## Batch runs\n%s\n' "${3-$GREEN}"
    printf '## Batches\n- b1 · ordered 13:40 · start card 13:58 · finish card none\n%s\n' "$2"; } > "$P" || die "cplan"
}
cdiag() { echo "  rc=$rc"; grep "^\*\*Testy całości:\*\*\|^gate \|^no merge mark" <<<"$out" | sed 's/^/  /'; }
M41='  - 41 · alfa · started · merged'
M46='  - 46 · beta · started · merged'
jq "$ONEGATE" "$T/profile.orig" > "$M/.claude/project-profile.json"; cplan "" "$M41"
out=$(card finish b1 2>/dev/null); rc=$?
ok '{ [ "$rc" = 0 ] && grep -q "^gate here: state ok " <<<"$out" && grep -qxF "**Testy całości:** here: nie wiadomo — nie zapisano, dokąd trafiło #41" <<<"$out" && ! grep -qF "nic z tych zmian tu nie trafiło" <<<"$out"; } || { cdiag; false; }' \
  "carried batch finish card says nie wiadomo on an ok gate"
jq '.teams.batch_gate = {line: "main", gates: {here: {repo: "."}, starter: {repo: "nosuch"}}}' "$T/profile.orig" > "$M/.claude/project-profile.json"
out=$(card finish b1 2>/dev/null); rc=$?
ok '{ [ "$rc" = 0 ] && grep -qxF "**Testy całości:** here: nie wiadomo — nie zapisano, dokąd trafiło #41 · starter: nie wiadomo — nie zapisano, dokąd trafiło #41" <<<"$out" && grep -q "^gate starter: state unknown · .* · line batch gate (starter): " <<<"$out"; } || { cdiag; false; }' \
  "two gates both say nie wiadomo for an unmarked member"
jq "$ONEGATE" "$T/profile.orig" > "$M/.claude/project-profile.json"
cplan "- 41 · alfa · 1 · merged here $H7" "$M41"
out=$(card finish b1 2>/dev/null); rc=$?; o1="$out"; rc1=$rc
cplan "- 41 · alfa · 1 · merged here $H7" "$M41"$'\n'"$M46"
out=$(card finish b1 2>/dev/null); rc=$?
ok '{ [ "$rc1" = 0 ] && grep -qxF "**Testy całości:** here: przeszły po tych zmianach" <<<"$o1" && [ "$rc" = 0 ] && grep -qxF "**Testy całości:** here: nie wiadomo — nie zapisano, dokąd trafiło #46" <<<"$out" && ! before_card "$out" | grep -q "przeszły"; } || { cdiag; false; }' \
  "a mixed batch never says przeszły for an unmarked member"
jq "$ONEGATE" "$T/profile.orig" > "$M/.claude/project-profile.json"; cplan "" "$M41" ""
out=$(card finish b1 2>/dev/null); rc=$?
ok '{ [ "$rc" = 0 ] && grep -q "^gate here: state due " <<<"$out" && grep -q "^\*\*Testy całości:\*\* here: należą się — " <<<"$out" && ! grep -qF "nic z tych zmian" <<<"$out"; } || { cdiag; false; }' \
  "an unmarked member keeps a due gate's words"
jq "$ONEGATE" "$T/profile.orig" > "$M/.claude/project-profile.json"
cplan "" "$M41" "- here · last green none · last run $H7 2026-11-30T10:00Z red smoke-1"
out=$(card finish b1 2>/dev/null); rc=$?
ok '{ [ "$rc" = 0 ] && grep -q "^gate here: state red " <<<"$out" && grep -qxF "**Testy całości:** here: czerwone — ‹co padło, prosto›" <<<"$out"; } || { cdiag; false; }' \
  "an unmarked member keeps a red gate's words"
jq "$ONEGATE" "$T/profile.orig" > "$M/.claude/project-profile.json"
cplan "- 41 · alfa · 1 · merged starter abc1234" "$M41"
out=$(card finish b1 2>/dev/null); rc=$?; o1="$out"; rc1=$rc
cplan "- 41 · alfa · 1 · merged starter abc1234" "$M41" ""
out=$(card finish b1 2>/dev/null); rc=$?
ok '{ [ "$rc1" = 0 ] && grep -q "^gate here: state ok " <<<"$o1" && grep -qxF "**Testy całości:** here: nic z tych zmian tu nie trafiło" <<<"$o1" && [ "$rc" = 0 ] && grep -q "^gate here: state due " <<<"$out" && grep -qxF "**Testy całości:** here: nic z tych zmian tu nie trafiło" <<<"$out"; } || { cdiag; false; }' \
  "a member marked only for another gate keeps nic here"
jq "$ONEGATE" "$T/profile.orig" > "$M/.claude/project-profile.json"
cplan "- 41 · alfa · 1 · merged here $H7" "$M41"$'\n'"$M46"
out=$(card finish b1 2>/dev/null); rc=$?; o1="$out"; rc1=$rc
cplan "" "$M46"$'\n'"$M41"
out=$(card finish b1 2>/dev/null); rc=$?; o2="$out"; rc2=$rc
jq '.teams.batch_gate = {line: "main", gates: {}}' "$T/profile.orig" > "$M/.claude/project-profile.json"; cplan "" "$M41"
o3=$(card finish b1 2>/dev/null); rc3=$?
cp "$T/profile.orig" "$M/.claude/project-profile.json"
out=$(card finish b1 2>/dev/null); rc=$?
ok '{ [ "$rc1" = 0 ] && [ "$(grep -c "^no merge mark" <<<"$o1")" = 1 ] && grep -qxF "no merge mark: 46" <<<"$o1" && [ "$(before_card "$o1" | grep -c "^no merge mark")" = 0 ] && [ "$rc2" = 0 ] && [ "$(grep -c "^no merge mark" <<<"$o2")" = 1 ] && grep -qxF "no merge mark: 46 41" <<<"$o2" && grep -qxF "**Testy całości:** here: nie wiadomo — nie zapisano, dokąd trafiło #46, #41" <<<"$o2" && [ "$rc3" = 0 ] && grep -qxF "**Testy całości:** nie wiadomo — zła konfiguracja testu całości" <<<"$o3" && ! grep -q "^no merge mark" <<<"$o3" && [ "$rc" = 0 ] && ! grep -q "^no merge mark" <<<"$out" && grep -qxF "**Testy całości:** ten projekt nie ma testu całości" <<<"$out"; } || { for out in "$o1" "$o2" "$o3" "$out"; do cdiag; done; false; }' \
  "fill-from names the members without a merge mark"
cp "$T/plan.orig" "$P"; cp "$T/profile.orig" "$M/.claude/project-profile.json"; rm "$M/.claude/lib/tests/team-suite.sh"

# ---- due and the Supervisor prompt hook ----------------------------------------------------------
I="$M/.agents/team/inbox/Supervisor/new"
mkdir -p "$I" && printf -- '---\nid: x\nfrom: theta\nto: Supervisor\nevent: decision\nticket: 432\nrun: theta-r1\nref: %s\n---\ndecision from theta\n' \
  "$R/d-1.md" > "$I/20261201T100000Z-theta-decision.md" || die "inbox"
out=$(card due 2>&1); rc=$?
ok '[ "$rc" = 0 ] && grep -qxF "card due: decision theta d-1 — bash .claude/lib/team-card.sh decision theta d-1" <<<"$out"' \
  "due names a pending decision message"
cp "$I/20261201T100000Z-theta-decision.md" "$I/20261201T110000Z-theta-decision.md"
out=$(card due 2>&1); rm -f "$I/20261201T110000Z-theta-decision.md"
ok '[ "$(grep -c "^card due: decision theta d-1 " <<<"$out")" = 1 ]' "#619 due lists a decision once"
ok 'grep -qxF "card due: start b1 — bash .claude/lib/team-card.sh start b1" <<<"$out" && grep -qxF "card due: finish b1 — bash .claude/lib/team-card.sh finish b1" <<<"$out" && ! grep -q "b2\|b3" <<<"$out"' \
  "due names start and finish cards by the day plan"
hk=$(echo '{}' | env CLAUDE_PROJECT_DIR="$M" HARNESS_ADDRESS=Supervisor HARNESS_MAIN="$M" bash "$HOOK" 2>&1)
ok '[ "$(head -n 1 <<<"$hk")" = "inbox: 1 waiting — .agents/team/inbox/Supervisor/new" ] && grep -qxF "card due: decision theta d-1 — bash .claude/lib/team-card.sh decision theta d-1" <<<"$hk"' \
  "prompt hook prints the card lines for the Supervisor"
mkdir -p "$M/.agents/team/inbox/theta/new" && cp "$I"/*.md "$M/.agents/team/inbox/theta/new/" || die "lead inbox"
hk=$(echo '{}' | env CLAUDE_PROJECT_DIR="$M" HARNESS_ADDRESS=theta-lead HARNESS_MAIN="$M" bash "$HOOK" 2>&1)
ok '[ "$hk" = "inbox: 1 waiting — .agents/team/inbox/theta/new" ]' "prompt hook prints no card lines for another address"
sed 's/^  - 43 · — · failed: brak klonu$/  - garbage/' "$T/plan.orig" > "$P"
out=$(card due 2>&1); rc=$?
ok '[ "$rc" = 0 ] && ! grep -q "b1" <<<"$out" && grep -q "decision theta d-1" <<<"$out"' "due is silent on a broken day plan"
cp "$T/plan.orig" "$P"
S1=$(snap)
card decision theta d-1 >/dev/null 2>&1; card start b1 >/dev/null 2>&1; card finish b1 >/dev/null 2>&1
card due >/dev/null 2>&1
ok '[ "$(snap)" = "$S1" ]' "team-card.sh writes nothing"

[ "$fail" -eq 0 ] || { echo "team-card-test: FAIL ($n checks)"; exit 1; }
echo "team-card-test: OK ($n checks)"
