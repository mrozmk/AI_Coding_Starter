"""Cross-run overlap of a team run with the line and this machine's other teams (core).

Usage: python3 -I team_overlap.py check <inputs.json> [--save-list]
       python3 -I team_overlap.py record <inputs.json> --list <digest> --by <who> --note <text>
                                  [--order <id,…>]
                                  [--reader <json> | --reader-failed <why>]
                                  [--codex <json> | --codex-absent <why>] [--goal <side>=<file>]…
                                  | [--defer-to <peer team>]
       python3 -I team_overlap.py pack <inputs.json> --list <digest> --out <new dir> [--order <id,…>]
                                  [--goal <side>=<file>]…
       python3 -I team_overlap.py record <inputs.json> --list <digest> --by Supervisor --note <text>
                                  --delegated <team>:<run>:<d-n> --lib <main .claude/lib>   (#584)
       python3 -I team_overlap.py with-lock <lock file> -- <command…>
                                  (runs the command holding an flock on the file; exit 3 when it is
                                  not taken within TEAM_OVERLAP_LOCK_SECS, default 10)
The inputs JSON is written by team-overlap.sh (the CLI); every revision in it is a pinned sha.
Exit: 0 none / not applicable / reviewed (record: written) · 2 usage · 3 review due (record:
refused) · 4 unresolved. `pack`: 0 written · 2 usage, --out exists · 3 refused (digest, nothing
due) · 4 git failure. `record --reader`: 0 clean · 3 findings or refused · 4 unresolved · 2 usage
or Codex required. `record --defer-to`: 0 written · 3 refused. Read-only except `record` (the
ledger), `check --save-list` (a snapshot of the list), both under the ledger dir of the main
checkout, and `pack` (its --out directory only).
"""
import argparse
import collections
import copy
import datetime
import fcntl
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time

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


def git_bytes(repo, *args, alt=None, ok=(0,), env_add=None):
    """→ (rc, raw stdout). A read that cannot run clone-configured code, honour replace refs or
    grafts, or read a commit-graph (team-lib.sh: a split graph plus alternates fails to parse
    commits)."""
    env = dict(_ENV)
    if alt:
        env["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = alt
    env.update(env_add or {})
    r = subprocess.run(["git", "--no-replace-objects", "-c", "core.fsmonitor=false",
                        "-c", "core.hooksPath=/dev/null", "-c", "core.commitGraph=false",
                        "-c", "core.attributesFile=/dev/null", "-c", "core.quotePath=false",
                        "-C", repo, *args],
                       capture_output=True, check=False, env=env)
    if r.returncode not in ok:
        err = r.stderr.decode("utf-8", "replace").strip().splitlines()
        raise GitFail(err[0] if err else "git %s exit %d" % (args[0], r.returncode))
    return r.returncode, r.stdout


def git(repo, *args, alt=None, ok=(0,), env_add=None):
    """→ (rc, stdout decoded); see git_bytes."""
    rc, out = git_bytes(repo, *args, alt=alt, ok=ok, env_add=env_add)
    return rc, out.decode("utf-8", "replace")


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


PACK_IDENT = {"GIT_AUTHOR_NAME": "overlap-pack", "GIT_AUTHOR_EMAIL": "overlap-pack@invalid",
              "GIT_AUTHOR_DATE": "@946684800 +0000", "GIT_COMMITTER_NAME": "overlap-pack",
              "GIT_COMMITTER_EMAIL": "overlap-pack@invalid", "GIT_COMMITTER_DATE": "@946684800 +0000"}


def composed(path, target, chain, alts, tmp):
    """→ the states of merging each (side id, tip) of `chain` in turn onto `target`, as the real
    merges would: the receiving tree's attributes, git's built-in merge. Runs in an isolated bare
    repository `tmp` whose alternates are the repo's objects and the peers' — the clone's config
    (a custom merge driver) is never read and no object lands outside `tmp`."""
    objs = git(path, "rev-parse", "--path-format=absolute", "--git-path", "objects")[1].strip()
    git(tmp, "init", "--bare", "-q", "--template=", tmp)
    os.makedirs(os.path.join(tmp, "objects", "info"), exist_ok=True)
    with open(os.path.join(tmp, "objects", "info", "alternates"), "w", encoding="utf-8") as fh:
        fh.write("\n".join([objs] + [a for a in alts if a]) + "\n")
    gd = "--git-dir=" + tmp
    states, prev = [], target
    for sid, tip in chain:
        rc, out = git(tmp, gd, "--attr-source", prev, "merge-tree", "--write-tree", prev, tip, ok=(0, 1))
        lines = out.split("\n")
        tree = lines[0].strip()
        if not tree:
            raise GitFail("merge-tree of %s and %s wrote no tree" % (prev[:12], tip[:12]))
        conflicted = set()
        for l in lines[1:]:
            if not l:
                break
            if "\t" in l:
                conflicted.add(l.split("\t", 1)[1])
        commit = git(tmp, gd, "commit-tree", tree, "-p", prev, "-p", tip, "-m", "overlap-pack",
                     env_add=PACK_IDENT)[1].strip()
        states.append({"after": sid, "base": prev, "tip": tip, "commit": commit, "conflict": rc == 1,
                       "conflicted": conflicted})
        prev = commit
    return states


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


def chains(text):
    """→ (match, source) of each jq-style chain in one line (`.a.b`, `'$t.a'`); group 1 is the
    chain, the match's offsets are in its source."""
    found = [(m, text) for m in JQPATH.finditer(text)]
    for seg in SQ.findall(text):
        found.extend((m, seg) for m in VARPATH.finditer(seg))
    return found


def jq_fields(text):
    """→ the field names of the jq-style chains in one line."""
    return [n for m, _ in chains(text) for n in m.group(1).split(".")[1:]]


ASSIGN = re.compile(r"\s*\|?=(?!=)\s*(.*)")
# An unquoted key of a jq (or JS) object constructor — `{merge_sha: $m, at: .x}`, also a key opening
# a continued line — when a value follows: not `${x:-y}`, not prose (`Usage: run …`).
JQKEY = re.compile(r"""(?:(?<![\w$])\{|,|^)\s*([A-Za-z_]\w*)\s*:\s*(?=[$."'({\[\d]|true\b|false\b|null\b)""")


def field_defs(text):
    """→ [(name, value)] of one line: a JSON or object-constructor key with its text up to the next
    key, a jq assignment with its right side; value None is a mention (a read)."""
    out = []
    keys = sorted(list(KEY_RE.finditer(text)) + list(JQKEY.finditer(text)), key=lambda m: m.start())
    for i, m in enumerate(keys):
        end = keys[i + 1].start() if i + 1 < len(keys) else len(text)
        out.append((m.group(1), text[m.end():end].strip().rstrip(",}] ")))
    for m, src in chains(text):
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
    def __init__(self, repo, sid, label, tip, entries, alt=None, parts=(), clone=None, ticket=None):
        self.repo, self.id, self.label, self.tip, self.alt = repo, sid, label, tip, alt
        self.entries = entries
        # The revision ranges the delta was computed over (diffs, line history); blobs stay at `at`.
        self.parts = [(a, b) for a, b in parts if a != b]
        self.clone, self.ticket = clone, ticket
        # Each path's blob is read where its entry ends; a later part of the line wins, so a
        # review clears a place only while neither side changed it again.
        self.at = {}
        for e in entries:
            for p in entry_paths(e):
                self.at[p] = e["at"]

    def blob(self, path):
        return blob(self.repo["path"], self.at[path], path, self.alt)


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


def place_canon(place, side_view):
    """→ the canonical JSON of a place: kind, name and its sides through `side_view`, sorted by id."""
    sides = sorted((side_view(s) for s in place["sides"]), key=lambda s: s["id"])
    return json.dumps({"kind": place["kind"], "name": place["name"], "sides": sides},
                      sort_keys=True, separators=(",", ":"))


def fingerprint(place):
    canon = place_canon(place, lambda s: {k: v for k, v in s.items() if k != "loc"})
    return hashlib.sha256(canon.encode("utf-8")).hexdigest()


def unresolved_fp(u):
    return hashlib.sha256("\0".join(("unresolved", u["repo"], u["side"], u["reason"]))
                          .encode("utf-8")).hexdigest()


def candidate_of(repo, notes):
    """→ (entries, symbol base, tip, line parts, source line, candidate parts) of the repo's
    candidate; a git failure raises GitFail."""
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
        return (entries, cbase, ctip, [(lb, tgt)], "%s cand %s base %s" % (rn, ctip[:12], cbase[:12]),
                [(cbase, ctip)])
    tip = landed.get("tip") or ""
    if not landed.get("base"):
        raise GitFail("starter receipt has no base")
    source = "%s cand landed %s base %s%s" % (
        rn, tip[:12], landed["base"][:12], " M %s" % landed["M"][:12] if landed.get("M") else "")
    if not landed.get("M"):
        return (delta(path, landed["base"], tip), landed["base"], tip, [(tip, tgt)], source,
                [(landed["base"], tip)])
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
    return entries, landed["base"], m, line_parts, source, [(m1, m)]


def line_delta(path, parts, tgt, own):
    """→ the line's delta over its parts. Two parts (before and after a landing): a path the
    landing brought in (`own`, the candidate's delta) keeps the parts' entries as they are — a
    later revert of the landed work stays a change, and a path only the part before the landing
    touched keeps its blob where the check before the landing read it; every other path is the
    net change base..target, so what the line added before the landing and reverted after it is
    no change."""
    parts = [(a, b) for a, b in parts if a != b]
    if len(parts) < 2:
        return delta(path, *parts[0]) if parts else []
    deltas = [delta(path, a, b) for a, b in parts]
    touched = set().union(*(side_paths(d) for d in deltas))
    mine = side_paths(own)
    out = [e for d in deltas for e in d if entry_paths(e) & mine]
    out.extend(e for e in delta(path, parts[0][0], tgt)
               if entry_paths(e) & touched and not entry_paths(e) & mine)
    return out


def peer_sid(rn, team):
    """→ the side id of a peer team in repo `rn` (`<repo>:peer:<team>`, as pack.json lists it)."""
    return "%s:peer:%s" % (rn, team)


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
    mb = merge_base(path, ptip, tgt, alt=alt)
    pe = delta(path, mb, ptip, alt=alt)
    return Side(repo, peer_sid(rn, p["team"]), "peer:%s" % p["team"], ptip, drop_union(path, tgt, pe), alt,
                parts=[(mb, ptip)], clone=p.get("clone"), ticket=p.get("ticket"))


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
    side_objs = {}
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
            cand_entries, cbase, ctip, line_parts, source, cparts = candidate_of(repo, notes)
            sources.append(source)
        except GitFail as e:
            unresolved.append({"repo": rn, "side": "cand", "reason": "%s candidate: %s" % (rn, e)})
            continue
        cand = Side(repo, "%s:cand" % rn, "cand", ctip, drop_union(path, tgt, cand_entries),
                    parts=cparts, clone=inp["clone"], ticket=inp["ticket"])
        sides_meta.append({"id": cand.id, "repo": rn, "sha": ctip})
        side_objs[cand.id] = cand
        others = []
        try:
            m = (repo.get("landed") or {}).get("M")
            own = cand_entries if m and is_ancestor(path, m, tgt) else []
            le = line_delta(path, line_parts, tgt, own)
            sources.append("%s line %s@%s from %s" % (rn, line, tgt[:12], line_parts[0][0][:12]))
            if le:
                other_sides += 1
                others.append(Side(repo, "%s:line:%s" % (rn, line), "line", tgt, drop_union(path, tgt, le),
                                   parts=line_parts))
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
            side_objs[o.id] = o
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
            "targets": targets, "notes": notes, "side_objs": side_objs,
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


def read_ledger_file(path):
    try:
        with open(path, encoding="utf-8") as fh:
            v = json.load(fh)
    except (OSError, ValueError):
        return {"reviews": []}
    return v if isinstance(v, dict) and isinstance(v.get("reviews"), list) else {"reviews": []}


def read_ledger(inp):
    return read_ledger_file(ledger_path(inp))


def run_entries(inp):
    """→ [(index, entry)] of the ledger entries of this team, ticket and run, oldest first."""
    return [(i, r) for i, r in enumerate(read_ledger(inp)["reviews"])
            if isinstance(r, dict) and all(r.get(k) == inp[k] for k in ("team", "ticket", "run"))]


Disp = collections.namedtuple("Disp", "state index entry")


def dispositions(entries):
    """→ {fingerprint: Disp}: of `entries` (run_entries()), the newest that judged a place decides
    it — a manual entry (a deferral, record_defer, is one) its `fingerprints`, a reader entry its
    `judged`. State: `cleared` (manual, reader clean), `findings` or `unresolved`."""
    out = {}
    for i, r in entries:
        rd = r.get("reader")
        if isinstance(rd, dict):
            fps = r.get("judged")
            st = {"clean": "cleared", "findings": "findings"}.get(rd.get("outcome"), "unresolved")
        else:
            fps, st = r.get("fingerprints"), "cleared"
        for fp in fps if isinstance(fps, list) else []:
            if isinstance(fp, str):
                out[fp] = Disp(st, i, r)
    return out


def cleared_fps(disp):
    return {fp for fp, d in disp.items() if d.state == "cleared"}


def due_places(res, order, disp):
    """→ the current places not cleared — a place a clean read cleared under another merge order is
    due again; a manual record's clearing stands."""
    due = []
    for p in res["places"]:
        d = disp.get(p["fingerprint"])
        if d is None or d.state != "cleared" \
                or (isinstance(d.entry.get("reader"), dict) and d.entry.get("order") != order):
            due.append(p)
    return due


def ledger_files(inp):
    """→ [(file name, reviews)] of every run ledger under the ledger dir (no receipt, no saved list)."""
    out = []
    try:
        names = sorted(os.listdir(inp["ledger_dir"]))
    except OSError:
        return out
    for n in names:
        if not n.endswith(".json") or n.endswith(".starter.json") or ".list-" in n:
            continue
        reviews = read_ledger_file(os.path.join(inp["ledger_dir"], n))["reviews"]
        out.append((n, [r for r in reviews if isinstance(r, dict)]))
    return out


def open_deferrals(inp):
    """→ [(key, entry)] of the deferrals to this ticket no ledger entry `settles` yet; key is
    `<ledger file>#<entry id>`. Keyed by ticket: a restarted run of the ticket inherits them."""
    files = ledger_files(inp)
    settled = {k for _n, rs in files for r in rs
               for k in (r.get("settles") if isinstance(r.get("settles"), list) else []) if isinstance(k, str)}
    me = norm_ticket(str(inp["ticket"]))
    out = []
    for n, rs in files:
        for r in rs:
            df = r.get("deferred")
            if isinstance(df, dict) and isinstance(df.get("ticket"), str) and norm_ticket(df["ticket"]) == me:
                key = "%s#%s" % (n, r.get("id"))
                if key not in settled:
                    out.append((key, r))
    return sorted(out, key=lambda x: x[0])


def due_state(res, order, disp, opened):
    """→ (due places, due unresolved entries): with an open deferral every place and entry is due."""
    if opened:
        return list(res["places"]), list(res["unresolved"])
    cleared = cleared_fps(disp)
    return due_places(res, order, disp), [u for u in res["unresolved"] if u["fingerprint"] not in cleared]


def finding_line(f):
    t, ps = f["tickets"], f["places"]
    return "%s × %s — %s: %s · %s: %s — %s → %s" % (
        t[0], t[1], ps[0]["side"], ps[0]["loc"], ps[1]["side"], ps[1]["loc"], f["condition"], f["effect"])


def print_settled(opened):
    for _k, r in opened:
        print("settled: deferred %s %s" % (r.get("ticket"), r.get("id")))


def default_order(res):
    """→ the side ids in the planned merge order by default: the line sides (merged) first, then the
    candidates, then the peers."""
    rank = {"line": 0, "cand": 1}
    so = res["side_objs"]
    return sorted(so, key=lambda sid: rank.get(so[sid].label, 2))


def valid_order(order, res):
    """→ whether `order` lists each current side once, every line side first."""
    ids = default_order(res)
    so = res["side_objs"]
    nl = sum(1 for i in ids if so[i].label == "line")
    return sorted(order) == sorted(ids) and all(so[i].label == "line" for i in order[:nl])


def planned_order(entries, res):
    """→ the order of this run's newest reader entry — the Supervisor's planned order, which `check`
    is not given — while it still fits the current sides, else default_order(res)."""
    for _i, r in reversed(entries):
        if isinstance(r.get("reader"), dict) and isinstance(r.get("order"), list):
            return r["order"] if valid_order(r["order"], res) else default_order(res)
    return default_order(res)


def planned_ahead(order, res):
    """→ the unmerged run sides `order` lands before a candidate of the same repo: a read under that
    order judged the candidate after them, so it clears the candidate only once they are on the line."""
    so = res["side_objs"]
    ahead = []
    for k, sid in enumerate(order):
        if so[sid].label == "cand":
            rn = so[sid].repo["name"]
            ahead += [x for x in order[:k] if so[x].repo["name"] == rn and so[x].label != "line"]
    return ahead


def parse_order(spec, res):
    """→ the order `--order` names, the default without one, or None when it is not a permutation
    of the sides with every line side first."""
    if not spec:
        return default_order(res)
    order = [s.strip() for s in spec.split(",") if s.strip()]
    return order if valid_order(order, res) else None


CODE = re.compile(r"\.(sh|py|mjs|js|ts|tsx|bash)$")
REGRESSION_RUN = re.compile(r"(^|/)\.claude/lib/regression/run(-[^/]*)?\.mjs$")


def codex_kind(path):
    """→ 'hook' | 'guard' | 'runner' | 'settings' | None — the four kinds of shared place the
    Operator gave a Codex second reader (#395); a Markdown file is never one."""
    base = os.path.basename(path or "")
    if ("settings" in base and (base.endswith(".json") or base.endswith(".json.tmpl"))) \
            or base in ("hooks.json", "stage-hooks.json"):
        return "settings"
    if not CODE.search(base):
        return None
    if re.search(r"(^|/)hooks/", path):
        return "hook"
    if "guard" in base:
        return "guard"
    if base.startswith("team-run") or "runner" in base or re.search(r"(^|/)runner/", path) \
            or REGRESSION_RUN.search(path):
        return "runner"
    return None


def codex_paths(places):
    return sorted({"%s (%s)" % (s["path"], codex_kind(s["path"]))
                   for p in places for s in p["sides"] if codex_kind(s["path"])})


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

def report(inp, res):
    print("sources: " + ("; ".join(res["sources"]) if res["sources"] else "none"))
    nv = "another machine's runs — compared when they land on the line"
    print("not visible: " + "; ".join([nv] + res["notes"]))
    entries = run_entries(inp)
    disp = dispositions(entries)
    order = planned_order(entries, res)
    opened = open_deferrals(inp)
    due_p, due_u = due_state(res, order, disp, opened)
    due_fp = {p["fingerprint"] for p in due_p}
    due_ufp = {u["fingerprint"] for u in due_u}
    for p in res["places"]:
        print(place_line(p) + ("" if p["fingerprint"] in due_fp else " [reviewed]"))
    for u in res["unresolved"]:
        print("unresolved: %s%s" % (u["reason"], "" if u["fingerprint"] in due_ufp else " [reviewed]"))
    for _k, r in opened:
        for f in r["deferred"].get("findings") or []:
            print("deferred: %s %s — %s" % (r.get("ticket"), r.get("id"), finding_line(f)))
    n = len(res["places"])
    if n or res["unresolved"] or opened:
        print("list: " + digest(res))
    rel = os.path.relpath(ledger_path(inp), inp["main_root"])
    if due_u:
        more = " (+%d more)" % (len(due_u) - 1) if len(due_u) > 1 else ""
        print("overlap: unresolved — %s%s" % (due_u[0]["reason"], more))
        return 4
    decided = [disp[fp] for fp in due_fp if fp in disp]
    unres = [d for d in decided if d.state == "unresolved"]
    if unres:
        newest = max(unres, key=lambda d: d.index)
        print("overlap: unresolved — reader: %s" % newest.entry["reader"].get("why", ""))
        return 4
    if opened:
        k = sum(len(r["deferred"].get("findings") or []) for _k, r in opened)
        if not due_p:
            print("overlap: review due — deferred findings %d · no shared place left: a manual record "
                  "settles them" % k)
        else:
            print("overlap: review due — %d places · deferred findings %d" % (len(due_p), k))
        return 3
    fnd = {d.index: d.entry for d in decided if d.state == "findings"}
    if fnd:
        k = sum(len(e["reader"].get("findings") or []) for e in fnd.values())
        print("overlap: review due — %d places · reader findings %d" % (len(due_p), k))
        return 3
    if due_p:
        print("overlap: review due — %d places" % len(due_p))
        return 3
    read = any(isinstance(disp[p["fingerprint"]].entry.get("reader"), dict) for p in res["places"])
    ahead = planned_ahead(order, res) if read else []
    if ahead:
        print("overlap: review due — read in a planned order that lands %s first: merge it first"
              % ", ".join(ahead))
        return 3
    if n or res["unresolved"]:
        print("overlap: reviewed — %d places (%s)%s" % (n, rel, codex_absent_suffix(entries, res)))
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
    return report(inp, res)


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
        rv = cleared_fps(dispositions(run_entries(inp)))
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


def refuse_digest(inp, res, wanted):
    """→ True (after printing the refusal and what changed) when `wanted` is not the current list."""
    d = digest(res)
    if wanted == d:
        return False
    print("refused: digest %s is not the current list %s" % (wanted, d))
    explain_mismatch(inp, res, wanted)
    return True


def entry_base(inp, res, order, a):
    """→ the keys every ledger entry carries, manual or reader."""
    return {"team": inp["team"], "ticket": inp["ticket"], "run": inp["run"], "sides": res["sides"],
            "sources": res["sources"], "targets": res["targets"], "order": order,
            "places": public_places(res), "unresolved": public_unresolved(res), "digest": digest(res),
            "by": a.by.strip(), "note": a.note.strip(),
            "at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}


def cmd_record(inp, a):
    reader = a.reader is not None or a.reader_failed is not None
    if a.defer_to is not None and (reader or a.codex is not None or a.codex_absent is not None):
        print("error: --defer-to takes no reader", file=sys.stderr)
        return 2
    if (a.codex is not None or a.codex_absent is not None) and not reader:
        print("error: --codex / --codex-absent need --reader or --reader-failed", file=sys.stderr)
        return 2
    if not (a.by or "").strip() or not (a.note or "").strip():
        print("error: --by and --note must not be empty", file=sys.stderr)
        return 2
    if a.delegated is not None:
        if reader or a.defer_to is not None or not a.lib:
            print("error: --delegated takes --lib and no reader or deferral", file=sys.stderr)
            return 2
        return record_delegated(inp, a)
    if reader:
        return record_reader(inp, a)
    if a.defer_to is not None:
        return record_defer(inp, a)
    res = compute(inp)
    opened = open_deferrals(inp)
    if not (res["places"] or res["unresolved"] or opened):
        print("overlap: nothing to review — refused, no record written")
        return 3
    if refuse_digest(inp, res, a.list):
        return 3
    order = [s.strip() for s in a.order.split(",") if s.strip()] if a.order else [s["id"] for s in res["sides"]]
    led = read_ledger(inp)
    entry = dict(entry_base(inp, res, order, a), fingerprints=fingerprints(res))
    if opened:
        entry["settles"] = [k for k, _r in opened]
    led["reviews"].append(entry)
    write_atomic(ledger_path(inp), led)
    print("recorded: %d places, %d unresolved → %s" % (
        len(res["places"]), len(res["unresolved"]), os.path.relpath(ledger_path(inp), inp["main_root"])))
    print_settled(opened)
    return 0


def inbox_taken(inp, peer, rid):
    """→ whether the peer's lead moved the `overlap-finding` item for entry `rid` of this ledger to
    its inbox's done/ (team-inbox.sh frontmatter, then the `entry <rid>:` message line)."""
    rel = os.path.relpath(ledger_path(inp), inp["main_root"])
    want = {"event": "overlap-finding", "ref": rel, "run": str(peer.get("run") or "")}
    d = os.path.join(inp["main_root"], ".agents", "team", "inbox", peer["team"], "done")
    try:
        names = sorted(os.listdir(d))
    except OSError:
        return False
    for n in names:
        raw = read_file(os.path.join(d, n)) if n.endswith(".md") else None
        if raw is None:
            continue
        lines = raw.decode("utf-8", "replace").split("\n")
        marks = [i for i, l in enumerate(lines) if l == "---"][:2]
        if len(marks) < 2 or marks[0] != 0:
            continue
        head = dict(l.split(": ", 1) for l in lines[1:marks[1]] if ": " in l)
        if all(head.get(k) == v for k, v in want.items()) \
                and any(l.startswith("entry %s:" % rid) for l in lines[marks[1] + 1:]):
            return True
    return False


def item_head(raw):
    """→ (frontmatter dict, the message line after the generated summary) of a team-inbox.sh item,
    or None when it does not read as one."""
    lines = raw.decode("utf-8", "replace").split("\n")
    marks = [i for i, l in enumerate(lines) if l == "---"][:2]
    if len(marks) < 2 or marks[0] != 0:
        return None
    head = dict(l.split(": ", 1) for l in lines[1:marks[1]] if ": " in l)
    msg = lines[marks[1] + 2] if len(lines) > marks[1] + 2 else ""
    return head, msg


def entry_routed_elsewhere(inp, team, rid):
    """→ whether an overlap-finding item for entry `rid` of this ledger sits in another address's
    inbox (new/ or done/) than `team`'s (#584: a finding routed to two teams is no one run's)."""
    rel = os.path.relpath(ledger_path(inp), inp["main_root"])
    base = os.path.join(inp["main_root"], ".agents", "team", "inbox")
    try:
        addrs = sorted(os.listdir(base))
    except OSError:
        return False
    for ad in addrs:
        if ad == team:
            continue
        for sub in ("new", "done"):
            d = os.path.join(base, ad, sub)
            try:
                names = sorted(os.listdir(d))
            except OSError:
                continue
            for n in names:
                raw = read_file(os.path.join(d, n)) if n.endswith(".md") else None
                got = item_head(raw) if raw is not None else None
                if got and got[0].get("event") == "overlap-finding" and got[0].get("ref") == rel \
                        and got[1].startswith("entry %s:" % rid):
                    return True
    return False


def outstanding_findings(inp, res):
    """→ (refusal line | None, order, due fingerprints, [(entry id, finding)], [entry ids]): the
    reader findings that decide this list's due places — no unresolved entry due, every due place
    decided by a reader finding (record_defer, and the delegated record of #584)."""
    entries = run_entries(inp)
    disp = dispositions(entries)
    order = planned_order(entries, res)
    due, due_u = due_state(res, order, disp, [])
    if due_u:
        return "refused: unresolved entry still due — %s" % due_u[0]["reason"], order, set(), [], []
    for pl in due:
        d = disp.get(pl["fingerprint"])
        if d is None or d.state != "findings":
            return "refused: %s has no reader finding — read it first" % place_line(pl), order, set(), [], []
    deciding = {disp[pl["fingerprint"]].index: disp[pl["fingerprint"]].entry for pl in due}
    due_fps = {pl["fingerprint"] for pl in due}
    out, rids = [], []
    for i in sorted(deciding):
        e = deciding[i]
        for f in e["reader"].get("findings") or []:
            fp = f.get("fingerprint") if isinstance(f, dict) else None
            fd = disp.get(fp)
            if fd is not None and fd.index == i and fp in due_fps:  # a place gone from the list is moot
                out.append((e.get("id"), f))
                if e.get("id") not in rids:
                    rids.append(e.get("id"))
    if not out:
        return "refused: no outstanding finding", order, due_fps, [], []
    return None, order, due_fps, out, rids


def record_delegated(inp, a):
    """#584: the record of the Supervisor's delegated merge-with-follow-up answer to the overlap
    decision of `<team>:<run>:<d-n>` — under the ledger lock (team-overlap.sh): the list is the
    current one, no open deferral, every outstanding finding names the answering run's ticket and
    one of its sides and was taken by its lead only; right before the write the list, the deferrals
    and the answer (mandate_overlap_verified) are checked again."""
    team, run, dn = (a.delegated.split(":") + ["", "", ""])[:3]

    def refuse(check, why):
        print("refused: delegated %s — %s — %s" % (dn, check, why))
        return 3

    res = compute(inp)
    cur = digest(res)
    if a.list != cur:
        rc = refuse("list", "the current list is %s, not %s" % (cur, a.list))
        explain_mismatch(inp, res, a.list)
        return rc
    if open_deferrals(inp):
        return refuse("coverage", "an open deferral is on the list")
    why, order, _due_fps, out, rids = outstanding_findings(inp, res)
    if why:
        return refuse("coverage", why[len("refused: "):] if why.startswith("refused: ") else why)
    try:
        with open(os.path.join(inp["main_root"], ".agents", "team", "anchors", team + ".json"), encoding="utf-8") as fh:
            anchor = json.load(fh)
    except (OSError, ValueError):
        anchor = {}
    if not isinstance(anchor, dict) or not anchor.get("clone"):
        return refuse("run", "team %s has no anchor naming its clone" % team)
    want = norm_ticket(str(anchor.get("ticket") or ""))
    label = "cand" if team == inp["team"] else "peer:" + team
    asides = {sid for sid, s in res["side_objs"].items() if s.label == label}
    for rid, f in out:
        t = [norm_ticket(str(x)) for x in f.get("tickets") or []]
        sides = {x.get("side") for x in f.get("places") or [] if isinstance(x, dict)}
        if want not in t or not sides & asides:
            return refuse("coverage", "finding %s is not run %s's (#%s)" % (rid, run, anchor.get("ticket")))
    for rid in rids:
        if not inbox_taken(inp, {"team": team, "run": run}, rid):
            return refuse("coverage", "%s has not taken finding %s" % (team, rid))
        if entry_routed_elsewhere(inp, team, rid):
            return refuse("coverage", "finding %s was routed to another team too" % rid)
    entry = dict(entry_base(inp, res, order, a), fingerprints=fingerprints(res))
    wait = os.environ.get("TEAM_OVERLAP_COMMIT_WAIT")  # test-only: a handshake before the final check
    if wait:
        os.makedirs(wait, exist_ok=True)
        open(os.path.join(wait, "reached"), "w").close()
        while not os.path.exists(os.path.join(wait, "go")):
            time.sleep(0.1)
    # The final check, immediately before the append: the whole list again (peers, closures and
    # starter worktrees included), the deferrals, and the answer with its grant.
    p = subprocess.run(["bash", os.path.join(a.lib, "team-overlap.sh"), "check", inp["team"], "--current"],
                       cwd=inp["main_root"], capture_output=True, text=True)
    lists = [l[len("list: "):] for l in p.stdout.splitlines() if l.startswith("list: ")]
    if not lists or lists[-1] != a.list:
        return refuse("list", "the list changed during the record")
    if open_deferrals(inp):
        return refuse("coverage", "an open deferral appeared during the record")
    v = subprocess.run(
        ["bash", "-c", '. "$1/team-lib.sh" && . "$1/team-lead-lib.sh" && . "$1/team-evidence.sh" '
         '&& . "$1/team-mandate.sh" && shift && mandate_overlap_verified "$@"', "_", a.lib,
         inp["main_root"], anchor["clone"], team, run, dn, inp["team"], a.list],
        cwd=inp["main_root"], capture_output=True, text=True)
    if v.returncode != 0:
        line = (v.stderr.strip().splitlines() or ["choice — the answer could not be verified"])[-1]
        print("refused: delegated %s — %s" % (dn, line))
        return 3
    fields = (v.stdout.strip().split("\t") + [""] * 6)[:6]
    rel = os.path.relpath(ledger_path(inp), inp["main_root"])
    if fields[0] != "merge-with-follow-up":
        return refuse("choice", "the answer is %s — act on it with team-delegate.sh overlap" % fields[0])
    if fields[3] != rel:
        return refuse("list", "the answer is for %s, not %s" % (fields[3], rel))
    led = read_ledger(inp)
    entry.update(id="r%d" % (len(led["reviews"]) + 1),
                 delegated={"team": team, "run": run, "decision": dn, "mandate": fields[1], "uuid": fields[5]})
    led["reviews"].append(entry)
    write_atomic(ledger_path(inp), led)
    print("recorded: %d places, %d unresolved → %s (delegated %s %s, %s)" % (
        len(res["places"]), len(res["unresolved"]), rel, team, dn, fields[1]))
    return 0


def with_lock(argv):
    """`with-lock <lock file> -- <command…>`: runs the command holding an exclusive flock on the
    file (the fd is inherited, TEAM_OVERLAP_LOCKED names the file); the kernel releases it when its
    holders die, so nothing is reclaimed by pid."""
    if len(argv) < 3 or argv[1] != "--":
        print("error: with-lock <lock file> -- <command…>", file=sys.stderr)
        return 2
    lock, cmd = argv[0], argv[2:]
    os.makedirs(os.path.dirname(lock) or ".", mode=0o700, exist_ok=True)
    fd = os.open(lock, os.O_RDWR | os.O_CREAT, 0o600)
    try:
        secs = float(os.environ.get("TEAM_OVERLAP_LOCK_SECS") or 10)
    except ValueError:
        secs = 10.0
    end = time.monotonic() + secs
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except OSError:
            if time.monotonic() >= end:
                print("refused: the overlap ledger is locked (%s) — another record holds it; retry" % lock)
                return 3
            time.sleep(0.2)
    rc = subprocess.call(cmd, env=dict(os.environ, TEAM_OVERLAP_LOCKED=lock), pass_fds=(fd,))
    return rc if rc >= 0 else 1


def record_defer(inp, a):
    """Clears the candidate's list on the outstanding reader findings when every one names the peer
    `--defer-to` and that peer's lead has taken it; the deferral stays open against the peer's
    ticket until its own list is read clean or ruled (open_deferrals)."""
    res = compute(inp)
    if refuse_digest(inp, res, a.list):
        return 3
    pt = a.defer_to.strip()
    p = next((x for x in inp.get("peers", []) if x.get("team") == pt and not x.get("problem")), None)
    psides = {sid for sid, s in res["side_objs"].items() if s.label == "peer:" + pt}
    if p is None or not psides:
        print("refused: %s is not a peer of this list" % pt)
        return 3
    why, order, due_fps, out, rids = outstanding_findings(inp, res)
    if why:
        print(why)
        return 3
    want = norm_ticket(str(p.get("ticket") or ""))
    for rid, f in out:
        t = [norm_ticket(str(x)) for x in f.get("tickets") or []]
        sides = {x.get("side") for x in f.get("places") or [] if isinstance(x, dict)}
        if want not in t or not sides & psides:
            tt = (list(f.get("tickets") or []) + ["?", "?"])[:2]
            print("refused: finding %s names %s × %s, not %s (#%s)" % (rid, tt[0], tt[1], pt, p.get("ticket")))
            return 3
    for rid in rids:
        if not inbox_taken(inp, p, rid):
            print("refused: %s has not taken finding %s" % (pt, rid))
            return 3
    led = read_ledger(inp)
    nid = "r%d" % (len(led["reviews"]) + 1)
    led["reviews"].append(dict(
        entry_base(inp, res, order, a), id=nid, fingerprints=sorted(due_fps),
        deferred={"team": pt, "ticket": p.get("ticket"), "run": p.get("run"), "entries": rids,
                  "findings": [f for _r, f in out]}))
    write_atomic(ledger_path(inp), led)
    print("recorded: deferred %s → %s (#%s) · findings %d → %s" % (
        nid, pt, p.get("ticket"), len(out), os.path.relpath(ledger_path(inp), inp["main_root"])))
    return 0


# ---- the cross-run reader (#395): pack, validation, reader records ------------------------------

def sane(s):
    return re.sub(r"[^A-Za-z0-9._-]", "_", s)


def safe_path(p):
    return bool(p) and not os.path.isabs(p) and ".." not in p.split("/")


def norm_ticket(t):
    return t.strip().lstrip("#").lower()


class Pack:
    """Writes files under `out` and remembers them (relative path → bytes) for the evidence hash."""

    def __init__(self, out):
        self.out, self.files, self.msgs, self.notes = out, {}, [], []

    def write(self, rel, data):
        if rel not in self.files:
            full = os.path.join(self.out, rel)
            os.makedirs(os.path.dirname(full), mode=0o700, exist_ok=True)
            with open(full, "wb") as fh:
                fh.write(data)
            self.files[rel] = data
        return rel


def read_file(path):
    try:
        with open(path, "rb") as fh:
            return fh.read()
    except OSError:
        return None


def brief_goal(clone, ticket):
    """→ the `## Ticket` section of the clone's order brief when its `ticket:` header names
    `ticket`, else None (a jira run has no ticket.md; its brief holds the ticket text)."""
    raw = read_file(os.path.join(clone, ".agents", "team", "order-brief.md"))
    if raw is None or ticket is None:
        return None
    lines = raw.decode("utf-8", "replace").split("\n")
    head = next((l for l in lines if l.startswith("ticket:")), None)
    if head is None or norm_ticket(head[len("ticket:"):]) != norm_ticket(ticket):
        return None
    out, inside = [], False
    for l in lines:
        if l.strip() == "## Ticket":
            inside = True
            continue
        if inside and l.strip() in ("## Not ordered", "## In-flight work"):
            break
        if inside:
            out.append(l)
    text = "\n".join(out).strip()
    return (text + "\n").encode("utf-8") if text else None


def side_goal(pk, side, paths, goals):
    rel = "goals/%s.md" % sane(side.id)
    if side.id in goals:
        return pk.write(rel, goals[side.id])
    if side.label == "line":
        chunks = []
        for a, b in side.parts if paths else ():  # no due place on the line: no pathspec, no history
            chunks.append(git_bytes(side.repo["path"], "log", "--format=commit %h%n%B", "%s..%s" % (a, b),
                                    "--", *sorted(paths), alt=side.alt)[1])
        return pk.write(rel, b"".join(chunks))
    clone = side.clone or ""
    text = read_file(os.path.join(clone, ".agents", "team", "ticket.md")) if clone else None
    if text is None and clone:
        text = brief_goal(clone, side.ticket)
    if text is None:
        pk.msgs.append("goal: missing — %s" % side.id)
        text = ("no ticket goal in %s\n" % (clone or "(no clone)")).encode("utf-8")
    return pk.write(rel, text)


def side_diff(pk, side, path):
    paths = next((sorted(entry_paths(e)) for e in side.entries if path in entry_paths(e)), [path])
    out = []
    for a, b in side.parts:
        out.append(("# part %s..%s\n" % (a[:12], b[:12])).encode("utf-8"))
        out.append(git_bytes(side.repo["path"], *DIFF, a, b, "--", *paths, alt=side.alt)[1])
    return pk.write("diffs/%s/%s.diff" % (sane(side.id), path), b"".join(out))


def endpoints(place):
    """→ candidate path lists: a file place is one logical file (its name, else a side's renamed
    path); a symbol or contract place has one endpoint per side path."""
    if place["kind"] == "file":
        cands = [place["name"]]
        for s in place["sides"]:
            if s["path"] not in cands:
                cands.append(s["path"])
        return [cands]
    seen = []
    for s in place["sides"]:
        if s["path"] not in seen:
            seen.append(s["path"])
    return [[p] for p in seen]


def place_states(pk, tmp, place, states, pos):
    """→ the place's composed states, from the first state that holds either side to the last."""
    gd = "--git-dir=" + tmp

    def has(rev, p):
        return git(tmp, gd, "cat-file", "-e", "%s:%s" % (rev, p), ok=(0, 1, 128))[0] == 0

    start = max(1, min(pos.get(s["id"], 0) for s in place["sides"]))
    out = []
    for k in range(start, len(states) + 1):
        st = states[k - 1]
        files = []
        for cands in endpoints(place):
            p = next((c for c in cands if has(st["commit"], c)), None)
            f = {"path": p or cands[0], "conflict": False, "file": None}
            if p:
                f["state"] = "present"
                f["conflict"] = p in st["conflicted"]
                data = git_bytes(tmp, gd, "cat-file", "blob", "%s:%s" % (st["commit"], p))[1]
                f["file"] = pk.write("composed/%d-%s/%s" % (k, sane(st["after"]), p), data)
            else:
                was = any(has(st["base"], c) or has(st["tip"], c) for c in cands)
                f["state"] = "deleted" if was else "absent"
            attr = git(tmp, gd, "check-attr", "--source", st["base"], "merge", "--", f["path"])[1].strip()
            f["merge_attr"] = attr.rsplit(": merge: ", 1)[-1] if attr else ""
            files.append(f)
        out.append({"after": st["after"], "files": files})
    return out


def packable(place):
    """→ whether the place's files can be written under a pack: its side paths (and a file place's
    name, a path too) are relative and stay inside. A symbol or contract name is not a path."""
    return all(safe_path(s["path"]) for s in place["sides"]) \
        and (place["kind"] != "file" or safe_path(place["name"]))


def build_pack(inp, res, order, due, out, goals):
    """→ (pack object, messages): writes the side files, diffs, composed states and goals of the due
    places under `out` (an existing directory); pack.json is the caller's to write."""
    pk = Pack(out)
    so = res["side_objs"]
    repos = {r["name"]: r for r in inp["repos"]}
    places, line_paths = [], {}
    for p in due:
        if not packable(p):
            pk.notes.append("skipped place %s: unsafe path" % p["fingerprint"][:12])
            continue
        sides = []
        for s in p["sides"]:
            side = so[s["id"]]
            f = None
            if s["blob"] != "-":
                data = git_bytes(side.repo["path"], "cat-file", "blob", s["blob"], alt=side.alt)[1]
                f = pk.write("files/%s/%s" % (sane(s["id"]), s["path"]), data)
            sides.append({"id": s["id"], "path": s["path"], "loc": s["loc"], "blob": s["blob"], "file": f,
                          "diff": side_diff(pk, side, s["path"])})
            if side.label == "line":
                line_paths.setdefault(s["id"], set()).add(s["path"])
        places.append({"fingerprint": p["fingerprint"], "kind": p["kind"], "name": p["name"],
                       "test": p["test"], "sides": sides, "states": []})
    def repo_of(sid):
        return so[sid].repo["name"]

    for rn in sorted({repo_of(pl["sides"][0]["id"]) for pl in places}):
        repo = repos[rn]
        chain = [(sid, so[sid].tip) for sid in order if repo_of(sid) == rn and so[sid].label != "line"]
        pos = {sid: k + 1 for k, (sid, _t) in enumerate(chain)}
        with tempfile.TemporaryDirectory() as tmp:
            states = composed(repo["path"], repo["target"], chain, [so[sid].alt for sid, _t in chain], tmp)
            for pl in places:
                if repo_of(pl["sides"][0]["id"]) == rn:
                    pl["states"] = place_states(pk, tmp, pl, states, pos)
    sides_out = []
    for sid in order:
        side = so[sid]
        sides_out.append({"id": sid, "repo": side.repo["name"], "tip": side.tip, "ticket": side.ticket,
                          "goal": side_goal(pk, side, line_paths.get(sid, set()), goals)})
    h = hashlib.sha256()
    for rel in sorted(pk.files):
        data = pk.files[rel]
        if rel.endswith(".diff"):  # the part headers name revisions, not content
            data = b"\n".join(l for l in data.split(b"\n") if not l.startswith(b"# part "))
        h.update(("%s\0%s\n" % (rel, hashlib.sha256(data).hexdigest())).encode("utf-8"))
    h.update(json.dumps({"order": order, "due": sorted(p["fingerprint"] for p in places),
                         "states": [pl["states"] for pl in places]}, sort_keys=True).encode("utf-8"))
    evidence = h.hexdigest()
    cp = codex_paths(places)
    obj = {"team": inp["team"], "ticket": inp["ticket"], "run": inp["run"], "digest": digest(res),
           "evidence": evidence, "order": order, "codex": {"required": bool(cp), "paths": cp},
           "sides": sides_out, "places": places, "unresolved": public_unresolved(res), "notes": pk.notes}
    return obj, pk.msgs


def parse_goals(specs):
    """→ ({side id: bytes}, error)."""
    goals = {}
    for g in specs or []:
        sid, sep, f = g.partition("=")
        if not sep or not sid or not f:
            return None, "--goal wants <side id>=<file>, got %s" % g
        data = read_file(os.path.abspath(f))
        if data is None:
            return None, "--goal file %s unreadable" % f
        goals[sid] = data
    return goals, ""


def pack_prelude(inp, a, res):
    """→ (order, due, goals, rc): the checks `pack` and `record --reader` share; rc None = go on,
    `due` may be empty (each caller words that refusal)."""
    if refuse_digest(inp, res, a.list):
        return None, None, None, 3
    order = parse_order(a.order, res)
    if order is None:
        print("error: --order must list each side once, the merged line first (sides: %s)"
              % ",".join(default_order(res)), file=sys.stderr)
        return None, None, None, 2
    goals, err = parse_goals(a.goal)
    if goals is None:
        print("error: %s" % err, file=sys.stderr)
        return None, None, None, 2
    due = due_state(res, order, dispositions(run_entries(inp)), open_deferrals(inp))[0]
    return order, due, goals, None


def cmd_pack(inp, a):
    res = compute(inp)
    order, due, goals, rc = pack_prelude(inp, a, res)
    if rc is not None:
        return rc
    if not due:
        print("pack: nothing due — refused")
        return 3
    out = os.path.abspath(a.out)
    if os.path.lexists(out):
        print("error: --out %s exists" % out, file=sys.stderr)
        return 2
    os.makedirs(out, 0o700)
    try:
        obj, msgs = build_pack(inp, res, order, due, out, goals)
    except GitFail as e:
        print("error: pack: %s" % e, file=sys.stderr)
        return 4
    write_atomic(os.path.join(out, "pack.json"), obj)
    for m in msgs:
        print(m)
    print("pack: %d places → %s" % (len(obj["places"]), out))
    cp = obj["codex"]["paths"]
    print("codex: required — %s" % ", ".join(cp) if cp else "codex: not required")
    return 0


READER_KEYS = {"digest", "evidence", "order", "verdict", "findings", "notes"}


def load_reader(path):
    """→ (object, error): one JSON object, one surrounding Markdown fence tolerated."""
    raw = read_file(path)
    if raw is None:
        return None, "cannot read %s" % path
    text = raw.decode("utf-8", "replace").strip()
    m = re.match(r"^```[A-Za-z]*\n(.*)\n```$", text, re.S)
    if m:
        text = m.group(1)
    try:
        return json.loads(text), ""
    except ValueError as e:
        return None, "not JSON (%s)" % e


def pair_paths(res, pair, side):
    return {s["path"] for p in res["places"] if {x["id"] for x in p["sides"]} == pair
            for s in p["sides"] if s["id"] == side}


def finding_problem(f, res, tickets):
    """→ why a finding is rejected, or '' when it names a listed place, its two sides, two tickets,
    a condition and an effect."""
    if not isinstance(f, dict):
        return "not an object"
    q = f.get("question")
    if isinstance(q, bool) or not isinstance(q, int) or not 1 <= q <= 4:
        return "question %r is not 1..4" % (q,)
    pl = next((p for p in res["places"] if p["fingerprint"] == f.get("fingerprint")), None)
    if pl is None:
        return "fingerprint %r is not a listed place" % (f.get("fingerprint"),)
    t = f.get("tickets")
    if not (isinstance(t, list) and len(t) == 2 and all(isinstance(x, str) and x.strip() for x in t)):
        return "a finding names two tickets"
    if norm_ticket(t[0]) == norm_ticket(t[1]):
        return "the two tickets are the same (%s)" % t[0]
    ps = f.get("places")
    if not (isinstance(ps, list) and len(ps) == 2 and all(
            isinstance(x, dict) and isinstance(x.get("side"), str) and x["side"]
            and isinstance(x.get("loc"), str) and x["loc"] for x in ps)):
        return "a finding names two places"
    if ps[0]["side"] == ps[1]["side"]:
        return "both places are on %s" % ps[0]["side"]
    pair = {s["id"] for s in pl["sides"]}
    if {ps[0]["side"], ps[1]["side"]} != pair:
        return "not the place's pair (%s)" % " · ".join(sorted(pair))
    for x in ps:
        p = re.sub(r":\d+$", "", x["loc"])
        if p not in pair_paths(res, pair, x["side"]):
            return "path %s is not listed for %s" % (p, x["side"])
    for i, x in enumerate(ps):
        want = tickets.get(x["side"])
        if want is not None and norm_ticket(t[i]) != norm_ticket(want):
            return "ticket %s is not %s's" % (t[i], x["side"])
    for k in ("condition", "effect"):
        if not (isinstance(f.get(k), str) and f[k].strip()):
            return "no %s" % k
    return ""


def validate_reader(obj, res, who, order, evidence):
    """→ (verdict or None, why, valid findings, rejected findings); verdict `incomplete` carries the
    reader's notes as `why`."""
    if not isinstance(obj, dict) or set(obj) != READER_KEYS:
        keys = sorted(obj) if isinstance(obj, dict) else type(obj).__name__
        return None, "reader output unreadable: keys %s, wanted %s" % (keys, sorted(READER_KEYS)), [], []
    if not (isinstance(obj["digest"], str) and isinstance(obj["evidence"], str)
            and isinstance(obj["verdict"], str) and isinstance(obj["findings"], list)
            and isinstance(obj["order"], list) and all(isinstance(x, str) for x in obj["order"])
            and isinstance(obj["notes"], list) and all(isinstance(x, str) for x in obj["notes"])):
        return None, "reader output unreadable: a field has the wrong type", [], []
    if obj["digest"] != digest(res):
        return None, "reader digest %s is not the current list" % obj["digest"], [], []
    if obj["order"] != order:
        return None, "reader order %s is not the planned order %s" % (
            ",".join(obj["order"]), ",".join(order)), [], []
    if obj["evidence"] != evidence():
        return None, "reader evidence is stale — pack again", [], []
    v, fs, notes = obj["verdict"], obj["findings"], obj["notes"]
    if v not in ("clean", "findings", "incomplete"):
        return None, "reader output unreadable: verdict %s" % v, [], []
    if (v == "clean" and fs) or (v == "findings" and not fs) or (v == "incomplete" and not notes):
        return None, "reader output contradicts itself", [], []
    if v == "incomplete":
        return v, "; ".join(notes), [], []
    tickets = {sid: s.ticket for sid, s in res["side_objs"].items()}
    valid, rejected = [], []
    for i, f in enumerate(fs, 1):
        why = finding_problem(f, res, tickets)
        if why:
            rejected.append({"reader": who, "index": i, "why": why, "finding": f})
        else:
            valid.append(dict(f, reader=who))
    return v, "", valid, rejected


def read_verdict(path, res, who, order, evidence):
    """→ (verdict or None, why, valid findings, rejected findings, notes) of one reader's file; the
    notes are the file's own whenever it holds a notes list."""
    obj, err = load_reader(path)
    if err:
        return None, "reader output unreadable: %s" % err, [], [], []
    notes = [n for n in obj["notes"] if isinstance(n, str)] \
        if isinstance(obj, dict) and isinstance(obj.get("notes"), list) else []
    return validate_reader(obj, res, who, order, evidence) + (notes,)


def is_peer(res, sid):
    return res["side_objs"][sid].label.startswith("peer:")


def drift_key(res, place):
    """→ the fingerprint's canonical form with a peer side cut to its id and path: two places with
    one key differ at most in what that peer committed to the place."""
    return place_canon(place, lambda s: {k: v for k, v in s.items() if k in ("id", "path")}
                       if is_peer(res, s["id"]) else {k: v for k, v in s.items() if k != "loc"})


def reproduce(inp, a, res):
    """→ (the list the reader read, its fingerprint → current fingerprint, moved places) when the
    reader's list `a.list` comes back from the peer tips its pack.json pinned and differs from the
    current list only in peer blobs of the same places; else None after printing the refusal."""
    def refuse(why):
        refuse_digest(inp, res, a.list)
        print("not a peer-only change: " + why)

    try:
        with open(os.path.join(os.path.dirname(os.path.abspath(a.reader)), "pack.json"), encoding="utf-8") as fh:
            pk = json.load(fh)
    except (OSError, ValueError):
        pk = None
    if not (isinstance(pk, dict) and pk.get("digest") == a.list and isinstance(pk.get("sides"), list)):
        return refuse("no pack.json for list %s beside the reader" % a.list)
    tips = {s.get("id"): s.get("tip") for s in pk["sides"] if isinstance(s, dict)}
    inp2 = copy.deepcopy(inp)
    for p in inp2.get("peers", []):
        for r in inp2["repos"]:
            half, t = p.get(r["name"]), tips.get(peer_sid(r["name"], p.get("team")))
            if isinstance(half, dict) and not half.get("error") and isinstance(t, str) and t:
                half["tip"] = t
    try:
        rr = compute(inp2)
    except GitFail:
        rr = None
    if rr is None or digest(rr) != a.list:
        return refuse("the pack's pinned peers do not reproduce list %s" % a.list)
    rk, ck = collections.defaultdict(list), collections.defaultdict(list)
    for pl in rr["places"]:
        rk[drift_key(rr, pl)].append(pl)
    for pl in res["places"]:
        ck[drift_key(res, pl)].append(pl)
    if {k: len(v) for k, v in rk.items()} != {k: len(v) for k, v in ck.items()}:
        return refuse("places differ beyond peer blobs")
    if {u["fingerprint"] for u in rr["unresolved"]} != {u["fingerprint"] for u in res["unresolved"]}:
        return refuse("unresolved entries differ")
    fpmap, moved = {}, []
    for k, rl in rk.items():
        for rp, cp in zip(rl, ck[k]):
            fpmap[rp["fingerprint"]] = cp["fingerprint"]
            now = {s["id"]: s for s in cp["sides"]}
            for s in rp["sides"]:
                c = now.get(s["id"])
                if is_peer(rr, s["id"]) and c is not None and c["blob"] != s["blob"]:
                    moved.append({"place": place_line(cp), "side": s["id"], "path": c["path"],
                                  "blob_read": s["blob"], "blob_now": c["blob"]})
    return rr, fpmap, moved


def record_reader(inp, a):
    res = compute(inp)
    if not (res["places"] or res["unresolved"]):
        print("overlap: nothing to review — refused, no record written")
        return 3
    # A peer that committed to a listed place during the read: validate against the list the reader
    # read, record against the current one (the peer's own merge check reads its newer change).
    rres, fpmap, moved = res, None, []
    if a.reader is not None and a.list != digest(res):
        got = reproduce(inp, a, res)
        if got is None:
            return 3
        rres, fpmap, moved = got
    order, due, goals, rc = pack_prelude(inp, a, rres)
    if rc is not None:
        return rc
    if not due:
        print("overlap: nothing due — refused, no record written")
        return 3
    cp = codex_paths([p for p in due if packable(p)])
    if a.reader is not None and cp and a.codex is None and a.codex_absent is None:
        print('refused: codex reader required (%s) — pass --codex <file> or --codex-absent "<why>"'
              % ", ".join(cp))
        return 2
    cache = {}

    def evidence():
        if "v" not in cache:
            with tempfile.TemporaryDirectory() as tmp:
                cache["v"] = build_pack(inp, rres, order, due, tmp, goals)[0]["evidence"]
        return cache["v"]

    try:
        notes = []
        if a.reader_failed is not None:
            cv, cwhy, valid, rejected = None, a.reader_failed.strip() or "reader failed", [], []
        else:
            cv, cwhy, valid, rejected, notes = read_verdict(a.reader, rres, "claude", order, evidence)
            if cv == "incomplete":
                cv, cwhy = None, "reader incomplete: %s" % cwhy
        cstat = cv or "none — %s" % cwhy
        xv, xincomplete, xabsent = None, "", None
        if a.codex_absent is not None:
            xabsent = a.codex_absent.strip() or "no reason given"
        elif a.codex is not None:
            xv, xwhy, xvalid, xrej, xnotes = read_verdict(a.codex, rres, "codex", order, evidence)
            if xv == "incomplete":
                xincomplete, xv = xwhy.strip() or "no reason given", None
                xstat = "incomplete — %s" % xincomplete
            elif xv is None:
                xabsent = "codex output invalid: %s" % xwhy
            else:
                xstat = xv
                valid += xvalid
                rejected += xrej
                notes += ["codex: %s" % n for n in xnotes]
        else:
            xstat = "not-required"
        if xabsent is not None:
            xstat = "absent — %s" % xabsent
    except GitFail as e:
        print("error: record: %s" % e, file=sys.stderr)
        return 4
    if cv is None:
        outcome, why = "unresolved", cwhy
    elif xincomplete:
        outcome, why = "unresolved", "codex incomplete: %s" % xincomplete
    elif valid:
        outcome, why = "findings", ""
    elif cv == "findings" or xv == "findings":
        outcome, why = "unresolved", "every finding rejected"
    else:
        outcome, why = "clean", ""
    if fpmap is not None:
        valid = [dict(f, fingerprint=fpmap.get(f["fingerprint"], f["fingerprint"]),
                      fingerprint_read=f["fingerprint"]) for f in valid]
    cur = (lambda fp: fpmap.get(fp, fp)) if fpmap is not None else (lambda fp: fp)
    judged = sorted(cur(p["fingerprint"]) for p in due if packable(p))  # an unpacked place stays due
    opened = open_deferrals(inp)
    settles = opened and outcome == "clean" and {p["fingerprint"] for p in res["places"]} <= set(judged)
    led = read_ledger(inp)
    rid = "r%d" % (len(led["reviews"]) + 1)
    entry = dict(
        entry_base(inp, res, order, a), id=rid, fingerprints=judged if outcome == "clean" else [],
        judged=judged, listed=fingerprints(res),
        reader={"outcome": outcome, "why": why, "claude": cstat, "codex": xstat,
                "findings": valid, "rejected": rejected, "notes": notes})
    if fpmap is not None:
        entry["drift"] = {"read_digest": a.list, "places": moved}
    if settles:
        entry["settles"] = [k for k, _r in opened]
    led["reviews"].append(entry)
    write_atomic(ledger_path(inp), led)
    for r in rejected:
        print("rejected: %s finding %d — %s" % (r["reader"], r["index"], r["why"]))
    for f in valid:
        print("finding: %s (%s)" % (finding_line(f), f["reader"]))
    for m in moved:
        print("drift: %s — %s %s→%s" % (m["place"], m["side"], m["blob_read"][:7], m["blob_now"][:7]))
    line = "recorded: reader %s %s" % (outcome, rid)
    if why:
        line += " — " + why
    if xabsent is not None:
        line += ", codex " + xstat
    print(line + " → " + os.path.relpath(ledger_path(inp), inp["main_root"]))
    if settles:
        print_settled(opened)
    cleared = cleared_fps(dispositions(run_entries(inp)))
    left = [u for u in res["unresolved"] if u["fingerprint"] not in cleared]
    if outcome == "clean" and left:
        print("unresolved entries remain: %d — a manual record accounts for them" % len(left))
    return {"clean": 0, "findings": 3}.get(outcome, 4)


def codex_absent_suffix(entries, res):
    """→ ` · codex absent — <why>` when the newest reader entry for the current list is clean and
    ran without its Codex reader."""
    d = digest(res)
    for _i, r in reversed(entries):
        if r.get("digest") == d and isinstance(r.get("reader"), dict):
            st = str(r["reader"].get("codex", ""))
            return " · codex " + st if r["reader"].get("outcome") == "clean" and st.startswith("absent") else ""
    return ""


class Parser(argparse.ArgumentParser):
    def error(self, message):
        print("error: %s" % message, file=sys.stderr)
        sys.exit(2)


def main(argv):
    if len(argv) > 1 and argv[1] == "with-lock":
        return with_lock(argv[2:])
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
    rg = r.add_mutually_exclusive_group()
    rg.add_argument("--reader")
    rg.add_argument("--reader-failed")
    xg = r.add_mutually_exclusive_group()
    xg.add_argument("--codex")
    xg.add_argument("--codex-absent")
    r.add_argument("--goal", action="append")
    r.add_argument("--defer-to")
    r.add_argument("--delegated")
    r.add_argument("--lib")
    pk = sub.add_parser("pack")
    pk.add_argument("inputs")
    pk.add_argument("--list", required=True)
    pk.add_argument("--out", required=True)
    pk.add_argument("--order")
    pk.add_argument("--goal", action="append")
    a = ap.parse_args(argv[1:])
    try:
        with open(a.inputs, encoding="utf-8") as fh:
            inp = json.load(fh)
        for k in ("team", "ticket", "run", "main_root", "ledger_dir", "repos", "clone"):
            inp[k]
    except (OSError, ValueError, KeyError, TypeError) as e:
        print("error: inputs unreadable: %s" % e, file=sys.stderr)
        return 2
    return {"check": cmd_check, "record": cmd_record, "pack": cmd_pack}[a.verb](inp, a)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
