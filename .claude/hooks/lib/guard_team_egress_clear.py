"""#323: the Supervisor clearance checker — one decider for both carriers (team-clearance-hook.sh, the
role-profile PermissionRequest hook; team-ask-hook.sh through team_prompt_check's `clearance:` line).

clear_class(tool, tool_input, cwd, project, ctx, main, rules_file) -> {result, class_id, reason, pins,
dest}, result one of
  hard       never cleared: an egress guard verdict (a deny or ask row of its table, #382), a
             human-only or never-waived tier cause, a write to a protected path (settings, role
             profiles, .claude/hooks/**, .codex/hooks.json, the clearance and team ledgers, the main
             checkout's trusted clearance code), a reserved gh operation, a deny or ask rule of the
             session, an unevaluable rule, any error;
  clearable  the one class of clearance-classes.json: starter-worktree-edit (a stage's file edit in
             its run's own starter worktree);
  none       everything else: Claude Code's normal path decides. Also "no decision": a launch rule
             digest that differs, a missing launch profile, a PreToolUse hook whose ask this checker
             does not reproduce (#323 R2-8, R3-1).
Order hard > clearable > none; fails closed (an exception -> hard). #382 removed the mechanical
`pass` and the four egress classes with the guard's proof of harmlessness: the guard no longer asks
for a harmless command, so nothing of that kind is left to clear.
CLI: classify | digest | protected | render | rules-digest (see main()).
Contract: .agents/reference/security-egress.md -> Supervisor clearance (#323).
"""
import ast
import fnmatch
import hashlib
import json
import os
import re
import subprocess
import sys
# Local imports below: never write __pycache__ into the project (callers run python3 -I, not -B).
sys.dont_write_bytecode = True
from urllib.parse import urlsplit

HERE = os.path.dirname(os.path.abspath(__file__))
LIB = os.path.normpath(os.path.join(HERE, "..", "..", "lib"))
sys.path.insert(0, HERE)  # python3 -I drops the script dir from sys.path

import guard_team_egress as g  # noqa: E402

CLASSES = os.path.join(HERE, "clearance-classes.json")
FILE_TOOLS = ("Edit", "Write", "MultiEdit", "NotebookEdit")
TOOLS = ("Bash", "WebFetch") + FILE_TOOLS
MANAGED = "/Library/Application Support/ClaudeCode/managed-settings.json"
LEDGER = re.compile(r"/\.agents/team/(?:clearance|relays|delegated|mandate\.json|registry/supervisor\.hooks\.jsonl)(?:$|[./-])"
                    r"|/\.agents/team/runs/[^/]+/(?:r[0-9]+/)?(?:asks|decisions)(?:$|/)")
HOOK_CMD = re.compile(r'^(?:[A-Z_][A-Z0-9_]*=\S*\s+)*bash\s+"?([^"\s]+)"?(?:\s+[A-Z]+)?$')
PROTECTED_BASE = ("settings*.json", "*.settings.json")


class Hard(Exception):
    """A request that is never passed or cleared."""


class NoDecision(Exception):
    """The checker may not decide this session's request: Claude Code's normal path does."""


def load_classes():
    with open(CLASSES, encoding="utf-8") as fh:
        data = json.load(fh)
    if not isinstance(data, dict) or not isinstance(data.get("version"), int):
        raise Hard("clearance-classes.json unreadable")
    return data


def _lib_path():
    """This checkout's .claude/lib on sys.path, for the lazy imports below. The imports stay
    literal statements: deps_of reads them for the load closure (R1-6)."""
    if LIB not in sys.path:
        sys.path.insert(0, LIB)


def _checker():
    """team_prompt_check (the tier's module `c`)."""
    _lib_path()
    import team_prompt_check
    return team_prompt_check


def _classes_lib():
    _lib_path()
    import team_prompt_classes
    return team_prompt_classes


def _touches():
    _lib_path()
    import touches
    return touches


# --- the list version: version + the policy digest of the trusted clearance code -----------------

def _local_dep(main, name, near):
    for d in (near, ".claude/hooks/lib", ".claude/lib"):
        rel = os.path.normpath(os.path.join(d, name))
        if os.path.isfile(os.path.join(main, rel)):
            return rel
    return None


def deps_of(main, rel):
    """The .claude/ modules one trusted file loads: Python imports of a local module, shell
    `.`/source statements of a sibling library given with a directory part, at a line start or
    after `;`, `&`, `|`, `{`, `(` (so `[ -n "$X" ] || . "$D/lib.sh"` counts too), whatever
    quoting the path carries (`. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"`). Not read: a source
    after `then`/`do`/`!` or without a `/` (no trusted file uses those forms)."""
    full, near, out = os.path.join(main, rel), os.path.dirname(rel), []
    try:
        with open(full, encoding="utf-8") as fh:
            text = fh.read()
    except (OSError, ValueError):
        return out
    if rel.endswith(".py"):
        for node in ast.walk(ast.parse(text)):
            names = [a.name for a in node.names] if isinstance(node, ast.Import) else \
                [node.module] if isinstance(node, ast.ImportFrom) and node.module and not node.level else []
            for n in names:
                dep = _local_dep(main, n.split(".")[0] + ".py", near)
                if dep:
                    out.append(dep)
    elif rel.endswith(".sh"):
        for m in re.finditer(r'(?m)(?:^|[;&|{(])\s*(?:\.|source)\s+[^;&|\n]*?/([A-Za-z0-9_.-]+\.sh)\b', text):
            dep = _local_dep(main, m.group(1), near)
            if dep:
                out.append(dep)
    return out


def closure_missing(main, listed):
    """Members of the load closure of the listed files that the list leaves out (#323 R1-6)."""
    seen, todo, missing = set(listed), list(listed), []
    while todo:
        for dep in deps_of(main, todo.pop()):
            if dep not in seen:
                seen.add(dep)
                missing.append(dep)
                todo.append(dep)
    return sorted(missing)


def policy_digest(main, classes=None):
    """sha256 over the bytes of every trusted_code file of <main>, in list order (a missing file is
    the literal `missing:<path>`); raises Hard when the load closure names an unlisted module."""
    k = classes or load_classes()
    listed = [p for p in k.get("trusted_code") or [] if isinstance(p, str)]
    if not listed:
        raise Hard("no trusted_code list")
    gap = closure_missing(main, listed)
    if gap:
        raise Hard("trusted_code misses " + ", ".join(gap))
    h = hashlib.sha256()
    for rel in listed:
        h.update(rel.encode() + b"\0")
        try:
            with open(os.path.join(main, rel), "rb") as fh:
                h.update(fh.read())
        except OSError:
            h.update(b"missing:" + rel.encode())
        h.update(b"\0")
    return h.hexdigest()


def list_version(main, classes=None):
    k = classes or load_classes()
    return "%d-%s" % (k["version"], policy_digest(main, k)[:16])


# --- the session's rules and hooks (R1-5, R2-2, R2-8, R3-1, R3-2) --------------------------------

def user_config_dir(main):
    """The session's Claude config dir as team_claude_home resolves it: the checkout's declared
    profile (.claude/claude-profile, first line that is neither blank nor a comment), else
    $CLAUDE_CONFIG_DIR, else ~/.claude."""
    try:
        with open(os.path.join(main, ".claude", "claude-profile"), encoding="utf-8") as fh:
            first = next((ln.strip() for ln in fh if ln.strip() and not ln.startswith("#")), "")
        if first:
            return os.path.realpath(os.path.expanduser(first))
    except OSError:
        pass
    return os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")


def rule_sources(project, rules_file, main=None):
    cfg = user_config_dir(main or project)
    out = [("profile", rules_file)] if rules_file else []
    return out + [("project", os.path.join(project, ".claude", "settings.json")),
                  ("local", os.path.join(project, ".claude", "settings.local.json")),
                  ("user", os.path.join(cfg, "settings.json")), ("managed", MANAGED)]


def load_sources(project, rules_file, main=None):
    """[(name, settings)] of every rule source that exists. A missing launch profile is no decision;
    a source that exists but does not read is hard."""
    out = []
    for name, path in rule_sources(project, rules_file, main):
        if name == "profile" and not os.path.isfile(path):
            raise NoDecision("the launch profile %s is missing" % path)
        if not os.path.exists(path):
            continue
        try:
            with open(path, encoding="utf-8") as fh:
                data = json.load(fh)
        except (OSError, ValueError):
            raise Hard("%s settings unreadable" % name)
        if not isinstance(data, dict):
            raise Hard("%s settings unreadable" % name)
        out.append((name, data))
    return out


def rules_of(sources):
    deny, ask = [], []
    for name, data in sources:
        perms = data.get("permissions") or {}
        if not isinstance(perms, dict):
            raise Hard("%s permissions unreadable" % name)
        for tier, acc in (("deny", deny), ("ask", ask)):
            v = perms.get(tier) or []
            if not isinstance(v, list):
                raise Hard("%s %s rules unreadable" % (name, tier))
            acc.extend(r for r in v if isinstance(r, str))
    return deny, ask


def rules_digest(sources):
    deny, ask = rules_of(sources)
    blob = json.dumps({"deny": sorted(set(deny)), "ask": sorted(set(ask))}, sort_keys=True)
    return hashlib.sha256(blob.encode()).hexdigest()


def matcher_hits(m, tool):
    """Claude Code's matcher: empty or * matches all, else a name list or a regex (unanchored; an
    invalid regex counts as matching)."""
    if not isinstance(m, str) or m.strip() in ("", "*"):
        return True
    if tool in [p.strip() for p in re.split(r"[|,]", m)]:
        return True
    try:
        return re.search(m, tool) is not None
    except re.error:
        return True


def foreign_hook(sources, tool, known):
    """The first PreToolUse hook matching <tool> whose ask this checker does not reproduce, or None."""
    for name, data in sources:
        hooks = data.get("hooks") or {}
        pre = hooks.get("PreToolUse") or [] if isinstance(hooks, dict) else None
        if not isinstance(pre, list):
            return "%s hooks unreadable" % name
        for ent in pre:
            if not isinstance(ent, dict):
                return "%s hooks unreadable" % name
            if not matcher_hits(ent.get("matcher"), tool):
                continue
            for h in ent.get("hooks") or []:
                cmd = h.get("command") if isinstance(h, dict) and (h.get("type") or "command") == "command" else None
                m = HOOK_CMD.match(cmd.strip()) if isinstance(cmd, str) else None
                if not (m and "/.claude/hooks/" in m.group(1) and os.path.basename(m.group(1)) in known):
                    return "%s hook %s" % (name, (cmd or "?")[:120] if isinstance(cmd, str) else "?")
    return None


# team-evidence.sh's plugin inventory (the TeamLead's ask provenance reads the same): every enabled
# plugin id → team_evidence_plugins, every CLAUDE_CODE_PLUGIN_DIRS directory → team_evidence_tree.
# Either names a cause for any hook a plugin brings for PreToolUse, PermissionRequest, PostToolUse or
# UserPromptSubmit, and for anything it cannot resolve.
PLUGIN_SH = r'''. "$1" || exit 3
TEAM_EVIDENCE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/clearance-plugins.XXXXXX")" || exit 3
rc=0
if [ -n "$3" ]; then team_evidence_plugins "$2" "$3" > "$TEAM_EVIDENCE_TMP/out" || rc=1; fi
if [ "$rc" = 0 ]; then
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    case "$d" in /*) ;; *) echo "plugin directory $d is not an absolute path" > "$TEAM_EVIDENCE_TMP/out"; rc=1; break ;; esac
    [ -f "$d/.claude-plugin/plugin.json" ] || { echo "plugin directory $d has no .claude-plugin/plugin.json" > "$TEAM_EVIDENCE_TMP/out"; rc=1; break; }
    team_evidence_tree "plugin directory $d" "$d" > "$TEAM_EVIDENCE_TMP/out" || { rc=1; break; }
  done <<<"$4"
fi
[ "$rc" = 0 ] || head -n 1 "$TEAM_EVIDENCE_TMP/out"
rm -rf "$TEAM_EVIDENCE_TMP"
exit "$rc"'''


def plugin_cause(sources, main, project):
    """Why the session's plugins may carry a hook this checker does not reproduce (R3-1), or None:
    an enabled plugin or a plugin directory whose inventory shows a guarded hook or cannot be
    resolved. No enabled plugin and no plugin directory → None without running anything."""
    ids, dirs = set(), []
    envs = [("environment", {k: v for k, v in os.environ.items() if k.startswith("CLAUDE_CODE_PLUGIN_")})]
    for name, data in sources:
        ep = data.get("enabledPlugins")
        if ep is not None and not isinstance(ep, dict):
            return "%s enabledPlugins unreadable" % name
        ids.update(k for k, v in (ep or {}).items() if v is not False and v is not None)
        env = data.get("env")
        if env is not None and not isinstance(env, dict):
            return "%s env unreadable" % name
        envs.append((name, env or {}))
    for name, env in envs:
        if env.get("CLAUDE_CODE_PLUGIN_CACHE_DIR") not in (None, ""):
            return "%s sets CLAUDE_CODE_PLUGIN_CACHE_DIR" % name
        pd = env.get("CLAUDE_CODE_PLUGIN_DIRS")
        if pd is not None and not isinstance(pd, str):
            return "%s CLAUDE_CODE_PLUGIN_DIRS unreadable" % name
        dirs += [os.path.expanduser(d) for d in (pd or "").split(":") if d]
    cfg = user_config_dir(main or project)
    for root, _, files in os.walk(os.path.join(cfg, "plugins", "synced"), followlinks=True):
        if any(f.lower() in ("hooks.json", "plugin.json") or f.lower().endswith(".md") for f in files):
            return "account-synced plugin content cannot be inventoried"  # as team_evidence_ask_hooks_in
    if not ids and not dirs:
        return None
    lib = os.path.join(main or project, ".claude", "lib", "team-evidence.sh")
    try:
        r = subprocess.run(["bash", "-c", PLUGIN_SH, "_", lib, cfg, "\n".join(sorted(ids)), "\n".join(sorted(set(dirs)))],
                           capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.SubprocessError) as e:
        return "the plugin inventory cannot run (%s)" % e.__class__.__name__
    if r.returncode == 0:
        return None
    return (r.stdout.strip().splitlines() or ["the plugin inventory failed (rc %d)" % r.returncode])[0][:200]


def path_rule_hit(pat, target, project):
    """A file rule's gitignore-style pattern against the resolved target (case-folded; `*` crosses
    `/`, erring toward the rule)."""
    low = target.lower()
    if pat.startswith("//"):
        full = pat[1:]
    elif pat.startswith("~/"):
        full = os.path.expanduser(pat)
    elif pat.startswith("/"):
        full = os.path.join(os.path.realpath(project), pat[1:])
    else:
        rel = os.path.relpath(target, os.path.realpath(project)).lower()
        p = pat[2:] if pat.startswith("./") else pat
        return (fnmatch.fnmatchcase(rel, p.lower()) or fnmatch.fnmatchcase(low, "*/" + p.lower().lstrip("*/"))
                or fnmatch.fnmatchcase(low, "*/" + p.lower()))
    return fnmatch.fnmatchcase(low, full.lower()) or low.startswith(full.lower().rstrip("*").rstrip("/") + "/")


def rule_hit(rule, tool, inp, target, project, c):
    """True when <rule> covers this call; Hard when it is relevant and cannot be evaluated."""
    name, paren, arg = rule.partition("(")
    family = FILE_TOOLS if tool in FILE_TOOLS else (tool,)
    if name not in family:
        return False
    if not paren:
        return True
    if not arg.endswith(")"):
        raise Hard("rule %s cannot be evaluated" % rule)
    arg = arg[:-1]
    if tool == "Bash":
        pat = arg[:-2] + "*" if arg.endswith(":*") else arg
        try:
            return bool(c.matches(inp.get("command") or "", [("rule", rule, pat)], True))
        except c.Refuse:
            raise Hard("rule %s cannot be evaluated on this command" % rule)
    if tool == "WebFetch":
        if not arg.startswith("domain:"):
            raise Hard("WebFetch rule %s cannot be evaluated" % rule)
        d, host = arg[7:].strip().lower().rstrip("."), (urlsplit(str(inp.get("url") or "")).hostname or "").lower()
        if d.startswith("*.") and "*" not in d[2:]:
            return host.endswith(d[1:])
        if "*" in d or not d:
            raise Hard("WebFetch rule %s cannot be evaluated" % rule)
        return host.rstrip(".") == d
    if target is None:
        raise Hard("rule %s: the target cannot be resolved" % rule)
    return path_rule_hit(arg, target, project)


# --- protected writes (R1-4, R3-5) ---------------------------------------------------------------

def protected(path, project, main, k):
    """Why a resolved write target is protected, or ''."""
    if not path:
        return ""
    low = os.path.realpath(path).lower()
    if g.guard_layer(os.path.realpath(path), project) in ("settings", "profile"):
        return "settings or a role profile"
    if fnmatch.fnmatchcase(low, "*/.claude/hooks/*") or low.endswith("/.claude/hooks"):
        return ".claude/hooks"
    if low.endswith("/.codex/hooks.json"):
        return ".codex/hooks.json"
    if LEDGER.search(low):
        return "a team ledger (clearance, relays, delegations, asks)"
    for rel in k.get("trusted_code") or []:
        if os.path.realpath(os.path.join(main, rel)).lower() == low:
            return "trusted clearance code (%s)" % rel
    return ""


def unresolved_protected(target):
    low = target.lower()
    base = os.path.basename(low)
    return (any(fnmatch.fnmatchcase(base, p) for p in PROTECTED_BASE) or base == "hooks.json"
            or "/.claude/hooks/" in "/" + low or ".agents/team/clearance" in low or base.startswith("clearance"))


def resolve(target, cwd):
    """The absolute realpath of a write target, or None when it is relative and <cwd> is unknown."""
    t = os.path.expanduser(target)
    if not os.path.isabs(t):
        if cwd is None:
            return None
        t = os.path.join(cwd, t)
    return os.path.realpath(t)


def bash_targets(cmd, project, cwd):
    """[(target, cwd | None)] of every write a Bash command names (the guard's reader)."""
    return [(t, c.cwd) for c in g.units(cmd, cwd or project) for t in g.write_targets(c) if not g.dynamic(t)]


def file_target(inp, cwd):
    t = inp.get("file_path") or inp.get("notebook_path")
    if not isinstance(t, str) or not t:
        return None
    return os.path.realpath(os.path.join(cwd, os.path.expanduser(t)))


def reserved_gh(cmd, k):
    """The reserved gh operation a Bash command runs anywhere (R1-1), or ''."""
    reserved = [r.split() for r in k.get("reserved_gh") or []]
    for c in g.units(cmd):
        if c.verb == "gh":
            for r in reserved:
                if c.words[1:1 + len(r)] == r:
                    return "gh " + " ".join(r)
    return ""


# --- the class detector --------------------------------------------------------------------------

def digest(path):
    a = _checker().team_prompt_authority
    return a.path_digest(path)


def starter_binding(project, main, target):
    """'' when <target> lies in the stage's own registered starter worktree; 'named' when it lies in
    a directory merely named like a starter worktree; 'other' otherwise (#323 R1-3)."""
    st = (g._json(os.path.join(main, ".claude", "project-profile.json")).get("teams") or {})
    root = st.get("starter_root") if isinstance(st, dict) else None
    if not isinstance(root, str) or not root:
        return "other"
    starter = os.path.realpath(os.path.join(main, root))
    low = target.lower()
    parent, stem = os.path.dirname(starter).lower(), os.path.basename(starter).lower() + "-"
    rel = low[len(parent) + 1:] if low.startswith(parent + os.sep) else ""
    if not rel or not rel.split(os.sep, 1)[0].startswith(stem):
        return "other"
    tpc = _classes_lib()
    team = tpc.anchor_team(project, main)
    a = g._json(os.path.join(main, ".agents", "team", "anchors", team + ".json")) if team else {}
    s = g._json(os.path.join(project, ".agents", "team", "session.json"))
    try:
        with open(os.path.join(project, ".agents", "team", "run"), encoding="utf-8") as fh:
            run = fh.read().strip()
    except OSError:
        run = ""
    if (not a or a.get("mismatch") or s.get("team") != team or not run or a.get("run") != run
            or any(str(a.get(f)) != str(s.get(f)) for f in ("ticket", "run", "session_id", "attempt"))
            or not s.get("session_id")):
        return "named"
    want = starter + "-" + str(team) + "-" + str(s.get("ticket"))
    listed = tpc.git(starter, "worktree", "list", "--porcelain")
    paths = {os.path.realpath(ln[len("worktree "):]) for ln in (listed or "").splitlines() if ln.startswith("worktree ")}
    if os.path.realpath(want) not in paths or os.path.realpath(want) == starter:
        return "named"
    return "" if g.inside(low, want) else "named"


def starter_worktree_edit(inp, cwd, project, main, why):
    """A stage file edit the tier refused as outside the clone (<why>, the caller's check)."""
    target = file_target(inp, cwd)
    if not target:
        return None
    where = starter_binding(project, main, target)
    if where:
        return None if where == "named" else ("hard", why)
    return "clearable", [digest(target)], target


# --- the decider ---------------------------------------------------------------------------------

def result(r, cls=None, reason="", pins=None, dest=None):
    return {"result": r, "class_id": cls, "reason": reason, "pins": pins or [], "dest": dest}


def tier_rest(tool, inp, cwd, project, main, rules_file):
    """(kind, why, rest) of tier_full on this structured request (team_prompt_authority)."""
    c = _checker()
    a = c.team_prompt_authority
    inp2 = dict(inp)
    target = inp2.get("file_path") or inp2.get("notebook_path")
    if isinstance(target, str) and target:
        inp2["file_path"] = os.path.join(cwd, os.path.expanduser(target))
    cmd = inp2.get("command") if isinstance(inp2.get("command"), str) else ""
    text = str(inp2.get("file_path") or inp2.get("url") or cmd.split("\n", 1)[0])
    extra = [rules_file] if rules_file and os.path.isfile(rules_file) else []
    kind, why, _, rest = a.tier_full(c, project, main, extra, tool, a.HEADERS.get(tool),
                                     [cmd] if tool == "Bash" else [], inp2, text, cwd)
    return kind, why, rest


def _clear(tool, inp, cwd, project, ctx, main, rules_file, launch_rules):
    k = load_classes()
    if tool not in TOOLS or not isinstance(inp, dict):
        return result("none", reason="tool not evaluated")
    cwd = cwd if isinstance(cwd, str) and cwd else project
    c = _checker()
    sources = load_sources(project, rules_file, main)
    if launch_rules is not None and launch_rules != rules_digest(sources):
        raise NoDecision("the session's rules changed since its launch")
    # 1. protected writes, reserved gh operations.
    target = file_target(inp, cwd) if tool in FILE_TOOLS else None
    if tool in FILE_TOOLS:
        if not target:
            return result("hard", reason="no file path")
        why = protected(target, project, main, k)
        if why:
            return result("hard", reason="write into " + why)
    cmd = inp.get("command") if tool == "Bash" else None
    if tool == "Bash":
        if not isinstance(cmd, str):
            return result("hard", reason="unreadable Bash command")
        for t, at in bash_targets(cmd, project, cwd):
            full = resolve(t, at)
            why = protected(full, project, main, k) if full else ("an unresolvable protected name"
                                                                 if unresolved_protected(t) else "")
            if why:
                return result("hard", reason="Bash write into " + why)
        why = reserved_gh(cmd, k)
        if why:
            return result("hard", reason="reserved operation: " + why)
    # 2. the egress guard: a row of its table is never cleared.
    kind, why = g.bash_effect(cmd, project, cwd) if tool == "Bash" else ("pass", "")
    if kind in ("deny", "operator"):
        return result("hard", reason="classifier %s: %s" % (kind, why))
    # 3. the tier.
    tkind, twhy, rest = tier_rest(tool, inp, cwd, project, main, rules_file)
    if rest is None:
        return result("hard", reason=str(twhy))
    worktree = (tool in FILE_TOOLS and ctx == "stage" and rest[0] == "operator"
                and str(rest[1]).startswith("refuse (outside clone)"))
    if rest[0] == "operator" and not worktree:
        return result("hard", reason=str(rest[1]))
    # 4. the session's effective rules: any deny or ask match, an unevaluable rule.
    deny, ask = rules_of(sources)
    for tier, rules in (("deny", deny), ("ask", ask)):
        for r in rules:
            if rule_hit(r, tool, inp, target, project, c):
                return result("hard", reason="%s rule %s" % (tier, r))
    hook = foreign_hook(sources, tool, set(k.get("reproduced_hooks") or []))
    if hook:
        raise NoDecision("a PreToolUse hook this checker does not reproduce: " + hook)
    why = plugin_cause(sources, main, project)
    if why:
        raise NoDecision("plugin hooks not reproduced: " + why)
    # 5. the class: a stage's file edit in its run's own starter worktree. A command the guard
    # passes is no class: the guard's quiet says nothing about the prompt Claude Code raised (#382).
    found = starter_worktree_edit(inp, cwd, project, main, str(rest[1])) if worktree else None
    if found and found[0] == "hard":
        return result("hard", reason="starter-worktree-edit: %s" % found[1])
    if found:
        return result("clearable", "starter-worktree-edit", "class starter-worktree-edit", found[1], found[2])
    return result("none", reason="no class matches")


def clear_class(tool, inp, cwd, project, ctx, main, rules_file=None, launch_rules=None):
    try:
        return _clear(tool, inp, cwd, project, ctx, main, rules_file, launch_rules)
    except NoDecision as e:
        return result("none", reason="no decision: %s" % e)
    except Hard as e:
        return result("hard", reason=str(e))
    except Exception as e:  # noqa: BLE001 — the checker fails closed
        return result("hard", reason="checker error (%s: %s)" % (e.__class__.__name__, str(e)[:120]))


def request_hash(payload, pins, dest, binding):
    """sha256 over the canonical payload, its pins, the resolved destination and the binding
    (session, role, team, run, attempt, switch, list version)."""
    blob = json.dumps({"tool_name": payload.get("tool_name"), "tool_input": payload.get("tool_input"),
                       "cwd": payload.get("cwd"), "pins": pins, "dest": dest, "binding": binding},
                      sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(blob.encode()).hexdigest()


def _cut(text, cap):
    text = str(text)
    return text if len(text.encode()) <= cap else \
        text.encode()[:cap].decode("utf-8", "ignore") + "\n    … cut at %d bytes of %d" % (cap, len(text.encode()))


def render(path, now):
    """One open request for the Supervisor (team-clearance.sh pending): the script's fields only,
    masked by touches.mask_obj; an edit's change and a body file's start, cut at the class file's caps."""
    touches = _touches()
    k = load_classes()
    with open(path, encoding="utf-8") as fh:
        r = json.load(fh)
    p = r.get("payload") or {}
    ti = touches.mask_obj(p.get("tool_input") or {})
    left = int((touches._epoch(r.get("expires_at")) or now) - now)
    who = " ".join(x for x in (r.get("role"), r.get("team"), r.get("run")) if x)
    out = ["%s — class %s · %s · dest %s · from %s (session %s%s) · %ds left" % (
        r.get("id"), r.get("class_id"), p.get("tool_name"), r.get("dest") or "-", who or "?",
        r.get("session_id") or "?", ", agent %s" % r["agent_type"] if r.get("agent_type") else "", max(left, 0))]
    out.append("  cwd: %s" % touches.mask_value(p.get("cwd") or ""))
    for key in ("command", "url", "file_path", "notebook_path"):
        if isinstance(ti.get(key), str):
            out.append("  %s: %s" % (key, ti[key].replace("\n", "\n    ")))
    if r.get("class_id") == "starter-worktree-edit":
        cap = int(k.get("edit_excerpt") or 4000)
        if "old_string" in ti:
            out.append("  change: %s\n  →\n  %s" % (_cut(ti.get("old_string", ""), cap), _cut(ti.get("new_string", ""), cap)))
        for e in ti.get("edits") or [] if isinstance(ti.get("edits"), list) else []:
            out.append("  change: %s\n  →\n  %s" % (_cut(e.get("old_string", ""), cap), _cut(e.get("new_string", ""), cap)))
        if "content" in ti or "new_source" in ti:
            out.append("  content: %s" % _cut(ti.get("content", ti.get("new_source", "")), cap))
    for pin in r.get("pins") or []:
        out.append("  pin: %s %s" % (pin[0], " ".join(str(x) for x in pin[1:])))
    out.append("  hash: %s · list %s · answer: bash .claude/lib/team-clearance.sh answer %s allow|deny|unsure" % (
        r.get("request_hash"), r.get("list_version"), r.get("id")))
    print("\n".join(out))


# --- CLI -----------------------------------------------------------------------------------------

USAGE = ("usage: guard_team_egress_clear.py classify --input-json <f> --project <p> --ctx "
         "stage|teamlead|advisor|supervisor --main <m> [--rules <f>] [--launch-rules <sha>] [--binding <json>]\n"
         "       guard_team_egress_clear.py digest --main <m>\n"
         "       guard_team_egress_clear.py protected --path <p> --project <p> --main <m>\n"
         "       guard_team_egress_clear.py render --request <f> [--now <epoch>]\n"
         "       guard_team_egress_clear.py rules-digest --project <p> [--rules <f>] [--main <m>]")


def _opts(argv, names):
    o = {}
    while argv:
        a = argv.pop(0)
        if a not in names or not argv:
            raise ValueError(a)
        o[a] = argv.pop(0)
    return o


def main(argv):
    cmd, rest = (argv[0], list(argv[1:])) if argv else ("", [])
    try:
        if cmd == "digest":
            o = _opts(rest, ("--main",))
            try:
                print(list_version(o["--main"]))
            except (Hard, OSError, ValueError) as e:
                print("error: %s" % e, file=sys.stderr)
                return 1
            return 0
        if cmd == "protected":
            o = _opts(rest, ("--path", "--project", "--main"))
            try:
                print(protected(o["--path"], o["--project"], o["--main"], load_classes()))
            except Exception as e:  # noqa: BLE001 — the write guard refuses on a bug
                print("error: %s" % e, file=sys.stderr)
                return 2
            return 0
        if cmd == "render":
            o = _opts(rest, ("--request", "--now"))
            try:
                render(o["--request"], int(o.get("--now") or 0))
            except (OSError, ValueError, KeyError, TypeError) as e:
                print("error: %s" % e, file=sys.stderr)
                return 1
            return 0
        if cmd == "rules-digest":
            o = _opts(rest, ("--project", "--rules", "--main"))
            try:
                print(rules_digest(load_sources(o["--project"], o.get("--rules"), o.get("--main"))))
            except (Hard, NoDecision) as e:
                print("error: %s" % e, file=sys.stderr)
                return 1
            return 0
        if cmd != "classify":
            raise ValueError(cmd)
        o = _opts(rest, ("--input-json", "--project", "--ctx", "--main", "--rules", "--launch-rules", "--binding"))
        if not all(x in o for x in ("--input-json", "--project", "--ctx", "--main")) \
                or o["--ctx"] not in ("stage", "teamlead", "advisor", "supervisor"):
            raise ValueError("missing option")
    except ValueError:
        print(USAGE, file=sys.stderr)
        return 2
    try:
        with open(o["--input-json"], encoding="utf-8") as fh:
            payload = json.load(fh)
        tool, inp = payload.get("tool_name"), payload.get("tool_input")
        binding = json.loads(o["--binding"]) if "--binding" in o else None
    except (OSError, ValueError, AttributeError):
        print("result: hard\nclass: -\nreason: unreadable input")
        return 2
    r = clear_class(tool, inp, payload.get("cwd"), o["--project"], o["--ctx"], o["--main"],
                    o.get("--rules"), o.get("--launch-rules"))
    print("result: %s\nclass: %s\nreason: %s\ndest: %s\npins: %s" % (
        r["result"], r["class_id"] or "-", str(r["reason"]).replace("\n", " "), r["dest"] or "-",
        json.dumps(r["pins"], sort_keys=True)))
    if binding is not None and r["result"] == "clearable":
        print("hash: " + request_hash(payload, r["pins"], r["dest"], binding))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
