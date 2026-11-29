#!/usr/bin/env bash
# Contract test for #377 — the design gate runs a live comparison through the configured browser
# driver; a missing one is not-verified. Pins the gate's §6 (driver resolution, live targets,
# provenance, the /qa-verify skeleton deltas, the LIVE: forms, the verdict rule), the designer's
# tool line and output block, /check-implementation's 1d / 1e / 1.5 handling of not-verified and the
# probe's network-free mode. Text checks only: no browser, no network.
#
# Usage: bash .claude/lib/tests/design-gate-live-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"

FAILS=()
N=0
check() {  # check <rc> <what>
  N=$((N + 1))
  [ "$1" -eq 0 ] || FAILS+=("$2")
}
has() { grep -qF -- "$2" "$ROOT/$1"; }
lacks() { ! grep -qF -- "$2" "$ROOT/$1"; }
want() { has "$1" "$2"; check $? "$1: missing '$2'"; }
refuse() { lacks "$1" "$2"; check $? "$1: still contains '$2'"; }

D=.claude/commands/gates/design-quality-check.md
A=.claude/agents/orchestrator-designer.md
C=.claude/commands/check-implementation.md
P=.claude/lib/qa-probe.sh
for f in "$D" "$A" "$C" "$P"; do
  [ -f "$ROOT/$f" ]; check $? "$f: missing"
done

# ---- the gate: §6 live comparison, §8 volume, §9 verdict, CRITICAL rules -------------------
want "$D" '## 6. Live visual validation'
refuse "$D" '## 6. Live visual validation (Playwright MCP) — optional'
want "$D" 'bash .claude/lib/qa-probe.sh --browser-only'
want "$D" 'Phase 0 step 3b'
want "$D" '"Before the first browser row" steps 1–2'
want "$D" 'qa-script:begin'
want "$D" 'exactly three declared deltas'
want "$D" "page.on('pageerror')"
want "$D" 'touch width × 812'
want "$D" '`browser_launch — every driver`'
want "$D" 'lsof -nP -iTCP:<port> -sTCP:LISTEN -t'
want "$D" 'LIVE: static only — <reason>'
want "$D" 'LIVE: partial — missing <section>[/<locale>]/<tag>'
want "$D" 'provenance <worktree|not verified>'
want "$D" 'A live comparison that did not fully run is never `passed`'
want "$D" 'mcp__playwright__browser_close'
want "$D" 'required capture set'
want "$D" 'UNVERIFIED:'
want "$D" 'browser action refused: <action> — <reason>'
want "$D" 'A spawned designer returns every finding'
want "$D" 'design-s<i>[-l<j>]-<pointer|touch>[-ref]'
want "$D" '<base>-<tag>-viewport.png'
want "$D" 'per width a fresh navigation'
want "$D" 'built from `GAPS` only'
want "$D" 'touch/w768'
want "$D" 'missing reference <section>'
want "$D" '.claude/lib/design-render.sh'

# ---- the designer agent ------------------------------------------------------------------
want "$A" 'tools: Read, Glob, Grep, Bash, Skill, Write, mcp__playwright__*'
want "$A" 'LIVE_URLS'
want "$A" 'LIVE: <driver> — <n>/<n> captures'
want "$A" 'mcp__playwright__browser_close'
want "$A" 'ARTIFACTS_DIR'
want "$A" 'UNVERIFIED:'
want "$A" 'browser action refused'
refuse "$A" 'it never loops (nothing mechanical to fix) and never blocks'
refuse "$A" '__browser_navigate'
refuse "$A" 'chromium.launch('

# ---- /check-implementation 1d / 1e / 1.5 -------------------------------------------------
want "$C" 'LIVE_URLS: <section>=<url>'
want "$C" 'design `not-verified` with GAPS'
want "$C" 'design `passed`/`skipped`/`not-verified`'
want "$C" 'and **all** design-gate'
want "$C" '`UNVERIFIED:` findings are never fed to `FOCUS`'
want "$C" 'never looped on when it carries no GAPS'
refuse "$C" 'and never looped on (nothing mechanical to fix)'
want "$C" 'counts as `passed` only with a full `LIVE:` line'
refuse "$C" 'design `passed`/`skipped`), and only if'

# ---- the probe's network-free mode -------------------------------------------------------
want "$P" '--browser-only'

for f in "${FAILS[@]+"${FAILS[@]}"}"; do echo "FAIL [$f]"; done
[ "${#FAILS[@]}" -eq 0 ] || exit 1
echo "design-gate-live-test: OK ($N checks)"
