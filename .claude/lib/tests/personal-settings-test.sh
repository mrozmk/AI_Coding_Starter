#!/usr/bin/env bash
# Offline test of the personal trust level (.claude/lib/personal_settings.py show | set | alerts |
# machine, #639): builds fixture repos cloned from a local bare origin (a committed profile, a Branch
# model, the core scripts) and runs the script through its CLI. The team layer is a stub of
# team-merge-policy.sh that answers --always-ask. HOME is a temp dir; nothing touches this checkout.
#
# Usage: bash .claude/lib/tests/personal-settings-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
unset TEAM_SESSION_ROLE HARNESS_MAIN
for v in $(compgen -v GIT_); do unset "$v"; done

TOP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TOP"' EXIT
check() { if [ "$1" -eq 0 ]; then echo "PASS $2"; else echo "FAIL [$2]"; fi; }  # check <rc> <case>
# group <name> — runs one group of cases with its own fixture directory and HOME; the groups share
# nothing, so finish runs them at the same time. A group that stops early lacks its END line.
group() {
  W="$TOP/$1"; export HOME="$W/home"; mkdir -p "$HOME"
  printf '[init]\n\tdefaultBranch = main\n[user]\n\tname = t\n\temail = t@t\n' > "$HOME/.gitconfig"
  "cases_$1"
  echo "END $1"
}
finish() {
  local g rc=0
  for g in "$@"; do (group "$g") > "$TOP/$g.log" 2>&1 & done
  wait
  for g in "$@"; do
    grep -v '^END ' "$TOP/$g.log"
    grep -qx "END $g" "$TOP/$g.log" || { echo "FAIL [group $g did not finish]"; rc=1; }
  done
  ! cat "$TOP"/*.log | grep -q '^FAIL ' || rc=1
  [ "$rc" -eq 0 ] || exit 1
  echo "personal-settings-test: OK ($(cat "$TOP"/*.log | grep -c '^PASS ') checks)"
}

EXAMPLE="$ROOT/.claude/project-profile.json.example"
LV=.claude/personal.local.json
PL=.claude/pr.local.json
UP=.agents/memory/user-profile.md
AUTO='{"schema":1,"workflow":{"pr_required":true,"team_merge":"auto","pr_open":true,"solo_merge":true}}'
BARE='{"schema":1,"workflow":{"pr_required":true}}'
ALWAYS='{"schema":1,"workflow":{"pr_required":true,"team_merge":"auto","pr_open":true,"solo_merge":true},"teams":{"policy":{"merge":{"mode":"enforce","rules":{"always-ask":true}}}}}'

# mk <name> <profile json> [ignore: full|old|none] → a clone of its own bare origin holding one commit
mk() {
  local d="$W/$1" ig="${3:-full}"
  mkdir -p "$d.seed/.claude/lib/trunk-trust" "$d.seed/.agents/memory"
  git init -q "$d.seed"
  printf '# x\n\n### Branch model\n\n**Trunk:** `main`\n' > "$d.seed/CLAUDE.md"
  printf '%s\n' "$2" > "$d.seed/.claude/project-profile.json"
  cp "$ROOT/.claude/lib/personal_settings.py" "$ROOT/.claude/lib/pr-delivery.sh" "$ROOT/.claude/lib/branch-model.sh" "$d.seed/.claude/lib/"
  cp "$ROOT/.claude/lib/trunk-trust/trunk_trust.py" "$d.seed/.claude/lib/trunk-trust/"
  printf -- '---\nstatus: empty\n---\n\n# User Profile\n\n## Communication style\n\n- keep me\n' > "$d.seed/$UP.example"
  { echo "$UP"; echo ".agents/team/"; case "$ig" in full) echo "$PL"; echo "$LV" ;; old) echo "$PL" ;; esac; } > "$d.seed/.gitignore"
  git -C "$d.seed" add -A; git -C "$d.seed" commit -q -m fixture
  git clone -q --bare "$d.seed" "$d.git"
  git clone -q "$d.git" "$d"
  printf '%s' "$d"
}
# layer <repo> <answer line | old> — the stub team layer, committed so the tree stays clean
layer() {
  if [ "$2" = old ]; then printf '#!/usr/bin/env bash\necho "usage: old" >&2\nexit 2\n' > "$1/.claude/lib/team-merge-policy.sh"
  else printf '#!/usr/bin/env bash\n[ "$1" = --always-ask ] && echo "%s"\n' "$2" > "$1/.claude/lib/team-merge-policy.sh"; fi
  git -C "$1" add .claude/lib/team-merge-policy.sh; git -C "$1" commit -q -m layer
}
# clone_of <main> <team> → a team clone of <main> whose anchor and teamlead.json bind it
clone_of() {
  local c="$1-$2"
  git clone -q "$1.git" "$c"
  mkdir -p "$c/.agents/team" "$1/.agents/team/anchors"
  printf '{"team":"%s"}\n' "$2" > "$c/.agents/team/team.json"
  jq -n --arg m "$1" '{main_root: $m}' > "$c/.agents/team/teamlead.json"
  jq -n --arg c "$c" --arg t "$2" '{team: $t, clone: $c}' > "$1/.agents/team/anchors/$2.json"
  printf '%s' "$c"
}
# run <dir> <args…> → RC, OUT, ERR with <dir> as the working directory
run() {
  local d="$1"; shift
  (cd "$d" && python3 -I .claude/lib/personal_settings.py "$@") > "$W/out" 2> "$W/err"
  RC=$?; OUT="$(cat "$W/out")"; ERR="$(cat "$W/err")"
}
rec() { sed -n "s/^$1=//p" "$W/out"; }
is() { [ "$(rec "$1")" = "$2" ] || { echo "  $1: '$(rec "$1")', expected '$2'"; return 1; }; }
refused() { [ "$RC" -eq 2 ] && [ -z "$OUT" ] && grep -q '^error: .* — repair: ' "$W/err" || { echo "  not refused: rc=$RC out=$OUT err=$ERR"; return 1; }; }
names() { grep -qF -- "$1" "$W/err" || { echo "  stderr lacks '$1': $ERR"; return 1; }; }
clean() { [ -z "$(git -C "$1" status --porcelain)" ] || { echo "  dirty: $(git -C "$1" status --porcelain)"; return 1; }; }
sum() { if [ -e "$1" ]; then cksum < "$1"; else echo absent; fi; }
state() { echo "$(sum "$1/$LV") $(sum "$1/$PL") $(sum "$1/.git/info/exclude")"; }
eqf() { [ "$(jq -cS . "$1")" = "$2" ] || { echo "  $1: $(cat "$1"), expected $2"; return 1; }; }
delivery() { bash "$1/.claude/lib/pr-delivery.sh" show --root "$1" | sed -n "s/^$2=//p"; }

cases_levels() {
# ---- show without a stored level ----
ok=0
d="$(mk rec "$(jq -c '.workflow.pr_required = true | del(.teams.policy.merge)' "$EXAMPLE")")"
run "$d" show
[ "$RC" -eq 0 ] && is level 4 && is level_source 'repo default' && is repo_level 4 && is repo_minimum none \
  && is solo_path open-merge && is team_merge_asks 'no team layer installed' || ok=1
want='level level_source repo_level repo_minimum repo_minimum_source team_merge_asks solo_path pr_open pr_open_source solo_merge solo_merge_source pr_open_unasked'
[ "$(sed -n '/^note: /!s/=.*//p' "$W/out" | tr '\n' ' ')" = "$want " ] || { ok=1; echo "  line order: $OUT"; }
check "$ok" "recommended answers without a personal file report level 4 as repo default"

ok=0
b="$(mk bare "$BARE")"
run "$b" show
[ "$RC" -eq 0 ] && is level 0 && is level_source 'repo default (not recorded)' && is repo_minimum 3 && is solo_path prepare || ok=1
[ "$(delivery "$b" path)" = prepare ] && [ "$(delivery "$b" pr_open_source)" = default ] && [ "$(delivery "$b" solo_merge_source)" = default ] || ok=1
check "$ok" "absent keys report level 0 as not recorded"

# ---- set 0, 1, 2 ----
ok=0
d="$(mk lv "$AUTO")"
printf '{"pr_open_unasked":false}\n' > "$d/$PL"
i=0
for want in 'prepare {"pr_open":false,"pr_open_unasked":false,"solo_merge":false}' \
            'open {"pr_open":true,"pr_open_unasked":false,"solo_merge":false}' \
            'open-merge {"pr_open":true,"pr_open_unasked":false,"solo_merge":true}'; do
  run "$d" set --level "$i"
  [ "$RC" -eq 0 ] && is level "$i" && is level_source personal && is solo_path "${want%% *}" || { ok=1; echo "  level $i: $ERR"; }
  eqf "$d/$LV" "{\"level\":$i}" && eqf "$d/$PL" "${want#* }" && [ "$(delivery "$d" path)" = "${want%% *}" ] || ok=1
  i=$((i + 1))
done
check "$ok" "levels 0, 1 and 2 write pr.local.json and pr-delivery reports their paths"

ok=0
dp="$(mk direct '{"workflow":{"pr_required":false,"team_merge":"auto"}}')"
run "$dp" show; [ "$RC" -eq 0 ] && is level 4 && is level_source 'repo default' && is solo_path direct-push && grep -q '^note: .*no effect' "$W/out" || ok=1
run "$dp" set --level 1; [ "$RC" -eq 0 ] && is level 1 && is solo_path direct-push || { ok=1; echo "  $ERR"; }
check "$ok" "a direct-push repo takes every level and says the PR keys have no effect"

ok=0
before="$(state "$d")"
run "$d" set --level 5; refused && names /delegate && names 'No human needed' && [ "$(state "$d")" = "$before" ] || ok=1
for x in 7 -1 3.0 true ''; do run "$d" set --level "$x"; refused && [ "$(state "$d")" = "$before" ] || { ok=1; echo "  value '$x'"; }; done
check "$ok" "level 5 is refused with the delegate pointer"

# ---- the repo minimum ----
ok=0
d="$(mk conf '{"workflow":{"pr_required":true,"team_merge":"confirm","pr_open":true,"solo_merge":true}}' none)"
before="$(state "$d")"
run "$d" set --level 4; refused && names workflow.team_merge && names '/setup:start --rerun' && [ "$(state "$d")" = "$before" ] || ok=1
run "$d" show; is level 3 && is repo_minimum 3 && is level_source 'repo default' || ok=1
# Strict on the trunk, loose in the working tree: the trunk decides and is named.
printf '%s\n' "$AUTO" > "$d/.claude/project-profile.json"
run "$d" set --level 4; refused && names origin/main && [ "$(state "$d")" = "$before" ] || ok=1
run "$d" show; is repo_minimum 3 && rec repo_minimum_source | grep -q 'origin/main' || ok=1
# Loose on the trunk, strict in the working tree.
d="$(mk conf2 "$AUTO" none)"; before="$(state "$d")"
printf '%s\n' '{"workflow":{"pr_required":true,"team_merge":"confirm"}}' > "$d/.claude/project-profile.json"
run "$d" set --level 4; refused && names working && [ "$(state "$d")" = "$before" ] || ok=1
check "$ok" "repo minimum from team_merge confirm refuses level 4 and writes nothing"

ok=0
before="$(state "$b")"
run "$b" set --level 4; refused && names 'not recorded' && names '/setup:start --rerun' && [ "$(state "$b")" = "$before" ] || ok=1
check "$ok" "repo minimum from an unrecorded team_merge refuses level 4 and writes nothing"

ok=0
d="$(mk always "$ALWAYS" none)"; before="$(state "$d")"
printf '%s\n' "$AUTO" > "$d/.claude/project-profile.json"
run "$d" set --level 4; refused && names always-ask && names origin/main && [ "$(state "$d")" = "$before" ] || ok=1
run "$d" show; is repo_minimum 3 && rec repo_minimum_source | grep -q 'always-ask.*origin/main' || ok=1
d="$(mk observe "$(jq -c '.teams.policy.merge.mode = "observe"' <<<"$ALWAYS")")"
run "$d" show; is repo_minimum none || ok=1
check "$ok" "repo minimum from the trunk always-ask refuses level 4 and writes nothing"

}

cases_writes() {
# ---- git status, the ignore lines, tracked targets ----
printf 'two teams, alfa and beta\n' > "$W/machine.txt"
every_write() {  # every_write <repo> → each writer once, the tree clean after every one
  local x rc=0
  for x in 0 1 2 3 4 default; do
    run "$1" set --level "$x"; [ "$RC" -eq 0 ] && clean "$1" || { rc=1; echo "  set $x: $ERR"; }
  done
  run "$1" alerts --ring Supervisor --wait 15; [ "$RC" -eq 0 ] && clean "$1" || { rc=1; echo "  alerts: $ERR"; }
  run "$1" machine --text-file "$W/machine.txt"; [ "$RC" -eq 0 ] && clean "$1" || { rc=1; echo "  machine: $ERR"; }
  return "$rc"
}
ok=0
d="$(mk clean "$AUTO")"; layer "$d" 'yes — personal level 3'
every_write "$d" || ok=1
[ "$(grep -c local.json "$d/.git/info/exclude")" = 0 ] || { ok=1; echo "  an ignored file got an exclude line"; }
check "$ok" "git status stays clean after every write"

ok=0
for ig in old none; do
  d="$(mk "ig$ig" "$AUTO" "$ig")"; layer "$d" 'yes — personal level 3'
  [ "$ig" = old ] || printf '{"pr_open":true}\n' > "$d/$PL"  # an untracked, unignored local file
  g="$(sum "$d/.gitignore")"
  every_write "$d" || ok=1
  grep -qxF "$LV" "$d/.git/info/exclude" && [ "$(sum "$d/.gitignore")" = "$g" ] || { ok=1; echo "  $ig: exclude or .gitignore"; }
  [ "$(grep -cxF "$LV" "$d/.git/info/exclude")" = 1 ] || { ok=1; echo "  $ig: the line repeats"; }
done
check "$ok" "git status stays clean without the gitignore line"

ok=0
d="$(mk tracked "$AUTO" none)"
for f in "$LV" "$PL"; do
  printf '{}\n' > "$d/$f"; git -C "$d" add "$f"; git -C "$d" commit -q -m t
  before="$(state "$d")"
  run "$d" set --level 2; refused && names tracked && names "$f" && [ "$(state "$d")" = "$before" ] && clean "$d" || { ok=1; echo "  $f"; }
  git -C "$d" rm -q "$f"; git -C "$d" commit -q -m rm
done
printf 'mine\n' > "$d/$UP"; git -C "$d" add -f "$UP"; git -C "$d" commit -q -m t
run "$d" machine --text-file "$W/machine.txt"; refused && names tracked && clean "$d" || ok=1
check "$ok" "a tracked target is refused"

}

cases_layer() {
# ---- the team layer's answer ----
ok=0
d="$(mk oldl "$AUTO")"; layer "$d" old
printf '{"pr_open":true}\n' > "$d/$PL"; before="$(state "$d")"
for x in 0 3; do run "$d" set --level "$x"; refused && names /setup:teams && [ "$(state "$d")" = "$before" ] || { ok=1; echo "  level $x"; }; done
run "$d" set --level 4; [ "$RC" -eq 0 ] || { ok=1; echo "  level 4 needs no brake: $ERR"; }
printf '{"level":3}\n' > "$d/$LV"
run "$d" show; [ "$RC" -eq 0 ] && is team_merge_asks 'brake not active — run /setup:teams' && grep -q '^note: ' "$W/out" || ok=1
check "$ok" "a team layer without the always-ask probe refuses level 3"

ok=0
for a in no 'error — trunk unreadable'; do
  d="$(mk "fail${a%% *}" "$AUTO" none)"; layer "$d" "$a"
  before="$(state "$d")"
  run "$d" set --level 3; refused && [ "$(state "$d")" = "$before" ] && clean "$d" || { ok=1; echo "  from absent, answer $a"; }
  printf '{"level":4}\n' > "$d/$LV"; printf '{"pr_open":true,"solo_merge":true}\n' > "$d/$PL"
  printf '%s\n%s\n' "$LV" "$PL" >> "$d/.git/info/exclude"; before="$(state "$d")"
  run "$d" set --level 0; refused && [ "$(state "$d")" = "$before" ] || { ok=1; echo "  from level 4, answer $a"; }
done
check "$ok" "a failed check restores both files"

ok=0
d="$(mk card "$AUTO")"; layer "$d" 'yes — personal level 3'
run "$d" set --level 3; [ "$RC" -eq 0 ] && is level 3 && is team_merge_asks 'card — personal level 3' || ok=1
jq '.workflow.team_merge = "confirm"' <<<"$AUTO" > "$d/.claude/project-profile.json"
run "$d" show; is team_merge_asks 'card — personal level 3 and script prompts' || ok=1
layer "$d" no; rm "$d/$LV"
run "$d" show; is team_merge_asks 'script prompts' || ok=1
printf '%s\n' "$AUTO" > "$d/.claude/project-profile.json"
run "$d" show; is team_merge_asks no || ok=1
check "$ok" "show names how team merges ask"

# ---- the level file, strictly ----
ok=0
d="$(mk strict "$AUTO")"
for bad in '' '{' '[]' '{}' '{"level":3}{"level":3}' '{"level":3,"x":1}' '{"level":3,"level":3}' '{"level":true}' '{"level":7}' \
           '{"level":-1}' '{"level":3.0}' '{"level":"3"}' '{"level":null}'; do
  printf '%s' "$bad" > "$d/$LV"
  run "$d" show; refused && names personal.local.json || { ok=1; echo "  content [$bad]"; }
done
printf '{"level":3}\n' > "$W/real.json"; rm "$d/$LV"; ln -s "$W/real.json" "$d/$LV"
run "$d" show; refused && names symbolic || ok=1
run "$d" set --level 3; refused && [ -L "$d/$LV" ] || { ok=1; echo "  set wrote through a symlink"; }
rm "$d/$LV"; mkdir "$d/$LV"; run "$d" show; refused || { ok=1; echo "  directory"; }
d="$(mk strict2 "$AUTO" old)"; printf '{"level":3}\n' > "$d/$LV"
run "$d" show; refused && names 'not ignored' || ok=1
check "$ok" "the level file is read strictly"

ok=0
d="$(mk def "$AUTO")"
run "$d" set --level 1
run "$d" set --level default; [ "$RC" -eq 0 ] && is level 4 && is level_source 'repo default' && [ ! -e "$d/$LV" ] && [ ! -e "$d/$PL" ] || ok=1
printf '{"pr_open_unasked":false}\n' > "$d/$PL"
run "$d" set --level 1; run "$d" set --level default
[ "$RC" -eq 0 ] && [ ! -e "$d/$LV" ] && eqf "$d/$PL" '{"pr_open_unasked":false}' || ok=1
run "$d" set --level default; [ "$RC" -eq 0 ] || { ok=1; echo "  a second default: $ERR"; }
check "$ok" "level default removes the level and only its two keys"

}

cases_clones() {
# ---- where a write is refused, whose file is read ----
printf 'two teams, alfa and beta\n' > "$W/machine.txt"
M="$(mk main "$AUTO")"; CL="$(clone_of "$M" alfa)"
git -C "$M" worktree add -q "$W/main-wt" -b wt
git clone -q "$M.git" "$W/worker"; mkdir -p "$W/worker/.git/team-worker"; printf '{}\n' > "$W/worker/.git/team-worker/provisioned.json"
ok=0
before="$(state "$M")"
writers() {  # writers <dir> [--root <dir>] → every writing op is refused there
  local at="$1" rc=0; shift
  run "$at" set --level 2 "$@"; refused && names 'main checkout' || rc=1
  run "$at" set --level default "$@"; refused || rc=1
  run "$at" alerts --wait 5 "$@"; refused && names 'main checkout' || rc=1
  run "$at" machine --text-file "$W/machine.txt" "$@"; refused && names 'main checkout' || rc=1
  return "$rc"
}
rm -rf "$HOME/.agent-comms"
for at in "$CL" "$W/main-wt" "$W/worker"; do writers "$at" || { ok=1; echo "  in $at"; }; writers "$M" --root "$at" || { ok=1; echo "  --root $at"; }; done
export TEAM_SESSION_ROLE=coder; writers "$M" || { ok=1; echo "  role session"; }; unset TEAM_SESSION_ROLE
[ "$(state "$M")" = "$before" ] && [ ! -e "$HOME/.agent-comms" ] && [ ! -e "$M/$UP" ] || { ok=1; echo "  something was written"; }
check "$ok" "every write is refused in a role session, a team clone, a worker clone and a linked worktree"

ok=0
writers "$CL" --root "$M" || ok=1
[ "$(state "$M")" = "$before" ] || ok=1
check "$ok" "a write with --root on the main checkout is refused from a clone"

ok=0
run "$M" set --level 1
printf '{"level":4}\n' > "$CL/$LV"  # the clone's own file never counts
git -C "$CL" worktree add -q "$W/clone-wt" -b cwt
for at in "$CL" "$W/main-wt" "$W/clone-wt"; do run "$at" show; [ "$RC" -eq 0 ] && is level 1 && is level_source personal || { ok=1; echo "  from $at: $ERR"; }; done
rm "$CL/.agents/team/teamlead.json"
export HARNESS_MAIN="$M"; run "$CL" show; [ "$RC" -eq 0 ] && is level 1 || { ok=1; echo "  HARNESS_MAIN: $ERR"; }; unset HARNESS_MAIN
check "$ok" "a team clone and a linked worktree read the main checkout level"

ok=0
run "$CL" show; refused && names 'main checkout' || ok=1
jq -n --arg m "$M" '{main_root: $m}' > "$CL/.agents/team/teamlead.json"
A="$M/.agents/team/anchors/alfa.json"; cp "$A" "$W/anchor"
jq '.clone = "/elsewhere"' "$W/anchor" > "$A"; run "$CL" show; refused || { ok=1; echo "  another clone's anchor"; }
rm "$A"; run "$CL" show; refused || { ok=1; echo "  no anchor"; }
cp "$W/anchor" "$A"; run "$CL" show; [ "$RC" -eq 0 ] || ok=1
jq -n --arg m "$W/nowhere" '{main_root: $m}' > "$CL/.agents/team/teamlead.json"; run "$CL" show; refused || { ok=1; echo "  a main that does not exist"; }
jq -n --arg m "$CL" '{main_root: $m}' > "$CL/.agents/team/teamlead.json"; run "$CL" show; refused || { ok=1; echo "  the clone named as its own main"; }
check "$ok" "a team clone without a main checkout is an error"

}

cases_files() {
# ---- show: trunk, minimum, drift ----
printf 'two teams, alfa and beta\n' > "$W/machine.txt"
ok=0
d="$(mk norem "$AUTO")"; git -C "$d" remote remove origin
run "$d" show; [ "$RC" -eq 0 ] && is level 4 && grep -q '^note: .*[Tt]runk' "$W/out" || ok=1
check "$ok" "an unreadable trunk leaves show working"

ok=0
d="$(mk loose '{"workflow":{"pr_required":true,"team_merge":"confirm","pr_open":true,"solo_merge":true}}')"
printf '{"level":4}\n' > "$d/$LV"
run "$d" show; refused && names workflow.team_merge || ok=1
run "$d" set --level 3; [ "$RC" -eq 0 ] && is level 3 || { ok=1; echo "  no way back: $ERR"; }
check "$ok" "a looser level written by hand is refused by show"

ok=0
d="$(mk drift "$AUTO")"
run "$d" set --level 3; ! grep -q '^note: ' "$W/out" || { ok=1; echo "  a note without a drift: $OUT"; }
printf '{"pr_open":false}\n' > "$d/$PL"
run "$d" show; [ "$RC" -eq 0 ] && is level 3 && is solo_path merge-deferred && grep -q '^note: .*merge-deferred.*open-merge' "$W/out" || ok=1
rm "$d/$LV"; run "$d" show; is level custom && is level_source personal || ok=1
mkdir -p "$d/.agents/team/anchors"; printf '{"branch":"main"}\n' > "$d/.agents/team/anchors/beta.json"
run "$d" show; [ "$RC" -eq 0 ] && is solo_path team && is level custom && grep -q '^note: ' "$W/out" || { ok=1; echo "  anchored branch: $ERR"; }
before="$(state "$d")"; run "$d" set --level 1; refused && [ "$(state "$d")" = "$before" ] || { ok=1; echo "  set on an anchored branch"; }
check "$ok" "show names a drift from the stored level"

# ---- alerts ----
ok=0
NJ="$HOME/.agent-comms/notify.json"
mode() { python3 -I -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$1"; }
d="$(mk al "$AUTO")"; cp "$ROOT/.claude/lib/notify.sh" "$d/.claude/lib/"; git -C "$d" add -A; git -C "$d" commit -q -m n
rm -rf "$HOME/.agent-comms"
run "$d" alerts --ring TeamLead,stage --wait 0
[ "$RC" -eq 0 ] && eqf "$NJ" '{"alerts":{"ring":["TeamLead","stage"],"supervisor_wait_min":0},"version":1}' && [ "$(mode "$NJ")" = 0o600 ] || { ok=1; echo "  new file: $ERR"; }
printf '%s\n' '{"version":1,"herdr":{"enabled":true},"alerts":{"ring":["stage"],"supervisor_wait_min":9,"later":"x"},"imessage":{"recipient":"é"}}' > "$NJ"; chmod 640 "$NJ"
run "$d" alerts --ring none
[ "$RC" -eq 0 ] && eqf "$NJ" '{"alerts":{"later":"x","ring":[],"supervisor_wait_min":9},"herdr":{"enabled":true},"imessage":{"recipient":"é"},"version":1}' && [ "$(mode "$NJ")" = 0o640 ] || { ok=1; echo "  ring none: $ERR"; }
run "$d" alerts --wait 30; [ "$(jq -c .alerts "$NJ")" = '{"ring":[],"supervisor_wait_min":30,"later":"x"}' ] || { ok=1; echo "  wait: $(cat "$NJ")"; }
before="$(sum "$NJ")"
for bad in '--ring Coder' '--ring stage,stage' '--wait -1' '--wait 1000000' '--wait x' ''; do
  # shellcheck disable=SC2086
  run "$d" alerts $bad; refused && [ "$(sum "$NJ")" = "$before" ] || { ok=1; echo "  option [$bad]"; }
done
for bad in '{' '[]' '{"alerts":{}}' '{"version":2}' '{"version":1,"alerts":[]}' '{"version":1,"alerts":{"ring":["Coder"]}}'; do
  printf '%s' "$bad" > "$NJ"; before="$(sum "$NJ")"
  run "$d" alerts --wait 5; refused && [ "$(sum "$NJ")" = "$before" ] || { ok=1; echo "  file [$bad]"; }
done
rm "$NJ"; printf '{"version":1}\n' > "$W/nj"; ln -s "$W/nj" "$NJ"; run "$d" alerts --wait 5; refused && [ -L "$NJ" ] || { ok=1; echo "  symlink"; }
check "$ok" "alerts changes only its two keys"

# ---- machine ----
ok=0
d="$(mk mach "$AUTO")"
run "$d" machine --text-file "$W/machine.txt"
[ "$RC" -eq 0 ] && [ "$(cat "$d/$UP")" = "$(printf -- '---\nstatus: populated\n---\n\n# User Profile\n\n## Communication style\n\n- keep me\n\n## This machine\n\ntwo teams, alfa and beta\n')" ] \
  || { ok=1; echo "  from the example: $ERR"; cat "$d/$UP"; }
printf -- '---\nstatus: populated\nx: 1\n---\n\n## This machine\n\nold\nold 2\n\n## After\n\nstays\n' > "$d/$UP"
run "$d" machine --text-file "$W/machine.txt"
[ "$RC" -eq 0 ] && [ "$(cat "$d/$UP")" = "$(printf -- '---\nstatus: populated\nx: 1\n---\n\n## This machine\n\ntwo teams, alfa and beta\n\n## After\n\nstays\n')" ] \
  || { ok=1; echo "  a middle section: $ERR"; cat "$d/$UP"; }
before="$(sum "$d/$UP")"
run "$d" machine --text-file "$W/machine.txt"; [ "$(sum "$d/$UP")" = "$before" ] || { ok=1; echo "  a rerun changed the file"; }
printf 'a\n## b\n' > "$W/bad.txt"; run "$d" machine --text-file "$W/bad.txt"; refused && [ "$(sum "$d/$UP")" = "$before" ] || { ok=1; echo "  a heading in the text"; }
run "$d" machine --text-file "$W/none.txt"; refused || ok=1
printf '%s\n' "$PL" "$LV" > "$d/.gitignore"; run "$d" machine --text-file "$W/machine.txt"; refused && names 'not ignored' && [ "$(sum "$d/$UP")" = "$before" ] || ok=1
git -C "$d" checkout -q .gitignore; mv "$d/$UP" "$W/up"; ln -s "$W/up" "$d/$UP"
run "$d" machine --text-file "$W/machine.txt"; refused && [ -L "$d/$UP" ] || { ok=1; echo "  symlink"; }
check "$ok" "machine replaces only its own section"
}

finish levels writes layer clones files
