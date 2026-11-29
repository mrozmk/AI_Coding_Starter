"""Cross-run overlap of a team run with the line and this machine's other teams (core).

Usage: python3 -I team_overlap.py check <inputs.json> [--save-list <dir>]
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


def git(repo, *args, alt=None, ok=(0,)):
    """→ (rc, stdout). A read that cannot run clone-configured code, honour replace refs or grafts,
    or read a commit-graph (team-lib.sh: a split graph plus alternates fails to parse commits)."""
    env = dict(_ENV)
    if alt:
        env["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = alt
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
            paths = [p for p in (e["old"], e["new"]) if p]
            body = git(repo, *DIFF, "-U0", a, b, "--", *paths, alt=alt)[1].split("\n")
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
            heads = [(i + 1, len(t) - len(t.lstrip("#")), HEAD_RE.match(t).group(1))
                     for i, t in enumerate(base) if HEAD_RE.match(t) and p.endswith(".md")]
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
            for ln, t in e["removed"] + e["added"]:
                for k in KEY_RE.findall(t):
                    out.append(Prod("field", k, p, ln, t))
                for k in jq_fields(t):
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
        s.update(p for p in (e["old"], e["new"]) if p)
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
    return [e for e in entries if not ({p for p in (e["old"], e["new"]) if p} & union)]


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
            for p in (e["old"], e["new"]):
                if p:
                    self.at[p] = e.get("at") or tip

    def blob(self, path):
        return blob(self.repo["path"], self.at.get(path, self.tip), path, self.alt)


def places_between(repo, cand, other, base, cache):
    places = []

    def side(s, path, line, text=None):
        d = {"id": s.id, "path": path, "blob": s.blob(path), "loc": loc(path, line)}
        if text is not None:
            d["line"] = text[:MAXLINE]
        return d

    # file
    for ce in cand.entries:
        cp = {p for p in (ce["old"], ce["new"]) if p}
        for oe in other.entries:
            op = {p for p in (oe["old"], oe["new"]) if p}
            hit = cp & op
            if not hit:
                continue
            name = path_of(ce) if path_of(ce) in hit else sorted(hit)[0]
            tag = any(TEST.search(p) for p in cp | op)
            places.append({"kind": "file", "test": tag, "name": name,
                           "sides": [side(cand, path_of(ce), first_line(ce)),
                                     side(other, path_of(oe), first_line(oe))]})
    # symbol
    cs, os_ = symbols(cand.entries), symbols(other.entries)
    index = {}
    for s in os_:
        index.setdefault((s.kind, s.scope, s.name), s)
    done = set()
    for s in cs:
        k = (s.kind, s.scope, s.name)
        if k in done or k not in index:
            continue
        done.add(k)
        if base_has(repo["path"], base, s.kind, s.scope, s.name, cache):
            continue
        o = index[k]
        places.append({"kind": "symbol", "test": False, "name": s.name,
                       "sides": [side(cand, s.path, s.line, s.text), side(other, o.path, o.line, o.text)]})
    # contract, both directions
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
                                   "sides": [side(prod, ppath, pline, ptext), side(cons, cp, ln, t)]})
    return places


def fingerprint(place):
    sides = sorted(({k: v for k, v in s.items() if k != "loc"} for s in place["sides"]),
                   key=lambda s: s["id"])
    canon = json.dumps({"kind": place["kind"], "name": place["name"], "sides": sides},
                       sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(canon.encode("utf-8")).hexdigest()


def unresolved_fp(u):
    return hashlib.sha256("\0".join(("unresolved", u["repo"], u["side"], u["reason"]))
                          .encode("utf-8")).hexdigest()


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
        cand_d = repo.get("candidate")
        landed = repo.get("landed")
        if not cand_d and not landed:
            if rn == "starter":
                notes.append("starter: none")
            continue
        try:
            if landed:
                tip = landed.get("tip") or ""
                if not landed.get("base"):
                    raise GitFail("starter receipt has no base")
                if landed.get("M"):
                    m = landed["M"]
                    if not tip:
                        raise GitFail("starter receipt has no tip")
                    m1 = rev(path, m + "^1")
                    # The symbol base stays the fork: M^1 already holds the line's own additions.
                    cand_entries, cbase, ctip = delta(path, m1, m), landed["base"], m
                    # Blobs at the landed tip, as the check before the landing read them.
                    for e in cand_entries:
                        e["at"] = tip
                    line_parts = [(landed["base"], m1)]
                    # An unpushed merge (exit-4/5 recovery) has the target behind M: M..target
                    # would replay the candidate in reverse as a line change.
                    if is_ancestor(path, m, tgt):
                        line_parts.append((m, tgt))
                    elif not is_ancestor(path, tgt, m):
                        line_parts.append((merge_base(path, m, tgt), tgt))
                else:
                    cand_entries, cbase, ctip = delta(path, landed["base"], tip), landed["base"], tip
                    line_parts = [(tip, tgt)]
                sources.append("%s cand landed %s base %s%s" % (
                    rn, tip[:12], landed["base"][:12], " M %s" % landed["M"][:12] if landed.get("M") else ""))
            else:
                ctip = cand_d["tip"]
                cbase = merge_base(path, ctip, tgt)
                cand_entries = delta(path, cbase, ctip)
                lb = repo.get("run_base") or ""
                if not lb or git(path, "cat-file", "-e", lb + "^{commit}", ok=(0, 1, 128))[0] != 0:
                    lb = cbase
                    notes.append("%s base fallback merge-base" % rn)
                line_parts = [(lb, tgt)]
                sources.append("%s cand %s base %s" % (rn, ctip[:12], cbase[:12]))
        except GitFail as e:
            unresolved.append({"repo": rn, "side": "cand", "reason": "%s candidate: %s" % (rn, e)})
            continue
        cand = Side(repo, "%s:cand" % rn, "cand", ctip, drop_union(path, tgt, cand_entries))
        sides_meta.append({"id": cand.id, "repo": rn, "sha": ctip})
        others = []
        try:
            le = []
            for a, b in line_parts:
                if a != b:
                    le.extend(delta(path, a, b))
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
            sid = "peer:%s" % p["team"]
            try:
                if half.get("error"):
                    raise GitFail(half["error"])
                alt = os.path.join(half["gitdir"], "objects") if half.get("gitdir") else None
                ptip = half["tip"]
                if git(path, "cat-file", "-e", ptip + "^{commit}", alt=alt, ok=(0, 1, 128))[0] != 0:
                    raise GitFail("tip %s not readable" % ptip[:12])
                if is_ancestor(path, ptip, tgt, alt=alt):
                    continue
                pb = merge_base(path, ptip, tgt, alt=alt)
                pe = delta(path, pb, ptip, alt=alt)
            except GitFail as e:
                unresolved.append({"repo": rn, "side": sid,
                                   "reason": "peer %s %s: %s" % (p["team"], rn, e)})
                continue
            other_sides += 1
            sources.append("%s peer %s %s@%s" % (rn, p["team"], half.get("ref", "?"), ptip[:12]))
            sides_meta.append({"id": "%s:%s" % (rn, sid), "repo": rn, "sha": ptip})
            others.append(Side(repo, "%s:%s" % (rn, sid), sid, ptip, drop_union(path, tgt, pe), alt))
        cache = {}
        for o in others:
            if o.label == "line":
                sides_meta.append({"id": o.id, "repo": rn, "sha": tgt})
            try:
                places.extend(places_between(repo, cand, o, cbase, cache))
            except SideFail as e:
                unresolved.append({"repo": rn, "side": e.side.label,
                                   "reason": "%s %s base text: %s" % (rn, e.side.id, e)})
    uniq, seen = [], set()
    for pl in places:
        pl["fingerprint"] = fingerprint(pl)
        if pl["fingerprint"] not in seen:  # a path the line changed before and after a landing
            seen.add(pl["fingerprint"])
            uniq.append(pl)
    places = uniq
    uniq, seen = [], set()
    for u in unresolved:
        u["fingerprint"] = unresolved_fp(u)
        if u["fingerprint"] not in seen:  # one candidate failure met against every other side
            seen.add(u["fingerprint"])
            uniq.append(u)
    unresolved = uniq
    return {"places": places, "unresolved": unresolved, "sources": sources, "sides": sides_meta,
            "targets": targets, "notes": notes,
            "applicable": other_sides > 0 or bool(unresolved)}


def digest(res):
    fps = sorted([p["fingerprint"] for p in res["places"]] + [u["fingerprint"] for u in res["unresolved"]])
    return hashlib.sha256("\n".join(fps).encode("utf-8")).hexdigest()


# ---- ledger ---------------------------------------------------------------------------------------

def ledger_path(inp):
    return os.path.join(inp["ledger_dir"], "%s-%s.json" % (inp["team"], inp["run"]))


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
        print(place_line(p) + ("" if p in due_p else " [reviewed]"))
    for u in res["unresolved"]:
        print("unresolved: %s%s" % (u["reason"], "" if u in due_u else " [reviewed]"))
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


def save_list(inp, res, d):
    if not (res["places"] or res["unresolved"]):
        return
    dg = digest(res)
    write_atomic(os.path.join(d, "%s-%s.list-%s.json" % (inp["team"], inp["run"], dg)),
                 {"digest": dg, "places": public_places(res), "unresolved": public_unresolved(res)})


def cmd_check(inp, a):
    res = compute(inp)
    if a.save_list:
        save_list(inp, res, a.save_list)
    return report(inp, res, reviewed_fps(inp))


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
        cur = {x["fingerprint"]: x for x in public_places(res) + public_unresolved(res)}
        saved_f = os.path.join(inp["ledger_dir"], "%s-%s.list-%s.json" % (inp["team"], inp["run"], a.list))
        saved = None
        try:
            with open(saved_f, encoding="utf-8") as fh:
                v = json.load(fh)
            saved = {x["fingerprint"]: x for x in v.get("places", []) + v.get("unresolved", [])}
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            saved = None
        desc = lambda x: ("%s: %s — %s" % (x["kind"], x["name"], " · ".join(x["locations"]))
                          if "kind" in x else "unresolved: %s" % x["reason"])
        if saved is None:
            print("no saved list for %s — read the current list:" % a.list)
            rv = reviewed_fps(inp)
            for fp, x in cur.items():
                if fp not in rv:
                    print("  " + desc(x))
        else:
            for fp, x in cur.items():
                if fp not in saved:
                    print("new: " + desc(x))
            for fp, x in saved.items():
                if fp not in cur:
                    print("gone: " + desc(x))
        return 3
    sides = res["sides"]
    order = [s.strip() for s in a.order.split(",") if s.strip()] if a.order else [s["id"] for s in sides]
    led = read_ledger(inp)
    led["reviews"].append({
        "team": inp["team"], "ticket": inp["ticket"], "run": inp["run"], "sides": sides,
        "sources": res["sources"], "targets": res["targets"], "order": order,
        "places": public_places(res), "unresolved": public_unresolved(res), "digest": d,
        "fingerprints": sorted([p["fingerprint"] for p in res["places"]]
                               + [u["fingerprint"] for u in res["unresolved"]]),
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
    c.add_argument("--save-list")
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
