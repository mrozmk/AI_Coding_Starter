"""Merge policy of a team run (#452, observe only): the core behind team-merge-policy.sh.

Usage: python3 -I team_merge_policy.py policy <root>
       python3 -I team_merge_policy.py evaluate <in.json> <record-path|->
`policy` prints one JSON line — {"state": "off"} | {"state": "on", …} | {"state": "error", …} — with
teams.policy.merge read only from the verified origin/<Trunk> (trunk_trust), never the working tree.
`evaluate` reads the wrapper's input, builds each half's candidate tree in an isolated bare
repository, applies the rules, writes the record atomically (`-` writes none) and prints the
MERGE-POLICY line, one `ask — <rule>: <paths>` line per rule hit and the record line.
Exit: 0 after valid usage, whatever the outcome (observe never refuses a merge) · 2 usage.
"""
import datetime
import fnmatch
import hashlib
import json
import os
import re
import sys
import tempfile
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
ENFORCE_NOTE = "enforce (not enforced before Merge policy 2/3 — observed)"

GATE = [".claude/lib/team-merge-policy.sh", ".claude/lib/team_merge_policy.py", ".claude/lib/team-merge-check.sh",
        ".claude/lib/team-integrate*.sh", ".claude/lib/team-automerge-check.sh", ".claude/lib/team-starter-land.sh",
        ".claude/lib/team_settings_diff.py", ".claude/lib/team-overlap.sh", ".claude/lib/team_overlap.py",
        ".claude/lib/team_prompt_classes.py", ".claude/lib/trunk-trust/**", ".claude/lib/branch-model.sh"]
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


def read_policy(root):
    try:
        sha, label = tt.verified_trunk(root, refresh=True)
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
                raise ov.GitFail("receipt M %s is not a merge commit" % m[:12])
            self.base = self.rev(m + "^1")
            self.tree = self.rev(m + "^{tree}")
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


# ---- evaluate -------------------------------------------------------------------------------------

def evaluate(inp, rec_path):
    pol = inp.get("policy") or {}
    root = inp.get("root") or "."
    record = {"schema": 1, "team": inp.get("team"), "run": inp.get("run"), "ticket": inp.get("ticket"),
              "run_mode": inp.get("run_mode"), "mode": pol.get("mode"),
              "at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
              "policy": None, "halves": {"project": None, "starter": None}, "hits": [],
              "outcome": "proceed", "reason": ""}
    if pol.get("state") == "on":
        record["policy"] = {"trunk": pol.get("trunk"), "trunk_sha": pol.get("trunk_sha"),
                            "digest": pol.get("digest"), "rules": pol.get("rule_ids")}
    asks, notes = [], []
    if pol.get("state") != "on":
        record.update(outcome="error", reason=pol.get("reason") or "policy unreadable")
    elif inp.get("error"):
        record.update(outcome="error", reason=inp["error"])
    elif inp.get("blocked"):
        record.update(outcome="blocked", reason=inp["blocked"])
    else:
        per_rule, total, half_name = {}, 0, ""
        try:
            for h in inp.get("halves") or []:
                half_name = h["name"]
                with tempfile.TemporaryDirectory() as tmp:
                    half = Half(h, tmp)
                    entry = {"source": half.source, "target": half.base, "tree": half.tree}
                    if half.name == "project":
                        entry["line"] = h.get("line")
                    else:
                        entry["from"] = h.get("from")
                    record["halves"][half.name] = entry
                    total += half.lines
                    for rid, (paths, details) in rule_hits(half, pol, inp.get("run_mode")).items():
                        per_rule.setdefault(rid, []).append((half.name, paths, details))
        except Blocked as e:
            record.update(outcome="blocked", reason=str(e))
        except ov.GitFail as e:
            record.update(outcome="error", reason="git: %s (%s)" % (e, half_name))
        else:
            size = pol["rules"].get("size")
            if isinstance(size, dict) and total > size["max_changed_lines"]:
                per_rule["size"] = [("both", [], ["%d lines" % total])]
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
    if rec_path == "-":
        last = "record: none — no run"
    else:
        tmp = "%s.tmp.%d" % (rec_path, os.getpid())
        try:
            os.makedirs(os.path.dirname(rec_path), exist_ok=True)
            with open(tmp, "w", encoding="utf-8") as fh:
                json.dump(record, fh, sort_keys=True, indent=1)
                fh.write("\n")
            os.replace(tmp, rec_path)
            last = "record: %s" % os.path.relpath(rec_path, root)
        except OSError as e:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            record.update(outcome="error", reason="record not written: %s" % e)
            asks = []
            last = "record: none — not written"
    reason = (" — " + record["reason"]) if record["outcome"] in ("blocked", "error") else ""
    if pol.get("state") != "on":
        head = "MERGE-POLICY: error — %s" % record["reason"]
    else:
        mode = ENFORCE_NOTE if pol.get("mode") == "enforce" else pol.get("mode")
        head = "MERGE-POLICY: %s · %s%s" % (mode, record["outcome"], reason)
    print("\n".join([head] + asks + notes + [last]))


def main(argv):
    if len(argv) == 3 and argv[1] == "policy":
        print(json.dumps(read_policy(argv[2]), sort_keys=True))
        return 0
    if len(argv) == 4 and argv[1] == "evaluate":
        try:
            with open(argv[2], encoding="utf-8") as fh:
                inp = json.load(fh)
        except (OSError, ValueError) as e:
            print("usage: cannot read %s: %s" % (argv[2], e), file=sys.stderr)
            return 2
        evaluate(inp, argv[3])
        return 0
    print("usage: " + __doc__.strip().splitlines()[2].strip()[len("Usage: "):], file=sys.stderr)
    print("       " + __doc__.strip().splitlines()[3].strip(), file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
