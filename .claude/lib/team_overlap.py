"""Cross-run overlap of a team run with the line and this machine's other teams (core).

Usage: python3 -I team_overlap.py check <inputs.json> [--save-list]
       python3 -I team_overlap.py record <inputs.json> --list <digest> --by <who> --note <text>
                                  [--order <id,…>]
The inputs JSON is written by team-overlap.sh (the CLI); every revision in it is a pinned sha.
Exit: 0 none / not applicable / reviewed (record: written) · 2 usage · 3 review due (record:
refused) · 4 unresolved. Read-only except `record` (the ledger) and `check --save-list` (a snapshot
of the list), both under the ledger dir of the main checkout.
"""
import argparse
import collections
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True

# ---- hardened git ---------------------------------------------------------------------------------

_ENV = dict(os.environ)
for k in ("GIT_EXTERNAL_DIFF", "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE",
          "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_OBJECT_DIRECTORY"):
    _ENV.pop(k, None)
_ENV.update({"GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull, "GIT_PAGER": "cat",
             "LC_ALL": "C", "GIT_NO_REPLACE_OBJECTS": "1", "GIT_GRAFT_FILE": os.devnull,
             "GIT_OPTIONAL_LOCKS": "0"})


class GitFail(Exception):
    pass


def git(repo, *args, alt=None, ok=(0,), env_add=None):
    """→ (rc, stdout). A read that cannot run clone-configured code, honour replace refs or grafts,
    or read a commit-graph (team-lib.sh: a split graph plus alternates fails to parse commits)."""
    env = dict(_ENV)
    if alt:
        env["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = alt
    env.update(env_add or {})
    r = subprocess.run(["git", "--no-replace-objects", "-c", "core.fsmonitor=false",
                        "-c", "core.hooksPath=/dev/null", "-c", "core.commitGraph=false",
                        "-c", "core.attributesFile=/dev/null", "-c", "core.quotePath=false",
                        "-C", repo, *args],
                       capture_output=True, check=False, env=env)
    out = r.stdout.decode("utf-8", "replace")
    if r.returncode not in ok:
        err = r.stderr.decode("utf-8", "replace").strip().splitlines()
        raise GitFail(err[0] if err else "git %s exit %d" % (args[0], r.returncode))
    return r.returncode, out


def rev(repo, spec, alt=None):
    return git(repo, "rev-parse", "--verify", "-q", spec + "^{commit}", alt=alt)[1].strip()


def is_ancestor(repo, a, b, alt=None):
    return git(repo, "merge-base", "--is-ancestor", a, b, alt=alt, ok=(0, 1))[0] == 0


def merge_base(repo, a, b, alt=None):
    mb = git(repo, "merge-base", a, b, alt=alt)[1].strip()
    if not mb:
        raise GitFail("no merge-base of %s and %s" % (a[:12], b[:12]))
    return mb


def blob(repo, tip, path, alt=None):
    rc, out = git(repo, "rev-parse", "--verify", "-q", "%s:%s" % (tip, path), alt=alt, ok=(0, 1, 128))
    return out.strip() if rc == 0 and out.strip() else "-"


def hand_resolved(repo, a, b, m):
    """→ the paths where the merge commit m differs from git's own merge of a and b (conflict
    markers included, the attributes of a — the branch the landing merges into). The replay writes
    its objects into a temporary store, so the repository's object database stays untouched."""
    objs = git(repo, "rev-parse", "--path-format=absolute", "--git-path", "objects")[1].strip()
    with tempfile.TemporaryDirectory() as tmp:
        env = {"GIT_OBJECT_DIRECTORY": tmp, "GIT_ALTERNATE_OBJECT_DIRECTORIES": objs}
        out = git(repo, "--attr-source", a, "merge-tree", "--write-tree", a, b, ok=(0, 1), env_add=env)[1]
        tree = out.split("\n", 1)[0].strip()
        if not tree:
            raise GitFail("merge-tree of %s and %s wrote no tree" % (a[:12], b[:12]))
        names = git(repo, "diff-tree", "-r", "--no-renames", "--name-only", "-z", tree, m, env_add=env)[1]
    return {p for p in names.split("\0") if p}


# ---- diff parsing ---------------------------------------------------------------------------------

HUNK = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")
DIFF = ["-c", "diff.renames=true", "diff", "--no-ext-diff", "--no-textconv", "--no-color", "-M"]


def name_status(repo, a, b, alt):
    raw = git(repo, *DIFF, "--name-status", "-z", a, b, alt=alt)[1].split("\0")
    entries, i = [], 0
    while i < len(raw) and raw[i]:
        st = raw[i]
        if st[0] in "RC":
            entries.append({"status": st[0], "old": raw[i + 1], "new": raw[i + 2]})
            i += 3
        else:
            p = raw[i + 1]
            entries.append({"status": st[0], "old": None if st[0] == "A" else p,
                            "new": None if st[0] == "D" else p})
            i += 2
    return entries


def parse_chunk(lines, e):
    e.update({"added": [], "removed": [], "hunks": [], "binary": False})
    o = n = 0
    in_hunk = False
    for l in lines:
        m = HUNK.match(l)
        if m:
            a, b, c, d = m.group(1), m.group(2), m.group(3), m.group(4)
            h = (int(a), 1 if b is None else int(b), int(c), 1 if d is None else int(d))
            e["hunks"].append(h)
            o, n, in_hunk = h[0], h[2], True
            continue
        if not in_hunk:
            if l.startswith("Binary files ") or l.startswith("GIT binary patch"):
                e["binary"] = True
            continue
        if l.startswith("+"):
            e["added"].append((n, l[1:]))
            n += 1
        elif l.startswith("-"):
            e["removed"].append((o, l[1:]))
            o += 1


def delta(repo, a, b, alt=None):
    """→ the tree delta a..b: one entry per changed file, renames followed."""
    entries = name_status(repo, a, b, alt)
    if not entries:
        return []
    patch = git(repo, *DIFF, "-U0", a, b, alt=alt)[1].split("\n")
    chunks, cur = [], None
    for l in patch:
        if l.startswith("diff --git "):
            cur = []
            chunks.append(cur)
        elif cur is not None:
            cur.append(l)
    if len(chunks) != len(entries):
        chunks = []
        for e in entries:
            body = git(repo, *DIFF, "-U0", a, b, "--", *sorted(entry_paths(e)), alt=alt)[1].split("\n")
            chunks.append([l for l in body if not l.startswith("diff --git ")])
    for e, ch in zip(entries, chunks):
        parse_chunk(ch, e)
        e["from"], e["at"] = a, b  # `at`: the revision the place's blob is read at
    return entries


# ---- extraction -----------------------------------------------------------------------------------

TEST = re.compile(r"(^|/)tests?/|[-_.]tests?\.")
HEAD_RE = re.compile(r"^#{1,6}\s+(.+?)\s*$")
FUNC_RES = [re.compile(r"^\s*(?:function\s+)?([A-Za-z_][\w:-]*)\s*\(\)\s*\{"),
            re.compile(r"^\s*def\s+(\w+)"),
            re.compile(r"^\s*(?:export\s+)?(?:async\s+)?function\s+(\w+)")]
OPT_RE = re.compile(r"(?<![\w-])--[a-z][a-z0-9-]+")
KEY_RE = re.compile(r'"([A-Za-z_][\w-]*)"\s*:')
PATH_RE = re.compile(r"\.(?:teams|workflow|github|upkeep|groups)(?:\.[A-Za-z_]\w*)+")
FIELD_FILES = re.compile(r"\.(json|sh|bash|py|mjs|js|jq)$|^[^.]*$")
# A jq-style chain only: not a path segment (`.claude/`, `*.md`, `${x}.json`, `<run>.json`,
# `x\.sh`, `.claude-x`) and not a method call (`", ".join(`); otherwise every path in a workflow
# repo reads as a record field. jq's `.x//empty` stays a field.
JQPATH = re.compile(r"(?<![\w/~*}>\\-])((?:\.[A-Za-z_]\w*)+)(?![\w.(-]|/(?!/))")
# A jq variable read (`$t.batch_gate`) only inside a single-quoted segment: the shell expands no
# `$` there, while a shell `"$f.json"` stays a file name.
SQ = re.compile(r"'([^']*)'")
VARPATH = re.compile(r"\$[A-Za-z_]\w*((?:\.[A-Za-z_]\w*)+)(?![\w.(-]|/(?!/))")
# A quoted name is a field only as an index, a key, a lookup or a jq argument — a bare string
# literal (`"status"`, `'main'`) is not.
FIELD_QUOTED = re.compile(r"""\[['"]([A-Za-z_]\w*)['"]\]|"([A-Za-z_]\w*)"\s*:|"""
                          r"""(?:get|has)\(\s*['"]([A-Za-z_]\w*)['"]|--arg\s+([A-Za-z_]\w*)\b""")
MAXLINE = 160
Sym = collections.namedtuple("Sym", "kind scope name path line text")
Prod = collections.namedtuple("Prod", "kind name path line text")


def path_of(e):
    return e["new"] or e["old"]


def entry_paths(e):
    return {p for p in (e["old"], e["new"]) if p}


def is_profile(p):
    return os.path.basename(p or "").startswith("project-profile.json") and \
        (p or "").startswith(".claude/")


def funcs_in(text):
    for r in FUNC_RES:
        m = r.match(text)
        if m:
            return m.group(1)
    return None


def symbols(entries):
    """→ list of Sym added by one side."""
    out = []
    for e in entries:
        if e["binary"] or not e["new"]:
            continue
        for ln, t in e["added"]:
            m = HEAD_RE.match(t)
            if m and e["new"].endswith(".md"):
                out.append(Sym("heading", e["new"], m.group(1), e["new"], ln, t))
            f = funcs_in(t)
            if f:
                out.append(Sym("function", "", f, e["new"], ln, t))
            for o in OPT_RE.findall(t):
                out.append(Sym("option", "", o, e["new"], ln, t))
            if is_profile(e["new"]):
                for k in KEY_RE.findall(t):
                    out.append(Sym("key", "", k, e["new"], ln, t))
            for p in PATH_RE.findall(t):
                out.append(Sym("path", "", p, e["new"], ln, t))
    return out


def ere(s):
    return re.sub(r"([.\[\]()*+?{}|^$\\])", r"\\\1", s)


def base_has(repo, base, kind, scope, name, cache):
    key = (base, kind, scope, name)
    if key in cache:
        return cache[key]
    n = ere(name)
    if kind == "heading":
        args = ["-E", "-e", r"^#{1,6}[[:space:]]+%s[[:space:]]*$" % n, base, "--", scope]
    elif kind == "function":
        args = ["-E", "-e", r"^[[:space:]]*(function[[:space:]]+)?%s[[:space:]]*\(\)[[:space:]]*\{" % n,
                "-e", r"^[[:space:]]*def[[:space:]]+%s([^[:alnum:]_]|$)" % n,
                "-e", r"^[[:space:]]*(export[[:space:]]+)?(async[[:space:]]+)?function[[:space:]]+%s([^[:alnum:]_]|$)" % n,
                base]
    elif kind == "option":
        args = ["-E", "-e", r"(^|[^[:alnum:]_-])%s([^[:alnum:]_-]|$)" % n, base]
    elif kind == "key":
        args = ["-E", "-e", r'"%s"[[:space:]]*:' % n, base, "--", ":(glob).claude/project-profile.json*"]
    else:
        args = ["-F", "-e", name, base]
    try:
        rc = git(repo, "grep", "-q", *args, ok=(0, 1))[0]
        cache[key] = rc == 0
    except GitFail:
        cache[key] = False  # unreadable base: list the place rather than hide it
    return cache[key]


def changed_base_lines(e):
    lines = {ln for ln, _ in e["removed"]}
    for a, b, _c, _d in e["hunks"]:
        if b == 0:
            lines.add(a)
    return lines


def base_text(repo, e, alt):
    """→ the base lines of the entry; a git failure raises (the side is then unresolved)."""
    if not e["old"] or e["binary"]:
        return []
    return git(repo, "cat-file", "blob", "%s:%s" % (e["from"], e["old"]), alt=alt)[1].split("\n")


def jq_fields(text):
    """→ the field names of the jq-style chains in one line (`.a.b`, `'$t.a'`)."""
    out = []
    chains = JQPATH.findall(text)
    for seg in SQ.findall(text):
        chains.extend(VARPATH.findall(seg))
    for chain in chains:
        out.extend(chain.split(".")[1:])
    return out


ASSIGN = re.compile(r"\s*\|?=(?!=)\s*(.*)")


def field_defs(text):
    """→ [(name, value)] of one line: a JSON key with its text up to the next key, a jq assignment
    with its right side; value None is a mention (a read)."""
    out = []
    keys = list(KEY_RE.finditer(text))
    for i, m in enumerate(keys):
        end = keys[i + 1].start() if i + 1 < len(keys) else len(text)
        out.append((m.group(1), text[m.end():end].strip().rstrip(",}] ")))
    found = [(m, text) for m in JQPATH.finditer(text)]
    for seg in SQ.findall(text):
        found.extend((m, seg) for m in VARPATH.finditer(seg))
    for m, src in found:
        names = m.group(1).split(".")[1:]
        a = ASSIGN.match(src, m.end())
        out.extend((n, None) for n in names[:-1])
        out.append((names[-1], a.group(1).strip() if a else None))
    return out


def field_occ(lines):
    """→ {name: (values, the first (line, text))} of the field names on the lines."""
    occ = {}
    for ln, t in lines:
        for name, val in field_defs(t):
            occ.setdefault(name, (set(), (ln, t)))[0].add(val)
    return occ


def changed_fields(e):
    """→ [(name, line, text)]: the fields an entry changed itself — a name its removed lines carry
    and its added lines do not (removed, renamed), or a kept key or assignment with a changed value.
    A name that merely stands on a changed line is no change of that field."""
    rem, add = field_occ(e["removed"]), field_occ(e["added"])
    out = []
    for name, (vals, (ln, t)) in rem.items():
        defs = vals - {None}
        if name not in add or (defs and defs != add[name][0] - {None}):
            out.append((name, ln, t))
    return out


def producers(repo, entries, alt):
    """→ list of Prod: names a side changed that a consumer may read. Function definition ranges
    produce no name (the plan's first cut line): a function name is a common word (`main`,
    `usage`) and matched as a bare word it listed most of a real merge."""
    out = []
    for e in entries:
        p = path_of(e)
        if e["status"] in "MRDT" and e["old"]:
            out.append(Prod("file", os.path.basename(e["old"]), p, None, ""))
            if e["new"] and os.path.basename(e["new"]) != os.path.basename(e["old"]):
                out.append(Prod("file", os.path.basename(e["new"]), p, None, ""))
        if e["binary"]:
            continue
        changed = changed_base_lines(e)
        base = base_text(repo, e, alt) if changed and p.endswith(".md") else []
        if base:
            heads = [(i + 1, len(t) - len(t.lstrip("#")), m.group(1))
                     for i, t in enumerate(base) for m in [HEAD_RE.match(t)] if m]
            for k, (start, lvl, text) in enumerate(heads):
                end = len(base)
                for s2, l2, _t in heads[k + 1:]:
                    if l2 <= lvl:
                        end = s2 - 1
                        break
                if any(start <= c <= end for c in changed):
                    out.append(Prod("heading", text, p, start, base[start - 1]))
        for ln, t in e["removed"]:
            m = HEAD_RE.match(t)
            if m and p.endswith(".md"):
                out.append(Prod("heading", m.group(1), p, ln, t))
        if FIELD_FILES.search(os.path.basename(p)):
            for k, ln, t in changed_fields(e):
                out.append(Prod("field", k, p, ln, t))
    seen, uniq = set(), []
    for x in out:
        if (x.kind, x.name, x.path) not in seen:
            seen.add((x.kind, x.name, x.path))
            uniq.append(x)
    return uniq


def fields_of(text):
    s = set(jq_fields(text))
    for m in FIELD_QUOTED.finditer(text):
        s.update(g for g in m.groups() if g)
    return s


def consumes(kind, name, text):
    if kind == "file":
        return re.search(r"(?<![\w.-])%s(?![\w-])" % re.escape(name), text) is not None
    if kind == "heading":
        return re.search(r"(?<!\w)%s(?!\w)" % re.escape(name), text) is not None
    return name in fields_of(text)


# ---- sides ----------------------------------------------------------------------------------------

def side_paths(entries):
    s = set()
    for e in entries:
        s.update(entry_paths(e))
    return s


def drop_union(repo, target, entries):
    paths = sorted({p for p in side_paths(entries) if p.startswith(".agents/memory/")})
    if not paths:
        return entries
    try:
        out = git(repo, "check-attr", "--source", target, "merge", "--", *paths)[1]
    except GitFail:
        return entries
    union = {l.rsplit(": merge: ", 1)[0] for l in out.splitlines() if l.endswith(": merge: union")}
    return [e for e in entries if not (entry_paths(e) & union)]


def first_line(e):
    if e["added"]:
        return e["added"][0][0]
    if e["hunks"]:
        return e["hunks"][0][2] or None
    return None


def loc(path, line):
    return path if not line else "%s:%d" % (path, line)


class SideFail(Exception):
    def __init__(self, side, err):
        Exception.__init__(self, str(err))
        self.side = side


class Side:
    def __init__(self, repo, sid, label, tip, entries, alt=None):
        self.repo, self.id, self.label, self.tip, self.alt = repo, sid, label, tip, alt
        self.entries = entries
        # Each path's blob is read where its entry ends; a later part of the line wins, so a
        # review clears a place only while neither side changed it again.
        self.at = {}
        for e in entries:
            for p in entry_paths(e):
                self.at[p] = e.get("at") or tip

    def blob(self, path):
        return blob(self.repo["path"], self.at.get(path, self.tip), path, self.alt)


def side_ref(s, path, line, text=None):
    d = {"id": s.id, "path": path, "blob": s.blob(path), "loc": loc(path, line)}
    if text is not None:
        d["line"] = text[:MAXLINE]
    return d


def file_places(cand, other):
    places = []
    for ce in cand.entries:
        cp = entry_paths(ce)
        for oe in other.entries:
            op = entry_paths(oe)
            hit = cp & op
            if not hit:
                continue
            name = path_of(ce) if path_of(ce) in hit else sorted(hit)[0]
            tag = any(TEST.search(p) for p in cp | op)
            places.append({"kind": "file", "test": tag, "name": name,
                           "sides": [side_ref(cand, path_of(ce), first_line(ce)),
                                     side_ref(other, path_of(oe), first_line(oe))]})
    return places


def symbols_by_path(side):
    """→ {(kind, scope, name): {path: the first Sym in that file}} of the symbols a side added."""
    idx = {}
    for s in symbols(side.entries):
        idx.setdefault((s.kind, s.scope, s.name), {}).setdefault(s.path, s)
    return idx


def symbol_places(repo, cand, other, base, cache):
    """One place per symbol both sides added (absent at base) and per pair of files adding it, so a
    later addition in another file is a new place."""
    places = []
    oidx = symbols_by_path(other)
    for k, cfiles in symbols_by_path(cand).items():
        if k not in oidx or base_has(repo["path"], base, *k, cache):
            continue
        for s in cfiles.values():
            for o in oidx[k].values():
                places.append({"kind": "symbol", "test": False, "name": s.name,
                               "sides": [side_ref(cand, s.path, s.line, s.text),
                                         side_ref(other, o.path, o.line, o.text)]})
    return places


def contract_places(repo, cand, other):
    """Both directions: a name one side produces that the other side's added lines read."""
    places = []
    for prod, cons in ((cand, other), (other, cand)):
        seen = set()
        try:
            prods = producers(repo["path"], prod.entries, prod.alt)
        except GitFail as e:
            raise SideFail(prod, e)
        for kind, name, ppath, pline, ptext in prods:
            for ce in cons.entries:
                cp = path_of(ce)
                if ce["binary"] or not ce["new"] or cp == ppath:
                    continue
                for ln, t in ce["added"]:
                    if (name, ppath, cp) in seen or not consumes(kind, name, t):
                        continue
                    seen.add((name, ppath, cp))
                    places.append({"kind": "contract", "test": False, "name": name,
                                   "sides": [side_ref(prod, ppath, pline, ptext), side_ref(cons, cp, ln, t)]})
    return places


def places_between(repo, cand, other, base, cache):
    return (file_places(cand, other) + symbol_places(repo, cand, other, base, cache)
            + contract_places(repo, cand, other))


def fingerprint(place):
    sides = sorted(({k: v for k, v in s.items() if k != "loc"} for s in place["sides"]),
                   key=lambda s: s["id"])
    canon = json.dumps({"kind": place["kind"], "name": place["name"], "sides": sides},
                       sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(canon.encode("utf-8")).hexdigest()


def unresolved_fp(u):
    return hashlib.sha256("\0".join(("unresolved", u["repo"], u["side"], u["reason"]))
                          .encode("utf-8")).hexdigest()


def candidate_of(repo, notes):
    """→ (entries, symbol base, tip, line parts, source line) of the repo's candidate; a git
    failure raises GitFail."""
    rn, path, tgt = repo["name"], repo["path"], repo["target"]
    landed = repo.get("landed")
    if not landed:
        ctip = repo["candidate"]["tip"]
        cbase = merge_base(path, ctip, tgt)
        entries = delta(path, cbase, ctip)
        lb = repo.get("run_base") or ""
        if not lb or git(path, "cat-file", "-e", lb + "^{commit}", ok=(0, 1, 128))[0] != 0:
            lb = cbase
            notes.append("%s base fallback merge-base" % rn)
        return entries, cbase, ctip, [(lb, tgt)], "%s cand %s base %s" % (rn, ctip[:12], cbase[:12])
    tip = landed.get("tip") or ""
    if not landed.get("base"):
        raise GitFail("starter receipt has no base")
    source = "%s cand landed %s base %s%s" % (
        rn, tip[:12], landed["base"][:12], " M %s" % landed["M"][:12] if landed.get("M") else "")
    if not landed.get("M"):
        return delta(path, landed["base"], tip), landed["base"], tip, [(tip, tgt)], source
    m = landed["M"]
    if not tip:
        raise GitFail("starter receipt has no tip")
    m1 = rev(path, m + "^1")
    # The symbol base stays the fork: M^1 already holds the line's own additions.
    entries = delta(path, m1, m)
    # Blobs at the landed tip, as the check before the landing read them — except a path the merge
    # resolved by hand (M differs from git's own merge there): read at M, its review is due again.
    resolved = hand_resolved(path, m1, tip, m)
    for e in entries:
        e["at"] = m if path_of(e) in resolved else tip
    line_parts = [(landed["base"], m1)]
    # An unpushed merge (exit-4/5 recovery) has the target behind M: M..target would replay the
    # candidate in reverse as a line change.
    if is_ancestor(path, m, tgt):
        line_parts.append((m, tgt))
    elif not is_ancestor(path, tgt, m):
        line_parts.append((merge_base(path, m, tgt), tgt))
    return entries, landed["base"], m, line_parts, source


def in_hunk(h, e):
    return any(h[0] <= ln < h[0] + h[1] for ln, _ in e["removed"]) or \
        any(h[2] <= ln < h[2] + h[3] for ln, _ in e["added"])


def line_delta(path, parts, tgt, own):
    """→ the line's delta over its parts. Two parts (before and after a landing) become the net
    change: base..target on the paths the parts touched, minus the lines the landing itself
    brought in (`own`, the candidate's delta) — so what the line added before the landing and
    reverted after it is no change."""
    parts = [(a, b) for a, b in parts if a != b]
    if len(parts) < 2:
        return delta(path, *parts[0]) if parts else []
    touched = set()
    for a, b in parts:
        touched |= side_paths(delta(path, a, b))
    mine = {p: e for e in own for p in entry_paths(e)}
    out = []
    for e in delta(path, parts[0][0], tgt):
        if not entry_paths(e) & touched:
            continue
        ce = next((mine[p] for p in sorted(entry_paths(e)) if p in mine), None)
        if ce and not e["binary"]:
            for k in ("added", "removed"):
                left = collections.Counter(t for _, t in ce[k])
                kept = []
                for ln, t in e[k]:
                    if left[t]:
                        left[t] -= 1
                    else:
                        kept.append((ln, t))
                e[k] = kept
            e["hunks"] = [h for h in e["hunks"] if in_hunk(h, e)]
            if e["status"] == "M" and not e["hunks"]:
                continue
        out.append(e)
    return out


def peer_side(repo, p, half):
    """→ the peer's Side in this repo, or None when its tip is already on the target; a git
    failure raises GitFail."""
    rn, path, tgt = repo["name"], repo["path"], repo["target"]
    if half.get("error"):
        raise GitFail(half["error"])
    alt = os.path.join(half["gitdir"], "objects") if half.get("gitdir") else None
    ptip = half["tip"]
    if git(path, "cat-file", "-e", ptip + "^{commit}", alt=alt, ok=(0, 1, 128))[0] != 0:
        raise GitFail("tip %s not readable" % ptip[:12])
    if is_ancestor(path, ptip, tgt, alt=alt):
        return None
    pe = delta(path, merge_base(path, ptip, tgt, alt=alt), ptip, alt=alt)
    sid = "peer:%s" % p["team"]
    return Side(repo, "%s:%s" % (rn, sid), sid, ptip, drop_union(path, tgt, pe), alt)


def dedupe(items):
    """→ items with one entry per fingerprint, first wins."""
    uniq, seen = [], set()
    for x in items:
        if x["fingerprint"] not in seen:
            seen.add(x["fingerprint"])
            uniq.append(x)
    return uniq


def compute(inp):
    """→ dict(places, unresolved, sources, sides, targets, applicable, notes)."""
    places, unresolved, sources, sides_meta, targets, notes = [], [], [], [], [], []
    other_sides = 0
    for p in inp.get("peers", []):
        if p.get("problem"):
            unresolved.append({"repo": "-", "side": "peer:%s" % p["team"],
                               "reason": "peer %s: %s" % (p["team"], p["problem"])})
    for repo in inp["repos"]:
        rn, path, line, tgt = repo["name"], repo["path"], repo["line"], repo["target"]
        targets.append({"repo": rn, "line": line, "sha": tgt})
        if not repo.get("candidate") and not repo.get("landed"):
            if rn == "starter":
                notes.append("starter: none")
            continue
        try:
            cand_entries, cbase, ctip, line_parts, source = candidate_of(repo, notes)
            sources.append(source)
        except GitFail as e:
            unresolved.append({"repo": rn, "side": "cand", "reason": "%s candidate: %s" % (rn, e)})
            continue
        cand = Side(repo, "%s:cand" % rn, "cand", ctip, drop_union(path, tgt, cand_entries))
        sides_meta.append({"id": cand.id, "repo": rn, "sha": ctip})
        others = []
        try:
            m = (repo.get("landed") or {}).get("M")
            own = cand_entries if m and is_ancestor(path, m, tgt) else []
            le = line_delta(path, line_parts, tgt, own)
            sources.append("%s line %s@%s from %s" % (rn, line, tgt[:12], line_parts[0][0][:12]))
            if le:
                other_sides += 1
                others.append(Side(repo, "%s:line:%s" % (rn, line), "line", tgt, drop_union(path, tgt, le)))
        except GitFail as e:
            unresolved.append({"repo": rn, "side": "line:%s" % line, "reason": "%s line %s: %s" % (rn, line, e)})
        for p in inp.get("peers", []):
            if p.get("problem") or p.get("closed"):
                continue
            half = p.get(rn)
            if not half:
                continue
            try:
                ps = peer_side(repo, p, half)
            except GitFail as e:
                unresolved.append({"repo": rn, "side": "peer:%s" % p["team"],
                                   "reason": "peer %s %s: %s" % (p["team"], rn, e)})
                continue
            if ps is None:
                continue
            other_sides += 1
            sources.append("%s peer %s %s@%s" % (rn, p["team"], half.get("ref", "?"), ps.tip[:12]))
            sides_meta.append({"id": ps.id, "repo": rn, "sha": ps.tip})
            others.append(ps)
        cache = {}
        for o in others:
            if o.label == "line":
                sides_meta.append({"id": o.id, "repo": rn, "sha": tgt})
            try:
                places.extend(places_between(repo, cand, o, cbase, cache))
            except SideFail as e:
                unresolved.append({"repo": rn, "side": e.side.label,
                                   "reason": "%s %s base text: %s" % (rn, e.side.id, e)})
    # One place for a path the line changed before and after a landing; one unresolved entry for a
    # candidate failure met against every other side.
    for pl in places:
        pl["fingerprint"] = fingerprint(pl)
    for u in unresolved:
        u["fingerprint"] = unresolved_fp(u)
    unresolved = dedupe(unresolved)
    return {"places": dedupe(places), "unresolved": unresolved, "sources": sources, "sides": sides_meta,
            "targets": targets, "notes": notes,
            "applicable": other_sides > 0 or bool(unresolved)}


def fingerprints(res):
    return sorted([p["fingerprint"] for p in res["places"]] + [u["fingerprint"] for u in res["unresolved"]])


def digest(res):
    return hashlib.sha256("\n".join(fingerprints(res)).encode("utf-8")).hexdigest()


# ---- ledger ---------------------------------------------------------------------------------------

def ledger_path(inp):
    return os.path.join(inp["ledger_dir"], "%s-%s.json" % (inp["team"], inp["run"]))


def list_path(inp, dg):
    return os.path.join(inp["ledger_dir"], "%s-%s.list-%s.json" % (inp["team"], inp["run"], dg))


def read_ledger(inp):
    try:
        with open(ledger_path(inp), encoding="utf-8") as fh:
            v = json.load(fh)
    except (OSError, ValueError):
        return {"reviews": []}
    return v if isinstance(v, dict) and isinstance(v.get("reviews"), list) else {"reviews": []}


def reviewed_fps(inp):
    s = set()
    for r in read_ledger(inp)["reviews"]:
        if isinstance(r, dict) and all(r.get(k) == inp[k] for k in ("team", "ticket", "run")):
            s.update(x for x in r.get("fingerprints", []) if isinstance(x, str))
    return s


def write_atomic(path, obj):
    d = os.path.dirname(path)
    os.makedirs(d, mode=0o700, exist_ok=True)
    tmp = "%s.tmp.%d" % (path, os.getpid())
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(obj, fh, indent=2, sort_keys=True)
        fh.write("\n")
    os.replace(tmp, path)


def public_places(res):
    return [{"fingerprint": p["fingerprint"], "kind": p["kind"], "name": p["name"],
             "locations": ["%s: %s" % (s["id"], s["loc"]) for s in p["sides"]]} for p in res["places"]]


def public_unresolved(res):
    return [{"fingerprint": u["fingerprint"], "repo": u["repo"], "side": u["side"],
             "reason": u["reason"]} for u in res["unresolved"]]


def place_line(p):
    a, b = p["sides"]
    return "%s%s: %s — %s: %s · %s: %s" % (p["kind"], " test" if p["test"] else "", p["name"],
                                           a["id"], a["loc"], b["id"], b["loc"])


# ---- verbs ----------------------------------------------------------------------------------------

def report(inp, res, reviewed):
    print("sources: " + ("; ".join(res["sources"]) if res["sources"] else "none"))
    nv = "another machine's runs — compared when they land on the line"
    print("not visible: " + "; ".join([nv] + res["notes"]))
    due_p = [p for p in res["places"] if p["fingerprint"] not in reviewed]
    due_u = [u for u in res["unresolved"] if u["fingerprint"] not in reviewed]
    for p in res["places"]:
        print(place_line(p) + (" [reviewed]" if p["fingerprint"] in reviewed else ""))
    for u in res["unresolved"]:
        print("unresolved: %s%s" % (u["reason"], " [reviewed]" if u["fingerprint"] in reviewed else ""))
    n = len(res["places"])
    if n or res["unresolved"]:
        print("list: " + digest(res))
    rel = os.path.relpath(ledger_path(inp), inp["main_root"])
    if due_u:
        more = " (+%d more)" % (len(due_u) - 1) if len(due_u) > 1 else ""
        print("overlap: unresolved — %s%s" % (due_u[0]["reason"], more))
        return 4
    if due_p:
        print("overlap: review due — %d places" % len(due_p))
        return 3
    if n or res["unresolved"]:
        print("overlap: reviewed — %d places (%s)" % (n, rel))
        return 0
    print("overlap: none" if res["applicable"] else "overlap: not applicable")
    return 0


def save_list(inp, res):
    if not (res["places"] or res["unresolved"]):
        return
    dg = digest(res)
    write_atomic(list_path(inp, dg),
                 {"digest": dg, "places": public_places(res), "unresolved": public_unresolved(res)})


def cmd_check(inp, a):
    res = compute(inp)
    if a.save_list:
        save_list(inp, res)
    return report(inp, res, reviewed_fps(inp))


def describe(x):
    if "kind" in x:
        return "%s: %s — %s" % (x["kind"], x["name"], " · ".join(x["locations"]))
    return "unresolved: %s" % x["reason"]


def explain_mismatch(inp, res, wanted):
    """Prints what changed between the saved list `wanted` and the current one — or, with no saved
    list, every current entry not yet reviewed."""
    cur = {x["fingerprint"]: x for x in public_places(res) + public_unresolved(res)}
    try:
        with open(list_path(inp, wanted), encoding="utf-8") as fh:
            v = json.load(fh)
        saved = {x["fingerprint"]: x for x in v.get("places", []) + v.get("unresolved", [])}
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        print("no saved list for %s — read the current list:" % wanted)
        rv = reviewed_fps(inp)
        for fp, x in cur.items():
            if fp not in rv:
                print("  " + describe(x))
        return
    for fp, x in cur.items():
        if fp not in saved:
            print("new: " + describe(x))
    for fp, x in saved.items():
        if fp not in cur:
            print("gone: " + describe(x))


def cmd_record(inp, a):
    if not (a.by or "").strip() or not (a.note or "").strip():
        print("error: --by and --note must not be empty", file=sys.stderr)
        return 2
    res = compute(inp)
    if not (res["places"] or res["unresolved"]):
        print("overlap: nothing to review — refused, no record written")
        return 3
    d = digest(res)
    if a.list != d:
        print("refused: digest %s is not the current list %s" % (a.list, d))
        explain_mismatch(inp, res, a.list)
        return 3
    sides = res["sides"]
    order = [s.strip() for s in a.order.split(",") if s.strip()] if a.order else [s["id"] for s in sides]
    led = read_ledger(inp)
    led["reviews"].append({
        "team": inp["team"], "ticket": inp["ticket"], "run": inp["run"], "sides": sides,
        "sources": res["sources"], "targets": res["targets"], "order": order,
        "places": public_places(res), "unresolved": public_unresolved(res), "digest": d,
        "fingerprints": fingerprints(res),
        "by": a.by.strip(), "note": a.note.strip(),
        "at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")})
    write_atomic(ledger_path(inp), led)
    print("recorded: %d places, %d unresolved → %s" % (
        len(res["places"]), len(res["unresolved"]), os.path.relpath(ledger_path(inp), inp["main_root"])))
    return 0


class Parser(argparse.ArgumentParser):
    def error(self, message):
        print("error: %s" % message, file=sys.stderr)
        sys.exit(2)


def main(argv):
    ap = Parser(prog="team_overlap.py")
    sub = ap.add_subparsers(dest="verb", required=True)
    c = sub.add_parser("check")
    c.add_argument("inputs")
    c.add_argument("--save-list", action="store_true")
    r = sub.add_parser("record")
    r.add_argument("inputs")
    r.add_argument("--list", required=True)
    r.add_argument("--by", required=True)
    r.add_argument("--note", required=True)
    r.add_argument("--order")
    a = ap.parse_args(argv[1:])
    try:
        with open(a.inputs, encoding="utf-8") as fh:
            inp = json.load(fh)
        for k in ("team", "ticket", "run", "main_root", "ledger_dir", "repos"):
            inp[k]
    except (OSError, ValueError, KeyError, TypeError) as e:
        print("error: inputs unreadable: %s" % e, file=sys.stderr)
        return 2
    return cmd_check(inp, a) if a.verb == "check" else cmd_record(inp, a)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
