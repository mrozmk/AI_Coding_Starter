#!/usr/bin/env bash
# Offline contract test of the executable-proof rule (#375): every behaviour criterion carries an
# executable proof through the user's entry point, a bug fix starts with a repro test red before
# the fix, and `manual` survives only with a reason as a `WARN` row. It pins the rule in
# `.agents/reference/executable-proof.md` and its application in /plan-feature, /execute,
# /gates:verify-implementation, /check-implementation, /quick-change, the team prompts,
# team-mode.md, regression.md and the starter-sync playbook.
# Text checks only — nothing is spawned.
#
# Usage: bash .claude/lib/tests/executable-proof-contract-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
command -v python3 >/dev/null 2>&1 || { echo "executable-proof-contract-test: FAIL — python3 missing"; exit 1; }
python3 - "$ROOT" <<'PY'
import os, sys

root = sys.argv[1]
fails, checks = [], 0

def read(rel):
    global checks
    checks += 1
    try:
        with open(os.path.join(root, rel), encoding="utf-8") as f:
            return f.read()
    except OSError:
        fails.append(f"{rel}: missing")
        return ""

def check(ok, what):
    global checks
    checks += 1
    if not ok:
        fails.append(what)

def between(text, start, end=None):
    """Fail closed: a missing end marker is a failure, never a slice widened to end of file."""
    i = text.find(start)
    if i < 0:
        return ""
    if end is None:
        return text[i:]
    j = text.find(end, i + len(start))
    check(j >= 0, f"slice {start!r} … {end!r}: end marker not found")
    return text[i:j] if j >= 0 else ""

def has(text, rel, *needles):
    for n in needles:
        check(n in text, f"{rel}: lacks {n!r}")

GRAMMAR = "Proof: manual — <what a human observes, and where> — reason: <why no executable proof exists>"

EP = ".agents/reference/executable-proof.md"
ep = read(EP)
check(ep.startswith("# Reference: executable proof of behaviour criteria\n"), f"{EP}: wrong title")
for h in ("## 1. Behaviour criterion", "## 2. Entry point per surface",
          "## 3. The test runner starts the app", "## 4. Errors count",
          "## 5. Bug fix — repro first", "## 6. Manual — only with a reason",
          "## 7. Who checks what"):
    check(f"\n{h}\n" in ep, f"{EP}: lacks heading {h!r}")
has(ep, EP, "main flow plus one edge",
    "new console errors, failed requests and unexpected responses ≥ 400",
    "is not a session starting the app", "red for the defect before the fix, green after",
    GRAMMAR, "why this criterion's entry point cannot be exercised", "no E2E runner", "it takes time")
check(any("`Proof: none" in l and "no executable proof" in l for l in ep.splitlines()),
      f"{EP}: `Proof: none` is not declared no executable proof")

PF = ".claude/commands/plan-feature.md"
pf = read(PF)
has(pf, PF, GRAMMAR)
per = between(pf, "**Per criterion (every project size):**", "### Core Functions")
has(per, PF + " Per criterion", "an **entry-point** test for every behaviour criterion",
    "executable-proof.md", "extra coverage only")
s51f = between(pf, "### Step 5.1f", "### Step 5.2")
has(s51f, PF + " Step 5.1f",
    "7. it is behavioural and has no executable proof through the user's entry point",
    "8. it is a UI behaviour criterion whose E2E proof does not cover the main flow plus one edge",
    "9. it fixes a bug and its proof is not a repro test ordered before the fix",
    "has no executable proof through the entry point",
    "a tagged criterion without an entry-point `Proof: test`")
lvl1 = between(pf, "### Level 1: Automated", "### Level 2")
has(lvl1, PF + " Level 1", "the invocation that runs every entry-point proof case")
lvl2 = between(pf, "### Level 2: Manual Validation", "## ACCEPTANCE CRITERIA")
has(lvl2, PF + " Level 2", "`none — every criterion has an executable proof`")

EX = ".claude/commands/execute.md"
ex = read(EX)
has(ex, EX, "**Entry-point proofs.**", "never start the app from the session", "executable-proof.md")
s25 = between(ex, "### 2.5 Validate User-Facing Flows", "> **Never tick")
has(s25, EX + " §2.5", "**A runner-owned proof settles this section.**", "is not an executable proof",
    "entry-point test proof is still written and run")

VI = ".claude/commands/gates/verify-implementation.md"
vi = read(VI)
lines = vi.splitlines()
check(any(l.startswith("| `unconfirmed` (no executable proof) |") and l.endswith("| `BLOCK` (High) |")
          for l in lines), f"{VI}: lacks the no-executable-proof BLOCK row")
check(any(l.startswith("| `unconfirmed` (declared manual) |") and l.endswith("| `WARN` (Medium) |")
          for l in lines), f"{VI}: lacks the declared-manual WARN row")
has(vi, VI, "**Entry point.**", "in this session's §3 run", "**UI main flow and edge.**",
    "**Re-declare the proof.**", "**Scenario beside a test.**", "`unconfirmed — repro not shown red`",
    "`unconfirmed — no executable proof`", "whose test row would otherwise be `met`",
    "unexpected responses ≥ 400")
deferred = [l for l in lines if l.startswith("| `deferred` |")]
check(len(deferred) == 1 and "`Proof: manual`, `Proof: none — <why>`" not in deferred[0],
      f"{VI}: the deferred row still takes manual/none proofs")
s3 = between(vi, "## 3. Quality Gates", "## 4.")
has(s3, VI + " §3", "**Level 1 proof invocations.**")
s6 = between(vi, "## 6. Plan-Specific Validation", "## 7. Final Verdict")
has(s6, VI + " §6", "does not start the app from this checkout", "decided before the weakest-verdict rule",
    "replaces the invalid `Proof:` line", "no E2E runner configured")

CI = ".claude/commands/check-implementation.md"
ci = read(CI)
has(ci, CI, "**Re-declare the proof.**", "only the `Proof:` lines",
    "takes the `re-declare the proof` rows out of the fix list", "Codex never writes under `.agents/`")
rep = [l for l in ci.splitlines() if l.startswith("- Acceptance criteria: <the gate's")]
check(len(rep) == 1 and "evidence starts `manual —`" in rep[0],
      f"{CI}: Step 3 report does not list declared-manual rows to check by hand")

QC = ".claude/commands/quick-change.md"
qc = read(QC)
has(qc, QC, GRAMMAR, "**The declared proof runs here.**",
    "plus the invocation that runs the criterion's entry-point proof")
p2 = between(qc, "## Phase 2 — ", "## Phase 3 — ")
has(p2, QC + " Phase 2", "**Proof self-check — before the brief, with or without Codex.**",
    "executable-proof.md")

for rel in (".claude/team/prompts/planner.md", ".claude/team/prompts/coder.md"):
    has(read(rel), rel, "executable-proof.md", "repro test")
CO = ".claude/team/prompts/coder.md"
has(read(CO), CO, "no app started by this session")
CL = ".claude/team/prompts/cli.md"
has(read(CL), CL, "executable-proof.md", "repro test first", "proof: <test file> :: <case> — passed")
QA = ".claude/team/prompts/qa.md"
has(read(QA), QA, "evidence starts `manual —`",
    "manual check: <the plan's what-and-where> — reason: <its reason>",
    "is never also under `To check by hand:`")

TM = ".agents/reference/team-mode.md"
tm = read(TM)
s9 = between(tm, "## 9. Never in team mode")
has(s9, TM + " §9", "is not a session starting the app", "executable-proof.md")
s7 = between(tm, "## 7. QA report", "## 8. ")
has(s7, TM + " §7", "— reason: <reason>")

RG = ".agents/reference/regression.md"
rg = read(RG)
has(rg, RG, "also carries an entry-point `Proof: test`", "the scenario's status is evidence only",
    "no app started by the session")
for gone in ("Without regression, `manual` as before",
             "proves its user-visible criteria `manual` as without regression"):
    check(gone not in rg, f"{RG}: still contains {gone!r}")

SP = ".claude/starter-sync-playbook.md"
sp = read(SP)
has(sp, SP, "`.agents/reference/executable-proof.md` — **the same explicit exception**")
cat_c = [l for l in sp.splitlines() if l.startswith("- `.agents/sources/`, `.agents/specs/`")]
check(len(cat_c) == 1 and "`.agents/reference/executable-proof.md`" in cat_c[0],
      f"{SP}: Category C exceptions omit executable-proof.md")

for f in fails:
    print(f"FAIL [{f}]")
if fails:
    print(f"executable-proof-contract-test: FAIL ({len(fails)} of {checks} checks)")
    sys.exit(1)
print(f"executable-proof-contract-test: PASS ({checks} checks)")
PY
