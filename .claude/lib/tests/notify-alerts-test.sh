#!/usr/bin/env bash
# Offline test of the per-person alerts (#638): the `alerts` block of ~/.agent-comms/notify.json and
# its ring file (A), the harness-notify mod's ring decisions under node (B) and its real main.js
# against a fixture Herdr (E), the waiting-Supervisor watch (C) and the notify kit with the wait on
# (D). Fixture HOME, an osascript stub and an `hc` stub reached only through NOTIFY_HC_BIN — nothing
# reaches a person, the real ~/.agent-comms or the real hc; the recipient is in no output or file.
set -u
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
N="$ROOT/.claude/lib/notify.sh"
MOD="$ROOT/.claude/team/herdr-mod/harness-notify"
. "$ROOT/.claude/lib/portable-lib.sh" || { echo "notify-alerts-test: FAIL — portable-lib.sh"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "notify-alerts-test: FAIL — jq missing"; exit 1; }
command -v node >/dev/null 2>&1 || { echo "notify-alerts-test: node missing"; exit 1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/notify-alerts.XXXXXX") || { echo "notify-alerts-test: FAIL — mktemp"; exit 1; }
trap 'rm -rf "$T"' EXIT
REAL_HOME="$(eval echo ~"$(id -un)")"
export HOME="$T/home"
[ "$HOME" != "$REAL_HOME" ] || { echo "notify-alerts-test: FAIL — the fixture HOME is the real home"; exit 1; }
mkdir -p "$HOME" "$T/sentinel" "$T/stub" || { echo "notify-alerts-test: FAIL — dirs"; exit 1; }

RC=""
fail() { echo "notify-alerts-test: FAIL — $1 (rc=${RC:-?})"; exit 1; }
ok() { eval "$1" || fail "$2"; }
pass() { echo "PASS $1"; }

# The sentinel: a bare `hc` anywhere on PATH is a test failure (the real one is ~/.local/bin/hc).
printf '#!/usr/bin/env bash\necho "hc $*" >> "%s/sentinel.log"\nexit 97\n' "$T" > "$T/sentinel/hc"
chmod +x "$T/sentinel/hc"
export PATH="$T/sentinel:$PATH"

# The osascript stub: checks the recipient and logs a token in its place, never the recipient.
RCP="+48 600 RCPTOKEN"
cat > "$T/osa" <<EOF
#!/usr/bin/env bash
case "\$3" in "$RCP") r=RCPT ;; *) r=WRONG-RECIPIENT ;; esac
printf '%s\n' "\$r" >> "$T/osa.log"
printf '%s\n' "\$4" >> "$T/osa.texts"
[ ! -f "$T/osa.sleep" ] || sleep "\$(cat "$T/osa.sleep")" </dev/null >/dev/null 2>&1
[ ! -f "$T/osa.err" ] || cat "$T/osa.err" >&2
exit "\$(cat "$T/osa.rc" 2>/dev/null || echo 0)"
EOF
chmod +x "$T/osa"
export NOTIFY_OSASCRIPT_BIN="$T/osa" NOTIFY_SYSTEM_TZ=Europe/Warsaw HERDR_APP_HOME="$T/herdr-app"
at() { TZ=Europe/Warsaw date -j -f '%Y-%m-%d %H:%M:%S' "$1:00" +%s 2>/dev/null || TZ=Europe/Warsaw date -d "$1" +%s; }
NOON="$(at '2026-11-15 12:00')"
export NOTIFY_NOW="$NOON"

# cap <cmd…>: stdout and stderr apart; a recipient in either fails with the command's name only.
cap() {
  "$@" >"$T/out" 2>"$T/err"; RC=$?
  ! grep -qF RCPTOKEN "$T/out" "$T/err" || fail "$(basename "$2" 2>/dev/null || echo "$1"): recipient in output"
}
nt() { cap bash "$N" "$@"; }
perm() { file_mode "$1"; }
OB() { echo "$HOME/.agent-comms/outbox"; }
RING() { echo "$HOME/.agent-comms/outbox/herdr/ring.json"; }
# cf <alerts json | -> [herdr on|off]: the switch file, iMessage on, quiet 22:00–07:00 Warsaw.
cf() {
  mkdir -p "$HOME/.agent-comms" || fail "conf dir"
  jq -n --arg r "$RCP" --arg a "$1" --arg h "${2:-on}" '{version: 1, herdr: {enabled: ($h == "on")},
    imessage: {enabled: true, recipient: $r, quiet: {start: "22:00", end: "07:00", tz: "Europe/Warsaw"}}}
    + (if $a == "-" then {} else {alerts: ($a | fromjson)} end)' > "$HOME/.agent-comms/notify.json" || fail "conf"
  chmod 600 "$HOME/.agent-comms/notify.json"
}
scan_home() {
  ! grep -rlqF RCPTOKEN "$HOME/.agent-comms/outbox" "$HOME/.agent-comms/bin" "$HOME/Library/LaunchAgents" \
    "$T/stub.log" "$T/sentinel.log" "$T/osa.log" "$T/osa.texts" 2>/dev/null || fail "the recipient is in a file"
}
K=0
fresh() {
  scan_home
  K=$((K + 1)); export HOME="$T/h$K"; mkdir -p "$HOME" || fail "fresh home"
  rm -f "$T"/hc.* "$T/stub.log" "$T"/osa.rc "$T"/osa.err "$T"/osa.sleep
}

# ---- A: the alerts block, the ring file, --check -----------------------------------------------------
cf -
nt --check; ok '[ "$RC" = 0 ] && ! grep -q "^alerts" "$T/out"' "A1 --check prints no alerts line"
nt alerts; ok '[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "state=none ring= wait=0" ]' "A1 alerts query"
nt list; ok '[ ! -e "$(RING)" ]' "A1 no ring file"
pass 'alerts: no block leaves no ring file and no alerts line'

cf '{"ring": ["Supervisor", "Advisor"]}'
nt list; ok '[ "$RC" = 0 ] && jq -e ".ring == [\"Supervisor\",\"Advisor\"]" "$(RING)" >/dev/null && [ "$(perm "$(RING)")" = 600 ]' \
  "A2 list writes ring.json mode 600"
nt alerts; ok '[ "$(cat "$T/out")" = "state=ok ring=Supervisor,Advisor wait=60" ]' "A2 alerts query"
nt --check; ok '[ "$RC" = 0 ] && grep -qx "alerts: ring Supervisor,Advisor · supervisor wait 60 min" "$T/out"' "A2 --check line"
cf '{"ring": []}'
nt list; ok 'jq -e ". == {ring: []}" "$(RING)" >/dev/null' "A2 an empty ring"
nt --check; ok 'grep -qx "alerts: ring none · supervisor wait 60 min" "$T/out"' "A2 --check says ring none"
cf '{"supervisor_wait_min": 60.0}'; nt alerts; ok '[ "$(cat "$T/out")" = "state=ok ring= wait=60" ]' "A2 a whole wait written 60.0"
cf '{"supervisor_wait_min": 1e3}'; nt alerts; ok '[ "$(cat "$T/out")" = "state=ok ring= wait=1000" ]' "A2 a whole wait written 1e3"
cf -
nt list; ok '[ ! -e "$(RING)" ]' "A2 no block removes ring.json"
pass 'alerts: a valid ring writes ring.json mode 600'

for a in '[]' '{"ring": ["Boss"]}' '{"ring": "Supervisor"}' '{"supervisor_wait_min": -1}' '{"supervisor_wait_min": 1.5}' \
  '{"ring": ["Boss"], "supervisor_wait_min": 60}' '{"ring": ["Supervisor", "Supervisor"]}'; do
  cf '{"ring": ["Supervisor"]}'; nt list; ok '[ -e "$(RING)" ]' "A3 setup ring file"
  cf "$a"
  nt --check; ok '[ "$RC" = 0 ] && grep -q "^alerts: invalid — .* (ignored)$" "$T/out"' "A3 --check names $a"
  nt alerts; ok '[ "$(cat "$T/out")" = "state=invalid ring= wait=0" ]' "A3 alerts query $a"
  ok '[ ! -e "$(RING)" ]' "A3 no ring file for $a"
done
pass 'alerts: an invalid block is ignored and named by --check'

mkdir -p "$HERDR_APP_HOME"
printf '%s\n' '{"sounds": {"enabled": true}}' > "$HERDR_APP_HOME/settings.json"
cf '{"ring": ["Supervisor"]}'; nt --check; ok 'grep -q "^alerts warning: Herdr" "$T/out"' "A4 warning with a ring"
cf '{"ring": []}'; nt --check; ok 'grep -q "^alerts warning: Herdr" "$T/out"' "A4 warning with an empty ring"
cf '{"supervisor_wait_min": 5}'; nt --check; ok '! grep -q "^alerts warning" "$T/out"' "A4 no warning without a ring key"
printf '%s\n' '{"sounds": {"enabled": false}}' > "$HERDR_APP_HOME/settings.json"
cf '{"ring": ["Supervisor"]}'; nt --check; ok '! grep -q "^alerts warning" "$T/out"' "A4 no warning with sounds off"
rm -f "$HERDR_APP_HOME/settings.json"
pass 'alerts: --check warns when Herdr sounds are on'

# ---- B: spool.js's ring decisions under plain node --------------------------------------------------
cap env MOD="$MOD" node --input-type=module -e '
  const s = await import("file://" + process.env.MOD + "/spool.js");
  const ok = (c, m) => { if (!c) { console.log("FAIL " + m); process.exit(1); } };
  const eq = (a, b) => JSON.stringify(a) === JSON.stringify(b);
  const SUP = { harness: "tt", kind: "role", address: "Supervisor" };
  const ADV = { harness: "tt", kind: "role", address: "Fable", class: "Advisor" };
  const MON = { harness: "tt", kind: "role", address: "Monitor" };
  const LEAD = { harness: "tt", kind: "team", address: "zeta-lead", team: "zeta" };
  const STAGE = { harness: "tt", kind: "team", address: "zeta-coder", team: "zeta" };
  const NONE = {};
  const SILENT = { toast: false, sound: false }, LOUD = { toast: true, sound: true };
  // B1
  const ring = s.ringConfig(JSON.stringify({ ring: ["Supervisor", "Advisor"] }));
  ok(eq(ring, ["Supervisor", "Advisor"]), "B1 ringConfig");
  ok(eq(s.entryAlert(ring, LEAD), SILENT) && eq(s.entryAlert(ring, STAGE), SILENT), "B1 lead and stage silent");
  ok(eq(s.entryAlert(ring, SUP), LOUD) && eq(s.entryAlert(ring, ADV), LOUD), "B1 Supervisor and Advisor ring");
  // B2
  const pane = (terminal, labels, status, focused = false) => ({ terminal, labels, status, focused });
  let r = s.agentAlerts(null, [pane("t7", SUP, "idle"), pane("t3", LEAD, "idle")], ring);
  ok(r.rings.length === 0 && r.seen && r.seen.t7 === "idle", "B2 baseline");
  const list1 = [pane("t7", SUP, "blocked"), pane("t3", LEAD, "blocked")];
  r = s.agentAlerts(r.seen, list1, ring);
  ok(r.rings.length === 1 && r.rings[0].terminal === "t7" && r.rings[0].sound === "blocked" && r.rings[0].toast === true,
    "B2 only the Supervisor rings: " + JSON.stringify(r.rings));
  r = s.agentAlerts(r.seen, list1, ring);
  ok(r.rings.length === 0, "B2 no second ring");
  r = s.agentAlerts(r.seen, [pane("t7", SUP, "done", true), pane("t3", LEAD, "blocked")], ring);
  ok(r.rings.length === 1 && r.rings[0].sound === "done" && r.rings[0].toast === false, "B2 done while focused: sound only");
  // B3
  for (const t of [null, "x", JSON.stringify({ ring: "x" }), JSON.stringify({ ring: ["Boss"] })]) ok(s.ringConfig(t) === null, "B3 ringConfig " + t);
  ok(eq(s.ringConfig(JSON.stringify({ ring: [] })), []), "B3 empty ring");
  ok(eq(s.entryAlert(null, LEAD), { toast: true, sound: false }), "B3 no ring file: today");
  ok(eq(s.entryAlert([], SUP), SILENT), "B3 empty ring: silent");
  ok(eq(s.agentAlerts({ t7: "idle" }, list1, null), { rings: [], seen: null }), "B3 no agent watch without a ring");
  // B4
  const all = ["Supervisor", "Advisor", "TeamLead", "stage"];
  ok(s.roleClass(MON) === "other" && s.roleClass(NONE) === "other" && s.roleClass(null) === "other", "B4 other");
  ok(eq(s.entryAlert(all, MON), SILENT) && eq(s.entryAlert(all, NONE), SILENT) && eq(s.entryAlert(all, undefined), SILENT), "B4 entries");
  r = s.agentAlerts(s.agentAlerts(null, [pane("t1", MON, "idle"), pane("t2", NONE, "idle")], all).seen,
    [pane("t1", MON, "blocked"), pane("t2", NONE, "blocked")], all);
  ok(r.rings.length === 0, "B4 panes");
  ok(s.roleClass(LEAD) === "TeamLead" && s.roleClass(STAGE) === "stage" && s.roleClass(ADV) === "Advisor", "B4 classes");
  const RADV = { ...ADV, address: "mac-mini/Fable" }, RLEAD = { ...LEAD, address: "mac-mini/zeta-lead" };
  r = s.agentAlerts(s.agentAlerts(null, [pane("mac-mini/t9", RADV, "idle"), pane("mac-mini/t8", RLEAD, "idle")], all).seen,
    [pane("mac-mini/t9", RADV, "blocked"), pane("mac-mini/t8", RLEAD, "blocked")], all);
  ok(r.rings.length === 0, "B4 panes of another machine: " + JSON.stringify(r.rings));
  // B5
  const x = { terminal: "t7", address: "Supervisor", harness: "tt", sound: "blocked", toast: true };
  const t = s.agentToast(x);
  ok(t.title === "[tt] Supervisor needs you" && t.body === "" && eq(t.action, { name: "agent.focus", args: { terminal: "t7" } }), "B5 toast");
  ok(!("action" in s.agentToast({ ...x, terminal: "t1; rm" })), "B5 a bad terminal drops the action");
  console.log("PASS ring: a project role and an unlabelled pane never ring");'
ok '[ "$RC" = 0 ]' "B: $(grep FAIL "$T/out" | head -1)"
cat "$T/out"

# ---- E: the real main.js against a fixture Herdr ----------------------------------------------------
fresh
mkdir -p "$T/mod" "$HOME/.agent-comms/outbox/herdr/new" "$HOME/.agent-comms/outbox/herdr/done" || fail "E dirs"
cat > "$T/mod/loader.mjs" <<'EOF'
import * as m from "node:module";
const MAP = { herdr: "herdr.mjs", "gpui-kit": "gpui-kit.mjs", "gpui-base": "gpui-base.mjs" };
// registerHooks (node >= 22.15) runs in this thread; older nodes take the deprecated register().
if (m.registerHooks) m.registerHooks({ resolve(spec, ctx, next) {
  return MAP[spec] ? { url: new URL(MAP[spec], import.meta.url).href, shortCircuit: true } : next(spec, ctx);
} });
else m.register("./hooks.mjs", import.meta.url);
EOF
cat > "$T/mod/hooks.mjs" <<'EOF'
const MAP = { herdr: "herdr.mjs", "gpui-kit": "gpui-kit.mjs", "gpui-base": "gpui-base.mjs" };
export async function resolve(spec, ctx, next) {
  if (MAP[spec]) return { url: new URL(MAP[spec], import.meta.url).href, shortCircuit: true };
  return next(spec, ctx);
}
EOF
cat > "$T/mod/gpui-kit.mjs" <<'EOF'
export class View {}
export const div = () => ({});
EOF
cat > "$T/mod/gpui-base.mjs" <<'EOF'
export const h_flex = () => ({});
EOF
cat > "$T/mod/herdr.mjs" <<'EOF'
import { execFileSync } from "node:child_process";
import { readFile } from "node:fs/promises";
const S = globalThis.__herdr;
export const notify = (n) => { S.notify.push(n); return null; };
export const playSound = (x) => { S.sounds.push(x); return null; };
export const run = (...a) => { S.run.push(a); return null; };
export const exec = async (cmd, args) => {
  if (!args.every((a) => a.startsWith("-") || a.startsWith(process.env.HOME + "/"))) return { code: 1 };
  try { execFileSync(cmd, args); return { code: 0 }; } catch { return { code: 1 }; }
};
export const readTextFile = (p) => readFile(p, "utf8");
export const watchFolder = () => new Promise(() => {});
export const home = () => process.env.HOME;
export const theme = () => ({});
export const terminals = () => { S.tCalls++; return S.terminals; };
export const agents = () => { S.aCalls++; return S.agents; };
EOF
cat > "$T/mod/drive.mjs" <<'EOF'
import { writeFileSync, rmSync, readdirSync } from "node:fs";
const S = globalThis.__herdr = { notify: [], sounds: [], run: [], terminals: [], agents: [], tCalls: 0, aCalls: 0 };
const store = {};
globalThis.localStorage = { getItem: (k) => store[k] ?? null, setItem: (k, v) => { store[k] = v; } };
const ok = (c, m) => { if (!c) { console.log("FAIL " + m + " " + JSON.stringify({ n: S.notify, s: S.sounds, t: S.tCalls, a: S.aCalls })); process.exit(1); } };
const H = process.env.HOME + "/.agent-comms/outbox/herdr";
const { default: Mod } = await import("file://" + process.env.MOD + "/main.js");
const timers = [];
const cx = { timer: { every: (ms, f) => timers.push({ ms, f }) }, spawn: (f) => { f(cx); }, notify: () => {} };
const m = new Mod();
m.init({}, cx);
const idle = async () => { while (m.scanning) await new Promise((r) => setTimeout(r, 5)); };
const scan = async () => { await idle(); await m.scan(cx); await idle(); };
const tick = timers.find((t) => t.ms === 3000);
ok(tick, "an agent tick every 3 s");
const reset = () => { S.notify.length = 0; S.sounds.length = 0; S.tCalls = 0; S.aCalls = 0; };
const ring = (r) => { if (r === null) rmSync(H + "/ring.json", { force: true }); else writeFileSync(H + "/ring.json", JSON.stringify({ ring: r })); };
const entry = (id, terminal) => writeFileSync(`${H}/new/${id}.json`, JSON.stringify({ id, title: "[tt] decision",
  body: "x", action: { name: "agent.focus", args: { terminal } }, created_at: new Date().toISOString() }));
const SUP = { harness: "tt", kind: "role", address: "Supervisor" };
const LEAD = { harness: "tt", kind: "team", address: "zeta-lead", team: "zeta" };
const term = (address, labels, status) => ({ address, labels, status, state: "live", name: address });
await idle();

// E1: with the ring, the lead's entry is a silent strip item, the Supervisor's toasts and rings.
ring(["Supervisor", "Advisor"]); reset();
S.terminals = [term("t3", LEAD, "blocked"), term("t7", SUP, "blocked")];
entry("tt_zeta_r1_d-1", "t3"); entry("tt_release_k1", "t7");
await scan();
ok(S.notify.length === 1 && S.notify[0].action.args.terminal === "t7", "E1 one toast, for the Supervisor");
ok(S.sounds.length === 1 && S.sounds[0] === "blocked", "E1 one sound");
ok(m.list.some((i) => i.id === "tt_zeta_r1_d-1") && m.list.some((i) => i.id === "tt_release_k1"), "E1 both in the strip");
ok(readdirSync(H + "/new").filter((n) => n.endsWith(".json")).length === 0, "E1 both moved to done/");
console.log("PASS ring: TeamLead and stage entries silent, Supervisor entry sound and popup");

// E2: no ring file: both entries toast, no sound, no terminals() read.
ring(null); reset();
entry("tt_zeta_r1_d-2", "t3"); entry("tt_release_k2", "t7");
await scan();
ok(S.notify.length === 2 && S.sounds.length === 0 && S.tCalls === 0, "E2 today's toasts");

// E3: agent panes with the ring: a silent baseline, then the Supervisor rings once, the lead never.
ring(["Supervisor", "Advisor"]); reset();
S.terminals = [term("t3", LEAD, "idle"), term("t7", SUP, "idle")];
S.agents = [{ address: "t3", focused: true }, { address: "t7", focused: false }];
await tick.f(cx);
ok(S.sounds.length === 0 && S.notify.length === 0, "E3 baseline silent");
S.terminals = [term("t3", LEAD, "blocked"), term("t7", SUP, "blocked")];
await tick.f(cx);
ok(S.sounds.length === 1 && S.sounds[0] === "blocked" && S.notify.length === 1 && S.notify[0].title === "[tt] Supervisor needs you",
  "E3 the Supervisor rings once");
await tick.f(cx);
ok(S.sounds.length === 1 && S.notify.length === 1, "E3 no second ring");
console.log("PASS ring: agent panes ring by class, once per change, baseline silent");

// E4: no ring file: the tick reads no live data.
ring(null); reset();
await tick.f(cx);
ok(S.tCalls === 0 && S.aCalls === 0 && S.sounds.length === 0, "E4 no agent watch without the ring");
console.log("PASS ring: no ring file keeps today (toast, no sound, no agent watch)");

// E5: a settings-only change: [] silences, a ring that comes back starts from a silent baseline.
ring(["Supervisor"]); reset();
S.terminals = [term("t7", SUP, "idle")];
await tick.f(cx);
ring([]); S.terminals = [term("t7", SUP, "blocked")];
await tick.f(cx);
ok(S.sounds.length === 0 && S.notify.length === 0, "E5 an empty ring rings nothing");
ring(["Supervisor"]);
await tick.f(cx);
ok(S.sounds.length === 0, "E5 a ring that comes back is a silent baseline");
S.terminals = [term("t7", SUP, "done")];
await tick.f(cx);
ok(S.sounds.length === 1 && S.sounds[0] === "done", "E5 the next change rings");
console.log("E OK");
process.exit(0);
EOF
cap env MOD="$MOD" node --import "$T/mod/loader.mjs" "$T/mod/drive.mjs"
ok '[ "$RC" = 0 ] && grep -qx "E OK" "$T/out"' "E: $(grep FAIL "$T/out" | head -1)$(head -3 "$T/err")"
grep '^PASS ' "$T/out"

# ---- C: the waiting-Supervisor watch ----------------------------------------------------------------
# The scripted hc: ls → $T/hc.ls.json, get <t> → $T/hc.get.<t>.json; rc files per call, a sleep file
# stalls one get. Reached only through NOTIFY_HC_BIN.
cat > "$T/stub/hc" <<EOF
#!/usr/bin/env bash
echo "hc \$*" >> "$T/stub.log"
case "\$1" in
  ls) f="$T/hc.ls" ;;
  get) f="$T/hc.get.\$2" ;;
  *) exit 64 ;;
esac
[ ! -f "\$f.sleep" ] || sleep "\$(cat "\$f.sleep")" </dev/null >/dev/null 2>&1
r="\$(cat "\$f.rc" 2>/dev/null || echo 0)"
[ "\$r" != 0 ] || cat "\$f.json" 2>/dev/null || r=3
exit "\$r"
EOF
chmod +x "$T/stub/hc"
export NOTIFY_HC_BIN="$T/stub/hc" NOTIFY_HC_TIMEOUT=2
LEGACY="$ROOT/.claude/lib/tests/fixtures/legacy/notify.sh"
old() { cap env NOTIFY_TEST_LEGACY=1 bash "$LEGACY" "$@"; }
# sup <prefix> <handle> <status> [created] [name]: a Supervisor terminal in ls and get.
sup() {
  local ls="$T/hc.ls.json"
  [ -f "$ls" ] || echo '{"terminals": []}' > "$ls"
  jq --arg t "$2" --arg s "$3" --arg n "${5:-$1-supervisor}" '.terminals |= (map(select(.address != $t))
    + [{address: $t, name: $n, state: "live", status: $s, labels: null}])' "$ls" > "$ls.tmp" && mv "$ls.tmp" "$ls"
  jq -n --arg t "$2" --arg s "$3" --arg n "${5:-$1-supervisor}" --arg p "$1" --argjson c "${4:-1000}" \
    '{address: $t, name: $n, state: "live", status: {state: $s}, created_ms: $c,
      labels: {harness: $p, kind: "role", address: "Supervisor"}}' > "$T/hc.get.$2.json"
}
gone() {  # gone <handle> <rc>: removed from ls, its get exits rc
  jq --arg t "$1" '.terminals |= map(select(.address != $t))' "$T/hc.ls.json" > "$T/hc.ls.tmp" && mv "$T/hc.ls.tmp" "$T/hc.ls.json"
  echo "$2" > "$T/hc.get.$1.rc"
}
lead() {  # a blocked TeamLead terminal, which never counts
  sup tt t5 blocked 900 tt-zeta-lead
  jq '.labels = {harness: "tt", kind: "team", address: "zeta-lead", team: "zeta"}' "$T/hc.get.t5.json" > "$T/x" && mv "$T/x" "$T/hc.get.t5.json"
}
osa_reset() { rm -f "$T/osa.texts" "$T/osa.log"; }
waits() { cat "$T/osa.texts" 2>/dev/null | grep -c "waits for you" || true; }
sends() { cat "$T/osa.log" 2>/dev/null | grep -c . || true; }
wst() { cut -d' ' -f1 "$(OB)/state/$1.imessage" 2>/dev/null; }
wstf() { cut -d' ' -f1,2,4 "$(OB)/state/$1.imessage" 2>/dev/null; }
WCONF='{"ring": ["Supervisor"], "supervisor_wait_min": 60}'
M() { echo $(( $1 + $2 * 60 )); }
NIGHT="$(at '2026-11-15 23:00')"; MORNING="$(at '2026-11-16 07:00')"

# C1: sent once after the threshold.
fresh; osa_reset; cf "$WCONF" off; lead; sup tt t7 blocked
nt watch --now "$NOON"; ok '[ "$RC" = 0 ] && [ -z "$(ls "$(OB)/events" 2>/dev/null)" ]' "C1 no event at the start"
nt watch --now "$(M "$NOON" 59)"; ok '[ -z "$(ls "$(OB)/events")" ]' "C1 no event at 59 min"
nt watch --now "$(M "$NOON" 61)"
F="tt_waiting_supervisor-$NOON"
ok '[ "$RC" = 0 ] && [ -f "$(OB)/events/$F.json" ] && jq -e --arg i "tt:waiting:supervisor-$NOON" ".id == \$i and .event == \"supervisor_waiting\"" "$(OB)/events/$F.json" >/dev/null' \
  "C1 the event at 61 min"
ok '[ "$(wst "$F")" = submitted ] && grep -q "\[tt\] waiting — Supervisor waits for you for 61 min" "$T/osa.texts"' "C1 sent"
ok '[ "$(ls "$(OB)/events" | grep -c .)" = 1 ]' "C1 the lead's blocked pane raised nothing"
nt watch --now "$(M "$NOON" 70)"
ok '[ "$(ls "$(OB)/events" | grep -c .)" = 1 ] && [ "$(sends)" = 1 ]' "C1 one event, one send"
pass 'watch: waiting event sent once after the threshold'

# C1b: a bare watch takes NOTIFY_NOW once.
fresh; cf "$WCONF" off; sup tt t7 blocked
nt watch; ok '[ "$RC" = 0 ] && [ "$(jq -r .since "$(OB)/watch/tt.json")" = "$NOTIFY_NOW" ]' "C1b since is NOTIFY_NOW"

# C1c: a `roles.sh here` terminal (its own name) with the Supervisor labels.
fresh; osa_reset; cf "$WCONF" off; sup tt t9 blocked 1000 t9
nt watch --now "$NOON"; nt watch --now "$(M "$NOON" 61)"
ok '[ -f "$(OB)/events/$F.json" ] && [ "$(waits)" = 1 ]' "C1c a here terminal is watched"
pass 'watch: a here terminal with Supervisor labels is watched'

# C2: held in quiet hours, resolved when the pane moves on before quiet.end.
fresh; osa_reset; cf "$WCONF" off; sup tt t8 blocked
nt watch --now "$NIGHT"; FN="tt_waiting_supervisor-$NIGHT"
nt watch --now "$(M "$NIGHT" 65)"
ok '[ -f "$(OB)/events/$FN.json" ] && [ "$(wst "$FN")" = watch ] && [ "$(waits)" = 0 ]' "C2 held as watch in quiet hours"
sup tt t8 working
nt human_decision --project acme --team alfa --run r1 --decision d-1 --summary "Q?" --answer acme-alfa-lead --main "$T" --now "$MORNING"
ok '[ "$RC" = 0 ] && [ "$(waits)" = 0 ] && [ "$(wst "$FN")" = watch ]' "C2 another event's flush leaves it"
nt watch --now "$(M "$MORNING" 1)"
ok '[ -e "$(OB)/state/$FN.resolved" ] && [ "$(cut -d" " -f1,2 "$(OB)/state/$FN.imessage")" = "skipped resolved" ] && [ "$(waits)" = 0 ]' \
  "C2 resolved, never sent"
ok '[ ! -e "$(OB)/watch/tt.json" ]' "C2 the episode file is gone"
touch -t 202001010000 "$(OB)/events/$FN.json"; NOTIFY_KEEP_DAYS=0 nt list
ok '[ ! -e "$(OB)/events/$FN.json" ]' "C2 pruned once resolved"
pass 'watch: held in quiet hours, resolved when the pane moves on'

# C2b: still waiting after quiet hours → one message.
fresh; osa_reset; cf "$WCONF" off; sup tt t8 blocked
nt watch --now "$NIGHT"; nt watch --now "$(M "$NIGHT" 65)"
nt watch --now "$(M "$MORNING" 1)"
ok '[ "$(waits)" = 1 ] && [ "$(wst "$FN")" = submitted ]' "C2b sent after quiet hours"
pass 'watch: a still-waiting Supervisor is messaged after quiet hours'

# C2c: the older sender never sends a waiting event.
cap env -u NOTIFY_TEST_LEGACY bash "$LEGACY" flush
ok '[ "$RC" = 2 ]' "C2c the legacy fixture runs only in a test"
fresh; osa_reset; cf "$WCONF" off; sup tt t8 blocked
nt watch --now "$NIGHT"; nt watch --now "$(M "$NIGHT" 65)"
old flush --now "$MORNING"; old flush --now "$NOON"
ok '[ "$(waits)" = 0 ] && [ "$(wst "$FN")" = watch ]' "C2c the old flush left it"
pass 'watch: another flush never sends a held waiting event'

# C3: two prefixes resolve apart.
fresh; cf "$WCONF" off; sup tt t7 blocked; sup hd t6 blocked
nt watch --now "$NOON"; nt watch --now "$(M "$NOON" 61)"
FH="hd_waiting_supervisor-$NOON"
ok '[ -f "$(OB)/events/$F.json" ] && [ -f "$(OB)/events/$FH.json" ]' "C3 two events"
sup hd t6 idle; nt watch --now "$(M "$NOON" 66)"
ok '[ -e "$(OB)/state/$FH.resolved" ] && [ ! -e "$(OB)/state/$F.resolved" ] && [ -f "$(OB)/watch/tt.json" ]' "C3 only hd resolved"
pass 'watch: two prefixes resolve apart'

# C4: no republish after prune while the episode lasts.
fresh; osa_reset; cf "$WCONF" off; sup tt t7 blocked
nt watch --now "$NOON"; nt watch --now "$(M "$NOON" 61)"
rm -f "$(OB)/events/$F.json" "$(OB)/state/$F".*
s0="$(sends)"; nt watch --now "$(M "$NOON" 70)"
ok '[ -z "$(ls "$(OB)/events")" ] && [ "$(sends)" = "$s0" ]' "C4 nothing republished"
pass 'watch: no republish after prune while the episode lasts'

# C4b: a crash before `published` is recorded: the episode end still resolves the event.
fresh; osa_reset; cf "$WCONF" off; sup tt t8 blocked
nt watch --now "$NIGHT"; NOTIFY_CRASH_AT=published nt watch --now "$(M "$NIGHT" 65)"
ok '[ -f "$(OB)/events/$FN.json" ] && [ "$(jq -r .published "$(OB)/watch/tt.json")" = false ]' "C4b published not recorded"
sup tt t8 idle; nt watch --now "$(M "$MORNING" 1)"
ok '[ -e "$(OB)/state/$FN.resolved" ] && [ "$(waits)" = 0 ]' "C4b resolved by its id"
pass 'watch: a crash before published is still resolved'

# C5: hc unreadable: no episode or waiting state changes, the ordinary flush still runs.
snap() { (cd "$(OB)" && for f in watch/* "state/$FN.imessage"; do [ -f "$f" ] && printf '%s %s\n' "$f" "$(cksum < "$f")"; done); }
fresh; osa_reset; cf "$WCONF" off; sup tt t8 blocked
nt watch --now "$NIGHT"; nt watch --now "$(M "$NIGHT" 65)"
nt human_decision --project acme --team alfa --run r1 --decision d-2 --summary "Q?" --answer acme-alfa-lead --main "$T" --now "$(M "$NIGHT" 70)"
ok '[ "$(wst acme_alfa_r1_d-2)" = held ]' "C5 a decision held overnight"
before="$(snap)"; echo 1 > "$T/hc.ls.rc"
nt watch --now "$MORNING"
ok '[ "$RC" = 0 ] && grep -q "watch: hc" "$T/err" && [ "$(snap)" = "$before" ]' "C5 episodes and waiting state unchanged"
ok '[ "$(sends)" = 1 ] && [ "$(waits)" = 0 ] && [ "$(wst acme_alfa_r1_d-2)" = submitted ]' "C5 the held decision went out"
pass 'watch: unreadable hc changes nothing'

# C5c: a removed terminal (get exits 3, then 11) ends its episode; the other prefix stays.
for rc in 3 11; do
  fresh; cf "$WCONF" off; sup tt t7 blocked; sup hd t6 blocked
  nt watch --now "$NOON"; nt watch --now "$(M "$NOON" 61)"
  gone t6 "$rc"; : > "$T/stub.log"; nt watch --now "$(M "$NOON" 66)"
  ok '[ "$RC" = 0 ] && [ -e "$(OB)/state/$FH.resolved" ] && [ ! -e "$(OB)/watch/hd.json" ] && [ ! -e "$(OB)/state/$F.resolved" ] && [ -f "$(OB)/watch/tt.json" ]' \
    "C5c hd ends (get exit $rc)"
  ok 'grep -q "^hc get t6 " "$T/stub.log" && grep -q "^hc get t7 " "$T/stub.log"' "C5c both read (exit $rc)"
done
pass 'watch: a removed terminal ends its episode'

# C5d: sends that fail stay with the watch.
fresh; osa_reset; cf "$WCONF" off; sup tt t7 blocked
nt watch --now "$NOON"
echo 1 > "$T/osa.rc"; echo 'execution error: (-600)' > "$T/osa.err"
nt watch --now "$(M "$NOON" 61)"
ok '[ "$(wstf "$F")" = "watch -600 1" ]' "C5d a pre-send failure returns to watch"
s0="$(sends)"; old flush --now "$(M "$NOON" 62)"
ok '[ "$(sends)" = "$s0" ]' "C5d the old flush does not retry it"
nt watch --now "$(M "$NOON" 63)"; nt watch --now "$(M "$NOON" 64)"
ok '[ "$(wstf "$F")" = "failed -600 3" ]' "C5d the third failure is final"
s0="$(sends)"; nt watch --now "$(M "$NOON" 65)"; old flush --now "$(M "$NOON" 66)"
ok '[ "$(sends)" = "$s0" ]' "C5d no fourth try"
fresh; osa_reset; cf "$WCONF" off; sup tt t7 blocked
nt watch --now "$NOON"; echo 1 > "$T/osa.rc"
nt watch --now "$(M "$NOON" 61)"
ok '[ "$(wstf "$F")" = "outcome_unknown unknown" ]' "C5d an ambiguous failure is final"
s0="$(sends)"; nt watch --now "$(M "$NOON" 62)"; old flush --now "$(M "$NOON" 63)"
ok '[ "$(sends)" = "$s0" ]' "C5d an ambiguous failure is never re-sent"
fresh; osa_reset; cf "$WCONF" off; sup tt t7 blocked
nt watch --now "$NOON"; echo 3 > "$T/osa.sleep"
NOTIFY_SEND_TIMEOUT=1 nt watch --now "$(M "$NOON" 61)"
ok '[ "$(wstf "$F")" = "outcome_unknown timeout" ]' "C5d a timeout is final"
fresh; osa_reset; cf "$WCONF" off; sup tt t7 blocked
nt watch --now "$NOON"; NOTIFY_CRASH_AT=wsending nt watch --now "$(M "$NOON" 61)"
ok '[ "$RC" = 137 ] && [ "$(wst "$F")" = wsending ]' "C5d a crash in wsending"
s0="$(sends)"; nt watch --now "$(M "$NOON" 62)"; old flush --now "$(M "$NOON" 63)"
ok '[ "$(wstf "$F")" = "outcome_unknown interrupted" ] && [ "$(sends)" = "$s0" ]' "C5d interrupted, not re-sent"

# C5e: an explicit resolve of a held waiting event wins over a still-blocked pane.
fresh; osa_reset; cf "$WCONF" off; sup tt t8 blocked
nt watch --now "$NIGHT"; nt watch --now "$(M "$NIGHT" 65)"
nt resolve --project tt --key "supervisor-$NIGHT"; ok '[ "$(cat "$T/out")" = "resolved tt:waiting:supervisor-$NIGHT" ]' "C5e resolve --key"
nt watch --now "$(M "$MORNING" 1)"
ok '[ "$(cut -d" " -f1,2 "$(OB)/state/$FN.imessage")" = "skipped resolved" ] && [ "$(sends)" = 0 ]' "C5e never sent"

# C5f: the waiting state cannot be written: no event is exposed.
fresh; osa_reset; cf "$WCONF" off; sup tt t7 blocked
nt watch --now "$NOON"; NOTIFY_TEST_FAIL_STATE_LINK=1 nt watch --now "$(M "$NOON" 61)"
ok '[ ! -e "$(OB)/events/$F.json" ] && [ "$(jq -r .published "$(OB)/watch/tt.json")" = false ]' "C5f no event file"
old flush --now "$(M "$NOON" 62)"; ok '[ "$(sends)" = 0 ]' "C5f no send by either sender"

# C5g: a stalled get is unreadable; a live owner's watch lock is never reclaimed.
fresh; osa_reset; cf "$WCONF" off; sup tt t7 blocked
echo 5 > "$T/hc.get.t7.sleep"
nt watch --now "$NOON"
ok '[ "$RC" = 0 ] && grep -q "watch: hc unreadable" "$T/err" && [ ! -e "$(OB)/watch/tt.json" ]' "C5g a stalled get"
rm -f "$T/hc.get.t7.sleep"
mkdir "$(OB)/.watch.lock" && echo $$ > "$(OB)/.watch.lock/pid"; : > "$T/stub.log"
nt watch --now "$NOON"
ok '[ "$RC" = 0 ] && grep -qx "watch: busy" "$T/err" && [ ! -s "$T/stub.log" ] && [ -d "$(OB)/.watch.lock" ]' "C5g a live owner keeps the lock"
pass 'watch: a failed or interrupted send stays with the watch'

# C5b: a fresh lock without an owner's pid: busy, no hc call.
rm -rf "$(OB)/.watch.lock"; mkdir "$(OB)/.watch.lock"; : > "$T/stub.log"
nt watch --now "$NOON"
ok '[ "$RC" = 0 ] && grep -qx "watch: busy" "$T/err" && [ ! -s "$T/stub.log" ]' "C5b busy"
rm -rf "$(OB)/.watch.lock"

# C6: no alerts block: no watch at all.
fresh; cf - off; sup tt t7 blocked; rm -f "$T/stub.log"
nt watch --now "$NOON"
ok '[ "$RC" = 0 ] && [ ! -e "$(OB)/watch" ] && [ ! -e "$T/stub.log" ]' "C6 no watch without the block"

# ---- D: the notify kit with the wait on --------------------------------------------------------------
printf '#!/usr/bin/env bash\necho "launchctl $*" >> "%s/lctl.log"\n' "$T" > "$T/lctl"; chmod +x "$T/lctl"
export LAUNCHCTL_BIN="$T/lctl"
KIT="$ROOT/.claude/team/notify-kit/install.sh"
kit() { cap bash "$KIT" "$@"; }
PL() { echo "$HOME/Library/LaunchAgents/harness.notify-flush.plist"; }
CP() { echo "$HOME/.agent-comms/bin/notify.sh"; }
hsnap() { (cd "$HOME" && find . | sort | while IFS= read -r f; do if [ -f "$f" ]; then echo "$f $(cksum < "$f")"; else echo "$f"; fi; done); }
has() { grep -qF -- "$1" "$2"; }

# D1: the copy, the watch verb, the 5-minute interval beside quiet.end, hc's dir on PATH.
fresh; cf "$WCONF" off; sup tt t7 blocked
kit; ok '[ "$RC" = 0 ] && has "watch every 5 min, runs $(CP)" "$T/out"' "D1 kit install"
ok 'cmp -s "$(CP)" "$N" && [ "$(perm "$(CP)")" = 700 ] && [ "$(perm "$HOME/.agent-comms/bin")" = 700 ]' "D1 the copy"
ok 'has "<string>$(CP)</string><string>watch</string>" "$(PL)" && has "<key>StartInterval</key><integer>300</integer>" "$(PL)" && has "<key>Hour</key><integer>7</integer><key>Minute</key><integer>0</integer>" "$(PL)"' \
  "D1 the plist"
ok 'grep -q "<key>PATH</key><string>$T/stub:" "$(PL)"' "D1 hc on the job PATH"
! command -v plutil >/dev/null 2>&1 || ok 'plutil -lint "$(PL)" >/dev/null' "D1 plist lint"
cap env -u NOTIFY_NOW bash "$(CP)" watch
ok '[ "$RC" = 0 ] && [ "$(jq -r .since "$(OB)/watch/tt.json")" -gt 0 ]' "D1 the installed copy runs the watch on the clock"
pass 'kit: wait on installs the copy and the interval'

# D2: --check names what is stale about the job.
nt --check; ok 'grep -q "flush job: installed$" "$T/out"' "D2 installed"
printf x >> "$(CP)"; nt --check; ok 'grep -q "flush job: stale copy (re-run the kit installer)" "$T/out"' "D2 stale copy"
kit; sed -i.bak 's|<key>StartInterval</key><integer>300</integer>||' "$(PL)"; rm -f "$(PL).bak"
nt --check; ok 'grep -q "flush job: stale (supervisor wait set; re-run the kit installer)" "$T/out"' "D2 no interval"
cap env NOTIFY_HC_BIN=/nonexistent/hc PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$(command -v jq)")" bash "$KIT"
ok '[ "$RC" = 0 ] && has "no hc found — the watch cannot read Herdr" "$T/out"' "D2 the installer warns about hc"
nt --check; ok 'grep -q "flush job: stale (no hc on the job'"'"'s PATH)" "$T/out"' "D2 no hc on the job PATH"
pass 'kit: --check names a stale copy and a missing interval'

# D3: the wait off: today's plist, and rollback removes the copy too.
cf '{"ring": ["Supervisor"], "supervisor_wait_min": 0}' off
kit; ok '[ "$RC" = 0 ] && has "<string>$N</string><string>flush</string>" "$(PL)" && ! has StartInterval "$(PL)"' "D3 today's plist"
kit --rollback; ok '[ "$RC" = 0 ] && [ ! -e "$(PL)" ] && [ ! -e "$(CP)" ]' "D3 rollback removes the plist and the copy"

# D4: an invalid block: today's plist.
cf '{"ring": ["Boss"], "supervisor_wait_min": 60}' off
kit; ok '[ "$RC" = 0 ] && has "<string>$N</string><string>flush</string>" "$(PL)" && [ ! -e "$(CP)" ]' "D4 invalid block"
kit --rollback

# D5: a dry run writes nothing, with a ring file present and in a home with no outbox.
cf "$WCONF" off; nt list; ok '[ -e "$(RING)" ]' "D5 setup"
s0="$(hsnap)"; kit --dry-run; ok '[ "$RC" = 0 ] && has "would copy" "$T/out" && [ "$(hsnap)" = "$s0" ]' "D5 dry run with a ring file"
fresh; cf "$WCONF" off
s0="$(hsnap)"; kit --dry-run; ok '[ "$RC" = 0 ] && [ "$(hsnap)" = "$s0" ]' "D5 dry run with no outbox"

scan_home
[ ! -e "$T/sentinel.log" ] || fail "a bare hc on PATH was called"
echo "notify-alerts-test: OK"
