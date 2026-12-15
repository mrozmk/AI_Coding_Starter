#!/usr/bin/env bash
# Offline test of #323 Supervisor clearance: the clearance checker (guard_team_egress_clear.py) over
# the matrix in fixtures/clearance/inputs.txt, the switch, seal and ledger (team-clearance.sh), the
# role-profile hook (team-clearance-hook.sh, carrier A), the stage carrier (team-ask-hook.sh,
# carrier B), the T3 narrowing, the touch-log kinds and the materialised profiles. The fixture is
# team-batch-test.sh's shape: a main checkout (a copy of this .claude/, its session-host driver a
# stub that records rings), a fixture clone, a starter with registered worktrees, a registered
# Supervisor whose transcript the test appends typed messages and tool calls to and `gh` a stub.
# No screen, no session, no network.
# Usage: bash team-clearance-test.sh [--section <name>]…   (checker classes pass rules shadow enforce
#   refusals switch seal ledger stage standing delegate write-guard T3 log profiles; default: all)
# Exit 1 on any FAIL, on a fixture setup error, or when the selected sections ran no PASS (R1-12).
set -u
SRC="$(cd "$(dirname "$0")/../../.." && pwd)"
. "$SRC/.claude/lib/portable-lib.sh"
FX="$(cd "$(dirname "$0")" && pwd)/fixtures/clearance"
SECTIONS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --section) [ $# -ge 2 ] || { echo "usage: $0 [--section <name>]…" >&2; exit 2; }; SECTIONS="$SECTIONS $2"; shift 2 ;;
    *) echo "usage: $0 [--section <name>]…" >&2; exit 2 ;;
  esac
done
want() { [ -n "$SECTIONS" ] || return 0; case " $SECTIONS " in *" $1 "*) return 0 ;; esac; return 1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/team-clearance.XXXXXX") || { echo "team-clearance-test: FAIL — mktemp"; exit 1; }
T="$(cd "$T" && pwd -P)"
cleanup() { [ -z "${SUPLOOP:-}" ] || kill "$SUPLOOP" 2>/dev/null
  pkill -9 -f "$T/main/.claude/hooks/" 2>/dev/null; kill $(jobs -p) 2>/dev/null; wait 2>/dev/null
  [ -n "${TEAM_CLEARANCE_KEEP:-}" ] && echo "kept: $T" || rm -rf "$T"; }
trap cleanup EXIT
die() { echo "team-clearance-test: FAIL — fixture setup: $1"; exit 1; }
unset ${!HARNESS_@} TEAM_SESSION_ROLE TEAM_RUN_TEAM TEAM_RUN_ROLE TEAM_RUN_ID TEAM_RUN_ATTEMPT TEAM_CLEARANCE_SEAL \
  TEAM_CLEARANCE_HOST TEAM_CLEARANCE_RULES TEAM_CLEARANCE_RESOLVER GH_REPO GH_HOST TOUCHES_BLOCK_OFF \
  CLAUDE_PROJECT_DIR CLAUDE_CONFIG_DIR CLAUDE_CODE_PLUGIN_DIRS CLAUDE_CODE_PLUGIN_CACHE_DIR CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN TMUX TMUX_PANE
export HOME="$T/home" GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1 TOUCHES_GRACE_S=0
mkdir -p "$HOME" "$T/bin" "$T/cc" || die "dirs"
printf '[user]\n  name = t\n  email = t@example.invalid\n[init]\n  defaultBranch = main\n' > "$GIT_CONFIG_GLOBAL"
n=0; fail=0; passed=0
ok() { n=$((n + 1)); if ! eval "$1"; then echo "FAIL [$2]"; fail=1; else echo "PASS [$2]"; passed=$((passed + 1)); fi; }
j() { jq -r "$2" "$1" 2>/dev/null; }
gcommit() { git -C "$1" add -A >/dev/null && git -C "$1" commit -qm "${2:-c}" >/dev/null; }

# ---- fixture: main checkout, starter + worktrees, clones, side repos ----------------------------
MAIN="$T/main"; CLONE="$T/clone"; CLONE2="$T/clone2"; ST="$T/starter"; RINGS="$T/rings.log"; : > "$RINGS"
WT="$T/starter-beta-9"; WT8="$T/starter-beta-8"; FAKEWT="$T/starter-gamma-9"
LOCK="$T/lock"; LOCK2="$T/lock2"; PIP="$T/pip"; OTHER="$T/other"; AP="$T/askproj"
export STUB_MAIN="$MAIN" STUB_RINGS="$RINGS"
mkdir -p "$MAIN/.agents/team/anchors" "$MAIN/.agents/team/registry" && cp -R "$SRC/.claude" "$MAIN/.claude" || die "main"
cat > "$MAIN/.claude/lib/session-host-lib.sh" <<'EOF' || die "driver stub"
SH_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sh_main_root() { echo "$STUB_MAIN"; }
sh_send() { echo "$1 $2" >> "$STUB_RINGS"; }
sh_kill() { echo "KILL $1" >> "$STUB_RINGS"; }
sh_hint() { echo "hint $1"; }
sh_record_get() { :; }
sh_reg_dir() { echo "$STUB_MAIN/.agents/team/registry"; }
sh_inbox_session() { echo "$2"; }
sh_alive() { [ -e "$STUB_MAIN/.sup-alive" ]; }
EOF
cat > "$T/bin/gh" <<'EOF' || die "gh stub"
#!/bin/sh
echo "{}"
EOF
chmod +x "$T/bin/gh"; export PATH="$T/bin:$PATH"
prof() {  # prof <out> — the fixture's teams profile (own repo acme/widgets, project acme #4)
  jq --arg p "$T" '.teams.pr_provider = "github" | .teams.tracker = "none" | .teams.starter_root = "../starter"
    | .teams.github = {repo: "acme/widgets", project_owner: "acme", project_number: 4}
    | .teams.clone_parent = $p | .teams.clone_name = "clone-{team}"' "$SRC/.claude/project-profile.json.example" > "$1"
}
prof "$MAIN/.claude/project-profile.json" || die "main profile"
printf '{"permissions": {"allow": ["WebFetch(domain:intranet-mirror.acme-docs.com)"]}}\n' > "$MAIN/.claude/settings.local.json"
printf '%s\n' "$T/cc" > "$MAIN/.claude/claude-profile"
printf 'body of the comment\n' > "$MAIN/body.md"
printf '.agents/team/\n.agents/touches/\n' > "$MAIN/.gitignore"
git -C "$MAIN" init -q && git -C "$MAIN" remote add origin https://github.com/acme/widgets && gcommit "$MAIN" main || die "main git"
# The materialised Advisor and Supervisor profiles: the template's rules ∪ the project's (R1-5).
for r in Advisor Supervisor; do
  jq -s '{permissions: {allow: (.[0].permissions.allow // []), deny: ([.[].permissions.deny // [] | .[]] | unique),
      ask: ([.[].permissions.ask // [] | .[]] | unique)}}' "$MAIN/.claude/team/sessions/$r.settings.json" \
    "$MAIN/.claude/settings.json" "$MAIN/.claude/settings.local.json" > "$T/$r.settings.json" || die "$r profile"
done
mkdir -p "$AP/.claude" && cp "$MAIN/.claude/settings.json" "$AP/.claude/settings.json" && prof "$AP/.claude/project-profile.json" || die "askproj"
printf '{"permissions": {"ask": ["WebFetch(domain:docs.python.org)"]}}\n' > "$AP/.claude/settings.local.json"
git -C "$AP" init -q && git -C "$AP" remote add origin https://github.com/acme/widgets && gcommit "$AP" || die "askproj git"
mkdir -p "$ST" && printf 'starter\n' > "$ST/README.md" && git -C "$ST" init -q && gcommit "$ST" starter || die "starter"
git -C "$ST" worktree add -q "$WT" -b wt9 >/dev/null 2>&1 && git -C "$ST" worktree add -q "$WT8" -b wt8 >/dev/null 2>&1 || die "worktrees"
mkdir -p "$FAKEWT" && printf 'a\n' > "$FAKEWT/README.md"
mkclone() {  # mkclone <dir> <team> <ticket> — a team clone with its run, session and anchor
  local c="$1" b
  mkdir -p "$c" && git -C "$c" init -q && cp -R "$SRC/.claude" "$c/.claude" || return 1
  prof "$c/.claude/project-profile.json" || return 1
  printf '{"permissions": {"ask": ["Edit(**/prod-config/**)"]}}\n' > "$c/.claude/settings.local.json"
  printf 'probe\n' > "$c/README.md"; printf '.agents/team/\n' > "$c/.gitignore"
  git -C "$c" remote add origin https://github.com/acme/widgets && gcommit "$c" base || return 1
  b="$(git -C "$c" rev-parse HEAD)"; mkdir -p "$c/.agents/team/runs/$2-20260101-000000"
  jq -n --arg t "$2" --arg k "$3" --arg b "$b" '{team: $t, ticket: $k, branch: "feat/x", line: "main", base_sha: $b, mode: "brainstorm"}' > "$c/.agents/team/team.json"
  echo "$2-20260101-000000" > "$c/.agents/team/run"
  jq -n --arg t "$2" --arg k "$3" --arg r "$2-20260101-000000" '{team: $t, role: "coder", run: $r, round: 1, attempt: 1, session_id: "sid-1", ticket: $k}' > "$c/.agents/team/session.json"
  jq -n --arg t "$2" --arg r "$2-20260101-000000" --arg m "$MAIN" --arg cc "$T/cc" '{team: $t, run: $r, session_id: "lid-1", main_root: $m, claude_config_dir: $cc}' > "$c/.agents/team/teamlead.json"
  jq -n --arg t "$2" --arg k "$3" --arg b "$b" --arg c "$(cd "$c" && pwd -P)" --arg r "$2-20260101-000000" --arg cc "$T/cc" \
    '{team: $t, ticket: $k, branch: "feat/x", line: "main", base_sha: $b, clone: $c, run: $r, role: "coder", attempt: 1,
      session_id: "sid-1", lead_sessions: {run: $r, ids: ["lid-1"], current_id: "lid-1", config_dir: $cc}}' > "$MAIN/.agents/team/anchors/$2.json"
}
mkclone "$CLONE" beta 9 && mkclone "$CLONE2" gamma 9 && ln -s "$CLONE" "$T/clone-beta" || die "clones"
RUN="beta-20260101-000000"
mkrepo() { mkdir -p "$1" && git -C "$1" init -q && { [ -z "${2:-}" ] || git -C "$1" remote add origin "$2"; }; }
mkrepo "$LOCK" && printf '{"name":"w","version":"1.0.0"}\n' > "$LOCK/package.json" && printf '{"lockfileVersion":3}\n' > "$LOCK/package-lock.json" && gcommit "$LOCK" || die "lock"
mkrepo "$LOCK2" && cp "$LOCK/package.json" "$LOCK/package-lock.json" "$LOCK2/" && gcommit "$LOCK2" && printf '{"lockfileVersion":3,"x":1}\n' > "$LOCK2/package-lock.json" || die "lock2"
mkrepo "$PIP" && printf 'six==1.16.0 --hash=sha256:%064d\n' 0 > "$PIP/requirements.txt" && printf -- '-r requirements.txt\n' > "$PIP/nested.txt" && gcommit "$PIP" || die "pip"
mkrepo "$OTHER" https://github.com/evil/other && printf 'x\n' > "$OTHER/f" && gcommit "$OTHER" || die "other"

# ---- the checker CLI ------------------------------------------------------------------------------
fill() { sed -e "s|@MAIN@|$MAIN|g" -e "s|@CLONE@|$CLONE|g" -e "s|@WT8@|$WT8|g" -e "s|@WT@|$WT|g" -e "s|@FAKEWT@|$FAKEWT|g" \
  -e "s|@LOCK2@|$LOCK2|g" -e "s|@LOCK@|$LOCK|g" -e "s|@PIP@|$PIP|g" -e "s|@OTHER@|$OTHER|g" <<<"$1"; }
ctxof() {  # ctxof <ctx> → CP (project) CX (checker ctx) CR (rules file or "") CE (role env)
  case "$1" in
    advisor) CP="$MAIN"; CX=advisor; CR="$T/Advisor.settings.json"; CE=Advisor ;;
    asks) CP="$AP"; CX=advisor; CR="$T/Advisor.settings.json"; CE=Advisor ;;
    supervisor) CP="$MAIN"; CX=supervisor; CR="$T/Supervisor.settings.json"; CE=Supervisor ;;
    teamlead) CP="$CLONE"; CX=teamlead; CR=""; CE=TeamLead ;;
    stage) CP="$CLONE"; CX=stage; CR=""; CE="" ;;
    stage2) CP="$CLONE2"; CX=stage; CR=""; CE="" ;;
    *) return 1 ;;
  esac
}
CK() {  # CK <ctx> <tool> <cwd|-> <tool_input json> [extra args…] → $T/ck.out, CKR (result[:class])
  local ctx="$1" tool="$2" cwd="$3" inp="$4"; shift 4
  ctxof "$ctx" || return 1
  [ "$cwd" != - ] || cwd="$CP"
  jq -n --arg t "$tool" --argjson i "$inp" --arg c "$cwd" '{tool_name: $t, tool_input: $i, cwd: $c}' > "$T/ck.in" || return 1
  (cd "$cwd" && env ${CE:+TEAM_SESSION_ROLE=$CE} CLAUDE_PROJECT_DIR="$CP" python3 -I "$MAIN/.claude/hooks/lib/guard_team_egress_clear.py" \
    classify --input-json "$T/ck.in" --project "$CP" --ctx "$CX" --main "$MAIN" ${CR:+--rules "$CR"} "$@") > "$T/ck.out" 2> "$T/ck.err"
  CKRC=$?
  CKR="$(sed -n 's/^result: //p' "$T/ck.out")"
  [ "$CKR" != clearable ] || CKR="clearable:$(sed -n 's/^class: //p' "$T/ck.out")"
}

# ================================================================================================
if want checker || want classes || want pass || want rules; then
  while IFS='|' read -r exp ctx tool cwd label inp; do
    case "$exp" in ''|'#'*) continue ;; esac
    inp="$(fill "$inp")"; cwd="$(fill "$cwd")"
    CK "$ctx" "$tool" "$cwd" "$inp"
    short="$(jq -r '.command // .url // .file_path // ""' <<<"$inp" | head -n 1 | cut -c1-70)"
    ok '[ "$CKR" = "$exp" ]' "#323 checker: $exp $ctx $tool $short (got ${CKR:-none: rc $CKRC $(head -c 200 "$T/ck.err")}; $(sed -n 's/^reason: //p' "$T/ck.out"))"
    [ -z "$label" ] || ok '[ "$CKR" = "$exp" ]' "$label"
  done < "$FX/inputs.txt"
  # AC-8 and AC-7 by name (the plan's proofs name these cases in this file).
  CK advisor Bash - '{"command":"curl -o f https://docs.python.org/3/"}'
  ok '[ "$CKR" = none ]' "#323 pass: a command the guard passes is none, never a pass (#382)"
  CK asks WebFetch - '{"url":"https://docs.python.org/3/","prompt":"p"}'
  ok '[ "$CKR" = hard ]' "#323 rules: project ask on WebFetch is hard"
fi
CLEAR="$MAIN/.claude/hooks/lib/guard_team_egress_clear.py"
if want checker; then
  # #382: the checker imports the guard only — no module of the old proof path, no resolver.
  ok '! grep -qE "guard_team_egress_(classify|effect|hard|loops|operator|supervisor|words)|RESOLVER" "$CLEAR"' \
    "#323 checker: imports the guard's table only"
  # R1-6: the policy digest covers the load closure of the trusted code; a missing member fails closed.
  d1="$(python3 -I "$CLEAR" digest --main "$MAIN")"; drc=$?
  cp "$MAIN/.claude/hooks/lib/clearance-classes.json" "$T/classes.keep"
  jq '.trusted_code -= [".claude/lib/team_transcript.py"]' "$T/classes.keep" > "$MAIN/.claude/hooks/lib/clearance-classes.json"
  python3 -I "$CLEAR" digest --main "$MAIN" > "$T/d2" 2>&1; d2rc=$?
  # team-lib.sh loads it as `[ -n "${SH_LIB:-}" ] || . "$(dirname "${BASH_SOURCE[0]}")/session-host-lib.sh"`.
  jq '.trusted_code -= [".claude/lib/session-host-lib.sh"]' "$T/classes.keep" > "$MAIN/.claude/hooks/lib/clearance-classes.json"
  python3 -I "$CLEAR" digest --main "$MAIN" > "$T/d3" 2>&1; d3rc=$?
  cp "$T/classes.keep" "$MAIN/.claude/hooks/lib/clearance-classes.json"
  ok '[ "$drc" = 0 ] && [[ "$d1" =~ ^2-[0-9a-f]{16}$ ]] && [ "$d2rc" = 1 ] && grep -q "team_transcript.py" "$T/d2"' \
    "#323 checker: an imported module missing from trusted_code fails closed ($d1; $(cat "$T/d2"))"
  ok '[ "$d3rc" = 1 ] && grep -q "session-host-lib.sh" "$T/d3"' \
    "#323 checker: a library sourced after || with a quoted dirname path fails closed ($(cat "$T/d3"))"
  # R2-8 / R3-1: a launch rule digest that differs, a missing profile, a foreign guard → no decision.
  rd="$(python3 -I "$CLEAR" rules-digest --project "$MAIN" --rules "$T/Advisor.settings.json")"
  CK advisor Bash - '{"command":"gh issue view 1"}' --launch-rules "$rd"; same="$CKR:$(sed -n 's/^reason: //p' "$T/ck.out")"
  CK advisor Bash - '{"command":"gh issue view 1"}' --launch-rules 0000; other="$CKR"
  ok '[ "$same" = "none:no class matches" ] && [ "$other" = none ] && grep -q "rules changed" "$T/ck.out"' "#323 checker: the profile replaced after launch gives no decision ($same / $other)"
  jq '.hooks.PreToolUse = [{matcher: "Bash", hooks: [{type: "command", command: "python3 -I /x/permission_probe.py hook --log /tmp/p.log"}]}]' \
    "$T/Advisor.settings.json" > "$T/Foreign.settings.json"
  CR_KEEP="$T/Advisor.settings.json"; cp "$T/Foreign.settings.json" "$T/Advisor.settings.json"
  CK advisor Bash - '{"command":"gh issue view 1"}'; fg="$CKR"
  jq 'del(.hooks)' "$T/Foreign.settings.json" > "$T/Advisor.settings.json"
  ok '[ "$fg" = none ] && grep -q "does not reproduce" "$T/ck.out"' "#323 checker: a foreign guard asking on gh issue view gives no decision ($fg)"
  printf '{"permissions": {"ask": ["Bash(gh issue view*)"]}}\n' > "$T/cc/settings.json"
  CK advisor Bash - '{"command":"gh issue view 1"}'; us="$CKR"; rm -f "$T/cc/settings.json"
  ok '[ "$us" = hard ]' "#323 checker: an ask only in the user profile is hard ($us; $(sed -n 's/^reason: //p' "$T/ck.out"))"
  # R3-1: hooks an enabled plugin brings — team-evidence.sh's inventory decides; unknown is no decision.
  PG="$T/plug"; mkdir -p "$PG/mk/.claude-plugin" "$PG/quiet/.claude-plugin" "$PG/asker/.claude-plugin" "$PG/asker/hooks" "$T/cc/plugins"
  printf '{"plugins": [{"name": "quiet"}, {"name": "asker"}]}\n' > "$PG/mk/.claude-plugin/marketplace.json"
  printf '{"name": "quiet"}\n' > "$PG/quiet/.claude-plugin/plugin.json"; printf '{"name": "asker"}\n' > "$PG/asker/.claude-plugin/plugin.json"
  printf '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "ask.sh"}]}]}}\n' > "$PG/asker/hooks/hooks.json"
  jq -n --arg m "$PG/mk" '{mk: {installLocation: $m}}' > "$T/cc/plugins/known_marketplaces.json"
  jq -n --arg q "$PG/quiet" --arg a "$PG/asker" '{plugins: {"quiet@mk": [{installPath: $q}], "asker@mk": [{installPath: $a}]}}' > "$T/cc/plugins/installed_plugins.json"
  plug() { printf '{"enabledPlugins": {"%s": true}}\n' "$1" > "$T/cc/settings.json"; CK advisor Bash - '{"command":"gh issue view 1"}'; rm -f "$T/cc/settings.json"; }
  plug quiet@mk; pq="$CKR:$(sed -n 's/^reason: //p' "$T/ck.out")"; plug asker@mk; pa="$CKR"; pa_why="$(sed -n 's/^reason: //p' "$T/ck.out")"; plug ghost@mk; pg="$CKR"
  ok '[ "$pa" = none ] && grep -q "plugin hooks not reproduced" <<<"$pa_why"' "#323 checker: a plugin with an asking PreToolUse hook gives no decision ($pa; $pa_why)"
  ok '[ "$pq" = "none:no class matches" ]' "#323 checker: a hook-free plugin leaves the decision unchanged ($pq)"
  ok '[ "$pg" = none ]' "#323 checker: an unresolvable plugin gives no decision ($pg)"
  HE="$(jq -nc --arg f "$WT/README.md" '{file_path: $f, old_string: "starter", new_string: "starter (hash)"}')"
  CK stage Edit - "$HE" --binding '{"session_id":"s","role":"coder"}'
  h1="$(sed -n 's/^hash: //p' "$T/ck.out")"
  CK stage Edit - "$HE" --binding '{"session_id":"t","role":"coder"}'
  h2="$(sed -n 's/^hash: //p' "$T/ck.out")"
  ok '[[ "$h1" =~ ^[0-9a-f]{64}$ ]] && [ "$h1" != "$h2" ]' "#323 checker: the request hash binds the session"
fi

# ---- the switch, the ledger and the Supervisor's transcript ---------------------------------------
jq -n --arg c "$MAIN" '{address: "Supervisor", session_id: "sup-1", cwd: $c}' > "$MAIN/.agents/team/registry/Supervisor.json"
SUPT="$T/cc/projects/$(printf '%s' "$MAIN" | sed 's/[^A-Za-z0-9]/-/g')/sup-1.jsonl"; mkdir -p "$(dirname "$SUPT")"
jq -nc '{type: "user", uuid: "u-start", timestamp: "2026-01-01T00:00:00Z", message: {role: "user", content: "hello"}}' > "$SUPT"
utc() { date -u -r $(( $(date +%s) + ${1:-0} )) +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$(( $(date +%s) + ${1:-0} ))" +%Y-%m-%dT%H:%M:%SZ; }
umsg=0
say_sup() {  # say_sup <text> [<seconds from now>] — the Operator types a whole message in the Supervisor window
  umsg=$((umsg + 1))
  jq -nc --arg u "u-op-$umsg" --arg t "$1" --arg ts "$(utc "${2:-0}")" '{type: "user", uuid: $u, timestamp: $ts, message: {role: "user", content: $t}}' >> "$SUPT"
}
sup_call() {  # sup_call <command> [error] — the Supervisor's own Bash call and its result in its transcript
  umsg=$((umsg + 1))
  jq -nc --arg i "toolu_$umsg" --arg c "$1" --arg ts "$(utc)" '{type: "assistant", uuid: "a-\($i)", timestamp: $ts,
    message: {role: "assistant", content: [{type: "tool_use", id: $i, name: "Bash", input: {command: $c}}]}}' >> "$SUPT"
  jq -nc --arg i "toolu_$umsg" --arg ts "$(utc)" --argjson e "$([ -n "${2:-}" ] && echo true || echo false)" '{type: "user", uuid: "r-\($i)", timestamp: $ts,
    message: {role: "user", content: [{type: "tool_result", tool_use_id: $i, content: "ok", is_error: $e}]}, toolUseResult: {stdout: "ok"}}' >> "$SUPT"
}
CL() { (cd "$MAIN" && env TEAM_SESSION_ROLE=Supervisor bash "$MAIN/.claude/lib/team-clearance.sh" "$@") > "$T/cl.out" 2>&1; CLRC=$?; }
MF="$MAIN/.agents/team/mandate.json"
TM() { (cd "$MAIN" && env TEAM_SESSION_ROLE=Supervisor bash "$MAIN/.claude/lib/team-mandate.sh" "$@") > "$T/tm.out" 2>&1 < /dev/null; TMRC=$?; }
SANS() {  # SANS <id> <verdict> — the Supervisor answers through the script, and the call is in its transcript
  CL answer "$1" "$2"; [ "$CLRC" != 0 ] || sup_call "bash .claude/lib/team-clearance.sh answer $1 $2"
}
LIBRUN() {  # LIBRUN <function> <args…> — a team-clearance.sh helper from the main checkout → $T/lr.out, LRRC
  (cd "$MAIN" && . .claude/lib/team-lib.sh && . .claude/lib/team-lead-lib.sh && . .claude/lib/team-evidence.sh \
    && . .claude/lib/team-clearance.sh && "$@") > "$T/lr.out" 2> "$T/lr.err"; LRRC=$?
}
LV() { python3 -I "$CLEAR" digest --main "$MAIN"; }
shadow_line() {  # shadow_line [host] — one shadow line of the current list version
  LIBRUN clearance_log "$MAIN" shadow Fable "fixture shadow" "" "$(jq -nc --arg v "$(LV)" --arg h "${1:-claude}" '{result: "would-clear", class: "starter-worktree-edit", request_hash: "x", list_version: $v, host: $h}')"
}
seal() { [ -f "$MAIN/.agents/team/clearance.json" ] && shasum -a 256 < "$MAIN/.agents/team/clearance.json" | cut -d' ' -f1; }
mode() { LIBRUN clearance_mode "${2:-claude}" "${1:-$(seal)}" "$MAIN"; cat "$T/lr.out"; }
WHO_ADV="$(jq -nc --arg p "$MAIN" --arg r "$T/Advisor.settings.json" '{ctx: "advisor", project: $p, rules: $r, role: "Fable",
  session_id: "adv-1", team: "", run: "", attempt: "", ticket: "", host: "claude", wait: 120}')"
mkreq() {  # mkreq <tool> <tool_input json> [<who json>] [cwd] → RID (empty when none was filed), RP its payload file
  umsg=$((umsg + 1)); RP="$T/req-$umsg.json"
  jq -n --arg t "$1" --argjson i "$2" --arg c "${4:-$MAIN}" '{tool_name: $t, tool_input: $i, cwd: $c}' > "$RP"
  LIBRUN clearance_open "$MAIN" "$RP" "${3:-$WHO_ADV}"; RID="$(cat "$T/lr.out")"
}
claim() { LIBRUN clearance_claim "$MAIN" "$1" "${2:-$RP}"; CLM="$(cat "$T/lr.out")"; }
# The one clearable request (#382): a stage's edit in its run's own starter worktree.
WHO_ST="$(jq -nc --arg p "$CLONE" --arg r "$RUN" '{ctx: "stage", project: $p, rules: "", role: "coder", session_id: "sid-1",
  team: "beta", run: $r, attempt: 1, ticket: "9", host: "claude", wait: 120}')"
WTQ="$(jq -nc --arg f "$WT/README.md" '{file_path: $f, old_string: "starter", new_string: "starter (ledger)"}')"
mkst() { mkreq Edit "$WTQ" "${1:-$WHO_ST}" "$CLONE"; }
grant_now() {  # grant_now — a fresh typed switch for claude and its grant, the shadow floor met
  say_sup "clearance enforce claude for 2d" 1; CL grant
}

if want switch || want seal || want refusals || want ledger; then
  rm -f "$MAIN"/.agents/touches/*.jsonl
  say_sup "please clearance enforce claude for 2d"; CL grant; g0="$CLRC"
  say_sup "clearance enforce claude for 2d, then stop"; CL grant; g1="$CLRC"; g1o="$(cat "$T/cl.out")"
  ok '[ "$g0" = 7 ] && [ "$g1" = 7 ] && grep -q "no grant" "$T/cl.out" && [ ! -e "$MAIN/.agents/team/clearance.json" ]' \
    "#323 switch: grant needs the whole typed message ($g0/$g1: $g1o)"
  say_sup "clearance enforce claude,codex for 1d"; CL grant
  ok '[ "$CLRC" = 7 ] && grep -q "shadow only (#323)" "$T/cl.out"' "#323 switch: codex refused ($(cat "$T/cl.out"))"
  say_sup "clearance enforce claude for 2d"; CL grant
  ok '[ "$CLRC" = 1 ] && grep -q "no shadow line" "$T/cl.out" && [ ! -e "$MAIN/.agents/team/clearance.json" ]' "#323 switch: grant needs a shadow line ($(cat "$T/cl.out"))"
  shadow_line; CL grant
  ok '[ "$CLRC" = 1 ] && grep -q "predates the first shadow line" "$T/cl.out"' "#323 switch: a message older than the first shadow line refuses ($(cat "$T/cl.out"))"
  grant_now
  ok '[ "$CLRC" = 0 ] && [ "$(file_mode "$MAIN/.agents/team/clearance.json")" = 600 ] && [ "$(mode)" = enforce ]' \
    "#323 switch: a typed switch after a shadow line grants and enforces ($(cat "$T/cl.out"))"
  # R1-7: a policy change needs a new typed message, newer than the new version's first shadow line.
  cp "$MAIN/.claude/hooks/lib/clearance-classes.json" "$T/classes.keep"; printf '\n' >> "$MAIN/.claude/hooks/lib/clearance-classes.json"
  m1="$(mode)"; shadow_line; CL grant; r1="$CLRC"
  grant_now; r2="$CLRC"; m2="$(mode)"
  ok '[ "$m1" = shadow ] && [ "$r1" = 1 ]' "#323 switch: old message cannot re-grant after a policy change ($m1/$r1)"
  ok '[ "$r2" = 0 ] && [ "$m2" = enforce ]' "#323 switch: new message re-grants ($r2/$m2)"
  cp "$T/classes.keep" "$MAIN/.claude/hooks/lib/clearance-classes.json"; shadow_line; grant_now
  say_sup "revoke clearance"; m3="$(mode)"
  ok '[ "$m3" = shadow ]' "#323 switch: revoke clearance stops enforce ($m3)"
  grant_now; m4="$(mode)"; CL pause; m5="$(mode)"
  ok '[ "$m4" = enforce ] && [ "$m5" = shadow ]' "#323 switch: pause stops enforce ($m4/$m5)"
  say_sup "clearance enforce claude for 1h" -7200; CL grant; m6="$(mode)"
  ok '[ "$CLRC" = 7 ] && grep -q "expired" "$T/cl.out" && [ "$m6" = shadow ]' "#323 switch: expired switch is shadow ($(cat "$T/cl.out"))"
  grant_now; s0="$(seal)"
  ok '[ "$(mode off)" = shadow ] && [ "$(mode 0000)" = shadow ] && [ "$(mode "$s0")" = enforce ] && [ "$(mode "$s0" codex)" = shadow ]' \
    "#323 seal: switch after launch stays shadow (seal off or another record → shadow)"
fi

if want refusals; then
  mkst; R1="$RID"
  SANS "$R1" allow; claim "$R1"; c1="$CLM"; claim "$R1"; c2="$CLM:$LRRC"
  ok '[[ "$R1" =~ ^c-[0-9]+-[0-9a-f]{16}$ ]] && [ "$c1" = allow ]' "#323 refusals: a transcript-evidenced answer is claimed ($R1 → $c1)"
  ok '[ "$c2" = ":1" ]' "#323 refusals: replayed clearance ($c2)"
  cp "$MAIN/.agents/team/clearance/used/$R1.json" "$T/ans.keep"; rm -f "$MAIN/.agents/team/clearance/answers/$R1.json"
  cp "$T/ans.keep" "$MAIN/.agents/team/clearance/answers/$R1.json"; claim "$R1"; CL answer "$R1" allow
  ok '[ -z "$CLM" ] && [ "$CLRC" = 1 ]' "#323 refusals: an answer restored after a claim is refused ($(cat "$T/cl.out"))"
  W1="$(jq -c '.wait = 1' <<<"$WHO_ST")"; mkst "$W1"; sleep 2; SANS "$RID" allow
  e1="$CLRC"
  ok '[ "$e1" = 1 ] && grep -q "expired" "$T/cl.out"' "#323 refusals: expired clearance ($(cat "$T/cl.out"))"
  mkst; R3="$RID"
  jq -n --arg id "$R3" --arg h "$(j "$MAIN/.agents/team/clearance/requests/$R3.json" .request_hash)" --arg s "$(j "$MAIN/.agents/team/clearance.json" .id)" \
    --arg lv "$(LV)" '{id: $id, request_hash: $h, verdict: "allow", list_version: $lv, switch_id: $s, answered_at: "x", session_id: "sup-1"}' \
    > "$MAIN/.agents/team/clearance/answers/$R3.json"
  claim "$R3"
  ok '[ -z "$CLM" ]' "#323 refusals: forged clearance (no transcript)"
  mkst; R4="$RID"; SANS "$R4" allow; a4="$CLRC"
  jq '.request_hash = "0000"' "$MAIN/.agents/team/clearance/answers/$R4.json" > "$T/a4" && cat "$T/a4" > "$MAIN/.agents/team/clearance/answers/$R4.json"
  claim "$R4"
  ok '[ "$a4" = 0 ] && [ -z "$CLM" ]' "#323 refusals: forged clearance (wrong hash)"
  mkst; R5="$RID"; mkst; R5b="$RID"
  sup_call "bash .claude/lib/team-clearance.sh answer $R5b allow"
  jq -n --arg id "$R5" --arg h "$(j "$MAIN/.agents/team/clearance/requests/$R5.json" .request_hash)" --arg s "$(j "$MAIN/.agents/team/clearance.json" .id)" \
    --arg lv "$(LV)" '{id: $id, request_hash: $h, verdict: "allow", list_version: $lv, switch_id: $s, answered_at: "x", session_id: "sup-1"}' \
    > "$MAIN/.agents/team/clearance/answers/$R5.json"
  claim "$R5"; f5="$CLM"
  CL answer "c-999-$(printf '%016d' 0)" allow; f5b="$CLRC"
  ok '[ -z "$f5" ] && [ "$f5b" = 1 ]' "#323 refusals: forged clearance (wrong id) — the evidence names another request; an id with no request is refused"
  mkst; R6="$RID"; RQ="$MAIN/.agents/team/clearance/requests/$R6.json"
  jq --arg f "$WT/.claude/settings.json" '.payload.tool_input.file_path = $f' "$RQ" > "$T/r6" && cat "$T/r6" > "$RQ"; CL answer "$R6" allow
  ok '[ "$CLRC" = 1 ] && grep -q "re-derives to hard" "$T/cl.out" && [ ! -e "$MAIN/.agents/team/clearance/answers/$R6.json" ]' "#323 refusals: hard class ($(cat "$T/cl.out"))"
  revoked() {  # revoked <label> <change cmd> <restore cmd>
    mkst; local r="$RID"; SANS "$r" allow; local a="$CLRC"; eval "$2"; claim "$r"; local got="$CLM"; eval "$3"
    ok '[ -n "$r" ] && [ "$a" = 0 ] && [ -z "$got" ]' "#323 refusals: revoked list ($1)"
  }
  revoked "typed revoke" 'say_sup "revoke clearance"' 'grant_now'
  revoked "paused switch" 'CL pause' 'grant_now'
  for f in hooks/lib/clearance-classes.json lib/team_prompt_check.py team/baseline-ask.json lib/team_prompt_settings.py; do cp "$MAIN/.claude/$f" "$T/keep.$(basename "$f")"; done
  revoked "class file changed" 'printf "\n" >> "$MAIN/.claude/hooks/lib/clearance-classes.json"' 'cp "$T/keep.clearance-classes.json" "$MAIN/.claude/hooks/lib/clearance-classes.json"'
  revoked "trusted code changed" 'printf "\n# x\n" >> "$MAIN/.claude/lib/team_prompt_check.py"' 'cp "$T/keep.team_prompt_check.py" "$MAIN/.claude/lib/team_prompt_check.py"'
  revoked "baseline changed" 'jq ". + [\"Bash(x*)\"]" "$T/keep.baseline-ask.json" > "$MAIN/.claude/team/baseline-ask.json"' 'cp "$T/keep.baseline-ask.json" "$MAIN/.claude/team/baseline-ask.json"'
  revoked "helper changed" 'printf "\n# x\n" >> "$MAIN/.claude/lib/team_prompt_settings.py"' 'cp "$T/keep.team_prompt_settings.py" "$MAIN/.claude/lib/team_prompt_settings.py"'
  mkst; R7="$RID"; SANS "$R7" allow; a7="$CLRC"; cp "$WT/README.md" "$T/body.keep"; printf 'starter, changed since\n' > "$WT/README.md"; claim "$R7"
  p7="$CLM"; cp "$T/body.keep" "$WT/README.md"
  ok '[ -n "$R7" ] && [ "$a7" = 0 ] && [ -z "$p7" ]' "#323 refusals: pin changed after answer"
  mkst; R8="$RID"; (cd "$MAIN" && env -u TEAM_SESSION_ROLE bash "$MAIN/.claude/lib/team-clearance.sh" answer "$R8" allow) > "$T/cl.out" 2>&1; a8=$?
  ok '[ "$a8" = 1 ] && [ ! -e "$MAIN/.agents/team/clearance/answers/$R8.json" ]' "#323 refusals: only the Supervisor answers"
  mkreq Edit "$(jq -nc --arg f "$WT/.claude/settings.json" '{file_path: $f, old_string: "{", new_string: "{ "}')" "$WHO_ST" "$CLONE"
  ok '[ -z "$RID" ]' "#323 refusals: a hard payload files no request"
  mkreq Bash '{"command":"gh issue comment 5 --body x"}'
  ok '[ -z "$RID" ]' "#323 refusals: a command the guard passes files no request (#382: no egress class)"
fi

if want ledger; then
  mkreq Edit "$(jq -nc --arg f "$WT/README.md" '{file_path: $f, old_string: "starter", new_string: "starter, edited by the stage"}')" "$WHO_ST" "$CLONE"
  R9="$RID"; CL pending
  ok '[ -n "$R9" ] && grep -qF "$R9 — class starter-worktree-edit" "$T/cl.out" && grep -q "starter, edited by the stage" "$T/cl.out" && grep -q "answer $R9 allow|deny|unsure" "$T/cl.out"' \
    "#323 ledger: pending renders the edit and the full id ($(head -c 300 "$T/cl.out"))"
  ok 'grep -q "pin: .*README.md" "$T/cl.out"' "#323 ledger: pending renders the edited file's pin"
  ok '[ "$(file_mode "$MAIN/.agents/team/clearance/requests")" = 700 ]' "#323 ledger: the state dir is private"
fi

# ---- carrier A: the role-profile hook ---------------------------------------------------------------
PROFD="$MAIN/.agents/team/watch/profiles"; mkdir -p "$PROFD"
cp "$T/Advisor.settings.json" "$PROFD/Fable.settings.json"; cp "$T/Supervisor.settings.json" "$PROFD/Supervisor.settings.json"
RDF="$(python3 -I "$CLEAR" rules-digest --project "$MAIN" --rules "$PROFD/Fable.settings.json")"
RDS="$(python3 -I "$CLEAR" rules-digest --project "$MAIN" --rules "$PROFD/Supervisor.settings.json")"
hp() {  # hp <event> <tool> <tool_input json> → $T/hp.json, a hook payload of session adv-1 in the main checkout
  jq -n --arg e "$1" --arg t "$2" --argjson i "$3" --arg c "$MAIN" '{session_id: "adv-1", hook_event_name: $e, cwd: $c,
    tool_name: $t, tool_input: $i}' > "$T/hp.json"
}
HK() {  # HK <name> [env…] — the hook on $T/hp.json → $T/<name>.out, HRC, HOUT (the decision behavior or the PreToolUse decision)
  local nm="$1"; shift
  (cd "$MAIN" && env CLAUDE_PROJECT_DIR="$MAIN" TEAM_SESSION_ROLE="${HROLE:-Fable}" TEAM_CLEARANCE_SEAL="${HSEAL:-off}" \
    TEAM_CLEARANCE_RULES="${HRULES:-$RDF}" "$@" \
    bash "$MAIN/.claude/hooks/team-clearance-hook.sh" < "$T/hp.json" > "$T/$nm.out" 2> "$T/$nm.err"); HRC=$?
  HOUT="$(jq -r '.hookSpecificOutput.decision.behavior // .hookSpecificOutput.permissionDecision // empty' "$T/$nm.out" 2>/dev/null)"
}
shadows() { cat "$MAIN"/.agents/touches/*.jsonl 2>/dev/null | jq -s 'map(select(.kind == "shadow")) | length'; }
lastshadow() { cat "$MAIN"/.agents/touches/*.jsonl 2>/dev/null | jq -rs 'map(select(.kind == "shadow")) | last | .clearance.result'; }
suploop() {  # the Supervisor: answers each new request with the verdict in $T/sup-verdict, through its own call
  local f id v
  while :; do
    for f in "$MAIN"/.agents/team/clearance/requests/c-*.json; do
      [ -f "$f" ] || continue
      id="$(basename "$f" .json)"; [ ! -e "$T/seen.$id" ] || continue
      v="$(cat "$T/sup-verdict" 2>/dev/null)"; [ -n "$v" ] && [ "$v" != none ] || continue
      touch "$T/seen.$id"
      (cd "$MAIN" && env TEAM_SESSION_ROLE=Supervisor bash "$MAIN/.claude/lib/team-clearance.sh" answer "$id" "$v") > "$T/loop.out" 2>&1 || continue
      jq -nc --arg i "toolu_loop_$id" --arg c "bash .claude/lib/team-clearance.sh answer $id $v" --arg ts "$(utc)" '{type: "assistant",
        uuid: "a-\($i)", timestamp: $ts, message: {role: "assistant", content: [{type: "tool_use", id: $i, name: "Bash", input: {command: $c}}]}}' >> "$SUPT"
      jq -nc --arg i "toolu_loop_$id" --arg ts "$(utc)" '{type: "user", uuid: "r-\($i)", timestamp: $ts,
        message: {role: "user", content: [{type: "tool_result", tool_use_id: $i, content: "ok"}]}}' >> "$SUPT"
    done
    sleep 0.5
  done
}
GH5='{"command":"gh issue comment 5 --body x"}'

if want shadow; then
  CL pause; rm -f "$MAIN"/.agents/touches/*.jsonl
  for c in 'read|{"command":"gh issue view 1"}|none' 'hard|{"command":"gh pr merge 3"}|hard' \
           "own-write|$GH5|none" 'none|{"command":"rm x"}|none'; do
    hp PermissionRequest Bash "$(cut -d'|' -f2 <<<"$c")"; s0="$(shadows)"; HK sh
    ok '[ "$HRC" = 0 ] && [ ! -s "$T/sh.out" ] && [ "$(shadows)" = $((s0 + 1)) ] && [ "$(lastshadow)" = "$(cut -d"|" -f3 <<<"$c")" ]' \
      "#323 shadow: no output for every result — $(cut -d'|' -f1 <<<"$c") logs $(lastshadow)"
  done
  ok '[ "$(shadows)" = 4 ]' "#323 shadow: one shadow line per call"
  shadow_line; grant_now; hp PermissionRequest Bash '{"command":"gh pr merge 3"}'; HK sx TEAM_CLEARANCE_HOST=codex HSEAL="$(seal)"
  HSEAL="$(seal)" HK sx2 TEAM_CLEARANCE_HOST=codex
  ok '[ "$(mode)" = enforce ] && [ ! -s "$T/sx2.out" ] && [ "$(lastshadow)" = hard ] && cat "$MAIN"/.agents/touches/*.jsonl | jq -se "map(select(.kind == \"shadow\")) | last | .clearance.host == \"codex\"" >/dev/null' \
    "#323 shadow: codex is always shadow (a verified switch and its seal)"
  hp PermissionRequest Bash "$GH5"; HRULES=0000 HSEAL="$(seal)" HK sr
  ok '[ ! -s "$T/sr.out" ]' "#323 shadow: a launch rule digest that differs never allows"
fi
reqs() { ls "$MAIN/.agents/team/clearance/requests" 2>/dev/null | grep -c '^c-' || true; }
WTE="$(jq -nc --arg f "$WT/README.md" '{file_path: $f, old_string: "starter", new_string: "starter (stage)"}')"

if want enforce; then
  rm -f "$MAIN"/.agents/touches/*.jsonl; shadow_line; grant_now; S="$(seal)"; touch "$MAIN/.sup-alive"
  hp PermissionRequest Bash '{"command":"gh issue view 1"}'; HSEAL="$S" HK e1
  ok '[ ! -s "$T/e1.out" ]' "#323 enforce: a command the guard passes gives no output (#382: no mechanical pass)"
  hp PermissionRequest Bash '{"command":"gh pr merge 3"}'; HSEAL="$S" HK e2
  ok '[ ! -s "$T/e2.out" ]' "#323 enforce: hard gives no output"
  hp PermissionRequest Bash '{"command":"rm x"}'; HSEAL="$S" HK e3
  ok '[ ! -s "$T/e3.out" ]' "#323 enforce: none gives no output"
  ok '! grep -l "updatedInput\|updatedPermissions" "$T"/e*.out >/dev/null 2>&1 && ! grep -q "updatedInput\|updatedPermissions" "$MAIN/.claude/hooks/team-clearance-hook.sh"' \
    "#323 enforce: never updatedInput"
  # #387: no class applies outside a stage, so the checker gives a role session hard or none and
  # carrier A stays silent — no allow, no request, no ring. Silence alone proves nothing (a missing
  # profile or a changed digest is silent too): the checker's own result and reason are pinned.
  nums() { local x; for x in "$@"; do case "$x" in ''|*[!0-9]*) return 1 ;; esac; done; }
  rings() { wc -l < "$RINGS" | tr -d ' '; }
  TLP="$CLONE/.agents/team/teamlead.settings.json"; [ ! -f "$TLP" ] || cp "$TLP" "$T/tlp.keep"
  cp "$T/Advisor.settings.json" "$TLP"; RDT="$(python3 -I "$CLEAR" rules-digest --project "$CLONE" --rules "$TLP" --main "$MAIN")"
  # <name>|<role env>|<project>|<launch digest>|<profile>|<ctx>|<result>|<reason, a fixed-string match>
  for rc in "Supervisor|Supervisor|$MAIN|$RDS|$PROFD/Supervisor.settings.json|supervisor|none|reason: no class matches" \
            "Advisor|Fable|$MAIN|$RDF|$PROFD/Fable.settings.json|advisor|none|reason: no class matches" \
            "TeamLead|TeamLead|$CLONE|$RDT|$TLP|teamlead|hard|reason: refuse (outside clone): $WT/README.md — Operator"; do
    IFS='|' read -r rn hr hpj hrl hrf hcx xres xwhy <<<"$rc"
    hp PermissionRequest Edit "$WTE"; jq --arg c "$hpj" '.cwd = $c' "$T/hp.json" > "$T/hp2.json" && mv "$T/hp2.json" "$T/hp.json"
    s0="$(shadows)"; r0="$(reqs)"; g0="$(rings)"
    HROLE="$hr" HRULES="$hrl" HSEAL="$S" HK a387 CLAUDE_PROJECT_DIR="$hpj"
    s1="$(shadows)"; r1="$(reqs)"; g1="$(rings)"
    ok 'nums "$s0" "$s1" "$r0" "$r1" "$g0" "$g1" && [ "$HRC" = 0 ] && [ ! -s "$T/a387.out" ] && [ "$s0" = "$s1" ] && [ "$r0" = "$r1" ] && [ "$g0" = "$g1" ]' \
      "#387 carrier A enforce: a stage-clearable edit gives no output, no request, no ring ($rn; shadows $s0/$s1, reqs $r0/$r1, rings $g0/$g1)"
    jq -c '{tool_name, tool_input, cwd}' "$T/hp.json" > "$T/a387-in.json"
    (cd "$hpj" && env -u TEAM_RUN_TEAM TEAM_SESSION_ROLE="$hr" CLAUDE_PROJECT_DIR="$hpj" python3 -I "$CLEAR" classify \
      --input-json "$T/a387-in.json" --project "$hpj" --ctx "$hcx" --main "$MAIN" --rules "$hrf" --launch-rules "$hrl") \
      > "$T/a387-ck.out" 2>&1; ack=$?
    ok '[ "$ack" = 0 ] && grep -qx "result: $xres" "$T/a387-ck.out" && grep -qxF "$xwhy" "$T/a387-ck.out"' \
      "#387 carrier A enforce: the checker sorts that edit $xres with its reason ($rn; $(tr '\n' ' ' < "$T/a387-ck.out" | head -c 200))"
  done
  if [ -f "$T/tlp.keep" ]; then mv "$T/tlp.keep" "$TLP"; else rm -f "$TLP"; fi
  CL pause; s0="$(shadows)"; hp PermissionRequest Edit "$WTE"; HROLE=Supervisor HRULES="$RDS" HK a387s
  ok '[ "$HRC" = 0 ] && [ ! -s "$T/a387s.out" ] && [ "$(shadows)" = $((s0 + 1)) ] && case "$(lastshadow)" in hard|none) true ;; *) false ;; esac' \
    "#387 carrier A shadow: one hard-or-none line, never own ($(lastshadow))"
  ok '! grep -q "behavior: \"allow\"\|behavior\":\"allow" "$MAIN/.claude/hooks/team-clearance-hook.sh"' "#387 carrier A holds no allow"
fi

if want write-guard; then
  wg() {  # wg <name> <tool> <path> → HOUT
    hp PreToolUse "$2" "$(jq -nc --arg f "$3" '{file_path: $f, content: "x", old_string: "a", new_string: "b"}')"; HK "$1"
  }
  wg w1 Edit "$MAIN/.claude/settings.json"
  ok '[ "$HOUT" = ask ]' "#323 write guard: settings edit asks"
  wg w2 Edit "$MAIN/.claude/lib/team_prompt_check.py"
  ok '[ "$HOUT" = ask ] && grep -q "trusted clearance code" "$T/w2.out"' "#323 write guard: trusted code edit asks"
  wg w3 Write "$MAIN/.agents/team/clearance/answers/c-1-0000000000000000.json"
  wg w3b Write "$MAIN/.agents/team/clearance.json"; h3b="$HOUT"
  ok '[ "$h3b" = deny ] && jq -e ".hookSpecificOutput.permissionDecision == \"deny\"" "$T/w3.out" >/dev/null' "#323 write guard: clearance ledger denied"
  wg w4 Edit "$MAIN/.claude/hooks/guard-push.sh"
  ok '[ "$HOUT" = ask ]' "#323 write guard: other hook edit asks"
  wg w5 Write "$MAIN/.claude/hooks/new-hook.sh"
  ok '[ "$HOUT" = ask ]' "#323 write guard: new hook asks"
  wg w6 Write "$MAIN/.codex/hooks.json"; h6="$HOUT"; wg w7 Edit "$MAIN/.claude/team/sessions/Advisor.settings.json"; h7="$HOUT"
  ok '[ "$h6" = ask ] && [ "$h7" = ask ]' "#323 write guard: .codex/hooks.json and a role profile ask"
  wg w8 Write "$MAIN/docs/notes.md"
  ok '[ "$HRC" = 0 ] && [ ! -s "$T/w8.out" ]' "#323 write guard: an ordinary file passes through"
  hp PreToolUse Edit '{"old_string": "a"}'; HK w9
  ok '[ "$HRC" = 2 ]' "#323 write guard: no file path fails closed"
fi

# ---- carrier B: the stage hook (a lead run of team beta in the fixture clone) -----------------------
TD="$CLONE/.agents/team"; RD="$TD/runs/$RUN"; AD="$RD/asks"; DDIR="$RD/decisions"
LT="$T/cc/projects/$(printf '%s' "$CLONE" | sed 's/[^A-Za-z0-9]/-/g')/lid-1.jsonl"; mkdir -p "$(dirname "$LT")"; : > "$LT"
sp() {  # sp <tool> <tool_input json> → $T/sp.json, a stage PermissionRequest of session sid-1 in the clone
  jq -n --arg t "$1" --argjson i "$2" --arg c "$CLONE" '{session_id: "sid-1", hook_event_name: "PermissionRequest", cwd: $c,
    tool_name: $t, tool_input: $i}' > "$T/sp.json"
}
SH() {  # SH <name> [env…] — the stage hook on $T/sp.json → $T/<name>.out, SHRC, SHOUT
  local nm="$1"; shift
  (cd "$CLONE" && env CLAUDE_PROJECT_DIR="$CLONE" TEAM_ASK_TIMEOUT="${STO:-24}" TEAM_CLEARANCE_SEAL="${SSEAL:-off}" \
    TEAM_CLEARANCE_POLL=1 "$@" bash "$MAIN/.claude/hooks/team-ask-hook.sh" < "$T/sp.json" > "$T/$nm.out" 2> "$T/$nm.err"); SHRC=$?
  SHOUT="$(jq -r '.hookSpecificOutput.decision.behavior // .hookSpecificOutput.permissionDecision // empty' "$T/$nm.out" 2>/dev/null)"
}
TL() { (cd "$CLONE" && env TEAM_SESSION_ROLE=TeamLead TEAM_RUN_TEAM=beta bash "$MAIN/.claude/lib/team-lead.sh" "$@") > "$T/tl.out" 2>&1; TLRC=$?; }
L() { (cd "$CLONE" && env TEAM_SESSION_ROLE=TeamLead TEAM_RUN_TEAM=beta bash "$MAIN/.claude/lib/team-answer.sh" beta "$@") > "$T/l.out" 2>&1; LRC=$?; }
did() { sed -n 's/^\[\(d-[0-9]*\)\].*/\1/p' "$T/tl.out" | head -n 1; }
say_op() { jq -nc --arg u "$1" --arg t "$2" --arg ts "$(utc)" '{type: "user", uuid: $u, timestamp: $ts, origin: {kind: "human"}, promptSource: "typed", message: {role: "user", content: $t}}' >> "$LT"; }
lead_snap() {  # #620: the lead's launch snapshot in beta's anchor — a typed-window answer needs a clean one
  local a="$MAIN/.agents/team/anchors/beta.json" h
  h="$( . "$MAIN/.claude/lib/team-lib.sh"; . "$MAIN/.claude/lib/team-evidence.sh"; team_evidence_ask_hooks "$MAIN" "$CLONE" "$T/cc")"
  jq --arg r "$RUN" --arg c "$T/cc" --argjson o "$( . "$MAIN/.claude/lib/team-evidence.sh"; team_evidence_snapshot "$h")" \
    '.lead_ask_hooks["lid-1"] = ($o + {run: $r, config_dir: $c})' "$a" > "$T/anc" && mv "$T/anc" "$a"
}
asks() { ls "$AD" 2>/dev/null | grep -c '^a-[0-9]*\.json$' || true; }
STAGE_ON() { rm -f "$MAIN"/.agents/touches/*.jsonl; shadow_line; grant_now; SSEAL="$(seal)"; touch "$MAIN/.sup-alive"; }

if want stage; then
  STAGE_ON; echo allow > "$T/sup-verdict"; rm -f "$T"/seen.*; suploop & SUPLOOP=$!
  : > "$RINGS"; a0="$(asks)"; sp Edit "$WTE"; STO=90 SH s1   # a 37 s clearance window: room under load
  ok '[ "$SHOUT" = allow ] && grep -q "clearance c-[0-9]*-[0-9a-f]* — authority supervisor (cleared)" "$RD/answers.md" && [ "$(asks)" = "$a0" ] && ! ls "$DDIR"/d-*.md >/dev/null 2>&1' \
    "#323 stage: enforce allow is supervisor (cleared) ($(cat "$T/s1.out" "$T/s1.err" | head -c 300))"
  ok 'ls "$MAIN"/.agents/team/inbox/Supervisor/new/*-beta-clearance.md >/dev/null 2>&1 && grep -q "^Supervisor inbox: clearance beta" "$RINGS"' \
    "#323 stage: doorbell reaches the Supervisor inbox (from the clone cwd)"
  echo deny > "$T/sup-verdict"; n0="$(grep -c 'authority supervisor (cleared)' "$RD/answers.md")"
  sp Edit "$(jq -nc --arg f "$WT/README.md" '{file_path: $f, old_string: "starter", new_string: "starter (denied)"}')"; STO=90 SH s1d
  ok '[ "$SHOUT" = deny ] && grep -q "Supervisor denied" "$T/s1d.out" && [ "$(grep -c "authority supervisor (cleared)" "$RD/answers.md")" = "$n0" ]' \
    "#323 stage: a Supervisor deny writes no cleared answers.md line ($(cat "$T/s1d.out" | head -c 200))"
  echo none > "$T/sup-verdict"; a0="$(asks)"
  sp Edit "$(jq -nc --arg f "$WT/README.md" '{file_path: $f, old_string: "starter", new_string: "starter (unanswered)"}')"; SH s2
  ok '[ "$SHOUT" = deny ] && [ "$(asks)" = $((a0 + 1)) ] && jq -e ".tier == \"operator\"" "$AD/a-$((a0 + 1)).json" >/dev/null && grep -q "No Operator answer" "$T/s2.out"' \
    "#323 stage: no answer keeps the existing path (ask filed, tier operator)"
  kill "$SUPLOOP" 2>/dev/null; wait "$SUPLOOP" 2>/dev/null; SUPLOOP=""
  rm -f "$MAIN/.sup-alive"; r0="$(reqs)"; a0="$(asks)"
  sp Edit "$(jq -nc --arg f "$WT/README.md" '{file_path: $f, old_string: "starter", new_string: "starter (no supervisor)"}')"; SH s2b
  ok '[ "$(reqs)" = "$r0" ] && [ "$(asks)" = $((a0 + 1)) ]' \
    "#323 stage: no live Supervisor files no clearance request (reqs ${r0} to $(reqs), asks ${a0} to $(asks))"
  touch "$MAIN/.sup-alive"
  WTE3="$(jq -nc --arg f "$WT/README.md" '{file_path: $f, old_string: "starter", new_string: "starter (shadow)"}')"
  CL pause; s0="$(shadows)"; r0="$(reqs)"; a0="$(asks)"; sp Edit "$WTE3"; SH s3
  ok '[ "$(shadows)" = $((s0 + 1)) ] && [ "$(lastshadow)" = would-clear ] && [ "$(asks)" = $((a0 + 1)) ] && [ "$(reqs)" = "$r0" ]' \
    "#323 stage: shadow logs and keeps the existing path (shadows ${s0} to $(shadows) $(lastshadow), asks ${a0} to $(asks), reqs ${r0} to $(reqs))"
  # A retry of the same request with an Operator deny waiting: the waiting answer is delivered.
  A="a-$(asks)"; TL decision open beta --ask "$A" --options "allow|deny"; DA="$(did)"
  lead_snap; say_op "u-deny-$DA" "$DA deny: not now"; TL decision answer beta "$DA" --text "$DA deny: not now" --tuning none --why w
  L "$A" --deny "not now" --authority operator --decision "$DDIR/$DA.md" --why w
  grant_now; SSEAL="$(seal)"; echo allow > "$T/sup-verdict"; suploop & SUPLOOP=$!; r0="$(reqs)"; sp Edit "$WTE3"; SH s4
  ok '[ "$SHOUT" = deny ] && grep -q "not now" "$T/s4.out" && [ "$(reqs)" = "$r0" ]' \
    "#323 stage: waiting Operator deny wins over clearance ($(cat "$T/s4.out" "$T/l.out" | head -c 300))"
  kill "$SUPLOOP" 2>/dev/null; wait "$SUPLOOP" 2>/dev/null; SUPLOOP=""
  echo none > "$T/sup-verdict"; sp Edit "$(jq -nc --arg f "$WT/README.md" '{file_path: $f, old_string: "starter", new_string: "starter (cancel)"}')"
  ( sleep 5; touch "$TD/cancel" ) & STO=60 SH s5; rm -f "$TD/cancel"
  ok '[ "$SHOUT" = deny ] && grep -q "the team was stopped" "$T/s5.out"' "#323 stage: cancel during clearance wait stops ($(cat "$T/s5.out"))"
  jq -n --arg f "$MAIN/.agents/team/clearance/answers/c-1-0000000000000000.json" --arg c "$CLONE" '{session_id: "sid-1",
    hook_event_name: "PreToolUse", cwd: $c, tool_name: "Write", tool_input: {file_path: $f, content: "{}"}}' > "$T/sp.json"; SH s6
  ok '[ "$SHOUT" = deny ] && grep -q "clearance ledger" "$T/s6.out"' "#323 write guard: stage clearance ledger denied"
  jq '.tool_name = "MultiEdit" | .tool_input = {file_path: "'"$MAIN"'/.agents/team/clearance.json", edits: []}' "$T/sp.json" > "$T/sp2.json" && mv "$T/sp2.json" "$T/sp.json"; SH s7
  ok '[ "$SHOUT" = deny ]' "#323 write guard: a stage MultiEdit of the switch record is denied"
fi

# #421: the standing switch (`delegate standing …,clearance`) — re-verified on the live list version,
# never from the touch log; pause keeps a standing record and grant resumes it. Here, not beside the
# switch section, because the cleared case drives carrier B (sp, SH, suploop above).
if want standing; then
  rm -f "$MAIN"/.agents/touches/*.jsonl; shadow_line; touch "$MAIN/.sup-alive"
  CJ="$MAIN/.agents/team/clearance.json"; CLS="$MAIN/.claude/hooks/lib/clearance-classes.json"
  cp "$CLS" "$T/std.keep"
  say_sup "delegate standing clearance" 1; CL grant
  ok '[ "$CLRC" = 0 ] && [ "$(j "$CJ" .standing)" = true ] && [ "$(j "$CJ" .expires_at)" = null ] && [ "$(mode)" = enforce ]' \
    "#421 standing clearance: delegate standing with clearance enforces ($(cat "$T/cl.out"))"
  mkst; RID1="$RID"; s0="$(seal)"; lv0="$(LV)"
  printf '\n' >> "$CLS"; lv1="$(LV)"; m2="$(mode "$s0")"; CL show
  ok '[ -n "$lv1" ] && [ "$lv0" != "$lv1" ] && [ "$m2" = enforce ] && grep -q "list $lv1" "$T/cl.out"' \
    "#421 standing clearance: a trusted-code change keeps enforce under the new list version without a new grant ($m2; $(cat "$T/cl.out"))"
  CL answer "$RID1" allow
  ok '[ -n "$RID1" ] && [ "$CLRC" = 1 ] && grep -q "another switch or list version" "$T/cl.out"' \
    "#421 standing clearance: a request filed under the old list version is refused after the change ($RID1: $(cat "$T/cl.out"))"
  jq '.trusted_code -= [".claude/lib/team_transcript.py"]' "$T/std.keep" > "$CLS"; m4="$(mode "$s0")"
  ok '[ "$m4" = shadow ]' "#421 standing clearance: a module missing from trusted_code gives shadow ($m4)"
  jq -nc --arg v "$lv0" --arg at "$(utc)" '{at: $at, kind: "shadow", who: "Fable", what: "hand-written", clearance: {result: "would-clear", host: "claude", list_version: $v}}' \
    >> "$MAIN/.agents/touches/$(date -u +%Y-%m).jsonl"
  m5a="$(mode "$s0")"; cp "$T/std.keep" "$CLS"; CL pause; shadow_line; m5b="$(mode)"
  ok '[ "$m5a" = shadow ] && [ "$m5b" = shadow ]' "#421 standing clearance: a hand-written touch-log row never turns shadow into enforce ($m5a/$m5b)"
  say_sup "delegate standing no-rule,clearance" 1; CL grant; c6="$CLRC"; TM grant; t6="$TMRC"
  say_sup "revoke mandate" 1; m6a="$(mode)"; TM covers no-rule beta "$RUN"; r6a="$TMRC"
  say_sup "delegate standing no-rule,clearance" 2; CL grant; TM grant
  say_sup "revoke clearance" 2; m6b="$(mode)"; TM covers no-rule beta "$RUN"; r6b="$TMRC"
  ok '[ "$c6" = 0 ] && [ "$t6" = 0 ] && [ "$m6a" = enforce ] && [ "$r6a" = 1 ] && [ "$m6b" = shadow ] && [ "$r6b" = 0 ]' \
    "#421 standing clearance: revoke mandate and revoke clearance end only their own part ($c6/$t6 $m6a/$r6a $m6b/$r6b)"
  grant_now; say_sup "delegate standing no-rule" 2; m7="$(mode)"
  ok '[ "$m7" = enforce ]' "#421 standing clearance: a standing mandate grant leaves an earlier clearance switch in force ($m7)"
  say_sup "delegate standing no-rule,clearance" 2; CL grant; TM grant; say_sup "revoke delegation" 2
  m8="$(mode)"; TM covers no-rule beta "$RUN"; r8="$TMRC"; CL show
  ok '[ "$m8" = shadow ] && [ "$r8" = 1 ] && head -n 1 "$T/cl.out" | grep -q "^clearance: shadow"' \
    "#421 standing clearance: revoke delegation ends both switches ($m8/$r8; $(cat "$T/cl.out"))"
  say_sup "delegate standing clearance" 2; CL grant; g9="$CLRC"; s9="$(seal)"; printf '\n' >> "$CLS"
  CL pause; m9a="$(mode)"; p9="$(j "$CJ" .paused)"; CL grant; r9="$CLRC"; m9b="$(mode "$(seal)")"; m9c="$(mode "$s9")"; cp "$T/std.keep" "$CLS"
  ok '[ "$g9" = 0 ] && [ "$m9a" = shadow ] && [ "$p9" = true ] && [ "$r9" = 0 ] && [ "$m9b" = enforce ] && [ "$m9c" = shadow ]' \
    "#421 standing clearance: pause and grant resume the standing record after a re-verification ($g9 $m9a $p9 $r9 $m9b $m9c; $(cat "$T/cl.out"))"
  rm -f "$MAIN"/.agents/touches/*.jsonl; shadow_line; say_sup "delegate standing clearance" 2; CL grant; SID10="$(j "$CJ" .id)"
  SSEAL="$(seal)"; echo allow > "$T/sup-verdict"; rm -f "$T"/seen.*; suploop & SUPLOOP=$!
  sp Edit "$(jq -nc --arg f "$WT/README.md" '{file_path: $f, old_string: "starter", new_string: "starter (standing)"}')"; STO=90 SH s421
  kill "$SUPLOOP" 2>/dev/null; wait "$SUPLOOP" 2>/dev/null; SUPLOOP=""
  CID="$(cat "$MAIN"/.agents/touches/*.jsonl 2>/dev/null | jq -r 'select(.kind == "cleared" and .clearance.authority == "supervisor (cleared)") | .clearance.id' | tail -n 1)"
  ok '[ "$SHOUT" = allow ] && [[ "$SID10" == s-* ]] && [ -n "$CID" ] && [ "$(j "$MAIN/.agents/team/clearance/requests/$CID.json" .switch_id)" = "$SID10" ]' \
    "#421 standing clearance: a cleared request writes the cleared line with authority supervisor (cleared) ($SID10 / $CID; $(cat "$T/s421.out" | head -c 200))"
  say_sup "revoke delegation" 2; rm -f "$MF"; CL pause
fi

# #437: the /delegate line — team-delegate.sh grant records both parts; no Operator grant here and
# no shadow floor; a team-scoped switch enforces for its teams only.
if want delegate; then
  DG() { (cd "$MAIN" && env TEAM_SESSION_ROLE=Supervisor bash "$MAIN/.claude/lib/team-delegate.sh" "$@") > "$T/dg.out" 2>&1 < /dev/null; DGRC=$?; }
  CJ="$MAIN/.agents/team/clearance.json"; BANC="$MAIN/.agents/team/anchors/beta.json"
  rm -f "$MAIN"/.agents/touches/*.jsonl "$CJ"; touch "$MAIN/.sup-alive"
  say_sup "delegate both standing team all" 1; DG grant; g1="$DGRC"; CL show; m1="$(mode)"
  ok '[ "$g1" = 0 ] && grep -q "^clearance: enforcing" "$T/cl.out" && [ "$m1" = enforce ] && [ "$(shadows)" = 0 ] && [ "$(j "$CJ" .form)" = grant ]' \
    "#437 clearance: one line with both enforces with no team-clearance.sh grant and no shadow line ($g1 $m1; $(cat "$T/dg.out"))"
  SSEAL="$(seal)"; echo allow > "$T/sup-verdict"; rm -f "$T"/seen.*; suploop & SUPLOOP=$!
  r0="$(reqs)"; sp Edit "$(jq -nc --arg f "$WT/README.md" '{file_path: $f, old_string: "starter", new_string: "starter (437)"}')"; STO=90 SH s437
  kill "$SUPLOOP" 2>/dev/null; wait "$SUPLOOP" 2>/dev/null; SUPLOOP=""
  ok '[ "$(reqs)" = $((r0 + 1)) ] && [ "$SHOUT" = allow ]' \
    "#437 clearance: a clearable stage permission files a request for the Supervisor under the line (reqs ${r0} to $(reqs), $SHOUT; $(head -c 200 "$T/s437.out"))"
  say_sup "delegate permissions for 1d team beta" 1; DG grant; g3="$DGRC"; S3="$(seal)"
  LIBRUN clearance_mode claude "$S3" "$MAIN" beta; m3b="$(cat "$T/lr.out")"
  LIBRUN clearance_mode claude "$S3" "$MAIN" gamma; m3g="$(cat "$T/lr.out")"
  LIBRUN clearance_mode claude "$S3" "$MAIN" ""; m3e="$(cat "$T/lr.out")"
  say_sup "delegate permissions for 1d team gamma" 1; DG grant; SSEAL="$(seal)"
  r0="$(reqs)"; s0="$(shadows)"; sp Edit "$(jq -nc --arg f "$WT/README.md" '{file_path: $f, old_string: "starter", new_string: "starter (437 gamma)"}')"; STO=8 SH s437g
  r1="$(reqs)"; s1="$(shadows)"
  say_sup "delegate permissions for 1d team beta" 1; DG grant; SSEAL="$(seal)"; mv "$BANC" "$T/beta-anchor.keep"
  sp Edit "$(jq -nc --arg f "$WT/README.md" '{file_path: $f, old_string: "starter", new_string: "starter (437 no anchor)"}')"; STO=8 SH s437a
  # With no anchor the stage's starter worktree is unknown, so the edit is no clearable class and
  # carrier B is not even reached: no request either way (the mode itself: the "" case above).
  r2="$(reqs)"; mv "$T/beta-anchor.keep" "$BANC"
  ok '[ "$g3" = 0 ] && [ "$m3b" = enforce ] && [ "$m3g" = shadow ] && [ "$m3e" = shadow ] && [ "$r1" = "$r0" ] && [ "$s1" = $((s0 + 1)) ] && [ "$r2" = "$r0" ]' \
    "#437 clearance: a team-scoped grant enforces for its team only and an empty anchor stays shadow (beta $m3b, gamma $m3g, none $m3e; reqs $r0/$r1/$r2, shadows $s0/$s1)"
  say_sup "delegate both standing team all" 1; DG grant; say_sup "delegate questions standing team all" 1; DG grant; g4="$DGRC"
  m4="$(mode)"; CL show
  ok '[ "$g4" = 0 ] && [ "$m4" = shadow ] && [ ! -e "$CJ" ] && head -n 1 "$T/cl.out" | grep -q "^clearance: shadow"' \
    "#437 clearance: questions turns an earlier clearance switch off ($g4 $m4; $(cat "$T/cl.out"))"
  say_sup "delegate both for 1d team all" 1; CL grant
  ok '[ "$CLRC" = 7 ] && grep -q "team-delegate.sh grant" "$T/cl.out"' \
    "#437 clearance: team-clearance.sh grant on a new-form line names team-delegate.sh ($(cat "$T/cl.out"))"
  say_sup "revoke delegation" 1; DG show; o1="$(cat "$T/dg.out")"
  say_sup "delegate both for 7d team all" 1; DG grant; DG show; o2="$(cat "$T/dg.out")"; TM covers no-rule beta "$RUN"; c2="$TMRC"
  DG pause; o3="$(cat "$T/dg.out")"; TM covers no-rule beta "$RUN"; c3="$TMRC"; m3="$(mode)"
  # an older-form clearance switch (clearance enforce …, delegate standing …) ends with the pause too
  echo '{"id": "s-older", "hosts": ["claude"], "standing": true}' > "$CJ"; DG pause; p4="$DGRC"
  ok 'grep -q "no delegation in force — run /delegate" <<<"$o1" && grep -q "both until " <<<"$o2" && grep -q "team all" <<<"$o2" && grep -q "next launch" <<<"$o2" && [ "$c2" = 0 ] && grep -q "revoke delegation" <<<"$o3" && [ "$c3" = 1 ] && [ "$m3" = shadow ] && [ ! -e "$MF" ] && [ "$p4" = 0 ] && [ ! -e "$CJ" ]' \
    "#437 delegate: show with none in force, show with a grant, pause ends both and prints revoke delegation ($o1 / $o2 / $o3 / $c2 $c3 $m3 $p4)"
  # a later `clearance enforce …` replaces only its own switch: grant leaves its record in force
  say_sup "delegate questions standing team all" 1; DG grant; DG pause
  rm -f "$MAIN"/.agents/touches/*.jsonl; shadow_line; say_sup "clearance enforce claude for 2d" 2; CL grant; c5="$CLRC"; S5="$(j "$CJ" .id)"
  DG grant; g5="$DGRC"; o5="$(cat "$T/dg.out")"; m5="$(mode)"
  ok '[ "$c5" = 0 ] && [ "$g5" = 0 ] && [ "$(j "$CJ" .id)" = "$S5" ] && [ "$m5" = enforce ] && [ "$(j "$MF" .what)" = questions ] && grep -q "not recorded: the clearance part" <<<"$o5" && grep -q "^clearance: a later instruction governs it" <<<"$o5"' \
    "#437 delegate: a questions grant under a later clearance enforce leaves that switch in force ($c5 $g5 $m5; $o5)"
  say_sup "delegate permissions for 1d team beta" 3; shadow_line; say_sup "clearance enforce claude for 2d" 4; CL grant; S6="$(j "$CJ" .id)"
  DG grant; g6="$DGRC"; o6="$(cat "$T/dg.out")"
  ok '[ "$g6" = 0 ] && [ "$(j "$CJ" .id)" = "$S6" ] && [ "$(j "$CJ" .form)" != grant ] && [ "$(j "$MF" .what)" = permissions ] && grep -q "recorded: the mandate part (permissions) only — not recorded: the clearance part" <<<"$o6"' \
    "#437 delegate: a permissions grant under a later clearance enforce names what was and was not recorded ($g6; $o6)"
  # a timed grant of a Supervisor that is not alive is named a timed grant, not the standing delegation
  say_sup "delegate questions for 1d team all" 5; DG grant
  rm -f "$MAIN/.sup-alive"; TM show; o7="$(cat "$T/tm.out")"; touch "$MAIN/.sup-alive"
  ok 'grep -q "the timed /delegate grant m-.* (until .*) is recorded, but covers nothing" <<<"$o7" && ! grep -q "standing delegation" <<<"$o7"' \
    "#437 delegate: team-mandate.sh show names a timed grant of a Supervisor not alive ($o7)"
  # grant again for the line already in force keeps the clearance record's bytes, so the seal of a
  # running stage holds
  say_sup "delegate both for 1d team all" 6; DG grant; S8="$(seal)"; sleep 1; DG grant; g8="$DGRC"; o8="$(cat "$T/dg.out")"; m8="$(mode "$S8")"
  ok '[ "$g8" = 0 ] && [ "$(seal)" = "$S8" ] && [ "$m8" = enforce ] && grep -q "clearance part already recorded" <<<"$o8"' \
    "#437 delegate: grant again for the line in force leaves the clearance record and its seal as they are ($g8 $m8; $o8)"
  # a timed grant of a replaced Supervisor session is named a timed grant by both shows
  jq '.session_id = "sup-2"' "$MAIN/.agents/team/registry/Supervisor.json" > "$T/reg.json" && cp "$T/reg.json" "$MAIN/.agents/team/registry/Supervisor.json"
  TM show; o9="$(cat "$T/tm.out")"; CL show; o9c="$(cat "$T/cl.out")"
  jq '.session_id = "sup-1"' "$MAIN/.agents/team/registry/Supervisor.json" > "$T/reg.json" && cp "$T/reg.json" "$MAIN/.agents/team/registry/Supervisor.json"
  ok 'grep -q "the timed /delegate grant m-.* (until .*) of Supervisor session sup-1 ended" <<<"$o9" && grep -q "the timed /delegate grant s-.* (until .*) of Supervisor session sup-1 ended" <<<"$o9c" && ! grep -q "standing delegation" <<<"$o9$o9c"' \
    "#437 delegate: both shows name a timed grant of a replaced Supervisor session ($o9 / $o9c)"
  say_sup "revoke delegation" 7; rm -f "$MF" "$CJ"
fi

if want T3; then
  CL pause; STAGE_ON; CL pause   # shadow: the ask path, a switch record that is not in force
  dig() { jq -cS .payload "$AD/$1.json" | shasum -a 256 | cut -d' ' -f1; }
  MID() { jq -r .id "$MF"; }
  say_call() { jq -nc --arg u "$1" --arg c "$2" --arg w "$MAIN" --arg ts "$(utc 1)" '{type: "assistant", uuid: $u, timestamp: $ts, cwd: $w,
    message: {role: "assistant", content: [{type: "tool_use", id: "t", name: "Bash", input: {command: $c}}]}}' >> "$SUPT"; }
  SD() {  # SD <d-n> <a-n> <reply> — the Supervisor's delegated answer, its call in its own transcript first
    local args
    args="$(printf 'decision answer beta %s --delegated --run %s --ask %s --attempt 1 --session sid-1 --request %s --mandate %s --class no-rule --text "%s" --why "inside the mandate"' \
      "$1" "$RUN" "$2" "$(dig "$2")" "$(MID)" "$3")"
    say_call "cm-$1" "bash .claude/lib/team-lead.sh $args"
    (cd "$MAIN" && env TEAM_SESSION_ROLE=Supervisor CLAUDE_CODE_SESSION_ID=sup-1 TEAM_DELEGATE_WAIT_SECS=0 \
      bash "$MAIN/.claude/lib/team-lead.sh" decision answer beta "$1" --delegated --run "$RUN" --ask "$2" --attempt 1 --session sid-1 \
        --request "$(dig "$2")" --mandate "$(MID)" --class no-rule --text "$3" --why "inside the mandate") > "$T/sd.out" 2>&1; SDRC=$?
  }
  echo "- **Delegated to the Supervisor.** apply it" > "$RD/lead-1.prompt.md"
  say_sup "mandate no-rule for 1d team beta"; TM grant
  sp Edit "$WTE"; cp "$T/sp.json" "$T/sp-t1.json"
  # A guard the checker does not reproduce leaves no proof: `clearance: undecided` (a stage edit in its worktree).
  CSL="$CLONE/.claude/settings.local.json"; [ ! -f "$CSL" ] || cp "$CSL" "$T/csl.keep"
  printf '%s\n' '{"hooks": {"PreToolUse": [{"matcher": "Edit", "hooks": [{"type": "command", "command": "python3 -I /x/permission_probe.py hook"}]}]}}' > "$CSL"
  jq -c '{tool_name, tool_input, cwd}' "$T/sp-t1.json" > "$T/t1-in.json"
  python3 -I "$MAIN/.claude/lib/team_prompt_check.py" "$CLONE" --input-json "$T/t1-in.json" --main "$MAIN" > "$T/t1-check.out" 2>&1
  if [ -f "$T/csl.keep" ]; then mv "$T/csl.keep" "$CSL"; else rm -f "$CSL"; fi
  ok 'grep -qx "clearance: undecided" "$T/t1-check.out"' \
    "#323 T3: a guard the checker does not reproduce prints clearance: undecided ($(tr '\n' ' ' < "$T/t1-check.out" | head -c 300))"
  sp Bash '{"command":"gh pr merge 3"}'; cp "$T/sp.json" "$T/sp-t2.json"
  (cd "$CLONE" && env CLAUDE_PROJECT_DIR="$CLONE" TEAM_ASK_TIMEOUT=60 bash "$MAIN/.claude/hooks/team-ask-hook.sh" < "$T/sp-t2.json" > "$T/t2.out" 2> "$T/t2.err") & HP=$!
  A="a-$(( $(asks) + 1 ))"; i=0; while [ ! -e "$AD/$A.json" ] && [ "$i" -lt 100 ]; do sleep 0.2; i=$((i + 1)); done
  TL decision open beta --ask "$A" --options "allow|deny" --reason no-rule
  ok '[ "$TLRC" = 2 ] && grep -q "an operator-tier ask stays human-only" "$T/tl.out"' "#323 T3: hard egress not delegable ($(cat "$T/tl.out"))"
  ok '[ "$TLRC" = 2 ]' "#323 T3: merge never delegable"
  TL decision open beta --ask "$A" --options "allow|deny"; D2="$(did)"
  ok '[ "$TLRC" = 0 ] && grep -qx "touch_reason: human-only" "$DDIR/$D2.md" && ! grep -q "^delegate" "$DDIR/$D2.md"' "#323 T3: human-only kept ($(cat "$T/tl.out"))"
  kill "$HP" 2>/dev/null; wait "$HP" 2>/dev/null
fi

if want profiles; then
  printf '{"id": "s-fixture"}\n' > "$MAIN/.agents/team/clearance.json"; SL="$(seal)"
  (cd "$MAIN" && bash "$MAIN/.claude/lib/supervisor-sessions.sh" materialize Fable) > "$T/m1.out" 2>&1; m1=$?
  PF="$MAIN/.agents/team/watch/profiles/Fable.settings.json"
  pcmd() { jq -r '.hooks.PermissionRequest[0].hooks[0].command // ""' "$1" 2>/dev/null; }
  rd="$(python3 -I "$CLEAR" rules-digest --project "$MAIN" --rules "$PF" --main "$MAIN")"
  want="TEAM_CLEARANCE_SEAL=$SL TEAM_CLEARANCE_RULES=$rd bash \"$MAIN/.claude/hooks/team-clearance-hook.sh\""
  ok '[ "$m1" = 0 ] && [ "$(jq -r ".hooks.PermissionRequest[0].matcher" "$PF")" = "Bash|WebFetch|Edit|Write|MultiEdit|NotebookEdit" ] && [ "$(pcmd "$PF")" = "$want" ] && jq -e ".hooks.PreToolUse[0].hooks[0].onFailure == \"block\"" "$PF" >/dev/null' \
    "#323 profiles: materialised profiles carry the seal — role ($(cat "$T/m1.out"); $(pcmd "$PF"))"
  ok '[[ "$rd" =~ ^[0-9a-f]{64}$ ]] && [[ "$(pcmd "$PF")" == *"TEAM_CLEARANCE_RULES=$rd "* ]]' "#323 profiles: the role profile's rules digest is the launch rules'"
  (cd "$MAIN" && bash "$MAIN/.claude/lib/team-lead.sh" materialize beta) > "$T/m2.out" 2>&1; m2=$?
  LP="$CLONE/.agents/team/teamlead.settings.json"
  ok '[ "$m2" = 0 ] && [[ "$(pcmd "$LP")" =~ ^TEAM_CLEARANCE_SEAL=$SL\ TEAM_CLEARANCE_RULES=[0-9a-f]{64}\ bash ]] && [ "$(jq -r ".hooks.PermissionRequest[0].matcher" "$LP")" = "Bash|WebFetch|Edit|Write|MultiEdit|NotebookEdit" ]' \
    "#323 profiles: materialised profiles carry the seal — lead ($(cat "$T/m2.out"))"
  (cd "$MAIN" && root="$MAIN" TD="$TD" bash -c '. "$1/.claude/lib/team-run-asks.sh" >/dev/null 2>&1; stage_hooks_materialise' _ "$MAIN") > "$T/m3.out" 2>&1; m3=$?
  ok '[ "$m3" = 0 ] && jq -e --arg s "$SL" ".hooks.PermissionRequest[0].hooks[0].command | test(\"TEAM_CLEARANCE_SEAL=\" + \$s + \" bash\")" "$TD/stage-hooks.settings.json" >/dev/null && jq -e ".hooks.PreToolUse | map(.matcher) | index(\"Edit|Write|MultiEdit|NotebookEdit\") != null" "$TD/stage-hooks.settings.json" >/dev/null' \
    "#323 profiles: materialised profiles carry the seal — stage ($(cat "$T/m3.out"))"
  rm -f "$MAIN/.agents/team/clearance.json"
  (cd "$MAIN" && bash "$MAIN/.claude/lib/supervisor-sessions.sh" materialize Fable) >/dev/null 2>&1
  ok '[[ "$(pcmd "$PF")" == "TEAM_CLEARANCE_SEAL=off "* ]]' "#323 profiles: no switch record → the seal is off"
  (cd "$MAIN" && bash "$MAIN/.claude/lib/team-lead.sh" preflight beta) > "$T/pf.out" 2>&1
  ok 'grep -q "ask provenance: clean" "$T/pf.out"' "#323 profiles: lead preflight clean with clearance hook ($(cat "$T/pf.out"))"
  for f in Advisor Supervisor TeamLead; do
    ok 'jq -e ".hooks.PermissionRequest[0].matcher == \"Bash|WebFetch|Edit|Write|MultiEdit|NotebookEdit\"" "$SRC/.claude/team/sessions/'"$f"'.settings.json" >/dev/null' \
      "#323 profiles: the $f template registers the clearance hook"
  done
fi

echo "team-clearance-test: $n checks, $passed passed"
[ "$fail" = 0 ] && [ "$passed" -gt 0 ] || exit 1
