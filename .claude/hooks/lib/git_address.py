"""The git address parser shared by the egress guard (team) and `.claude/lib/git_origin.py` (core) —
core: it ships with the starter in every project. `git_address` is the guard's canonical form;
`address_detail` adds what setup needs and the canonical form folds away; `public_kind` names the
platform of a public host from a fixed table, never from a substring of the host name.
"""
import re

UNREADABLE = ("?",)
GIT_FAMILY = {"ssh": "ssh", "git+ssh": "ssh", "ssh+git": "ssh", "https": "https", "http": "http", "git": "git"}
GIT_PORT = {"ssh": 22, "https": 443, "http": 80, "git": 9418}
GITHUB_HOSTS = {"github.com", "www.github.com", "ssh.github.com"}


def git_address(word):
    """(family, host, port, path) of a git address, one canonical form for every spelling; None
    for no address (a remote name, a local path); UNREADABLE for an address the guard cannot read
    (another scheme, a `transport::address` remote helper — the helper defines its meaning).
    github.com folds `www.` / `ssh.`, family, port and path case; another host keeps its family,
    port and path case, and an ssh path keeps being absolute (`/x`) or home-relative (`x`)."""
    if "::" in word:
        return UNREADABLE
    m = re.match(r"^([A-Za-z][A-Za-z0-9+.-]*)://([^/]*)(/.*)?$", word)
    if m:
        fam = GIT_FAMILY.get(m.group(1).lower())
        hm = re.match(r"^([^:\[\]]+)(?::(\d*))?$", m.group(2).rpartition("@")[2]) if fam else None
        if not hm:
            return UNREADABLE
        host, port, path = hm.group(1).lower(), int(hm.group(2) or GIT_PORT[fam]), m.group(3) or ""
        path = path[3:] if fam == "ssh" and path.startswith("/~/") else path if fam == "ssh" else path.lstrip("/")
    else:
        m = re.match(r"^(?:[^@/:]+@)?([^/:@]+):(.*)$", word)  # scp: no `/` before the first `:`
        if not m or len(m.group(1)) < 2:  # a one-letter host is a Windows drive: a local path
            return None
        fam, host, port, path = "ssh", m.group(1).lower(), 22, re.sub(r"^~/", "", m.group(2))
    path = re.sub(r"\.git$", "", path.rstrip("/"))
    if host in GITHUB_HOSTS:
        return ("github", "github.com", None, path.strip("/").lower())
    return (fam, host, port, path)


def address_detail(word):
    """`git_address` plus the raw facts it folds away, as a dict: `path_as_written` (the path
    before github.com's lower-casing), `transport` (the scheme as written, or `scp`),
    `port_explicit` and `user` (a `user@` part present — never its value). None / UNREADABLE
    exactly when `git_address` is."""
    a = git_address(word)
    if a is None or a is UNREADABLE:
        return a
    family, host, port, path = a
    m = re.match(r"^([A-Za-z][A-Za-z0-9+.-]*)://([^/]*)(/.*)?$", word)
    if m:
        transport, auth = m.group(1).lower(), m.group(2)
        port_explicit = bool(re.search(r":\d+$", auth.rpartition("@")[2]))
        user = "@" in auth
        raw = m.group(3) or ""
        ssh = GIT_FAMILY[transport] == "ssh"
        raw = raw[3:] if ssh and raw.startswith("/~/") else raw if ssh else raw.lstrip("/")
    else:
        m = re.match(r"^(?:([^@/:]+)@)?([^/:@]+):(.*)$", word)
        transport, port_explicit, user = "scp", False, m.group(1) is not None
        raw = re.sub(r"^~/", "", m.group(3))
    raw = re.sub(r"\.git$", "", raw.rstrip("/"))
    if host == "github.com":
        raw = raw.strip("/")
    return {"family": family, "host": host, "port": port, "path": path, "path_as_written": raw,
            "transport": transport, "port_explicit": port_explicit, "user": user}


def public_kind(host):
    """The platform of a public host, or None — a fixed table, never a substring guess."""
    host = (host or "").lower()
    if host in GITHUB_HOSTS:
        return "github"
    if host == "bitbucket.org":
        return "bitbucket"
    if host == "gitlab.com":
        return "gitlab"
    if host in ("dev.azure.com", "ssh.dev.azure.com") or host.endswith(".visualstudio.com"):
        return "azure-devops"
    return None
