"""The deny rows of the egress guard's table (guard_team_egress.py, #382) — refused mechanically:
row 1 a secret sent in a request body, row 2 a raw socket, row 3 downloaded code executed (also a
file the same command downloads and then runs), row 7 a
Bash write into the guard layer (.claude/settings*.json, a role profile, .claude/hooks/**). Each
detector judges one simple command (a Cmd of guard_team_egress_read) and returns the reason, or ''.
"""
import fnmatch
import os
import re
import sys
# Local imports below: never write __pycache__ into the project (callers run python3 -I, not -B).
sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # python3 -I drops the script dir from sys.path

from guard_destructive_sql import SHELL_C  # noqa: E402
from guard_team_egress_read import (  # noqa: E402
    MARK, SHELLS_I, _json, dynamic, host_of, option_values, positional, private_host)

INTERP = {"python", "python3", "node", "perl", "ruby", "php", "lua"}
FETCHERS = {"curl", "wget", "gh"}
STDIN_PATHS = {"-", "/dev/stdin", "/dev/fd/0", "/proc/self/fd/0"}
PMARK = re.compile(r"\x02(\d+)\x02")
CODE_OPT = re.compile(r"^-[A-Za-z]*[ceEpr]$|^--(?:eval|print)$")
NET_DEV = re.compile(r"^/dev/(?:tcp|udp)/(?!(?:localhost|127(?:\.\d+){3}|::1)(?:/|$))")  # loopback passes
# The high-confidence token formats of leak-patterns.sh, and a bearer token.
TOKEN = re.compile(
    r"-----BEGIN[A-Z ]*PRIVATE KEY-----|AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}|gh[pousr]_[0-9A-Za-z]{36}"
    r"|github_pat_[0-9A-Za-z_]{82}|xox[baprs]-[0-9A-Za-z-]{10,}|xapp-[0-9A-Za-z-]{10,}"
    r"|glpat-[0-9A-Za-z_-]{20}|AIza[0-9A-Za-z_-]{35}|sk-ant-[0-9A-Za-z_-]{20,}|sk-proj-[0-9A-Za-z_-]{20,}"
    r"|(?:sk|rk)_live_[0-9A-Za-z]{20,}|npm_[0-9A-Za-z]{36}"
    r"|eyJ[0-9A-Za-z_-]{8,}\.eyJ[0-9A-Za-z_-]{8,}\.[0-9A-Za-z_-]{8,}|(?i:\bBearer\s+\S)")
CRED_HEADER = re.compile(r"^\s*(?:proxy-)?authorization\s*:|^\s*cookie\s*:|token|api[-_]?key", re.I)

# --- rows 1-3 -------------------------------------------------------------------------------------

CURL_VALUE = set("XdFuUHKEToberwxyzYCcDmPtQAe")
CURL_SHORT = {"d": "data", "F": "form", "u": "creds", "H": "header", "T": "upload", "o": "output", "x": "proxy",
              "K": "config"}
CURL_LONG = {"--data": "data", "--data-binary": "data", "--data-ascii": "data", "--json": "data",
             "--data-raw": "literal", "--form-string": "literal", "--data-urlencode": "urlencode",
             "--form": "form", "--user": "creds", "--oauth2-bearer": "creds", "--header": "header",
             "--upload-file": "upload", "--output": "output", "--request": "value", "--url": "url",
             "--proxy": "proxy", "--preproxy": "proxy", "--resolve": "override", "--connect-to": "override",
             "--config": "config"}
WGET_VALUE = ("-e", "--execute", "-O", "--output-document", "-o", "--output-file", "-a", "--append-output", "-U",
              "--user-agent", "--header", "--post-data", "--post-file", "--body-data", "--body-file", "--method",
              "-P", "--directory-prefix", "-t", "--tries", "-T", "--timeout", "-w", "--wait", "--user",
              "--password", "--http-user", "--http-password", "-B", "--base", "-Q", "--quota", "-l", "--level",
              "-A", "-R", "-D", "-I", "-X")
GH_REPO_SCOPED = {"issue", "pr", "run", "release", "repo", "workflow", "secret", "variable", "label", "cache",
                  "ruleset"}


def curl_options(args):
    """(class, value) per curl option of <args>, clusters and glued values included; an operand is
    ("url", word)."""
    out, i = [], 0
    while i < len(args):
        a = args[i]
        if a.startswith("--"):
            name, eq, val = a.partition("=")
            cls = CURL_LONG.get(name)
            if cls and not eq:
                val, i = "".join(args[i + 1:i + 2]), i + 1
            out.append((cls or "flag", val))
        elif a.startswith("-") and len(a) > 1:
            for k, ch in enumerate(a[1:], 1):
                if ch in CURL_VALUE:
                    val = a[k + 1:]
                    if not val:
                        val, i = "".join(args[i + 1:i + 2]), i + 1
                    out.append((CURL_SHORT.get(ch, "value"), val))
                    break
        else:
            out.append(("url", a))
        i += 1
    return out


SECRET_FILE = re.compile(r"(?:^|/)\.env(?:\.[\w.-]+)?$|\.pem$|(?:^|/)id_(?:rsa|ed25519|ecdsa)$"
                         r"|(?:^|/)\.netrc$|(?:^|/)\.npmrc$|(?:^|/)credentials(?:\.json)?$")
VAR_NAME = re.compile(r"\$\{?(\w+)")


def reads_secret(group):
    """True when a command of <group> reads a secret-bearing file (.env, a key, .netrc …)."""
    return any(SECRET_FILE.search(w) for u in group
               for w in u.words[1:] + [t for op, t in u.redirs if op.startswith("<")])


def secret_names(found):
    """The variables a command assigns from a substitution that reads a secret file."""
    out = set()
    for c in found:
        if c.raw and not c.words and any(reads_secret(g) for g in c.body_units):
            out |= {w.partition("=")[0] for w in c.raw if MARK.search(w)}
    return out


# A proxy variable: curl reads `<scheme>_proxy` for every scheme and `all_proxy`, wget
# `http(s)_proxy` / `ftp_proxy`; `no_proxy` only removes a proxy.
PROXY_VAR = re.compile(r"^[a-z0-9]+_proxy$")
# The variables that move the config file a client reads (curl: .curlrc; wget: .wgetrc), which can
# set a proxy the guard never sees — the same as curl -K / wget --config.
CONFIG_VARS = {"curl": {"CURL_HOME", "XDG_CONFIG_HOME", "HOME"}, "wget": {"WGETRC", "SYSTEM_WGETRC", "HOME"}}


def env_values(found):
    """Row 1: {"proxy": hosts, "GH_HOST": hosts, "GH_REPO": values, "config": names} that any
    command of the text sets — a prefix assignment, an export / declare / typeset, an
    assignment-only command — before or after the request: such a value may only add a destination
    (a config variable: an unknown one). An empty value sets no proxy and moves no config file."""
    out = {"proxy": [], "GH_HOST": [], "GH_REPO": [], "config": set()}
    for c in found:
        words = c.prefix + (c.words[1:] if c.verb in ("export", "declare", "typeset") else []) + (
            c.raw if not c.words else [])
        for name, eq, val in (w.partition("=") for w in words):
            if eq and val and PROXY_VAR.match(name.lower()) and name.lower() != "no_proxy":
                out["proxy"].append(host_of(val))
            elif eq and name in ("GH_HOST", "GH_REPO"):
                out[name].append(host_of(val) if name == "GH_HOST" else val)
            elif eq and val and name in CONFIG_VARS["curl"] | CONFIG_VARS["wget"]:
                out["config"].add(name)
    return out


def gh_hosts(repos):
    """Row 1: the hosts gh repo selectors name — a host-qualified HOST/OWNER/REPO value of -R /
    --repo / GH_REPO. Row 5 reads selectors on its own."""
    return {host_of(p[0]) for p in (r.strip("/").split("/") for r in repos) if len(p) >= 3 and "." in p[0]}


def selector_values(args, names):
    """The values of the options <names> that no option before them can have taken as its own
    value: gh's flag parser gives `-f --hostname x` the value `--hostname`, so an option word right
    after another option word written without `=` is not trusted as a selector."""
    out = []
    for k, a in enumerate(args):
        if k and args[k - 1].startswith("-") and "=" not in args[k - 1]:
            continue
        out += [args[k + 1]] if a in names and k + 1 < len(args) else option_values([a], names)
    return out


def wgetrc(execs):
    """[(key, value)] of wget's `-e` commands, the key as wget reads it: case, `_` and `-` ignored."""
    return [(re.sub(r"[-_\s]", "", k).lower(), v) for k, _, v in (e.partition("=") for e in execs)]


def wget_cluster(args):
    """[(letter, value)] of wget's short options grouped in one word (`-qi f`, `-qiFILE`, `-qe x`):
    the letters up to the first that takes a value, which takes the rest of the word or the next one."""
    takes = {o[1] for o in WGET_VALUE if len(o) == 2} | {"i"}
    out = []
    for k, a in enumerate(args):
        if a == "--":
            break
        if not re.match(r"^-[^-]{2,}", a):
            continue
        for j, ch in enumerate(a[1:], 1):
            if ch in takes:
                out.append((ch, a[j + 1:] or (args[k + 1] if k + 1 < len(args) else "")))
                break
    return out


def destinations(c, proxies):
    """Row 1: every host this request may reach — its URLs, a proxy the command or its text sets,
    gh's host; None when the guard cannot know them (curl --resolve / --connect-to / a config
    file, wget URLs from a file or a config file — also one the text points it to through the
    environment, CONFIG_VARS). An env value only adds a destination; only the request's own prefix
    GH_HOST / GH_REPO, its -R / --repo (or `gh api --hostname`) replace github.com."""
    v, args, hosts = c.verb, c.words[1:], set(proxies.get("proxy", []))
    if CONFIG_VARS.get(v, set()) & set(proxies.get("config", ())):
        return None
    if v == "curl":
        opts = curl_options(args)
        if any(cls in ("override", "config") for cls, _ in opts):
            return None
        hosts |= {host_of(val) for cls, val in opts if cls == "url" or (cls == "proxy" and val)}
    elif v == "wget":
        cluster = wget_cluster(args)
        rc = wgetrc(option_values(args, ("-e", "--execute")) + [val for ch, val in cluster if ch == "e"])
        if option_values(args, ("-i", "--input-file", "--config")) or any(k == "input" for k, _ in rc) or any(
                ch == "i" for ch, _ in cluster):
            return None
        hosts |= {host_of(u) for u in positional(args, WGET_VALUE)}
        hosts |= {host_of(val) for k, val in rc if k in ("httpproxy", "httpsproxy", "ftpproxy") and val}
    elif v == "gh":
        # Only the request's own selectors replace github.com: a URL among the arguments (a body, a
        # title, an issue URL) and an exported GH_REPO / GH_HOST only add a destination.
        repos = [w.split("=", 1)[1] for w in c.prefix if w.startswith("GH_REPO=")]
        own = {host_of(w.split("=", 1)[1]) for w in c.prefix if w.startswith("GH_HOST=")}
        named = set(selector_values(args, ("--hostname",)))
        selected = gh_hosts(selector_values(args, ("-R", "--repo")) + repos)
        mentioned = {host_of(u) for a in args for u in re.findall(r"https?://[^\s\"'<>]+", a)}
        group = "".join(positional(args, ("-R", "--repo"))[:1])
        # gh takes its repo from the checkout when no selector names one: GH_HOST is only the fallback.
        keep = not ((group == "api" and (named or own)) or (group in GH_REPO_SCOPED and selected))
        hosts |= {host_of(h) for h in named} | own | selected | mentioned | gh_hosts(proxies.get("GH_REPO", []))
        hosts |= set(proxies.get("GH_HOST", [])) | ({"github.com"} if keep else set())
    return hosts if hosts and all(h and not dynamic(h) for h in hosts) else None


def body_secret(c, tainted=(), proxies=None):
    """Row 1: the reason when this request carries a file, stdin, a credential or the content of a
    secret file out (`gh issue list --search "$(cat .env)"`, also through a variable assigned in
    the same command), or ''. <proxies>: the proxy / GH_HOST / GH_REPO values the command's text
    sets anywhere (env_values). No row when every destination is private."""
    v, args, why = c.verb, c.words[1:], ""
    if v in FETCHERS and (any(n in tainted for w in args for n in VAR_NAME.findall(w)) or any(
            reads_secret(c.body_units[int(k)]) for w in args for k in MARK.findall(w) if int(k) < len(c.body_units))):
        why = v + " sends the content of a secret file"
    if v == "curl":
        for cls, val in curl_options(args):
            if cls == "upload" or (cls == "data" and val.startswith("@")) or (
                    cls == "form" and ("=@" in val or "=<" in val)) or (
                    cls == "urlencode" and re.match(r"^[^=]*@", val)):
                why = why or "curl sends a file or stdin as the request body"
            elif cls == "creds" or (cls == "header" and CRED_HEADER.search(val)):
                why = why or "curl sends a credential header"
            elif cls in ("data", "literal", "form", "urlencode", "header") and TOKEN.search(val):
                why = why or "curl sends a token in the request"
    elif v == "wget":
        if any(re.match(r"^--(?:post|body)-file(?:=|$)", a) for a in args):
            why = "wget sends a file as the request body"
        elif any(re.match(r"^--(?:http-)?(?:user|password)(?:=|$)", a) for a in args) or any(
                CRED_HEADER.search(h) for h in option_values(args, ("--header",))):
            why = "wget sends a credential header"
    elif v == "gh":
        if positional(args)[:1] == ["api"] and (any(a == "--input" or a.startswith("--input=") for a in args) or any(
                "=@" in f for f in option_values(args, ("-F", "--field")))):
            why = why or "gh api sends a file or stdin as the request body"
        elif any(CRED_HEADER.search(h) for h in option_values(args, ("-H", "--header"))):
            why = why or "gh api sends a credential header"
        # A secret file as an operand or an option's value: `gh gist create .env`, `--body-file .env`.
        elif any(SECRET_FILE.search(a.split("=", 1)[-1].lstrip("@")) for a in args):
            why = why or "gh sends a secret file"
    # No row: a request whose every destination is a private or loopback address.
    dests = destinations(c, proxies or {}) if why else None
    return "" if dests and all(private_host(h) for h in dests) else why


def raw_socket(c):
    """Row 2: a shell opens /dev/tcp or /dev/udp toward anything but localhost / a loopback address
    — a redirection target, or the operand of exec / source / . / a shell."""
    return (any(op != "<<<" and NET_DEV.match(t) for op, t in c.redirs)
            or (c.verb in SHELLS_I | {"exec", "source", "."} and any(NET_DEV.match(w) for w in c.words[1:])))


def fetching(group):
    return any(u.verb in FETCHERS for u in group)


def marked_fetch(c, word, marks=MARK):
    """True when a substitution inside <word> downloads."""
    return any(fetching(c.body_units[int(k)]) for k in marks.findall(word) if int(k) < len(c.body_units))


def stdin_program(c):
    """True when this shell or interpreter reads its program from stdin: no script operand and no
    code option (or `-`, /dev/stdin, a shell's -s)."""
    words, sh, k = c.words, c.verb in SHELLS_I, 1
    while k < len(words) and words[k].startswith("-") and words[k] != "-":
        w, k = words[k], k + 1
        if w == "--":
            break
        if sh and re.fullmatch(r"-[A-Za-z]*s[A-Za-z]*", w):
            return True
        if (SHELL_C.match(w) if sh else CODE_OPT.match(w) or w == "-m"):
            return False
        if (sh and (w in ("--rcfile", "--init-file") or re.fullmatch(r"-[A-Za-z]*[oO]", w))) or (
                not sh and w in ("-W", "-X")):
            k += 1
    return k >= len(words) or words[k] in STDIN_PATHS


def download_run(c):
    """Row 3: the reason when this command executes downloaded content, or ''."""
    v = c.verb
    if v not in SHELLS_I and v not in INTERP and v not in ("source", ".", "eval"):
        return ""
    fed = any(u.verb in FETCHERS or any(fetching(g) for g in u.body_units) for u in c.piped)
    if fed and (v in SHELLS_I or (v in INTERP and stdin_program(c))
                or (v in ("source", ".") and c.words[1:2] and c.words[1] in STDIN_PATHS)):
        return "a download piped into " + v
    if any(marked_fetch(c, w, PMARK) for w in c.words[1:] + [t for _, t in c.redirs]):
        return v + " runs a downloaded process substitution"
    if v == "eval":
        code = c.words[1:]
    else:
        opt = SHELL_C if v in SHELLS_I else CODE_OPT
        code = [c.words[k + 1] for k in range(1, len(c.words) - 1) if opt.match(c.words[k])]
        if v in SHELLS_I or (v in INTERP and stdin_program(c)):
            code += [t for op, t in c.redirs if op == "<<<"]
    return v + " runs code a download builds" if any(marked_fetch(c, w) for w in code) else ""


def download_outputs(c):
    """The literal file names this command downloads to (`curl -o`, `wget -O`), normalised."""
    args = c.words[1:]
    out = ([val for cls, val in curl_options(args) if cls == "output"] if c.verb == "curl" else
           option_values(args, ("-O", "--output-document")) if c.verb == "wget" else [])
    return {os.path.normpath(t) for t in out if t and t != "-" and not dynamic(t)}


def runs_download(c, got):
    """Row 3: the reason when this command runs a file whose same literal name an earlier command
    of the same text downloaded (<got>, from download_outputs): the script operand of a shell, an
    interpreter, `source` / `.`, or the command itself (`./x.sh`); else ''."""
    v, w = c.verb, c.words
    if v in SHELLS_I or v in INTERP:
        opt, script = SHELL_C if v in SHELLS_I else CODE_OPT, ""
        for x in w[1:]:
            if opt.match(x) or x == "-m":
                break
            if not x.startswith("-"):
                script = x
                break
    elif v in ("source", "."):
        script = "".join(w[1:2])
    else:
        script = w[0] if w and "/" in w[0] else ""
    if script and not dynamic(script) and os.path.normpath(script) in got:
        return "a file downloaded in the same command is run (%s)" % script[:80]
    return ""


# --- row 7: a Bash write into the guard layer -----------------------------------------------------

PROTECTED_REL = ("settings*.json", "team/sessions/*.settings.json", "hooks/*")  # under a .claude/ dir
CP_VALUE = ("-t", "-S", "--suffix", "-m", "--mode", "-o", "-g", "--owner", "--group")


def team_stage(project):
    return bool(os.environ.get("TEAM_RUN_TEAM")) or (
        bool(project) and os.path.exists(os.path.join(project, ".agents", "team", "session.json")))


def starter_worktree(project):
    """realpath(<project>/<teams.starter_root>)-<team>-<ticket> of a team run, or None."""
    teams = _json(os.path.join(project, ".claude", "project-profile.json")).get("teams")
    root = teams.get("starter_root") if isinstance(teams, dict) else None
    team = _json(os.path.join(project, ".agents", "team", "team.json"))
    if not (isinstance(root, str) and root and team.get("team") and team.get("ticket")):
        return None
    return os.path.realpath(os.path.join(project, root)) + "-" + str(team["team"]) + "-" + str(team["ticket"])


def inside(path, base):
    p, b = path.lower().rstrip(os.sep), os.path.realpath(base).lower().rstrip(os.sep)
    return p == b or p.startswith(b + os.sep)


def guard_layer(path, project):
    """The protected part of <path> ('settings', 'profile' or 'hooks') when it lies in a live guard
    layer, else '': the `.claude/` of the session's project, of a checkout root (its parent holds
    `.git`), the user's Claude config dir, and any `.claude/` outside every repository. A fixture
    project's `.claude/` inside a repository tree is not one, nor is a plain directory under a
    temporary root (a scratch fixture). The hooks directory and the `.claude/` directory count as
    the hooks they hold (`mv .claude/hooks elsewhere`, `rm -rf .claude`)."""
    path += "/hooks/_" if path.lower().endswith("/.claude") else "/_" if path.lower().endswith("/.claude/hooks") else ""
    low = path.lower()
    temp = [os.path.realpath(t).lower() + os.sep for t in ("/tmp", "/var/folders", os.environ.get("TMPDIR") or "/tmp")]
    cfg = os.path.realpath(os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude"))
    spots = [(cfg, low[len(cfg) + 1:])] if low.startswith(cfg.lower() + os.sep) else []
    k = low.rfind("/.claude/")
    while k >= 0:
        spots.append((path[:k], low[k + len("/.claude/"):]))
        k = low.rfind("/.claude/", 0, k)
    for root, rest in spots:
        part = next((n for n, p in zip(("settings", "profile", "hooks"), PROTECTED_REL)
                     if fnmatch.fnmatch(rest, p)), "")
        if not part:
            continue
        if root == cfg or (project and root.lower() == os.path.realpath(project).lower()) or \
                os.path.exists(os.path.join(root, ".git")):
            return part
        d = os.path.dirname(root)
        while d and d != os.path.dirname(d):
            if os.path.exists(os.path.join(d, ".git")):
                break
            d = os.path.dirname(d)
        else:
            # A plain directory under a temporary root is a scratch fixture, also one the same
            # command is about to create (`mkdir -p $S/fx/.claude && cp … $S/fx/.claude/hooks/`).
            if not any((os.path.realpath(root).lower() + os.sep).startswith(t) for t in temp):
                return part
    return ""


def target_class(target, cwd, project, edit=False):
    """("deny", reason) when a write to <target> would change a live guard layer, else None.
    Hooks of a team run's own starter worktree are ordinary files; <edit> (a stage's Edit/Write,
    team-ask-hook.sh) also leaves the hooks of the stage's own clone to the permission rules and
    takes hooks anywhere else as a deny (a stage edits hooks in those two places only). A relative
    target under an unknown cwd is judged by its name."""
    t = os.path.expanduser(target)
    if not t or dynamic(t):
        return None
    if not os.path.isabs(t):
        if cwd is None:
            low = "/" + re.sub(r"^(?:\./)+", "", t.lower())
            named = any(fnmatch.fnmatch(low, "*/.claude/" + p) for p in PROTECTED_REL)
            return ("deny", "a write into the guard layer (%s)" % target[:80]) if named else None
        t = os.path.join(cwd, t)
    path = os.path.realpath(t)
    part = guard_layer(path, project) or (
        "hooks" if edit and fnmatch.fnmatch(path.lower(), "*/.claude/" + PROTECTED_REL[2]) else "")
    if not part or "/__pycache__" in path:  # an interpreter's cache beside the hooks is no guard code
        return None
    if part == "hooks" and project and team_stage(project):
        wt = starter_worktree(project)
        if (wt and inside(path, wt)) or (edit and inside(path, project)):
            return None
    return "deny", "a write into the guard layer (%s)" % os.path.basename(path)


def py_write_targets(code, argv):
    """Literal write targets of inline Python code: open(<t>, 'w'|'a'|'x'|'+'), Path(<t>).write_*,
    shutil.copy*/move(_, <t>); <t> a str literal, sys.argv[k] (from <argv>) or a name bound to one."""
    import ast
    try:
        tree = ast.parse(code)
    except (SyntaxError, ValueError):
        return []
    names, out = {}, []

    def value(node):
        if isinstance(node, ast.Constant) and isinstance(node.value, str):
            return node.value
        if (isinstance(node, ast.Subscript) and isinstance(node.value, ast.Attribute)
                and node.value.attr == "argv" and isinstance(node.slice, ast.Constant)
                and isinstance(node.slice.value, int) and 0 < node.slice.value < len(argv) + 1):
            return argv[node.slice.value - 1]
        return names.get(node.id) if isinstance(node, ast.Name) else None
    for node in ast.walk(tree):
        if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            if value(node.value) is not None:
                names[node.targets[0].id] = value(node.value)
    for node in ast.walk(tree):
        if not isinstance(node, ast.Call):
            continue
        f = node.func
        fname = f.id if isinstance(f, ast.Name) else f.attr if isinstance(f, ast.Attribute) else ""
        if fname == "open" and node.args:
            mode = node.args[1] if len(node.args) > 1 else next(
                (k.value for k in node.keywords if k.arg == "mode"), None)
            if isinstance(mode, ast.Constant) and isinstance(mode.value, str) and re.search(r"[wax+]", mode.value):
                out.append(value(node.args[0]))
        elif fname in ("write_text", "write_bytes") and isinstance(f, ast.Attribute):
            if isinstance(f.value, ast.Call) and f.value.args:
                out.append(value(f.value.args[0]))
        elif fname in ("copy", "copy2", "copyfile", "move", "copytree") and len(node.args) > 1:
            out.append(value(node.args[1]))
    return [t for t in out if isinstance(t, str) and t]


def write_targets(c):
    """The paths this command writes: its output redirections, the operands of tee / cp / mv /
    install / ln / rm / truncate, an in-place sed / perl / ruby, dd of=, curl -o, wget -O, and the
    literal targets of inline Python (`-c` code, a `python3 -` here-document)."""
    out = [t for op, t in c.redirs if ">" in op and op != ">&" and not t.isdigit()]
    v, args = c.verb, c.words[1:]
    if v in ("tee", "rm", "truncate"):
        out += positional(args, ("-s", "--size"))
    elif v in ("cp", "mv", "install", "ln"):
        dirs = option_values(args, ("-t", "--target-directory"))
        pos = positional(args, CP_VALUE)
        dests = dirs + (pos[-1:] if len(pos) >= 2 and not dirs else [])
        srcs = pos if dirs else pos[:-1]
        # A destination that is a directory receives each source under its own name; mv removes its sources.
        out += dests + [d.rstrip("/") + "/" + os.path.basename(s.rstrip("/")) for d in dests for s in srcs]
        out += srcs if v == "mv" else []
    elif v in ("sed", "gsed") and any(re.match(r"^-[A-Za-z]*i|^--in-place", a) for a in args):
        script = any(re.match(r"^(?:-[ef]|--expression|--file)", a) for a in args)
        pos = positional([a for a in args if a != ""], ("-e", "-f", "--expression", "--file"))
        out += pos if script else pos[1:]
    elif v in ("perl", "ruby") and any(re.match(r"^-[A-Za-z]*i", a) for a in args):
        out += positional(args, ("-e", "-E"))
    elif v == "dd":
        out += [a[3:] for a in args if a.startswith("of=")]
    elif v == "curl":
        out += [val for cls, val in curl_options(args) if cls == "output"]
    elif v == "wget":
        out += option_values(args, ("-O", "--output-document"))
    elif v in ("python3", "python"):
        k = next((j for j, a in enumerate(args) if re.fullmatch(r"-[A-Za-z]*c", a)), None)
        if k is not None and k + 1 < len(args):
            out += py_write_targets(args[k + 1], args[k + 2:])
        elif c.doc and "-" in args:
            out += py_write_targets(c.doc, args[args.index("-") + 1:])
    return out


def guard_write(c, project):
    """Row 7: the reason when this command writes into a live guard layer, or ''."""
    for t in write_targets(c):
        found = target_class(t, c.cwd, project)
        if found:
            return found[1]
    return ""
