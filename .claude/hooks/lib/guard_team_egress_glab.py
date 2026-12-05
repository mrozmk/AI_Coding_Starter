"""The glab rows of the egress guard's table (guard_team_egress.py, #382, #493): row 1 a secret sent
in a glab request, row 5 a glab write to someone else's project or toward another GitLab host, row 6
a heavy account operation. The own side: every non-github.com address of own_addresses() as a
(hostname, path) pair, port ignored. Each detector returns the reason, or '' — a command it cannot
read passes. Contract: .agents/reference/security-egress.md.
"""
import functools
import os
import re
import sys
# Local imports below: never write __pycache__ into the project (callers run python3 -I, not -B).
sys.dont_write_bytecode = True
from urllib.parse import quote, unquote

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # python3 -I drops the script dir from sys.path

from guard_team_egress_read import MARK, dynamic, host_of, option_values, positional, private_host  # noqa: E402
from guard_team_egress_ask import UNREADABLE, git_address, git_lines, own_addresses  # noqa: E402
from guard_team_egress_deny import (  # noqa: E402
    CRED_HEADER, SECRET_FILE, TOKEN, VAR_NAME, reads_secret, selector_values)

GLAB_HOST_VARS = ("GITLAB_HOST", "GITLAB_URI", "GL_HOST", "GITLAB_URL", "GITLAB_API_HOST")
GLAB_HEAVY = {g: acts for names, acts in (
    (("repo", "project"), {"create", "delete", "transfer", "update", "mirror", "publish"}),
    (("variable", "var"), {"set", "new", "create", "update", "delete", "remove", "import", "im"}),
    (("release",), {"create", "delete", "upload"}),
    (("ci", "pipe", "pipeline"), {"run", "create", "run-trig", "trigger"}),
    (("schedule", "sched", "skd"), {"create", "update", "delete", "run"}),
    (("deploy-key",), {"add", "delete"}), (("ssh-key",), {"add", "delete"}),
    (("token",), {"create", "new", "revoke", "rm", "rotate", "rot"})) for g in names}
GLAB_READS = {"list", "view", "show", "get", "status", "diff", "download", "clone", "checkout", "trace",
              "lint", "export", "search", "contributors", "ls", "archive", "issues"}  # repo archive downloads; mr issues lists
GLAB_REPO_SCOPED = {"issue", "mr", "release", "repo", "project", "ci", "pipe", "pipeline", "variable", "var",
                    "schedule", "sched", "skd", "label", "snippet", "deploy-key", "incident"}  # honour -R / GITLAB_REPO
GLAB_VALUE = ("-R", "--repo", "-g", "--group")  # positional() value options for group/action
GLAB_TEXT_VALUE = GLAB_VALUE + ("-m", "--message", "-t", "--title", "-d", "--description", "-l", "--label",
                                "-a", "--assignee", "--milestone", "--reviewer")  # step 2 URL operands
GLAB_API_VALUE = ("-X", "--method", "-f", "-F", "--field", "--raw-field", "--form", "-H", "--header",
                  "--input", "--hostname", "--placeholder", "--output")
GLAB_API_HEAVY = re.compile(r"^/(?:variables|releases|pipeline|trigger/pipeline|pipeline_schedules"
                            r"|deploy_keys|access_tokens)(?:/|$)")
ISSUE_URL = re.compile(r"^https?://[^/]+/(.+?)/-/(?:issues|merge_requests)/\d+")
HEAVY = "a heavy account operation"


def pair(host, path):
    """The (hostname, path) pair in its one canonical form: path without `/` at its ends, lower case."""
    return host, path.strip("/").lower()


def pair_of(url):
    """(hostname, path) of a GitLab address, or None for no address, an unreadable one or a
    github.com one."""
    a = git_address(url)
    if a is None or a is UNREADABLE or a[0] == "github":
        return None
    return pair(a[1], a[3])


@functools.lru_cache(maxsize=16)
def own_gitlab(project):
    """The project's own GitLab projects: (hostname, path) of every non-github.com own address."""
    return frozenset(pair(host, path) for fam, host, _port, path in own_addresses(project) if fam != "github")


def checkout_pairs(c, project, remotes=None):
    """The GitLab pairs of every remote of the checkout the command runs in (glab's implicit
    project), plus every URL a remote got earlier in the same command (<remotes>); None when there
    is none or git cannot tell."""
    repo, urls = c.cwd or project, []
    for name in (git_lines(repo, ("remote",)) or []) if repo else []:
        urls += git_lines(repo, ("remote", "get-url", "--all", name)) or []
    urls += [u for v in (remotes or {}).values() for u in v]
    pairs = [p for p in map(pair_of, urls) if p]
    return pairs or None


def env_of(words, name):
    """The values of <name>= among <words>."""
    return [w.split("=", 1)[1] for w in words if w.startswith(name + "=")]


def url_selector(v):
    """True when a -R / GITLAB_REPO value names a host: a URL or an scp / ssh git address."""
    return "://" in v or git_address(v) not in (None, UNREADABLE)


def glab_effect(c, project, exported, remotes=None):
    """Rows 5 and 6: the reason when this glab command writes outside the project's own GitLab
    projects, names another GitLab host, or is a heavy account operation; ''. Reads of any project
    pass, unless they go to another host."""
    args = c.words[1:]
    env = c.prefix + exported
    own = own_gitlab(project)
    hosts = {h for h, _ in own}
    # 1. A named host: the host variables and --hostname (every occurrence).
    by_var = [host_of(v) for n in GLAB_HOST_VARS for v in env_of(env, n) if v and not dynamic(v)]
    by_opt = [host_of(v) for v in option_values(args, ("--hostname",)) if not dynamic(v)]
    for h in by_var + by_opt:
        if h and h not in hosts:
            return "glab toward another GitLab host (%s)" % h[:60]
    # --hostname wins over the variables, GITLAB_HOST over the later ones.
    named_host = next((h for h in by_opt[::-1] + by_var if h), "")
    # 2. Selectors that carry a host: a URL-form -R / GITLAB_REPO, an issue or MR URL operand.
    pos = positional(args, GLAB_VALUE)
    group, action = "".join(pos[:1]), "".join(pos[1:2])
    repos = option_values(args, ("-R", "--repo")) or env_of(env, "GITLAB_REPO")
    repos = [r for r in repos if r and not dynamic(r)]
    url_pairs = []
    for r in repos:
        if url_selector(r):
            p = pair_of(r)
            if p is None:
                return "glab toward another GitLab host (%s)" % (host_of(r) or "an unreadable address")[:60]
            url_pairs.append(p)
    if group in ("issue", "mr") and action not in ("create", "list"):
        for w in positional(args, GLAB_TEXT_VALUE)[2:]:
            m = ISSUE_URL.match(w)
            if m and not dynamic(w):
                url_pairs.append(pair(host_of(w), m.group(1)))
    for h, _ in url_pairs:
        if h not in hosts:
            return "glab toward another GitLab host (%s)" % h[:60]
    # 2b. Help prints usage and sends nothing.
    if "--help" in args or "-h" in args or group == "help":
        return ""
    # 3. A heavy account operation, also on the own project.
    if action in GLAB_HEAVY.get(group, ()):
        return "%s (glab %s %s)" % (HEAVY, group, action)
    checkout = checkout_pairs(c, project, remotes)
    co_hosts = {h for h, _ in checkout or ()}
    co_host = next(iter(co_hosts)) if len(co_hosts) == 1 else None
    host = named_host or (co_host if checkout else "gitlab.com")
    # 4. glab api: a write is judged by its projects/<sel> path.
    if group == "api":
        return api_effect(args, own, checkout, co_host, named_host)
    # 5. Reads of any project pass.
    if action in GLAB_READS:
        return ""
    # 6. The project the write acts on: named ones, else the checkout's.
    named = list(url_pairs) + [pair(host, r) for r in repos if not url_selector(r)]
    if not named and checkout:
        named = list(checkout) if not named_host else [(named_host, p) for _, p in checkout]
    for h, p in named:
        if not h or (h, p) not in own:
            return "a glab write to someone else's project (%s/%s)" % ((h or "?")[:40], p[:60])
    return ""


def api_effect(args, own, checkout, co_host, named_host):
    """Step 4 of glab_effect: a `glab api` call toward another host by an absolute endpoint (row 5,
    reads too), a writing one outside the project's own projects (row 5), or a heavy endpoint (row
    6); a read, graphql and a dynamic path pass."""
    # -X is a string flag: its last value wins.
    method = "".join(option_values(args, ("-X", "--method"))[-1:]).upper() or (
        "POST" if any(re.match(r"^(?:-[fF]|--field|--raw-field|--form|--input)", a) for a in args) else "GET")
    path = "".join(positional(args, GLAB_API_VALUE)[1:2])
    # glab expands a custom :<name> of --placeholder <name>=<value> into one path segment.
    for name, _, value in (s.partition("=") for s in option_values(args, ("--placeholder",))):
        if dynamic(value):
            return ""
        if name:
            path = re.sub(r":%s(?=[/?#]|$)" % re.escape(name), lambda _m, v=value: quote(v, safe=""), path)
    if dynamic(path):
        return ""
    if "://" in path:  # glab sends an absolute endpoint to its own host, whatever --hostname says
        h = host_of(path)
        if h not in {o for o, _ in own}:
            return "glab toward another GitLab host (%s)" % (h or "an unreadable address")[:60]
        named_host, path = h, re.sub(r"^[^/]*//[^/]*/(?:api/v4/)?", "", path)
    path = re.split(r"[?#]", path.lstrip("/"))[0]
    if method in ("GET", "HEAD") or path == "graphql":
        return ""
    host = named_host or (co_host if checkout else "gitlab.com")
    outside = "a writing glab api call outside the project's own projects (%s)" % path[:60]
    m = re.match(r"projects/([^/]+)(/.*)?$", path)
    if not m:
        return outside
    sel, rest = m.group(1), m.group(2) or ""
    if (method == "DELETE" and not rest.strip("/")) or GLAB_API_HEAVY.match(rest):
        return "%s (glab api %s %s)" % (HEAVY, method, path[:60])
    switched = bool(named_host) and named_host != co_host
    if sel.isdigit():
        return outside if switched else ""  # honest limit: a numeric id's owner is not resolved
    if sel == ":id":
        return "" if not switched and checkout and all(p in own for p in checkout) else outside
    if sel in (":fullpath", ":repo"):
        return "" if checkout and host and all((host, p) in own for _, p in checkout) else outside
    return "" if host and pair(host, unquote(sel)) in own else outside


def glab_secret(c, tainted, proxies, exported):
    """Row 1: the reason when this glab request carries a file, stdin, a credential or the content
    of a secret file out, or ''. No row when every destination is private and glab's own host is
    established by the request itself (a host variable, --hostname, a URL-form -R / GITLAB_REPO)."""
    if c.verb != "glab":
        return ""
    args, why = c.words[1:], ""
    group = "".join(positional(args, GLAB_VALUE)[:1])
    if any(n in tainted for w in args for n in VAR_NAME.findall(w)) or any(
            reads_secret(c.body_units[int(k)]) for w in args for k in MARK.findall(w) if int(k) < len(c.body_units)):
        why = "glab sends the content of a secret file"
    # issue note / mr note read the message from stdin.
    elif any(op.startswith("<") and op not in ("<<", "<<-", "<<<") and SECRET_FILE.search(t)
             for op, t in c.redirs) or reads_secret(c.piped):
        why = "glab sends the content of a secret file"
    elif group == "api" and (any(a == "--input" or a.startswith("--input=") for a in args) or any(
            "=@" in f for f in option_values(args, ("-F", "--field", "--form")))):
        why = "glab api sends a file or stdin as the request body"
    elif group == "api" and any(CRED_HEADER.search(h) for h in option_values(args, ("-H", "--header"))):
        why = "glab api sends a credential header"
    elif any(SECRET_FILE.search(v) for a in args for v in secret_forms(a)):
        why = "glab sends a secret file"
    elif any(TOKEN.search(a) for a in args):
        why = "glab sends a token in the request"
    if not why:
        return ""
    if group == "auth":  # auth login checks the token on its own --api-host: never exempt
        return why
    # A host selector glab may give to the option before it: the destination is unknown.
    host_opts = ("--hostname",) + (("-R", "--repo") if group in GLAB_REPO_SCOPED else ())
    if len(selector_values(args, host_opts)) < len(option_values(args, host_opts)):
        return why
    # Established: the request's own host selectors. Added: what may only add a destination.
    established = {host_of(v) for n in GLAB_HOST_VARS for v in env_of(c.prefix, n)}
    established |= {host_of(v) for v in selector_values(args, ("--hostname",))}
    if group in GLAB_REPO_SCOPED:
        repos = selector_values(args, ("-R", "--repo"))
        given = option_values(args, ("-R", "--repo"))
        repos = repos if given else env_of(c.prefix, "GITLAB_REPO")
        established |= {selector_host(r) for r in repos if url_selector(r)}
    added = set(proxies.get("proxy", []))
    added |= {host_of(u) for a in args for u in re.findall(r"https?://[^\s\"'<>]+", a)}
    added |= {host_of(v) for n in GLAB_HOST_VARS for v in env_of(exported, n)}
    added |= {selector_host(v) for v in env_of(exported, "GITLAB_REPO") if url_selector(v)}
    every = established | added
    if established and all(h and not dynamic(h) and private_host(h) for h in every):
        return ""
    return why


def secret_forms(a):
    """The file names an argument may send: after `=`, `@` stripped, and its part before a `#` (a
    release asset `file#display name#type`)."""
    v = a.split("=", 1)[-1].lstrip("@")
    return (v, v.split("#", 1)[0])


def selector_host(v):
    """The hostname of a URL-form or scp-form project selector."""
    p = pair_of(v)
    return p[0] if p else host_of(v)
