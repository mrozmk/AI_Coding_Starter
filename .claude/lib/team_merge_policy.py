"""Merge policy of a team run (#452 observe, #453 enforce): the core behind team-merge-policy.sh.

Usage: python3 -I team_merge_policy.py policy <root> [--gate|--offline]
       python3 -I team_merge_policy.py evaluate <in.json> <record-path|->
       python3 -I team_merge_policy.py sent <record-path> <team> merge-<n>
`policy` prints one JSON line — {"state": "off"} | {"state": "on", …} | {"state": "error", …} — with
teams.policy.merge read only from the verified origin/<Trunk> (trunk_trust), never the working tree;
`--gate` requires origin to answer (a publication gate), `--offline` reads the local refs alone (the
--always-ask probe). A personal level of 3 or lower (#639, personal_settings.py) is laid over what the
trunk says: mode enforce with the always-ask rule. `evaluate` reads the wrapper's input, builds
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
import personal_settings as ps  # noqa: E402
import team_overlap as ov  # noqa: E402
import trunk_trust as tt  # noqa: E402
from team_settings_diff import is_settings  # noqa: E402

PROFILE = ".claude/project-profile.json"
SUITE = ".claude/lib/tests/team-suite.sh"
SMOKE = ".claude/lib/tests/team-smoke.sh"
SHIPPED = ("gate", "settings", "guards", "ci", "removed-gate", "test-skip")
OPTIONAL = ("sensitive-paths", "size", "run-mode", "always-ask")
TS = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")

GATE = [".claude/lib/team-merge-policy.sh", ".claude/lib/team_merge_policy.py", ".claude/lib/team-merge-check.sh",
        ".claude/lib/team-integrate*.sh", ".claude/lib/team-automerge-check.sh", ".claude/lib/team-starter-land.sh",
        ".claude/lib/team_settings_diff.py", ".claude/lib/team-overlap.sh", ".claude/lib/team_overlap.py",
        ".claude/lib/team_prompt_classes.py", ".claude/lib/trunk-trust/**", ".claude/lib/branch-model.sh",
        # The answer path (#453): the transcript reader, the profile that picks the transcript's config
        # dir and the ADO completion route — a change to how an Operator answer is recognised always asks.
        ".claude/lib/team-evidence.sh", ".claude/lib/team-mandate.sh", ".claude/lib/team-lead-lib.sh",
        ".claude/lib/team-lib.sh", ".claude/lib/team-profile.sh", ".claude/claude-profile",
        ".claude/commands/pr-merge.md",
        # The personal level (#639): what makes every merge of a machine ask.
        ".claude/lib/personal_settings.py"]
SETTINGS = [".claude/team/sessions/**", ".claude/team/roles.json"]
GUARDS = [".claude/hooks/**", "**/guard-*", "**/guard_*", ".claude/team/stage-hooks.json",
          ".claude/lib/team-run*.sh", ".claude/lib/team-lib.sh", ".claude/lib/team-validate.sh",
          ".claude/lib/team-verdict.sh", ".claude/lib/team-lead*.sh", ".claude/lib/team-answer*.sh",
          ".claude/lib/team-pr*.sh", ".claude/lib/team-mandate.sh", ".claude/lib/team-delegate.sh",
          ".claude/lib/team-clearance.sh", ".claude/lib/team_prompt_authority.py",
          ".claude/lib/team_prompt_check.py", ".claude/lib/team_prompt_settings.py"]
# `*` crosses `/`, so `*pipelines.yml` covers every same-repository Bitbucket import, which Atlassian
# requires to end in `pipelines.yml`.
CI = [".github/**", ".gitlab-ci.yml", "*pipelines.yml"]
GITLAB_CI = ".gitlab-ci.yml"
INCLUDE_CAP = 150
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
        elif rid == "always-ask":
            if not isinstance(v, bool):
                raise Invalid("always-ask must be true or false")
            if v:
                rules[rid] = True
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


def legacy_layout(root, sha, offline=False):
    """origin's default branch names no Trunk: no branch-model.sh there, or no Trunk in its CLAUDE.md
    Branch model — decided by the files, never by a refusal's wording. Offline the tree decides whether
    a file is there; one that is listed but not readable (a partial clone) raises GitFail."""
    if offline:
        for path in (".claude/lib/branch-model.sh", "CLAUDE.md"):
            if not ov.git(root, "ls-tree", sha, "--", path)[1].strip():
                return True
            text = ov.git(root, "cat-file", "blob", "%s:%s" % (sha, path))[1]
        return not effective_trunk(text)
    if ov.git(root, "cat-file", "-e", "%s:.claude/lib/branch-model.sh" % sha, ok=(0, 1, 128))[0] != 0:
        return True
    rc, text = ov.git(root, "show", "%s:CLAUDE.md" % sha, ok=(0, 128))
    return not effective_trunk(text if rc == 0 else None)


def trunk_at(root, gate, offline=False):
    """(sha, label) the policy is read at. A gate needs origin's answer (the default_branch call inside
    verified_trunk is the one that counts); the legacy layout reads the online-verified default branch.
    The plain step keeps #452's read and falls back to the same legacy read; <offline> does so over the
    local refs, asking nobody and moving nothing."""
    if offline:
        try:
            return tt.verified_trunk(root, offline=True)
        except tt.Refused:
            dsha, d, _ = tt.default_branch(root, offline=True)
            if legacy_layout(root, dsha, offline=True):
                return dsha, "origin/%s" % d
            raise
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


def read_policy(root, gate=False, offline=False):
    """The trunk's policy with this machine's personal level laid over it. An error under a level of 3 or
    lower carries mode enforce, so no gate takes it for a policy that only observes."""
    try:
        level = ps.brake(root)
    except ps.Refused as e:
        return {"state": "error", "reason": "personal settings: %s" % e, "mode": "enforce"}
    pol = trunk_policy(root, gate, offline, level)
    if level is not None and pol["state"] == "error":
        pol["mode"] = "enforce"
    return pol


def overlay(merge):
    """→ (what a level of 3 or lower makes of a valid or absent <merge>, whether that changed it)."""
    if merge is None or merge["mode"] == "off":
        return {"mode": "enforce", "rules": {"always-ask": True}}, True
    rules = merge.get("rules", {})
    return dict(merge, mode="enforce", rules=dict(rules, **{"always-ask": True})), \
        merge["mode"] != "enforce" or rules.get("always-ask") is not True


def trunk_policy(root, gate, offline, level):
    try:
        sha, label = trunk_at(root, gate, offline)
        if ov.git(root, "ls-tree", sha, "--", PROFILE)[1].strip():
            raw = ov.git_bytes(root, "cat-file", "blob", "%s:%s" % (sha, PROFILE))[1]
        elif level is None:
            return {"state": "off"}
        else:
            raw = b"{}"
    except (tt.Refused, ov.GitFail) as e:
        return {"state": "error", "reason": "trunk unreadable: %s" % e}
    try:
        prof = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        return {"state": "error", "reason": "trunk unreadable: profile on %s is not UTF-8 JSON" % label}
    teams = prof.get("teams") if isinstance(prof, dict) else None
    policy = teams.get("policy") if isinstance(teams, dict) else None
    merge = policy.get("merge") if isinstance(policy, dict) else None
    if level is None and (merge is None or (isinstance(merge, dict) and merge.get("mode") == "off")):
        return {"state": "off"}
    source = "repo minimum"
    try:
        if level is not None:
            # What the trunk holds is judged as written, an explicit null included, then overlaid.
            if isinstance(policy, dict) and "merge" in policy:
                validate(merge, policy)
            merge, changed = overlay(merge)
            if changed:
                source = "personal level %d" % level
        v = validate(merge, policy)
    except Invalid as e:
        mode = merge.get("mode") if isinstance(merge, dict) else None
        return {"state": "error", "reason": "policy invalid: %s" % e, "mode": mode if isinstance(mode, str) else None,
                "trunk": label, "trunk_sha": sha}
    v.update(state="on", trunk=label, trunk_sha=sha)
    if "always-ask" in v["rules"]:
        v["always_ask"] = source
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


# ---- GitLab CI includes (#488) --------------------------------------------------------------------
# A line-based, quote-aware reader of the `include:` forms GitLab documents. It never raises on
# content: a form it cannot read in full is reported as unsupported, and the caller asks.

KEY = r"""(?:{0}|"{0}"|'{0}')\s*:(.*)$"""
INCLUDE_KEY = re.compile(r"\s*" + KEY.format("include"))
SPEC_KEY = re.compile(r"\s*" + KEY.format("spec"))
TRIGGER_KEY = re.compile(r"\s+" + KEY.format("trigger"))
KEYTOK = re.compile(r"""([A-Za-z_][\w-]*|"[^"]*"|'[^']*')\s*:(?=\s|$)(.*)$""")
QKEY = re.compile(r"""("[^"]*"|'[^']*')\s*:(.*)$""")  # in a flow, a quoted key may touch its value
FIRSTKEY = re.compile(r"""(?:-\s+)?(?:"[^"]*"|'[^']*'|[^\s"'#][^:#]*?)\s*:(?:\s+(.*))?$""")
BLOCK_SCALAR = re.compile(r"""(?:-\s+)?(?:(?:"[^"]*"|'[^']*'|[^\s"'#][^#]*?)\s*:\s+)?[|>][1-9]?[-+]?[1-9]?$""")
FLOW_JOB = re.compile(r"""\s*(?:trigger|include|"(?:trigger|include)"|'(?:trigger|include)')\s*:""")
SPECIAL = tuple("*&|>!")


def indent(line):
    return len(line) - len(line.lstrip(" "))


def content(line):
    s = line.strip()
    return bool(s) and not s.startswith("#")


def unq(key):
    return key[1:-1] if len(key) >= 2 and key[0] == key[-1] and key[0] in "\"'" else key


def unquoted(s):
    """→ (index, char) of every character of s outside YAML quotes (a quote opens only at a token start)."""
    q, i = None, 0
    while i < len(s):
        c = s[i]
        if q == '"':
            if c == "\\":
                i += 2
                continue
            if c == '"':
                q = None
        elif q == "'":
            if c == "'":
                if s.startswith("''", i):
                    i += 2
                    continue
                q = None
        elif c in "\"'" and (i == 0 or s[i - 1] in " \t[{,:"):
            q = c
        else:
            yield i, c
        i += 1


def strip_comment(s):
    for i, c in unquoted(s):
        if c == "#" and (i == 0 or s[i - 1] in " \t"):
            return s[:i].rstrip()
    return s.rstrip()


def flow_end(s):
    """→ the index of the bracket closing the flow collection s opens; -1 when it is not on this line."""
    depth = 0
    for i, c in unquoted(s):
        if c in "[{":
            depth += 1
        elif c in "]}":
            depth -= 1
            if depth == 0:
                return i
    return -1


def flow_split(s):
    """→ the top-level comma-separated items of a flow collection's inner text."""
    parts, depth, last = [], 0, 0
    for i, c in unquoted(s):
        if c in "[{":
            depth += 1
        elif c in "]}":
            depth -= 1
        elif c == "," and depth == 0:
            parts.append(s[last:i].strip())
            last = i + 1
    parts.append(s[last:].strip())
    return [p for p in parts if p]


def yaml_scalar(s, flow=False):
    """→ (value, bad) of one scalar: quotes decoded; a plain one cut at ` #` (in a flow also at , ] })."""
    s = s.strip()
    if s[:1] == "'":
        if len(s) < 2 or not s.endswith("'"):
            return None, True
        return s[1:-1].replace("''", "'"), False
    if s[:1] == '"':
        if len(s) < 2 or not s.endswith('"'):
            return None, True
        out, i, body = [], 0, s[1:-1]
        while i < len(body):
            if body[i] == "\\":
                nxt = body[i + 1:i + 2]
                if nxt not in ('"', "\\", "/"):
                    return None, True
                out.append(nxt)
                i += 2
                continue
            out.append(body[i])
            i += 1
        return "".join(out), False
    s = re.split(r"\s#", s, 1)[0]
    if flow:
        s = re.split(r"[,\]}]", s, 1)[0]
    return s.strip(), False


def norm_target(t):
    """→ (repository path | None, bad): a remote skipped, leading `/` dropped, interpolations made `*`."""
    if t.lower().startswith(("http://", "https://")):
        return None, False
    t = t.lstrip("/")
    if not t or ".." in t.split("/") or any(ord(c) < 32 or ord(c) == 127 for c in t):
        return None, True
    t = re.sub(r"\$\[\[.*?\]\]", "*", t)
    return re.sub(r"\$\{?[A-Za-z_][A-Za-z0-9_]*\}?", "*", t), False


def scalar_target(raw, flow=False):
    """→ (targets, bad) of an include given as a bare scalar: at most one target."""
    raw = raw.strip()
    if not raw or raw.startswith(SPECIAL) or raw.startswith("<<"):
        return [], True
    v, bad = yaml_scalar(raw, flow)
    if bad:
        return [], True
    t, bad = norm_target(v)
    return ([t] if t else []), bad


def key_target(key, val, targets, flow=False):
    """One immediate key of an include item; `local` adds its target → True when unsupported."""
    if val.startswith(SPECIAL):
        return True
    if key != "local":
        return False
    t, bad = scalar_target(val, flow) if val else ([], True)
    targets += t
    return bad


def flow_map(s):
    """→ (targets, bad) of one flow mapping `{…}`: its `local` key; unclosed on this line → bad."""
    end = flow_end(s)
    if end < 0:
        return [], True
    targets, bad = [], False
    for part in flow_split(s[1:end]):
        m = KEYTOK.match(part) or QKEY.match(part)
        if m:
            bad |= key_target(unq(m.group(1)), m.group(2).strip(), targets, flow=True)
        else:
            bad = True  # a merge key `<<`, or an entry this reader cannot split into key and value
    return targets, bad


def flow_value(v):
    """→ (targets, bad) of an include value on one line: a flow sequence, a flow mapping or a scalar."""
    if not v.startswith(("[", "{")):
        return scalar_target(v)
    if v[0] == "{":
        return flow_map(v)
    end = flow_end(v)
    if end < 0:
        return [], True
    targets, bad = [], False
    for item in flow_split(v[1:end]):
        if item.startswith("{"):
            t, b = flow_map(item)
        elif item.startswith("["):
            t, b = [], True
        else:
            t, b = scalar_target(item, flow=True)
        targets += t
        bad |= b
    return targets, bad


def map_keys(lines, rows, kc):
    """→ (targets, bad) of the immediate keys at column kc among rows; deeper lines are children."""
    targets, bad = [], False
    for j in rows:
        if indent(lines[j]) != kc:
            continue
        t = strip_comment(lines[j].strip())
        if t.startswith("<<"):
            bad = True
            continue
        m = KEYTOK.match(t)
        if m:
            bad |= key_target(unq(m.group(1)), m.group(2).strip(), targets)
    return targets, bad


def seq_items(lines, rows, ii):
    """→ (targets, bad) of a block sequence whose items start at column ii."""
    targets, bad = [], False
    for k, j in enumerate(rows):
        ln = lines[j]
        if indent(ln) != ii or not ln.lstrip().startswith("-"):
            continue
        pos = ln.index("-") + 1
        after = strip_comment(ln[pos:]).strip()
        kc = pos + len(ln[pos:]) - len(ln[pos:].lstrip(" "))
        region = []
        for r in rows[k + 1:]:
            if indent(lines[r]) <= ii:
                break
            region.append(r)
        if not after:
            first = strip_comment(lines[region[0]].strip()) if region else ""
            if not KEYTOK.match(first) and not first.startswith("<<"):
                bad = True
                continue
            t, b = map_keys(lines, region, indent(lines[region[0]]))
        elif after.startswith("{"):
            t, b = flow_map(after)
        elif after.startswith(("[", "<<")):
            t, b = [], True
        elif KEYTOK.match(after):
            m, t = KEYTOK.match(after), []
            b = key_target(unq(m.group(1)), m.group(2).strip(), t)
            t2, b2 = map_keys(lines, region, kc)
            t, b = t + t2, b or b2
        else:
            t, b = scalar_target(after)
        targets += t
        bad |= b
    return targets, bad


def include_value(lines, i):
    """→ (targets, unsupported) of the `include` key on line i."""
    col = indent(lines[i])
    rem = strip_comment(INCLUDE_KEY.match(lines[i]).group(1)).strip()
    if rem:
        return flow_value(rem)
    body = []
    for j in range(i + 1, len(lines)):
        ln = lines[j]
        if not content(ln):
            continue
        if indent(ln) > col or (indent(ln) == col and ln.lstrip().startswith("-")):
            body.append(j)
        else:
            break
    if not body:
        return [], False
    fi, ft = indent(lines[body[0]]), strip_comment(lines[body[0]].strip())
    if ft == "-" or ft.startswith("- "):
        return seq_items(lines, body, fi)
    if ft.startswith(("[", "{")):
        return flow_value(ft)
    if ft.startswith("<<"):
        return [], True
    if KEYTOK.match(ft):
        return map_keys(lines, body, fi)
    return scalar_target(ft)


def child_keys(lines, i):
    """→ [(line, key)] — the immediate keys of the block mapping that is line i's value."""
    out, ind, kc = [], indent(lines[i]), None
    for j in range(i + 1, len(lines)):
        if not content(lines[j]):
            continue
        d = indent(lines[j])
        if d <= ind:
            break
        kc = d if kc is None else kc
        if d == kc:
            t = strip_comment(lines[j].strip())
            m = KEYTOK.match(t)
            if m:
                out.append((j, unq(m.group(1))))
            elif t.startswith("<<"):
                out.append((j, "<<"))  # a merge key may supply an `include` this reader cannot see
    return out


def trigger_value(lines, i, rem):
    """→ (targets, bad) of a job's `trigger:` on line i, whose inline value is rem."""
    if not rem:
        targets, bad = [], False
        for j, k in child_keys(lines, i):
            if k == "include":
                t, b = include_value(lines, j)
                targets += t
                bad |= b
            elif k == "<<":
                bad = True
        return targets, bad
    if rem.startswith("{"):
        e = flow_end(rem)
        if e < 0:
            return [], True
        targets, bad = [], False
        for part in flow_split(rem[1:e]):
            m = KEYTOK.match(part) or QKEY.match(part)
            if not m:
                bad = True
            elif unq(m.group(1)) == "include":
                v = m.group(2).strip()
                t, b = flow_value(v) if v else ([], True)
                targets += t
                bad |= b
        return targets, bad
    # An inline scalar is a multi-project downstream: another repository, nothing to read here.
    return [], rem.startswith(SPECIAL + ("[",))


def flow_job(t):
    """True when a line's value is a flow collection holding a `trigger` or `include` key."""
    m = FIRSTKEY.match(t)
    v = (m.group(1) or "") if m else ""
    if not v.startswith(("{", "[")):
        return False
    return any(c in "{[," and FLOW_JOB.match(v, i + 1) for i, c in unquoted(v))


def local_includes(text):
    """→ (local include targets, unsupported) of one GitLab CI file: the top-level `include`, the
    `spec:` header's `include` and every job's `trigger: include`; targets normalised (norm_target)."""
    if text.startswith("﻿"):
        text = text[1:]
    docs, cur, raw, bad = [], [], [], False
    for ln in text.split("\n"):
        ln = ln.rstrip("\r")
        if ln == "---" or ln.startswith("--- "):
            docs.append(cur)
            cur = []
            # Content on the separator line itself (`--- {include: …}`) is not read: ask.
            bad |= content(ln[4:])
        else:
            cur.append(ln)
    docs.append(cur)
    for lines in docs:
        head = next((ln for ln in lines if content(ln) and not ln.lstrip().startswith("%")), "")
        if head.lstrip().startswith(("{", "[")):
            # A flow-style (JSON) document: its keys are not lines this reader reads, so it asks.
            bad = True
            continue
        root = indent(head)
        masked = set()
        for i, ln in enumerate(lines):
            if i in masked or not content(ln) or not BLOCK_SCALAR.match(strip_comment(ln.strip())):
                continue
            for j in range(i + 1, len(lines)):
                if content(lines[j]) and indent(lines[j]) <= indent(ln):
                    break
                masked.add(j)
        for i, ln in enumerate(lines):
            if i in masked or not content(ln):
                continue
            d, t, b = indent(ln), [], False
            inc = INCLUDE_KEY.match(ln) if d == root else None
            spec = SPEC_KEY.match(ln) if d == root else None
            trig = TRIGGER_KEY.match(ln) if d > root else None
            if inc:
                t, b = include_value(lines, i)
            elif spec and not strip_comment(spec.group(1)).strip():
                for j, k in child_keys(lines, i):
                    if k == "include":
                        tj, bj = include_value(lines, j)
                        t, b = t + tj, b or bj
                    elif k == "<<":
                        b = True
            elif trig:
                t, b = trigger_value(lines, i, strip_comment(trig.group(1)).strip())
            else:
                b = flow_job(strip_comment(ln.strip()))
            raw += t
            bad |= b
    return raw, bad


def wild_match(path, pat):
    """`*` (crossing `/`) is the only wildcard; case-folded, linear, no backtracking. GitLab's `**/` also
    matches no directory at all, so it is read as a plain `*`: a wider match, never a narrower one."""
    p, parts = path.lower(), pat.lower().replace("**/", "*").split("*")
    if len(parts) == 1:
        return p == parts[0]
    head, tail = parts[0], parts[-1]
    if len(p) < len(head) + len(tail) or not p.startswith(head) or not p.endswith(tail):
        return False
    i, end = len(head), len(p) - len(tail)
    for mid in parts[1:-1]:
        k = p.find(mid, i, end)
        if k < 0:
            return False
        i = k + len(mid)
    return True


def gitlab_includes(half):
    """→ (literal targets, wildcard patterns, reasons discovery was incomplete) of the local includes
    `.gitlab-ci.yml` pulls in, nested, read at the half's base and at its tree."""
    lits, pats, why = set(), set(), []
    for role, rev in (("base", half.base), ("tree", half.tree)):
        queue, seen, opened, files, expanded = [GITLAB_CI], set(), 0, None, set()
        while queue:
            path = queue.pop(0)
            if path in seen:
                continue
            seen.add(path)
            # The type comes from the tree entry: cat-file on a directory or a gitlink would raise.
            out = half.g("--literal-pathspecs", "ls-tree", "-z", rev, "--", path)[1]
            ent = [r for r in out.split("\0") if "\t" in r and r.split("\t", 1)[1] == path]
            if not ent:
                continue
            if ent[0].split("\t", 1)[0].split(" ")[1] != "blob":
                why.append("not a file %s" % path)
                continue
            if path != GITLAB_CI:
                if opened >= INCLUDE_CAP:
                    why.append("cap %d reached in %s" % (INCLUDE_CAP, role))
                    break
                opened += 1
            try:
                text = half.raw(rev, path).decode("utf-8")
            except UnicodeDecodeError:
                why.append("unreadable %s" % path)
                continue
            targets, bad = local_includes(text)
            if bad:
                why.append("unsupported include form in %s" % path)
            for t in targets:
                if "*" in t:
                    pats.add(t)
                    if t in expanded:
                        continue
                    expanded.add(t)
                    if files is None:
                        files = [f for f in half.g("ls-tree", "-r", "--name-only", "-z", rev)[1].split("\0") if f]
                    queue.extend(f for f in files if wild_match(f, t))
                else:
                    lits.add(t)
                    queue.append(t)
    return lits, pats, list(dict.fromkeys(why))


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

    lits, pats, why = gitlab_includes(half) if "ci" in rules else (set(), set(), [])
    low = {lit.lower() for lit in lits}
    for p in half.paths:
        if any_match(p, GATE):
            add("gate", p)
        if is_settings(p) or any_match(p, SETTINGS):
            add("settings", p)
        if any_match(p, GUARDS):
            add("guards", p)
        if any_match(p, CI):
            add("ci", p)
        elif p.lower() in low or any(wild_match(p, q) for q in pats):
            add("ci", p, "gitlab-ci include")
        if rules.get("sensitive-paths") and any_match(p, pol["sensitive_paths"]):
            add("sensitive-paths", p)
        for rid in pol["project"]:
            if any_match(p, rules[rid]["paths"]):
                add(rid, p)
    for reason in why:
        add("ci", GITLAB_CI, "gitlab-ci includes incomplete — " + reason)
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
    if half.name == "project" and "always-ask" in rules:
        add("always-ask", None, pol["always_ask"])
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


def take_all_lock(ledger):
    """The lock over every team's cards (`_all.lock`; no team name starts with `_`): which sent card
    waited when a word was typed has one answer. Always after the team lock, never around the git work
    of an evaluation, which would block every other team."""
    return take_lock(ledger, "_all")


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


def gate_verdict(record, decision, card, mis, published, answers, point, indet=None):
    """→ (exit code, the one line) at a publication point under enforce (spec → Gate verdict, first
    match wins). A pass names both trees: the lander and the integrator push only those. <answers>:
    the answers that count (effective_answers); <indet>: the card whose delegated answer cannot be
    verified now and would change the decision (#578) — every gate refuses it. <point>: the consent of
    an always-ask card covers both halves, so the project half waits until the starter half landed."""
    hv = record["halves"]
    trees = " · project-tree %s · starter-tree %s" % ((hv.get("project") or {}).get("tree") or "-",
                                                      (hv.get("starter") or {}).get("tree") or "-")
    out = record["outcome"]
    la = latest(answers, (card or {}).get("id")) or {}
    delegated = la.get("via") == "supervisor-delegated"
    by = "the Supervisor (delegated %s)" % la.get("mandate") if delegated else "the Operator"
    if decision == "closed":
        why = "closed by %s (%s)" % (by, card.get("id"))
    elif out in ("error", "blocked"):
        why = "%s — %s" % (out, record["reason"])
    elif mis:
        why = mis
    elif indet:
        why = "delegated answer of %s cannot be verified now" % indet
    elif not record["obligations"]:
        return 0, "merge policy: proceed" + trees
    elif decision == "approved" and point in ("integrate", "recheck") and hv.get("starter") and not published \
            and "always-ask@project" in record["obligations"]:
        why = "starter half not landed — run team-starter-land.sh %s, then retry" % record["team"]
    elif decision == "approved":
        if delegated:
            return 0, "merge policy: approved by the Supervisor (delegated %s, %s, %s)%s" % (
                la.get("mandate"), card.get("id"), la.get("recorded_at"), trees)
        return 0, "merge policy: approved by the Operator (%s, %s)%s" % (card.get("id"), la.get("recorded_at"), trees)
    else:
        rules = []
        for o in record["obligations"]:
            r = o.rsplit("@", 1)[0]
            if r not in rules:
                rules.append(r)
        why = "ask — %s (card %s, %s)" % (", ".join(rules), (card or {}).get("id") or "none",
                                         "held by " + by if decision == "held" else "unanswered")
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
# Every row a person typed, whatever its time (#639): how the answer of an always-ask card is read.
TYPED = '. "$1/team-evidence.sh" || exit 9\nteam_evidence_typed_rows "$2" || exit 7\n'
WORDS = ("merge", "hold", "close")


# ---- the Supervisor's delegated answer (#578) ------------------------------------------------------

# Run with the main checkout's mandate libraries sourced: $1 is the library dir, the script's own
# arguments follow.
MANDATE_PRE = ('for f in team-lib.sh team-lead-lib.sh team-evidence.sh team-mandate.sh; do . "$1/$f" || exit 9; done\n'
               'shift\n')
# yes | no | unknown — does the grant <mandate> still cover merge-policy for <team> <run>? unknown when
# the Supervisor history does not read whole (it may hold the revoke).
COVER = ('mandate_instructions "$1" >/dev/null 2>&1 || { echo unknown; exit 0; }\n'
         'if [ "$(mandate_covers "$1" merge-policy "$2" "$3" "$4")" = "$4" ]; then echo yes; else echo no; fi\n')
# The delegated answer again, under the lock: the registered Supervisor session, the grant covering
# merge-policy with exactly that id, the call found standalone after the card was issued — then the
# call's own command, printed for the caller to parse.
DVERIFY = ('sid="$(jq -r \'.session_id // empty\' "$1/.agents/team/registry/Supervisor.json" 2>/dev/null)"\n'
           '[ -n "$sid" ] && [ "${CLAUDE_CODE_SESSION_ID:-}" = "$sid" ] || exit 7\n'
           '[ "$(mandate_covers "$1" merge-policy "$2" "$3" "$4")" = "$4" ] || exit 7\n'
           't="$(mandate_transcript "$1" 2>/dev/null)" || exit 7\n'
           'floor="$(team_run_floor "$3" "$6")"; [ -n "$floor" ] || exit 7\n'
           '[ "$(team_evidence_tool_call "$t" "$floor" "$1" "$7" team-merge-policy.sh)" = "$5" ] || exit 7\n'
           'jq -r --arg u "$5" \'select(type == "object" and .type == "assistant" and .uuid == $u)'
           ' | .message.content[]? | select(type == "object" and .type == "tool_use" and .name == "Bash")'
           ' | .input.command // empty\' "$t" 2>/dev/null | head -n 1\n')
DCALL = re.compile(r'^bash (?:\S*/)?\.claude/lib/team-merge-policy\.sh (\S+) answer --delegated --mandate (\S+) '
                   r'--text "([^"]*)" --why "([^"]*)"$')


def mandate_bash(root, script, *args):
    """→ the CompletedProcess of <script> run with <root>'s mandate libraries sourced."""
    lib = os.path.join(root, ".claude", "lib")
    return subprocess.run(["bash", "-c", MANDATE_PRE + script, "merge-policy-delegated", lib] + [str(a) for a in args],
                          capture_output=True, text=True, stdin=subprocess.DEVNULL)


def effective_answers(root, team, run, answers, cache):
    """→ (the answers that count, the delegated ones that cannot be verified now). An Operator answer
    always counts; a delegated one only while its grant still covers merge-policy for the run (a revoke
    stops it at once); its history stays in the record. A delegated hold or close that no longer counts
    hands its card back to the Operator: the answers before it on that card stop counting too, so an
    earlier approve cannot pass. A coverage read that fails is unknown. One read per grant (cache)."""
    eff, unk = [], []
    for a in answers:
        if a.get("via") != "supervisor-delegated":
            eff.append(a)
            continue
        m = str(a.get("mandate") or "")
        if m not in cache:
            r = mandate_bash(root, COVER, root, team, run or "", m) if m else None
            cache[m] = "no" if r is None else r.stdout.strip() if r.returncode == 0 else "unknown"
        if cache[m] == "yes":
            eff.append(a)
            continue
        if cache[m] == "unknown":
            unk.append(a)
        if a.get("answer") in ("hold", "close"):
            eff = [x for x in eff if x.get("card") != a.get("card")]
    return eff, unk


def ledger_write(root, rec_path):
    """The run's ledger rows of every delegated answer of the record (mandate_ledger_merge, once per
    answer); a failure is named and the answer stands — team-delegate.sh's next read completes it."""
    r = mandate_bash(root, 'mandate_ledger_merge "$1" "$2"', root, rec_path)
    if r.returncode != 0:
        print("ledger: not written — %s" % ((r.stderr or "").strip().splitlines() or ["the ledger could not be written"])[0])


def record_delegated(inp, record, rec_path, fresh, mis, d, cache):
    """→ the delegated answer's exit code (#578); writes the record only when the answer is recorded."""
    a, team, root = inp["answer"], record["team"], inp.get("root") or "."
    cid, option, text = a["card"], a["option"], a["text"]
    cards, answers = record["cards"], record["answers"]
    mid, uuid, why = str(d.get("mandate") or ""), str(d.get("uuid") or ""), str(d.get("why") or "")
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
    held = sorted({str(o).rsplit("@", 1)[0] for o in known.get("obligations") or []} & {"gate", "settings", "guards"})
    if held:
        print("answer: %s holds %s — such a card lands only on the Operator's word; send it and record not-done — "
              "nothing recorded" % (cid, ", ".join(held)))
        return 7
    lo = latest([x for x in answers if x.get("via") != "supervisor-delegated"], cid)
    if lo and lo.get("answer") == "hold":
        print("answer: the Operator holds %s (%s) — a decision the Operator took is not delegated; record it "
              "not-done — nothing recorded" % (cid, lo.get("recorded_at")))
        return 7
    ok = bool(mid and uuid and why)
    if ok:
        prefix = '%s answer --delegated --mandate %s --text "%s" --why "' % (team, mid, text)
        r = mandate_bash(root, DVERIFY, root, team, record["run"] or "", mid, uuid, known.get("issued_at") or "", prefix)
        m = DCALL.match(r.stdout.strip()) if r.returncode == 0 else None
        ok = bool(m) and m.group(1) == team and m.group(2) == mid and m.group(3) == text and m.group(4) == why
        if ok:
            t = re.match(r"^%s\s+(merge-[0-9]+)\s+([A-Za-z]+)$" % re.escape(team), m.group(3))
            ok = bool(t) and t.group(1) == cid and t.group(2).lower() == option
    if not ok:
        print("answer: the delegated answer of %s does not verify now (the grant, the Supervisor session or its own "
              "call) — nothing recorded" % cid)
        return 7
    eff, _ = effective_answers(root, team, record["run"], answers, cache)
    la = latest(eff, cid)
    if any(x.get("card") == cid and x.get("uuid") == uuid for x in answers) \
            or (la and la.get("via") == "supervisor-delegated" and la.get("mandate") == mid and la.get("answer") == option):
        print("answer: already recorded (%s %s)" % (cid, option))
        ledger_write(root, rec_path)
        return 0
    if uuid_elsewhere(rec_path, team, answers, uuid, cid):
        print("answer: call %s already answered another card — nothing recorded" % uuid)
        return 4
    cl = closed_card(eff)
    if cl:
        print("answer: run %s was closed (%s) — nothing recorded" % (record["run"], cl))
        return 4
    if fresh or cards[-1].get("id") != cid or record.get("decision") == "none":
        print("answer: %s is not the current card of run %s — the revision or the policy changed; nothing "
              "recorded" % (cid, record["run"]))
        return 4
    lp = record.get("last_pass") or {}
    if option in ("close", "hold") and lp.get("card") == cid:
        print("answer: %s was already cleared for publication at %s (%s) — check whether it landed; nothing "
              "recorded" % (cid, lp.get("at"), lp.get("point")))
        return 4
    take_all_lock(os.path.dirname(rec_path))
    now = utc()
    answers.append({"card": cid, "answer": option, "words": text, "uuid": uuid, "typed_at": now,
                    "recorded_at": now, "via": "supervisor-delegated", "mandate": mid, "why": why})
    eff, _ = effective_answers(root, team, record["run"], answers, cache)
    record["decision"] = decide(cards, eff, record["binding"], record["obligations"])[0]
    try:
        write_atomic(rec_path, dump(record))
    except OSError as e:
        print("answer: record not written — %s" % e)
        return 4
    print("recorded: %s %s %s — decision: %s (the Supervisor, delegated %s)" % (team, cid, option, record["decision"], mid))
    ledger_write(root, rec_path)
    return 0


def transcript_rows(path, reader=READER):
    """→ the rows of <reader> in transcript order ({uuid, ts, m}; READER: the typed user messages naming
    `merge-`); None unless the whole transcript reads (a write in progress gets three retries)."""
    if not path:
        return None
    for i in range(4):
        r = subprocess.run(["bash", "-c", reader, "merge-policy-answer", HERE, path], capture_output=True,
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
    record of the ledger that <team> (`*`: any) matches refuses."""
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


def waiting_at(record, t):
    """Did a sent card of <record> still wait for the Operator at <t>? Stamps are whole seconds, so what
    happened in the same second as <t> clears nothing; a hold and a delegated answer leave it waiting."""
    cards = [c for c in record.get("cards") or [] if isinstance(c, dict)]
    mine = [a for a in record.get("answers") or [] if isinstance(a, dict)
            and a.get("via") != "supervisor-delegated" and (a.get("typed_at") or t) < t]
    for i, c in enumerate(cards):
        if not c.get("sent_at") or c["sent_at"] > t or any((k.get("issued_at") or t) < t for k in cards[i + 1:]):
            continue
        if (latest(mine, c.get("id")) or {}).get("answer") not in ("approve", "close"):
            return True
    return False


def other_waiting(root, ledger, team, t):
    """→ why a bare word typed at <t> may have meant another team, or None. A record counts while its run
    is the one its team's anchor names, or may have been at <t> (the anchor was written since)."""
    for p in sorted(glob.glob(os.path.join(ledger, "*.json"))):
        try:
            rec = load_record(p) or {}
            other = str(rec.get("team") or "")
            anchor = None if other == team else load_record(os.path.join(root, ".agents/team/anchors", other + ".json"))
        except Unreadable:
            return "%s or its team's anchor is unreadable, so another team may have waited" % os.path.basename(p)
        if anchor is None:
            continue
        since = max(str(anchor.get("written_at") or ""), str(anchor.get("launched_at") or ""))
        if (anchor.get("run") == rec.get("run") or not since or since >= t) and waiting_at(rec, t):
            return "a merge card of team %s waited too when it was typed" % other
    return None


def strict_row(inp, team, ledger, known):
    """→ (the Operator's row, None) or (None, why not) for a card that asks for every merge. The newest
    row that could answer is picked first and judged only then: a later hold without a time must win."""
    a, word = inp["answer"], inp["answer"].get("word")
    if not known.get("sent_at"):
        return None, "%s was not sent yet" % known.get("id")
    rows = transcript_rows(a.get("transcript"), TYPED)
    if rows is None:
        return None, "the Supervisor transcript does not read whole"
    if not word:
        addr = re.compile(r"%s\s+merge-[0-9]+(\s|$)" % re.escape(team))
        rows = [r for r in rows if addr.match(r["m"]) or r["m"].lower() in WORDS]
    row = rows[-1] if rows else {"m": ""}
    if row["m"].lower() != word if word else row["m"] != a["text"]:
        return None, "the newest line the Operator typed is not \"%s\"" % (word or a["text"])
    if not row["ok"] or row["ts"] <= known["sent_at"]:
        return None, "the line was not typed after %s was sent (%s)" % (known.get("id"), known["sent_at"])
    why = other_waiting(inp.get("root") or ".", ledger, team, row["ts"]) if word else None
    return (None, why) if why else (row, None)


def record_answer(inp, record, rec_path, fresh, mis, cache):
    """→ the answer verb's exit code; writes the record only when the answer is recorded (Verbs)."""
    if isinstance(inp["answer"].get("delegated"), dict):
        return record_delegated(inp, record, rec_path, fresh, mis, inp["answer"]["delegated"], cache)
    a, team = inp["answer"], record["team"]
    cid, option, text, word = a["card"], a["option"], a["text"], a.get("word")
    cards, answers = record["cards"], record["answers"]
    exact = "%s %s %s" % (team, cid, option) if word else text

    def no(rc, why, typed=False):
        """A refusal. One of a word, and one a new line can heal (<typed>), name the line to type."""
        print("answer: %s — nothing recorded%s" % (why, "; type exactly: " + exact if word or typed else ""))
        return rc

    if record["outcome"] not in ("ask", "proceed"):
        return no(4, "the run is %s — %s" % (record["outcome"], record["reason"]))
    if mis:
        return no(4, "the card's recovery no longer holds (%s)" % mis)
    known = next((c for c in cards if c.get("id") == cid), None)
    if known is None:
        return no(4, "%s is no card of run %s" % (cid, record["run"]))
    if any(str(o).startswith("always-ask@") for o in known.get("obligations") or []):
        ledger = os.path.dirname(rec_path)
        take_all_lock(ledger)
        row, why = strict_row(inp, team, ledger, known)
        if why:
            return no(7, why, typed=True)
        uuid, typed_at, text = row["uuid"], row["ts"], row["m"]
    elif word:
        return no(7, "one word answers only a card that asks for every merge (always-ask)")
    else:
        rows = transcript_rows(a.get("transcript"))
        if rows is None:
            return no(7, "the Supervisor transcript does not read whole", typed=True)
        addr = re.compile(r"%s\s+merge-[0-9]+(\s|$)" % re.escape(team))
        addressed = [r for r in rows if addr.match(str(r.get("m") or "").strip())]
        if any(not r.get("uuid") or not TS.match(str(r.get("ts") or "")) for r in addressed):
            return no(7, "a line addressed to %s merge-… has no message id or time" % team)
        since = [r for r in addressed if r["ts"] >= (known.get("issued_at") or "")]
        if not since or str(since[-1]["m"]).strip() != text:
            return no(7, "the newest line the Operator typed for %s merge-… after %s was issued is not \"%s\""
                      % (team, cid, text), typed=True)
        uuid, typed_at = since[-1]["uuid"], since[-1]["ts"]
    if any(x.get("card") == cid and x.get("uuid") == uuid for x in answers):
        print("answer: already recorded (%s %s)" % (cid, latest(answers, cid).get("answer")))
        return 0
    if uuid_elsewhere(rec_path, "*" if word else team, answers, uuid, cid):
        return no(4, "message %s already answered another card" % uuid)
    root = inp.get("root") or "."
    cl = closed_card(effective_answers(root, team, record["run"], answers, cache)[0])
    if cl:
        return no(4, "run %s was closed by the Operator (%s)" % (record["run"], cl))
    # A revision that asks nothing has no current card: a late reply to the old one changes nothing.
    if fresh or cards[-1].get("id") != cid or record.get("decision") == "none":
        return no(4, "%s is not the current card of run %s — the revision or the policy changed" % (cid, record["run"]))
    lp = record.get("last_pass") or {}
    if option in ("close", "hold") and lp.get("card") == cid:
        return no(4, "%s was already cleared for publication at %s (%s) — check whether it landed"
                  % (cid, lp.get("at"), lp.get("point")))
    answers.append({"card": cid, "answer": option, "words": text, "uuid": uuid, "typed_at": typed_at,
                    "recorded_at": utc(), "via": "supervisor-window"})
    eff = effective_answers(root, team, record["run"], answers, cache)[0]
    record["decision"] = decide(cards, eff, record["binding"], record["obligations"])[0]
    try:
        write_atomic(rec_path, dump(record))
    except OSError as e:
        return no(4, "record not written — %s" % e)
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
    # The answers that decide (#578): a delegated one only while its grant still covers it.
    dcache = {}
    eff, unk = effective_answers(root, team, record["run"], record["answers"], dcache) if enforce else (record["answers"], [])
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
                    h = published_recovery(h, record["cards"], eff, inp.get("starter_origin"))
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
    decision, card, mis, fresh, num, indet = None, None, None, False, 0, None
    if enforce:
        cl = closed_card(eff)
        if record["outcome"] in ("ask", "proceed"):
            mis = mismatch(inp, record) if (gate or ans is not None) else None
            decision, card, issue = decide(record["cards"], eff, record["binding"], record["obligations"])
            if unk:
                # A delegated answer that cannot be verified now and would change the decision: no gate
                # passes on it either way.
                both = [x for x in record["answers"] if any(x is y for y in eff + unk)]
                if decide(record["cards"], both, record["binding"], record["obligations"])[0] != decision:
                    indet = unk[-1].get("card")
                    notes.append("delegated answer of %s cannot be verified now — no gate passes until it can" % indet)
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
        return record_answer(inp, record, rec_path, fresh, mis, dcache) if ledger else 4
    rc, verdict = 0, None
    if gate:
        rc, verdict = gate_verdict(record, decision, card, mis, published, eff, gate, indet)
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
                rc, verdict = gate_verdict(record, None, None, None, published, eff, gate)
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
        lines.append(decision_line(decision, card, eff))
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
        try:
            take_all_lock(os.path.dirname(rec_path))
            c["sent_at"] = utc()
            write_atomic(rec_path, dump(rec))
        except OSError as e:
            print("sent: record not written — %s" % e)
            return 3
    print("sent: %s (%s)" % (cid, c["sent_at"]))
    return 0


def main(argv):
    if len(argv) in (3, 4) and argv[1] == "policy" and argv[3:] in ([], ["--gate"], ["--offline"]):
        tt.OFFLINE_READS = argv[3:] == ["--offline"]
        print(json.dumps(read_policy(argv[2], gate=argv[3:] == ["--gate"], offline=tt.OFFLINE_READS), sort_keys=True))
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
