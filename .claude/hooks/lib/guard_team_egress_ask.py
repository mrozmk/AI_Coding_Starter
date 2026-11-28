"""The ask rows of the egress guard's table (guard_team_egress.py, #382) — the Operator's prompt:
row 4 a push to a foreign host, row 5 a gh write to someone else's repo or account, row 6 heavy
account operations, row 8 remote shells and copies, row 9 installing a package the project does
not have yet. Each detector returns the reason, or '' — a command it cannot read passes. The
project's own repos: `teams.own_repos` of the profile, `github.repo` / `teams.github.repo`, origin.
"""
import functools
import os
import re
import subprocess
import sys
# Local imports below: never write __pycache__ into the project (callers run python3 -I, not -B).
sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # python3 -I drops the script dir from sys.path

from guard_team_egress_read import _json, dynamic, option_values, plain, positional  # noqa: E402

LOOPBACK = {"localhost", "127.0.0.1", "::1"}


@functools.lru_cache(maxsize=256)
def git_lines(repo, args):
    """Lines git prints for `git -C <repo> <args>`, or None on any failure."""
    try:
        r = subprocess.run(["git", "-C", repo] + list(args), capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.SubprocessError, ValueError):
        return None
    return [ln.strip() for ln in r.stdout.splitlines() if ln.strip()] if r.returncode == 0 else None


def repo_slug(url):
    """`owner/repo` of a remote URL whose host is github.com, lower case, or ''. The host is read
    as the host: a `github.com` further along another host's path names nothing."""
    m = re.match(r"^(?:[a-z+]+://)?(?:[^@/\s]+@)?(?:www\.|ssh\.)?github\.com(?::\d+)?[:/]+"
                 r"([^/\s]+/[^/\s]+?)(?:\.git)?/?$", url, re.I)
    return m.group(1).lower() if m else ""


@functools.lru_cache(maxsize=16)
def own_repos(project):
    """(slugs, urls) of the project's own repos: `teams.own_repos` of the profile (an `OWNER/REPO`
    or a whole remote URL per entry), `github.repo` / `teams.github.repo`, and origin's URLs."""
    prof = _json(os.path.join(project, ".claude", "project-profile.json")) if project else {}
    teams = prof.get("teams") if isinstance(prof.get("teams"), dict) else {}
    listed = teams.get("own_repos") if isinstance(teams.get("own_repos"), list) else []
    for block in (teams.get("github"), prof.get("github")):
        if isinstance(block, dict) and isinstance(block.get("repo"), str):
            listed = listed + [block["repo"]]
    urls = set(git_lines(project, ("remote", "get-url", "--all", "origin")) or []) if project else set()
    slugs = {repo_slug(u) for u in urls} - {""}
    for entry in listed:
        if not isinstance(entry, str) or not entry:
            continue
        if "://" in entry or "@" in entry:
            urls.add(entry)
            slugs.add(repo_slug(entry))
        else:
            slugs.add(entry.lower())
    return frozenset(slugs - {""}), frozenset(urls)


def own_dest(dest, project):
    """True when a push destination is one of the project's own repos, a local path, or unknown
    (built at run time: what the guard cannot read passes)."""
    if dynamic(dest) or dest.startswith(("/", ".", "~")) or dest.lower().startswith("file://"):
        return True
    slugs, urls = own_repos(project)
    slug = repo_slug(dest)
    return slug in slugs if slug else dest in urls or dest.rstrip("/") in {u.rstrip("/") for u in urls}



# --- rows 4-6, 8, 9: ask --------------------------------------------------------------------------

PUSH_VALUE = ("--repo", "-o", "--push-option", "--receive-pack", "--exec")


def foreign_push(c, project):
    """Row 4: the reason when this `git push` goes outside the project's own repos, or ''. A
    destination the guard cannot resolve (a repo behind a variable, no such remote) passes."""
    w, i, repo, dests = c.words, 1, c.cwd or project or None, []
    while i < len(w) and w[i].startswith("-"):
        if w[i] == "-C" and i + 1 < len(w):
            d = os.path.expanduser(w[i + 1])
            repo = None if dynamic(d) else d if os.path.isabs(d) else os.path.join(repo, d) if repo else None
        elif w[i] == "-c" and i + 1 < len(w):
            key, _, val = w[i + 1].partition("=")
            m = re.match(r"(?i)^url\.(.+)\.(?:push)?insteadof$", key)
            dests += [val] if re.match(r"(?i)^remote\..+\.(?:push)?url$", key) else [m.group(1)] if m else []
        i += 2 if w[i] in ("-C", "-c") else 1
    if w[i:i + 1] != ["push"]:
        return ""
    args = w[i + 1:]
    pos = option_values(args, ("--repo",)) or positional(args, PUSH_VALUE)[:1]
    remote = None
    if pos and (re.search(r"://|^[^/\s]+@[^/\s]+:|^[./~]", pos[0]) or dynamic(pos[0])):
        dests.append(pos[0])
    elif pos:
        remote = pos[0]
    elif repo:
        branch = (git_lines(repo, ("symbolic-ref", "--short", "-q", "HEAD")) or [""])[0]
        keys = (["branch.%s.pushRemote" % branch] if branch else []) + ["remote.pushDefault"] + (
            ["branch.%s.remote" % branch] if branch else [])
        remote = next((got[0] for got in (git_lines(repo, ("config", "--get", k)) for k in keys) if got),
                      "origin")
    if remote and repo:
        dests += git_lines(repo, ("remote", "get-url", "--push", "--all", remote)) or []
    bad = [d for d in dests if not own_dest(d, project)]
    # The reason goes into the touch log: never with a URL's userinfo.
    where = re.sub(r"//[^/@\s]*@", "//", plain(bad[0]))[:80] if bad else ""
    return "git push to a host outside the project's own repos (%s)" % where if bad else ""


GH_READS = {"view", "list", "status", "diff", "checks", "watch", "download", "clone", "checkout", "ls",
            "item-list", "field-list"}
GH_HEAVY = {"repo": {"delete", "archive", "unarchive", "rename", "edit"}, "secret": {"set", "delete", "remove"},
            "variable": {"set", "delete"}, "release": {"create", "delete", "edit", "upload", "delete-asset"},
            "workflow": {"run", "enable", "disable"}}
GH_API_VALUE = ("-X", "--method", "-f", "-F", "--field", "--raw-field", "-H", "--header", "--input",
                "-q", "--jq", "-t", "--template", "--hostname", "-p", "--preview", "--cache")
GH_API_HEAVY = re.compile(r"^/(?:actions/(?:secrets|variables)|dispatches|releases|actions/workflows/.+/dispatches)")


def gh_effect(c, project, exported):
    """Rows 5 and 6: the reason when this gh command writes outside the project's own repos, names
    another host, or is a heavy account operation; ''. Reads of any repo pass."""
    args = c.words[1:]
    env = [w for w in c.prefix + exported if re.match(r"^GH_(?:HOST|REPO)=", w)]
    if any(a == "--hostname" or a.startswith("--hostname=") for a in args) or any(
            e.startswith("GH_HOST=") for e in env):
        return "gh toward another GitHub host (GH_HOST / --hostname)"
    pos = positional(args, ("-R", "--repo"))
    group, action = "".join(pos[:1]), "".join(pos[1:2])
    if action in GH_HEAVY.get(group, ()):
        return "a heavy account operation (gh %s %s)" % (group, action)
    slugs, _ = own_repos(project)
    if group == "api":
        method = "".join(option_values(args, ("-X", "--method"))[:1]).upper() or (
            "POST" if any(re.match(r"^(?:-[fF]|--field|--raw-field)", a) for a in args) else "GET")
        path = "".join(positional(args, GH_API_VALUE)[1:2]).lstrip("/")
        if method in ("GET", "HEAD") or path == "graphql" or dynamic(path):
            return ""
        m = re.match(r"repos/([^/]+/[^/]+)(/.*)?$", path)
        if m and (m.group(1).lower() in slugs or re.match(r"[{:]owner\}?/[{:]repo\}?$", m.group(1))):
            rest = m.group(2) or ""
            heavy = (method == "DELETE" and not rest.strip("/")) or GH_API_HEAVY.match(rest)
            return "a heavy account operation (gh api %s %s)" % (method, path[:60]) if heavy else ""
        return "a writing gh api call outside the project's own repos (%s)" % path[:60] if slugs else ""
    named = option_values(args, ("-R", "--repo")) + [e.split("=", 1)[1] for e in env if e.startswith("GH_REPO=")]
    # A host-qualified repo (HOST/OWNER/REPO) on another host is gh on that host, a read too.
    for repo in named:
        parts = repo.strip("/").split("/")
        if len(parts) >= 3 and "." in parts[0] and parts[0].lower() != "github.com" and not dynamic(repo):
            return "gh toward another GitHub host (%s)" % repo[:60]
    # … and so is an issue / PR / run selector that is a URL on another host.
    m = re.match(r"^https?://([^/@]+@)?([^/:]+)", "".join(pos[2:3])) if group in ("issue", "pr", "run", "release") else None
    if m and m.group(2).lower() not in ("github.com", "www.github.com"):
        return "gh toward another GitHub host (%s)" % m.group(2)[:60]
    if action in GH_READS or group in ("search", "status", "browse") or not slugs:
        return ""
    named += [m.group(1) for a in pos for m in [re.match(r"^https?://github\.com/([^/]+/[^/]+)", a)] if m]
    named += pos[2:3] if group == "repo" and re.match(r"^[\w.-]+/[\w.-]+$", "".join(pos[2:3])) else []
    here = os.path.realpath(c.cwd) if c.cwd and project else ""
    if not named and here and not (here + os.sep).startswith(os.path.realpath(project) + os.sep):
        # No repo named: gh takes it from the directory it runs in — another checkout's origin.
        named += [s for s in map(repo_slug, git_lines(here, ("remote", "get-url", "origin")) or []) if s][:1]
    for repo in named:
        if dynamic(repo):
            continue
        if re.sub(r"\.git$", "", "/".join(repo.strip("/").split("/")[-2:]).lower()) not in slugs:
            return "a gh write to someone else's repo (%s)" % repo[:60]
    # A project board belongs to an owner: only the owners of the project's own repos (or @me).
    owner = "".join(option_values(args, ("--owner",))[:1]) if group == "project" else ""
    if owner and not dynamic(owner) and owner.lower() not in {s.split("/")[0] for s in slugs} | {"@me"}:
        return "a gh write to someone else's project (%s)" % owner[:60]
    return ""


def remote_shell(c):
    """Row 8: ssh / scp / sftp / ftp / nc / telnet typed by the agent, rsync with a remote operand."""
    v, args = c.verb, c.words[1:]
    if v in ("nc", "ncat", "netcat") and "".join(positional(args, ("-w", "-G", "-p", "-s"))[:1]) in LOOPBACK:
        return ""
    if v in ("ssh", "scp", "sftp", "ftp", "telnet", "nc", "ncat", "netcat"):
        return "a remote shell or copy (%s)" % v
    if v == "rsync" and (any(re.match(r"^(?:-e|--rsh)", a) for a in args) or any(
            re.match(r"^rsync://|^[^/\s:]+:", a) for a in positional(args))):
        return "rsync to a remote host"
    return ""


NPM_INSTALL = ("i", "install", "add", "isntall", "in")
NPM_VALUE = ("--prefix", "-C", "-w", "--workspace", "--userconfig", "--registry", "--tag")
PIP_VALUE = ("-r", "--requirement", "-c", "--constraint", "-e", "--editable", "-t", "--target", "--prefix",
             "--root", "-i", "--index-url", "--extra-index-url", "-f", "--find-links", "--only-binary",
             "--no-binary", "--python-version", "--platform", "--implementation", "--abi", "--cache-dir")
PIP_FILES = ("pyproject.toml", "setup.cfg", "setup.py", "Pipfile")
OTHER_INSTALL = {"brew": ("install",), "gem": ("install",), "cargo": ("install", "add"), "go": ("install", "get"),
                 "apt": ("install",), "apt-get": ("install",), "uv": ("add",), "pipx": ("install", "run")}


def npm_sub_index(args):
    """The index of npm's command in <args>: global options may come first (`npm --prefix P ci`)."""
    i = 0
    while i < len(args) and args[i].startswith("-"):
        i += 2 if args[i] in NPM_VALUE else 1
    return i


def pip_form(verb, args):
    """(verb, args) with `python3 -m pip …` and `uv pip …` read as `pip …`."""
    if verb in ("python3", "python") and args[:2] == ["-m", "pip"]:
        return "pip", args[2:]
    return ("pip", args[1:]) if verb == "uv" and args[:1] == ["pip"] else (verb, args)


def local_spec(spec):
    """A package operand that names no registry package: a local path, or a word the shell builds
    at run time (what the guard cannot read passes)."""
    return spec in (".", "..") or spec.startswith(("./", "../", "/", "~", "file:")) or dynamic(spec)


def in_package_json(spec, dirs, binary=False):
    """True when the npm package <spec> names is a dependency of a package.json in <dirs> (or, for
    npx, a binary of its node_modules)."""
    name = spec if spec.startswith("@") and spec.count("@") == 1 else spec.rsplit("@", 1)[0] or spec
    if "://" in spec or spec.startswith(("git+", "github:", "git@")):
        return False
    for d in dirs:
        deps = _json(os.path.join(d, "package.json"))
        if any(name in (deps.get(k) or {}) for k in ("dependencies", "devDependencies", "optionalDependencies",
                                                     "peerDependencies")):
            return True
        if binary and os.path.exists(os.path.join(d, "node_modules", ".bin", name)):
            return True
    return False


def in_python_manifest(spec, dirs):
    name = re.split(r"[=<>!~\[;@ ]", spec)[0]
    pat = re.compile(r"(?i)(?<![\w.-])" + re.escape(name).replace(r"\-", "[-_.]").replace("_", "[-_.]") + r"(?![\w.-])")
    for d in dirs:
        try:
            names = [f for f in os.listdir(d) if f in PIP_FILES or re.match(r"^requirements.*\.txt$", f)]
        except OSError:
            continue
        for f in names:
            try:
                with open(os.path.join(d, f), encoding="utf-8", errors="replace") as fh:
                    if pat.search(fh.read(1 << 20)):
                        return True
            except OSError:
                pass
    return False


def install(c, project):
    """Row 9: the reason when this command installs a package the project does not have yet, or ''.
    Installing from the lockfile or the manifest (`npm ci`, `npm install`, `pip install -r`) passes."""
    v, args = pip_form(c.verb, c.words[1:])
    # The manifest's directory: the cwd and its parents up to its repository root (npm and npx look
    # up the tree), then the project.
    dirs, d = [], c.cwd
    while d and len(dirs) < 8:
        dirs.append(d)
        if os.path.exists(os.path.join(d, ".git")) or d == os.path.dirname(d):
            break
        d = os.path.dirname(d)
    dirs += [project] if project and project not in dirs else []
    if v in ("npm", "pnpm", "yarn", "bun"):
        i = npm_sub_index(args)
        sub, rest = "".join(args[i:i + 1]), args[i + 1:]
        dirs = [os.path.join(dirs[0], p) if dirs else p for p in option_values(args, ("--prefix", "-C"))[:1]] + dirs
        if sub in ("dlx", "x") and v != "npm":
            v, args = "npx", rest
        elif sub in NPM_INSTALL:
            new = [p for p in positional(rest, NPM_VALUE) if not local_spec(p) and not in_package_json(p, dirs)]
            return "%s %s of a package that is not in package.json (%s)" % (v, sub, new[0][:60]) if new else ""
    if v in ("npx", "pnpx", "bunx"):
        pkg = (option_values(args, ("-p", "--package")) or positional(args, ("-c", "--call")))[:1]
        if pkg and not local_spec(pkg[0]) and not in_package_json(pkg[0], dirs, binary=True):
            return "npx of a package that is not in the project (%s)" % pkg[0][:60]
    if v in ("pip", "pip3") and args[:1] == ["install"]:
        new = [p for p in positional(args[1:], PIP_VALUE) if not local_spec(p) and not in_python_manifest(p, dirs)]
        return "pip install of a package that is not in the project's manifest (%s)" % new[0][:60] if new else ""
    # Other installers: a named package asks; a local path (`cargo install --path .`, `go install ./...`) passes.
    if v == "uvx" or ("".join(args[:1]) in OTHER_INSTALL.get(v, ()) and any(
            not local_spec(p) for p in positional(args[1:]))):
        return "%s installs a package" % " ".join([v] + args[:1])
    return ""
