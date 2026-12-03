"""Merge policy of a team run (#452 observe, #453 enforce): the core behind team-merge-policy.sh.

Usage: python3 -I team_merge_policy.py policy <root> [--gate]
       python3 -I team_merge_policy.py evaluate <in.json> <record-path|->
       python3 -I team_merge_policy.py sent <record-path> <team> merge-<n>
`policy` prints one JSON line — {"state": "off"} | {"state": "on", …} | {"state": "error", …} — with
teams.policy.merge read only from the verified origin/<Trunk> (trunk_trust), never the working tree;
`--gate` requires origin to answer (a publication gate). `evaluate` reads the wrapper's input, builds
each half's candidate tree in an isolated bare repository, applies the rules, under `enforce` binds
the revision and issues or reuses the decision card, writes the record atomically under the per-team
lock (`-` writes none) and prints the MERGE-POLICY lines — or, with `gate` in the input, the one
`merge policy: …` verdict line; with `answer` in the input it records the Operator's typed answer.
Exit: plain step 0 whatever the outcome · gate 0 pass, 1 refused · answer 0 recorded, 3 not an enforce
policy, 4 no such current card, 7 no matching typed line · sent 0, 3 record unreadable, 4 not the
current card · 2 usage.
"""
import datetime
import fcntl
import fnmatch
import glob
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
# Local imports below: never write __pycache__ into the project (callers run python3 -I, not -B).
sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "trunk-trust"))
sys.path.insert(0, HERE)
import team_overlap as ov  # noqa: E402
import trunk_trust as tt  # noqa: E402
from team_settings_diff import is_settings  # noqa: E402

PROFILE = ".claude/project-profile.json"
SUITE = ".claude/lib/tests/team-suite.sh"
SMOKE = ".claude/lib/tests/team-smoke.sh"
SHIPPED = ("gate", "settings", "guards", "ci", "removed-gate", "test-skip")
OPTIONAL = ("sensitive-paths", "size", "run-mode")
TS = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")

GATE = [".claude/lib/team-merge-policy.sh", ".claude/lib/team_merge_policy.py", ".claude/lib/team-merge-check.sh",
        ".claude/lib/team-integrate*.sh", ".claude/lib/team-automerge-check.sh", ".claude/lib/team-starter-land.sh",
        ".claude/lib/team_settings_diff.py", ".claude/lib/team-overlap.sh", ".claude/lib/team_overlap.py",
        ".claude/lib/team_prompt_classes.py", ".claude/lib/trunk-trust/**", ".claude/lib/branch-model.sh",
        # The answer path (#453): the transcript reader, the profile that picks the transcript's config
        # dir and the ADO completion route — a change to how an Operator answer is recognised always asks.
        ".claude/lib/team-evidence.sh", ".claude/lib/team-mandate.sh", ".claude/lib/team-lead-lib.sh",
        ".claude/lib/team-lib.sh", ".claude/lib/team-profile.sh", ".claude/claude-profile",
        ".claude/commands/pr-merge.md"]
SETTINGS = [".claude/team/sessions/**", ".claude/team/roles.json"]
GUARDS = [".claude/hooks/**", "**/guard-*", "**/guard_*", ".claude/team/stage-hooks.json",
          ".claude/lib/team-run*.sh", ".claude/lib/team-lib.sh", ".claude/lib/team-validate.sh",
          ".claude/lib/team-verdict.sh", ".claude/lib/team-lead*.sh", ".claude/lib/team-answer*.sh",
          ".claude/lib/team-pr*.sh", ".claude/lib/team-mandate.sh", ".claude/lib/team-delegate.sh",
          ".claude/lib/team-clearance.sh", ".claude/lib/team_prompt_authority.py",
          ".claude/lib/team_prompt_check.py", ".claude/lib/team_prompt_settings.py"]
CI = [".github/**"]
TEST_BASE = ["*.test.*", "*.spec.*", "*_test.*", "test_*.py", "*-test.sh", "*-smoke.sh"]
TEST_DIR = [".claude/lib/tests/*", "tests/*", "*/tests/*", "*/test/*", "*/__tests__/*"]
FIXTURE_DIRS = ("fixtures", "__fixtures__")
SKIPS = [re.compile(p) for p in (
    r"\b(it|test|describe|suite)\.skip\s*\(", r"\bx(it|test|describe)\s*\(", r"\bskip\s*:\s*true\b",
    r"@pytest\.mark\.skip", r"@unittest\.skip", r"\bpytest\.skip\s*\(", r"\.skipTest\s*\(",
    r"\bt\.Skip(Now)?\s*\(")]
DIFF = ["-c", "diff.renames=false", "diff", "--no-ext-diff", "--no-textconv", "--no-color"]


class Invalid(Exception):
    pass


class Blocked(Exception):
    pass


def match(path, glob):
    # `*` crosses `/`; case-folded like is_settings (the main checkout's FS is case-insensitive).
    return fnmatch.fnmatchcase(path.lower(), glob.lower())


def any_match(path, globs):
    return any(match(path, g) for g in globs)


def is_test(path):
    # A file under a fixtures/ directory is test data, not a test: deleting or editing one removes or
    # skips no gate (measured on real history — tests/fixtures/** deletions were the only noise).
    if any(seg in FIXTURE_DIRS for seg in path.lower().split("/")[:-1]):
        return False
    return any_match(os.path.basename(path), TEST_BASE) or any_match(path, TEST_DIR)


# ---- policy ---------------------------------------------------------------------------------------

def strlist(v):
    return isinstance(v, list) and len(v) > 0 and all(isinstance(e, str) and e for e in v)


def plain(d):
    return {k: v for k, v in d.items() if not k.startswith("_")}


def validate(merge, policy):
    """→ the validated policy fields; Invalid names the first problem (spec → Policy shape)."""
    if not isinstance(merge, dict):
        raise Invalid("teams.policy.merge is not an object")
    extra = [k for k in plain(merge) if k not in ("mode", "rules")]
    if extra:
        raise Invalid("unknown key %s" % extra[0])
    mode = merge.get("mode")
    if mode not in ("off", "observe", "enforce"):
        raise Invalid("mode must be off, observe or enforce")
    given = merge.get("rules", {})
    if not isinstance(given, dict):
        raise Invalid("rules is not an object")
    rules, project, sens = {r: True for r in SHIPPED}, {}, None
    for rid, v in plain(given).items():
        if rid in SHIPPED:
            if not isinstance(v, bool):
                raise Invalid("%s must be true or false" % rid)
            if rid == "gate" and not v:
                raise Invalid("gate cannot be switched off")
            if not v:
                del rules[rid]
        elif rid == "sensitive-paths":
            if not isinstance(v, bool):
                raise Invalid("sensitive-paths must be true or false")
            if v:
                sens = policy.get("sensitive_paths") if isinstance(policy, dict) else None
                if not strlist(sens):
                    raise Invalid("sensitive-paths needs a non-empty teams.policy.sensitive_paths list")
                rules[rid] = True
        elif rid == "size":
            n = v.get("max_changed_lines") if isinstance(v, dict) else None
            if not isinstance(v, dict) or list(plain(v)) != ["max_changed_lines"] \
                    or isinstance(n, bool) or not isinstance(n, int) or n < 1:
                raise Invalid("size needs {max_changed_lines: <int >= 1>}")
            rules[rid] = {"max_changed_lines": n}
        elif rid == "run-mode":
            if not isinstance(v, dict) or list(plain(v)) != ["modes"] or not strlist(v["modes"]):
                raise Invalid("run-mode needs {modes: [<mode>, …]}")
            rules[rid] = {"modes": v["modes"]}
        else:
            if not isinstance(v, dict) or list(plain(v)) != ["paths"] or not strlist(v["paths"]):
                raise Invalid("project rule %s needs {paths: [<glob>, …]}" % rid)
            project[rid] = {"paths": v["paths"]}
    order = [r for r in SHIPPED if r in rules] + [r for r in OPTIONAL if r in rules] + sorted(project)
    rules.update(project)
    src = plain(merge)
    if sens is not None:
        src = dict(src, sensitive_paths=sens)
    digest = hashlib.sha256(json.dumps(src, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    return {"mode": mode, "rules": rules, "rule_ids": order, "project": sorted(project),
            "sensitive_paths": sens, "digest": "sha256:" + digest}


def legacy_layout(root, sha):
    """origin's default branch names no Trunk: no branch-model.sh there, or no Trunk in its CLAUDE.md
    Branch model — decided by the files, never by a refusal's wording."""
    if ov.git(root, "cat-file", "-e", "%s:.claude/lib/branch-model.sh" % sha, ok=(0, 1, 128))[0] != 0:
        return True
    rc, text = ov.git(root, "show", "%s:CLAUDE.md" % sha, ok=(0, 128))
    return not effective_trunk(text if rc == 0 else None)


def trunk_at(root, gate):
    """(sha, label) the policy is read at. A gate needs origin's answer (the default_branch call inside
    verified_trunk is the one that counts); the legacy layout reads the online-verified default branch.
    The plain step keeps #452's read and falls back to the same legacy read."""
    if gate:
        dsha, d, online = tt.default_branch(root, refresh=True)
        if not online:
            raise tt.Refused("origin did not answer — a publication gate needs the trunk verified online")
        if legacy_layout(root, dsha):
            return dsha, "origin/%s" % d
        return tt.verified_trunk(root, refresh=True, require_online=True)
    try:
        return tt.verified_trunk(root, refresh=True)
    except tt.Refused:
        dsha, d, _ = tt.default_branch(root)
        if legacy_layout(root, dsha):
            return dsha, "origin/%s" % d
        raise


def read_policy(root, gate=False):
    try:
        sha, label = trunk_at(root, gate)
        if not ov.git(root, "ls-tree", sha, "--", PROFILE)[1].strip():
            return {"state": "off"}
        raw = ov.git_bytes(root, "cat-file", "blob", "%s:%s" % (sha, PROFILE))[1]
    except (tt.Refused, ov.GitFail) as e:
        return {"state": "error", "reason": "trunk unreadable: %s" % e}
    try:
        prof = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        return {"state": "error", "reason": "trunk unreadable: profile on %s is not UTF-8 JSON" % label}
    teams = prof.get("teams") if isinstance(prof, dict) else None
    policy = teams.get("policy") if isinstance(teams, dict) else None
    merge = policy.get("merge") if isinstance(policy, dict) else None
    if merge is None or (isinstance(merge, dict) and merge.get("mode") == "off"):
        return {"state": "off"}
    try:
        v = validate(merge, policy)
    except Invalid as e:
        mode = merge.get("mode") if isinstance(merge, dict) else None
        return {"state": "error", "reason": "policy invalid: %s" % e, "mode": mode if isinstance(mode, str) else None,
                "trunk": label, "trunk_sha": sha}
    v.update(state="on", trunk=label, trunk_sha=sha)
    return v


# ---- reading a candidate as data ------------------------------------------------------------------

def effective_trunk(text):
    """The Trunk value branch-model.sh would read (its `load`/`field`/`names`), without running it:
    the first code span of `**Trunk:**` inside `### Branch model`; None when there is none."""
    if text is None:
        return None
    on = False
    for line in text.split("\n"):
        if not on:
            on = re.match(r"### Branch model\s*$", line) is not None
            continue
        if line.startswith("#"):
            break
        if re.match(r"\s*>", line):
            continue
        for i, seg in enumerate(line.split(" · **")):
            s = seg if i == 0 else "**" + seg
            if s.startswith("**Trunk:**"):
                m = re.search(r"`([^`]*)`", s[len("**Trunk:**"):].split(" — ")[0])
                return m.group(1) if m else ""
    return None


def code_lines(text, path):
    """→ the file's lines with string literals and comments blanked, positions kept: one pass over
    the whole file, so a marker inside an earlier-opened comment or multi-line string is not code."""
    hashy = path.lower().endswith((".py", ".sh", ".bash"))
    py = path.lower().endswith(".py")
    out, i, n, st = [], 0, len(text), None
    while i < n:
        c = text[i]
        if st is None:
            if hashy and c == "#":
                st = "\n"
            elif not hashy and text.startswith("//", i):
                st = "\n"
            elif not hashy and text.startswith("/*", i):
                st = "*/"
            elif py and (text.startswith('"""', i) or text.startswith("'''", i)):
                st = text[i:i + 3]
                out.append("   ")
                i += 3
                continue
            elif c in "\"'`":
                st = c
            else:
                out.append(c)
                i += 1
                continue
            out.append(" ")
            i += 1
            continue
        if c == "\n":
            out.append("\n")
            i += 1
            if st == "\n" or st in "\"'":  # a line comment or an unclosed one-line string ends here
                st = None
            continue
        if st in "\"'`" and c == "\\":
            out.append(" " if i + 1 >= n or text[i + 1] == "\n" else "  ")
            i += 2 if i + 1 < n and text[i + 1] != "\n" else 1
            continue
        if len(st) > 1 and st != "\n" and text.startswith(st, i):
            out.append(" " * len(st))
            i += len(st)
            st = None
            continue
        if len(st) == 1 and st != "\n" and c == st:
            st = None
        out.append(" ")
        i += 1
    return "".join(out).split("\n")


def profile_json(raw):
    """→ (ok, parsed) — ok False when present but not strict UTF-8 JSON (the trunk read's rule)."""
    if raw is None:
        return True, None
    try:
        return True, json.loads(raw.decode("utf-8"))
    except ValueError:  # UnicodeDecodeError included
        return False, None


def dig(d, *keys):
    for k in keys:
        d = d.get(k) if isinstance(d, dict) else None
    return d


def suite_names(text):
    """→ {name: source path} of the suite inventory (team-suite.sh STANDALONE and KNOWN literals)."""
    names = {}
    if text is None:
        return names
    m = re.search(r"^STANDALONE=\((.*?)\)", text, re.M | re.S)
    if m:
        names.update((w, SUITE) for w in m.group(1).split())
    for line in text.split("\n"):
        k = re.match(r'\s*KNOWN="(.*)"\s*$', line)
        if k:
            names.update((w, SUITE) for w in k.group(1).split() if not w.startswith("$"))
    return names


def smoke_parts(text):
    out = {}
    for line in (text or "").split("\n"):
        m = re.match(r" *all\) parts=\((.*)\) ;;$", line)
        if m:
            out.update((w, SMOKE) for w in m.group(1).split())
    return out


class Half:
    """One half's facts, read in an isolated bare repository whose alternates are the half's object
    store: the repository's config (a merge driver) never takes part and no object lands in it."""

    def __init__(self, h, tmp):
        self.name, self.h, self.tmp = h["name"], h, tmp
        objs = ov.git(h["repo"], "rev-parse", "--path-format=absolute", "--git-path", "objects")[1].strip()
        ov.git(tmp, "init", "--bare", "-q", "--template=", tmp)
        os.makedirs(os.path.join(tmp, "objects", "info"), exist_ok=True)
        with open(os.path.join(tmp, "objects", "info", "alternates"), "w", encoding="utf-8") as fh:
            fh.write(objs + "\n")
        self.source = h.get("source") or ""
        if h["kind"] == "candidate":
            self.base = h["target"]
            rc, out = self.g("--attr-source", self.base, "merge-tree", "--write-tree", "--no-messages",
                             self.base, self.source, ok=(0, 1))
            if rc == 1:
                raise Blocked("merge conflict (%s)" % self.name)
            self.tree = out.split("\n", 1)[0].strip()
        elif h.get("M"):
            m = h["M"]
            if self.g("rev-parse", "--verify", "-q", m + "^2", ok=(0, 1))[0] != 0:
                raise ov.GitFail("%s M %s is not a merge commit" % (h.get("from") or "receipt", m[:12]))
            # A hand recovery names its base (the fetched origin/main a reconciled merge sits on).
            self.base = self.rev(h["merge_base"] + "^{commit}") if h.get("merge_base") else self.rev(m + "^1")
            self.tree = self.rev(m + "^{tree}")
            if not self.source:
                self.source = self.rev(m + "^2")
            elif h.get("from") == "merge" and self.g("merge-base", "--is-ancestor", self.source, m, ok=(0, 1))[0] != 0:
                raise Blocked("starter merge does not contain the worktree tip")
        else:  # a fast-forward landing: what was published is base..tip
            self.base = self.rev(h["base"] + "^{commit}")
            self.tree = self.rev(self.source + "^{tree}")
        if not self.tree:
            raise ov.GitFail("no candidate tree for %s" % self.name)
        z = self.g(*DIFF, "--name-only", "--no-renames", "-z", self.base, self.tree)[1]
        self.paths = sorted(p for p in z.split("\0") if p)
        # Rename-aware: a test moved to another test path is no removed gate; one moved to a path that
        # is not a test (out of the test dirs, under fixtures/) is.
        self.deleted = sorted(e["old"] for e in ov.name_status(tmp, self.base, self.tree, None)
                              if e["status"] == "D"
                              or (e["status"] == "R" and is_test(e["old"]) and not is_test(e["new"])))
        self.lines = 0
        for rec in self.g(*DIFF, "--numstat", "--no-renames", "-z", self.base, self.tree)[1].split("\0"):
            parts = rec.split("\t")
            if len(parts) >= 2:
                self.lines += sum(int(x) for x in parts[:2] if x.isdigit())
        self.added = {}
        if any(is_test(p) for p in self.paths):
            for e in ov.delta(tmp, self.base, self.tree):
                if e.get("new") and is_test(e["new"]) and not e["binary"] and e["added"]:
                    self.added[e["new"]] = [ln for ln, _ in e["added"]]

    def g(self, *args, ok=(0,)):
        return ov.git(self.tmp, "--git-dir=" + self.tmp, *args, ok=ok)

    def rev(self, spec):
        out = self.g("rev-parse", "--verify", "-q", spec, ok=(0, 1))[1].strip()
        if not out:
            raise ov.GitFail("cannot resolve %s (%s)" % (spec, self.name))
        return out

    def raw(self, rev, path):
        if self.g("rev-parse", "--verify", "-q", "%s:%s" % (rev, path), ok=(0, 1, 128))[0] != 0:
            return None
        return ov.git_bytes(self.tmp, "--git-dir=" + self.tmp, "cat-file", "blob", "%s:%s" % (rev, path))[1]

    def text(self, rev, path):
        raw = self.raw(rev, path)
        return None if raw is None else raw.decode("utf-8", "replace")


# ---- rules ----------------------------------------------------------------------------------------

def rule_hits(half, pol, run_mode):
    """→ {rule id: (paths, details)} for one half; the size rule is summed by the caller."""
    rules, hits = pol["rules"], {}

    def add(rule, path, detail=None):
        ps, ds = hits.setdefault(rule, ([], []))
        if path and path not in ps:
            ps.append(path)
        if detail and detail not in ds:
            ds.append(detail)

    for p in half.paths:
        if any_match(p, GATE):
            add("gate", p)
        if is_settings(p) or any_match(p, SETTINGS):
            add("settings", p)
        if any_match(p, GUARDS):
            add("guards", p)
        if any_match(p, CI):
            add("ci", p)
        if rules.get("sensitive-paths") and any_match(p, pol["sensitive_paths"]):
            add("sensitive-paths", p)
        for rid in pol["project"]:
            if any_match(p, rules[rid]["paths"]):
                add(rid, p)
    if PROFILE in half.paths:
        okb, pb = profile_json(half.raw(half.base, PROFILE))
        okc, pc = profile_json(half.raw(half.tree, PROFILE))
        # Canonical JSON, not ==: Python takes true == 1, and validate() tells them apart.
        key = lambda d: json.dumps([dig(d, "teams", "policy", "merge"), dig(d, "teams", "policy", "sensitive_paths")],
                                   sort_keys=True)
        if not okc or not okb or key(pb) != key(pc):
            add("gate", PROFILE)
        gb, gc = dig(pb, "teams", "batch_gate", "gates"), dig(pc, "teams", "batch_gate", "gates")
        if isinstance(gb, dict) and isinstance(gc, dict):
            for g in sorted(k for k in gb if k in gc and not k.startswith("_")):
                sb, sc = dig(gb, g, "skip"), dig(gc, g, "skip")
                sb = sb if isinstance(sb, list) else []
                for x in (sc if isinstance(sc, list) else []):
                    if x not in sb:
                        add("removed-gate", PROFILE, "batch-gate %s skip +%s" % (g, x))
    if "CLAUDE.md" in half.paths and \
            effective_trunk(half.text(half.base, "CLAUDE.md")) != effective_trunk(half.text(half.tree, "CLAUDE.md")):
        add("gate", "CLAUDE.md")
    for p in half.deleted:
        if is_test(p):
            add("removed-gate", p)
    for path, reader in ((SUITE, suite_names), (SMOKE, smoke_parts)):
        if path in half.paths:
            tb, tc = half.text(half.base, path), half.text(half.tree, path)
            if tb is not None and tc is not None:
                was, now = reader(tb), reader(tc)
                for name in sorted(set(was) - set(now)):
                    add("removed-gate", was[name], "step %s" % name)
    for path, numbers in sorted(half.added.items()):
        code = code_lines(half.text(half.tree, path) or "", path)
        if any(0 < ln <= len(code) and any(r.search(code[ln - 1]) for r in SKIPS) for ln in numbers):
            add("test-skip", path)
    if half.name == "project" and isinstance(rules.get("run-mode"), dict) and run_mode in rules["run-mode"]["modes"]:
        add("run-mode", None, "mode %s" % run_mode)
    return {r: v for r, v in hits.items() if r in rules}


# ---- the ledger: per-team lock, card counter, previous record --------------------------------------

def utc():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


class Unreadable(Exception):
    pass


def take_lock(ledger, team):
    """The per-team lock beside the records: evaluation, sent and answer never interleave. Held until
    the process exits (after the record is written)."""
    os.makedirs(ledger, exist_ok=True)
    fd = os.open(os.path.join(ledger, "%s.lock" % team), os.O_RDWR | os.O_CREAT, 0o600)
    fcntl.flock(fd, fcntl.LOCK_EX)
    return fd


def load_record(path):
    """→ the record at path (None when absent); Unreadable when it exists but is no JSON object."""
    try:
        with open(path, encoding="utf-8") as fh:
            d = json.load(fh)
    except FileNotFoundError:
        return None
    except (OSError, ValueError):
        raise Unreadable("record unreadable")
    if not isinstance(d, dict):
        raise Unreadable("record unreadable")
    return d


def read_seq(ledger, team):
    """→ the last card number issued for the team (0 when none); Unreadable for a damaged counter."""
    try:
        with open(os.path.join(ledger, "%s.seq" % team), encoding="utf-8") as fh:
            text = fh.read()
    except FileNotFoundError:
        return 0
    except (OSError, ValueError):
        raise Unreadable("card counter unreadable")
    if not re.fullmatch(r"[0-9]+\n?", text):
        raise Unreadable("card counter unreadable")
    return int(text)


def write_atomic(path, text):
    tmp = "%s.tmp.%d" % (path, os.getpid())
    try:
        with open(tmp, "w", encoding="utf-8") as fh:
            fh.write(text)
        os.replace(tmp, path)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def dump(record):
    return json.dumps(record, sort_keys=True, indent=1) + "\n"


# ---- cards and the decision -----------------------------------------------------------------------

def latest(answers, cid):
    got = [a for a in answers if a.get("card") == cid]
    return got[-1] if got else None


def closed_card(answers):
    return next((a.get("card") for a in answers if a.get("answer") == "close"), None)


def covered(o, card, binding):
    obl = card.get("obligations") or []
    return card.get("binding") == binding and (o in obl or (o == "size@project" and "size@both" in obl))


def decide(cards, answers, binding, obligations):
    """→ (decision, card, issue) for a fresh binding: a close ends the run; an approve of the current
    card covers every obligation it held for this binding; the current card is reused while binding and
    obligations are the same; otherwise a new card is due (issue True)."""
    c = closed_card(answers)
    if c:
        return "closed", next((k for k in cards if k.get("id") == c), {"id": c}), False
    if not obligations:
        return "none", None, False
    cur = cards[-1] if cards else None
    la = latest(answers, cur.get("id")) if cur else None
    if cur and la and la.get("answer") == "approve" and all(covered(o, cur, binding) for o in obligations):
        return "approved", cur, False
    if cur and cur.get("binding") == binding and sorted(cur.get("obligations") or []) == obligations:
        return ("held" if la and la.get("answer") == "hold" else "open"), cur, False
    return "open", None, True


def mismatch(inp, record):
    """The caller's identity and pins against the fresh evaluation (spec → Gate verdict 3)."""
    exp = inp.get("expect_run") or ""
    if exp and exp != record.get("run"):
        return "identity — run %s, expected %s" % (record.get("run"), exp)
    ep = inp.get("expect_pr") or ""
    if ep and ep != (record.get("pr") or ""):
        return "identity — pr %s, expected %s" % (record.get("pr") or "none", ep)
    for half, pin in sorted((inp.get("pins") or {}).items()):
        e = record["halves"].get(half)
        if not e:
            return "not evaluated — %s" % half
        if [e.get("source"), e.get("target")] != list(pin):
            return "moved — %s: evaluated %s:%s, expected %s:%s" % (half, e.get("source"), e.get("target"),
                                                                 pin[0], pin[1])
    sb = inp.get("starter_base") or ""
    if sb and sb != (inp.get("starter_origin") or ""):
        return "moved — starter: base %s is not origin/main %s" % (sb, inp.get("starter_origin") or "(unread)")
    # A hand-resolved merge without --starter-base is evaluated against M^1: that must be what the
    # push of M fast-forwards from, or it would publish commits the policy never saw.
    st = record["halves"].get("starter") or {}
    if not sb and st.get("from") == "merge" and st.get("target") != (inp.get("starter_origin") or ""):
        return "moved — starter: merge base %s is not origin/main %s" % (st.get("target"),
                                                                       inp.get("starter_origin") or "(unread)")
    return None


def published_recovery(h, cards, answers, origin):
    """A landing receipt names the lander's first merge; a hand recovery the Operator approved, pushed
    to the starter's origin/main and containing the receipt's tip, is what was published instead."""
    for c in reversed(cards):
        r, la = c.get("recovery") or {}, latest(answers, c.get("id"))
        if not (r.get("starter_merge") and r.get("starter_base") and la and la.get("answer") == "approve" and origin):
            continue
        try:
            if ov.is_ancestor(h["repo"], r["starter_merge"], origin) and ov.is_ancestor(h["repo"], h["source"], r["starter_merge"]):
                return dict(h, M=r["starter_merge"], merge_base=r["starter_base"])
        except ov.GitFail:
            continue
    return h


def decision_line(decision, card, answers):
    cid = (card or {}).get("id") or "none"
    la = latest(answers, cid) or {}
    if decision == "open":
        sent = (card or {}).get("sent_at")
        return "decision: open — card: %s (%s)" % (cid, "sent %s" % sent if sent else "unsent")
    if decision == "approved":
        return "decision: approved (%s, %s)" % (cid, la.get("recorded_at"))
    if decision == "held":
        return "decision: held (%s, %s) — card: %s" % (cid, la.get("recorded_at"), cid)
    if decision == "closed":
        return "decision: closed (%s)" % cid
    return "decision: none"


def gate_verdict(record, decision, card, mis, published):
    """→ (exit code, the one line) at a publication point under enforce (spec → Gate verdict, first
    match wins). A pass names both trees: the lander and the integrator push only those."""
    hv = record["halves"]
    trees = " · project-tree %s · starter-tree %s" % ((hv.get("project") or {}).get("tree") or "-",
                                                      (hv.get("starter") or {}).get("tree") or "-")
    out = record["outcome"]
    if decision == "closed":
        why = "closed by the Operator (%s)" % card.get("id")
    elif out in ("error", "blocked"):
        why = "%s — %s" % (out, record["reason"])
    elif mis:
        why = mis
    elif not record["obligations"]:
        return 0, "merge policy: proceed" + trees
    elif decision == "approved":
        la = latest(record["answers"], card.get("id")) or {}
        return 0, "merge policy: approved by the Operator (%s, %s)%s" % (card.get("id"), la.get("recorded_at"), trees)
    else:
        rules = []
        for o in record["obligations"]:
            r = o.rsplit("@", 1)[0]
            if r not in rules:
                rules.append(r)
        why = "ask — %s (card %s, %s)" % (", ".join(rules), (card or {}).get("id") or "none",
                                         "held by the Operator" if decision == "held" else "unanswered")
    return 1, "merge policy: refused — " + why + (" · starter published, project pending" if published else "")


# ---- the Operator's answer, read from the registered Supervisor transcript -------------------------

# The mandate's complete-history reader (every record parsed or nothing taken), machine lines dropped
# with the evidence matcher: the same files the gate rule holds, sourced from this checkout.
READER = ('for f in team-lib.sh team-lead-lib.sh team-evidence.sh team-mandate.sh; do . "$1/$f" || exit 9; done\n'
          'rows="$(mandate_read "$2" "merge-")" || exit 7\n'
          'printf "%s\\n" "$rows" | while IFS= read -r r; do\n'
          '  [ -n "$r" ] || continue\n'
          '  team_evidence_machine_line "$(jq -r .m <<<"$r")" || printf "%s\\n" "$r"\n'
          'done\n')


def transcript_rows(path):
    """→ the typed user messages naming `merge-` in transcript order ({uuid, ts, m}); None unless the
    whole transcript reads (a write in progress gets three retries)."""
    if not path:
        return None
    for i in range(4):
        r = subprocess.run(["bash", "-c", READER, "merge-policy-answer", HERE, path], capture_output=True,
                           text=True, stdin=subprocess.DEVNULL)
        if r.returncode == 0:
            break
        if i < 3:
            time.sleep(0.3)
    else:
        return None
    rows = []
    for line in r.stdout.splitlines():
        try:
            d = json.loads(line)
        except ValueError:
            return None
        if isinstance(d, dict):
            rows.append(d)
    return rows


def uuid_elsewhere(rec_path, team, answers, uuid, cid):
    """A transcript message answers one card only: its uuid on another card of this run or in any other
    record of the ledger refuses."""
    if any(a.get("uuid") == uuid and a.get("card") != cid for a in answers):
        return True
    for p in glob.glob(os.path.join(os.path.dirname(rec_path), "%s-*.json" % team)):
        if os.path.abspath(p) == os.path.abspath(rec_path):
            continue
        try:
            d = load_record(p) or {}
        except Unreadable:
            continue
        if any(isinstance(a, dict) and a.get("uuid") == uuid for a in d.get("answers") or []):
            return True
    return False


def record_answer(inp, record, rec_path, fresh, mis):
    """→ the answer verb's exit code; writes the record only when the answer is recorded (Verbs)."""
    a, team = inp["answer"], record["team"]
    cid, option, text = a["card"], a["option"], a["text"]
    cards, answers = record["cards"], record["answers"]
    if record["outcome"] not in ("ask", "proceed"):
        print("answer: the run is %s — %s; nothing recorded" % (record["outcome"], record["reason"]))
        return 4
    if mis:
        print("answer: the card's recovery no longer holds (%s) — nothing recorded" % mis)
        return 4
    known = next((c for c in cards if c.get("id") == cid), None)
    if known is None:
        print("answer: %s is no card of run %s — nothing recorded" % (cid, record["run"]))
        return 4
    rows = transcript_rows(a.get("transcript"))
    if rows is None:
        print("answer: the Supervisor transcript does not read whole — nothing recorded; retry, or type exactly: %s" % text)
        return 7
    addr = re.compile(r"%s\s+merge-[0-9]+(\s|$)" % re.escape(team))
    addressed = [r for r in rows if addr.match(str(r.get("m") or "").strip())]
    if any(not r.get("uuid") or not TS.match(str(r.get("ts") or "")) for r in addressed):
        print("answer: a line addressed to %s merge-… has no message id or time — nothing recorded" % team)
        return 7
    since = [r for r in addressed if r["ts"] >= (known.get("issued_at") or "")]
    if not since or str(since[-1]["m"]).strip() != text:
        print("answer: the newest line the Operator typed for %s merge-… after %s was issued is not \"%s\" — "
              "nothing recorded; type exactly: %s" % (team, cid, text, text))
        return 7
    uuid, typed_at = since[-1]["uuid"], since[-1]["ts"]
    if any(x.get("card") == cid and x.get("uuid") == uuid for x in answers):
        print("answer: already recorded (%s %s)" % (cid, latest(answers, cid).get("answer")))
        return 0
    if uuid_elsewhere(rec_path, team, answers, uuid, cid):
        print("answer: message %s already answered another card — nothing recorded" % uuid)
        return 4
    cl = closed_card(answers)
    if cl:
        print("answer: run %s was closed by the Operator (%s) — nothing recorded" % (record["run"], cl))
        return 4
    # A revision that asks nothing has no current card: a late reply to the old one changes nothing.
    if fresh or cards[-1].get("id") != cid or record.get("decision") == "none":
        print("answer: %s is not the current card of run %s — the revision or the policy changed; nothing "
              "recorded" % (cid, record["run"]))
        return 4
    lp = record.get("last_pass") or {}
    if option in ("close", "hold") and lp.get("card") == cid:
        print("answer: %s was already cleared for publication at %s (%s) — check whether it landed; nothing "
              "recorded" % (cid, lp.get("at"), lp.get("point")))
        return 4
    answers.append({"card": cid, "answer": option, "words": text, "uuid": uuid, "typed_at": typed_at,
                    "recorded_at": utc(), "via": "supervisor-window"})
    record["decision"] = decide(cards, answers, record["binding"], record["obligations"])[0]
    try:
        write_atomic(rec_path, dump(record))
    except OSError as e:
        print("answer: record not written — %s" % e)
        return 4
    print("recorded: %s %s %s — decision: %s" % (team, cid, option, record["decision"]))
    return 0


# ---- evaluate -------------------------------------------------------------------------------------

def evaluate(inp, rec_path):
    """→ the exit code (module docstring). Under enforce the record also binds the revision and carries
    the run's cards and answers; observe and off keep #452's output."""
    pol = inp.get("policy") or {}
    root = inp.get("root") or "."
    team, gate, ans = inp.get("team") or "", inp.get("gate"), inp.get("answer")
    enforce = pol.get("state") == "on" and pol.get("mode") == "enforce"
    if gate and pol.get("state") == "on" and not enforce:
        return 0
    if ans is not None and not enforce:
        print("answer: no enforce merge policy on the trunk (%s) — nothing recorded"
              % (pol.get("reason") or "mode %s" % (pol.get("mode") or "off")))
        return 3
    record = {"schema": 2, "team": team, "run": inp.get("run"), "ticket": inp.get("ticket"),
              "run_mode": inp.get("run_mode"), "mode": pol.get("mode"), "at": utc(),
              "policy": None, "halves": {"project": None, "starter": None}, "hits": [],
              "outcome": "proceed", "reason": "", "pr": inp.get("pr") or None, "binding": None,
              "obligations": [], "cards": [], "answers": [], "decision": None}
    if pol.get("state") == "on":
        record["policy"] = {"trunk": pol.get("trunk"), "trunk_sha": pol.get("trunk_sha"),
                            "digest": pol.get("digest"), "rules": pol.get("rule_ids")}
    # An enforce record or counter that cannot be read is an error and is never overwritten.
    early, prev, nowrite = None, None, False
    ledger = os.path.dirname(rec_path) if rec_path != "-" else None
    if ledger:
        try:
            take_lock(ledger, team)
        except OSError as e:
            if enforce:
                early = "record not written: %s" % e
        if early is None:
            try:
                prev = load_record(rec_path)
            except Unreadable as e:
                if enforce:
                    early, nowrite = str(e), True
    if prev and prev.get("run") == record["run"] and prev.get("schema") == 2:
        record["cards"] = [c for c in prev.get("cards") or [] if isinstance(c, dict)]
        record["answers"] = [x for x in prev.get("answers") or [] if isinstance(x, dict)]
        if isinstance(prev.get("last_pass"), dict):
            record["last_pass"] = prev["last_pass"]
    halves = inp.get("halves") or []
    published = any(h.get("name") == "starter" and h.get("from") == "receipt" for h in halves)
    asks, notes = [], []
    run_mode = inp.get("run_mode")
    if pol.get("state") != "on":
        record.update(outcome="error", reason=pol.get("reason") or "policy unreadable")
    elif early:
        record.update(outcome="error", reason=early)
    elif inp.get("error"):
        record.update(outcome="error", reason=inp["error"])
    elif inp.get("blocked"):
        record.update(outcome="blocked", reason=inp["blocked"])
    elif enforce and isinstance(pol["rules"].get("run-mode"), dict) \
            and (not inp.get("anchor_mode") or inp.get("anchor_mode") != run_mode):
        # Under enforce the run mode must be the one the runner launched with (the anchor's copy).
        record.update(outcome="blocked", reason="run mode unbound")
    else:
        per_rule, total, gated, half_name = {}, 0, 0, ""
        try:
            for h in halves:
                half_name = h["name"]
                if enforce and h["name"] == "starter" and h.get("from") == "receipt":
                    h = published_recovery(h, record["cards"], record["answers"], inp.get("starter_origin"))
                with tempfile.TemporaryDirectory() as tmp:
                    half = Half(h, tmp)
                    entry = {"source": half.source, "target": half.base, "tree": half.tree}
                    if half.name == "project":
                        entry["line"] = h.get("line")
                    else:
                        entry["from"] = h.get("from")
                    record["halves"][half.name] = entry
                    total += half.lines
                    if h.get("from") != "receipt":
                        gated += half.lines
                    for rid, (paths, details) in rule_hits(half, pol, run_mode).items():
                        per_rule.setdefault(rid, []).append((half.name, paths, details))
        except Blocked as e:
            record.update(outcome="blocked", reason=str(e))
        except ov.GitFail as e:
            record.update(outcome="error", reason="git: %s (%s)" % (e, half_name))
        else:
            size = pol["rules"].get("size")
            # Under enforce a published starter half asks nothing more: size counts the gated halves.
            n, label = (gated, "project") if enforce and published else (total, "both")
            if isinstance(size, dict) and n > size["max_changed_lines"]:
                per_rule["size"] = [(label, [], ["%d lines" % n])]
            for rid in pol["rule_ids"]:
                for hn, paths, details in per_rule.get(rid, []):
                    record["hits"].append({"rule": rid, "half": hn, "paths": paths, "detail": "; ".join(details)})
                shown = [("starter:" + p if hn == "starter" else p) for hn, paths, _ in per_rule.get(rid, [])
                         for p in paths]
                if rid in per_rule:
                    what = shown or [d for _, _, ds in per_rule[rid] for d in ds]
                    asks.append("ask — %s: %s" % (rid, ", ".join(what)))
            record["outcome"] = "ask" if record["hits"] else "proceed"
    if pol.get("state") == "on" and inp.get("starter_none"):
        notes.append("starter: none found (no worktree, no landing receipt)")
    if record["outcome"] in ("ask", "proceed"):
        trio = lambda e: {k: e.get(k) for k in ("source", "target", "tree")} if e else None
        record["binding"] = {"run": record["run"], "pr": record["pr"], "digest": pol.get("digest"),
                             "project": trio(record["halves"]["project"]),
                             "starter": trio(record["halves"]["starter"])}
        record["obligations"] = sorted({"%s@%s" % (x["rule"], x["half"]) for x in record["hits"]
                                        if not (published and x["half"] == "starter")})
    decision, card, mis, fresh, num = None, None, None, False, 0
    if enforce:
        cl = closed_card(record["answers"])
        if record["outcome"] in ("ask", "proceed"):
            mis = mismatch(inp, record) if (gate or ans is not None) else None
            decision, card, issue = decide(record["cards"], record["answers"], record["binding"], record["obligations"])
            # A caller that pinned another revision gets no card for this one.
            if issue and not mis:
                try:
                    num = read_seq(ledger, team) + 1 if ledger else 0
                except Unreadable as e:
                    record.update(outcome="error", reason=str(e))
                    decision, nowrite, asks = None, True, []
                else:
                    card = {"id": "merge-%d" % num, "issued_at": utc(), "sent_at": None,
                            "binding": record["binding"], "obligations": record["obligations"]}
                    recovery = {k: inp[k] for k in ("starter_merge", "starter_base", "worktree") if inp.get(k)}
                    if recovery and gate:
                        card["recovery"] = recovery
                    record["cards"].append(card)
                    fresh = True
        elif cl:
            decision, card = "closed", next((k for k in record["cards"] if k.get("id") == cl), {"id": cl})
        record["decision"] = decision
    if ans is not None:
        return record_answer(inp, record, rec_path, fresh, mis) if ledger else 4
    rc, verdict = 0, None
    if gate:
        rc, verdict = gate_verdict(record, decision, card, mis, published)
        if rc == 0:
            record["last_pass"] = {"point": gate, "card": (card or {}).get("id"), "at": utc()}
    if rec_path == "-":
        last = "record: none — no run"
    elif nowrite:
        last = "record: none — not written"
    else:
        try:
            os.makedirs(ledger, exist_ok=True)
            if fresh:
                write_atomic(os.path.join(ledger, "%s.seq" % team), "%d\n" % num)
            write_atomic(rec_path, dump(record))
            last = "record: %s" % os.path.relpath(rec_path, root)
        except OSError as e:
            record.update(outcome="error", reason="record not written: %s" % e)
            asks, decision = [], None
            last = "record: none — not written"
            if gate:
                rc, verdict = gate_verdict(record, None, None, None, published)
    if gate:
        print(verdict)
        return rc
    reason = (" — " + record["reason"]) if record["outcome"] in ("blocked", "error") else ""
    if pol.get("state") != "on":
        head = "MERGE-POLICY: error — %s" % record["reason"]
    else:
        head = "MERGE-POLICY: %s · %s%s" % (pol.get("mode"), record["outcome"], reason)
    lines = [head] + asks + notes
    if enforce and decision:
        lines.append(decision_line(decision, card, record["answers"]))
    if enforce and published:
        lines.append("starter: published (landing receipt) — project pending")
    print("\n".join(lines + [last]))
    return 0


def sent(rec_path, team, cid):
    """Records that the current card was sent (once; a repeat changes nothing)."""
    rel = os.path.basename(rec_path)
    try:
        take_lock(os.path.dirname(rec_path), team)
        rec = load_record(rec_path) or {}
    except (OSError, Unreadable) as e:
        print("sent: %s unreadable — %s" % (rel, e))
        return 3
    cards = rec.get("cards") or []
    if not cards or not isinstance(cards[-1], dict) or cards[-1].get("id") != cid:
        print("sent: %s is not the current card of the run — nothing recorded" % cid)
        return 4
    c = cards[-1]
    if not c.get("sent_at"):
        c["sent_at"] = utc()
        try:
            write_atomic(rec_path, dump(rec))
        except OSError as e:
            print("sent: record not written — %s" % e)
            return 3
    print("sent: %s (%s)" % (cid, c["sent_at"]))
    return 0


def main(argv):
    if len(argv) in (3, 4) and argv[1] == "policy" and argv[3:] in ([], ["--gate"]):
        print(json.dumps(read_policy(argv[2], gate=len(argv) == 4), sort_keys=True))
        return 0
    if len(argv) == 4 and argv[1] == "evaluate":
        try:
            with open(argv[2], encoding="utf-8") as fh:
                inp = json.load(fh)
        except (OSError, ValueError) as e:
            print("usage: cannot read %s: %s" % (argv[2], e), file=sys.stderr)
            return 2
        return evaluate(inp, argv[3])
    if len(argv) == 5 and argv[1] == "sent" and re.fullmatch(r"merge-[0-9]+", argv[4]):
        return sent(argv[2], argv[3], argv[4])
    lines = __doc__.strip().splitlines()
    print("usage: " + lines[2].strip()[len("Usage: "):], file=sys.stderr)
    for ln in lines[3:5]:
        print("       " + ln.strip(), file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
