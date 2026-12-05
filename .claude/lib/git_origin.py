#!/usr/bin/env python3
"""The platform of this repository's `origin`, read once for every command (#485).

    python3 -I .claude/lib/git_origin.py parse <url> | parse --origin [--root <dir>]
    python3 -I .claude/lib/git_origin.py redact <url> | redact --origin [--root <dir>] | redact -
    python3 -I .claude/lib/git_origin.py resolve [--root <dir>]
    python3 -I .claude/lib/git_origin.py pr-link --source <BRANCH> --dest <DEST> [--root <dir>]

`parse` reads one address with the egress guard's own parser (.claude/hooks/lib/git_address.py);
`redact` removes URL user info; `resolve` joins `origin` with the profile's `git_host` / `git_web`
(written together by /setup:start) into {kind, web, path, host, source, auth_ok, display};
`pr-link` prints the create-PR link for a self-hosted GitLab or Bitbucket Data Center. No network,
no writes, the raw origin is never printed. Exit: 0 ok · 1 no link (pr-link) · 2 usage or an
invalid `git_web` · 3 no readable address (parse).
"""
import json
import os
import re
import subprocess
import sys
from urllib.parse import quote
# Local imports below: never write __pycache__ into the project (callers run python3 -I, not -B).
sys.dont_write_bytecode = True

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "hooks", "lib"))

from git_address import UNREADABLE, address_detail, public_kind  # noqa: E402

KINDS = {"github", "bitbucket", "bitbucket-dc", "gitlab", "other", "none"}
WEB_KINDS = {"github", "bitbucket", "gitlab", "bitbucket-dc"}
DEFAULT_PORT = {"https": 443, "http": 80}
URL_USER = re.compile(r"([A-Za-z][A-Za-z0-9+.-]*://)[^/\s]*@")


def usage():
    sys.stderr.write(__doc__.split("\n\n")[1] + "\n")
    sys.exit(2)


def fail(msg):
    sys.stderr.write("git_origin: " + msg + "\n")
    sys.exit(2)


def redact(text):
    """The text with URL user info removed (up to the last `@` before the path)."""
    return URL_USER.sub(r"\1", text)


def redact_word(word):
    """One address: URL user info removed; an scp-style `user@` dropped unless it is `git@`."""
    word = redact(word)
    m = re.match(r"^([^@/:\s]+)@([^/:@\s]+:.*)$", word)
    return m.group(2) if m and m.group(1) != "git" else word


def origin_url(root):
    try:
        r = subprocess.run(["git", "-C", root, "remote", "get-url", "origin"],
                           capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.SubprocessError, ValueError):
        return None
    lines = r.stdout.splitlines() if r.returncode == 0 else []
    return lines[0].strip() or None if lines else None


def load_profile(root):
    try:
        with open(os.path.join(root, ".claude", "project-profile.json"), encoding="utf-8") as f:
            prof = json.load(f)
    except (OSError, ValueError):
        return {}
    return prof if isinstance(prof, dict) else {}


def web_of(gw):
    """`scheme://host[:port]` of a recorded `git_web`, validated; exits 2 when it is invalid."""
    where = "git_web in .claude/project-profile.json is invalid — "
    if not isinstance(gw, dict):
        fail(where + "not an object")
    scheme, host, port = gw.get("scheme"), gw.get("host"), gw.get("port")
    if scheme not in DEFAULT_PORT:
        fail(where + "scheme must be https or http")
    if not isinstance(host, str) or not re.match(r"^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$", host.lower()):
        fail(where + "host must be a bare host name (no path, port or user info)")
    if port is not None and (isinstance(port, bool) or not isinstance(port, int) or not 1 <= port <= 65535):
        fail(where + "port must be null or 1-65535")
    host = host.lower()
    suffix = "" if port is None or port == DEFAULT_PORT[scheme] else ":%d" % port
    return "%s://%s%s" % (scheme, host, suffix), host


def resolve(root):
    origin = origin_url(root)
    d = address_detail(origin) if origin else None
    if d is UNREADABLE:
        d = None
    ohost = d["host"] if d else None
    prof = load_profile(root)
    git_host = prof.get("git_host") if prof.get("git_host") in KINDS else None
    pk = public_kind(ohost)
    pub_web = "https://" + ("dev.azure.com" if ohost == "ssh.dev.azure.com" else ohost) if pk else None
    web = web_host = None
    if git_host in WEB_KINDS:
        kind, source = git_host, "profile"
        if prof.get("git_web") is not None:
            web, web_host = web_of(prof["git_web"])
        elif pk == git_host:  # a recorded kind never borrows another platform's public host
            web, web_host = pub_web, ohost
    elif git_host == "other":
        kind, source = "other", "profile"
    else:
        kind, source = pk, "public-host" if pk else "none"
        if pk:
            web, web_host = pub_web, ohost
    path = None
    if d:
        path = re.sub(r"^~/", "", d["path_as_written"].lstrip("/"))
        if kind == "bitbucket-dc" and d["transport"] in ("http", "https"):
            path = re.sub(r"^scm/", "", path, flags=re.I)
    auth_ok = bool(web and web.startswith("https://") and ohost and web_host == ohost)
    return {"kind": kind, "web": web, "path": path, "host": ohost, "source": source,
            "auth_ok": auth_ok, "display": redact_word(origin) if origin else None}


def pr_link(res, source, dest):
    web, path, kind = res["web"], res["path"], res["kind"]
    if not web or not path:
        return None
    b, t = quote(source, safe=""), quote(dest, safe="")
    if kind == "gitlab":
        return ("%s/%s/-/merge_requests/new?merge_request%%5Bsource_branch%%5D=%s"
                "&merge_request%%5Btarget_branch%%5D=%s" % (web, path, b, t))
    if kind == "bitbucket-dc" and len(path.split("/")) == 2:
        key, slug = path.split("/")
        return ("%s/projects/%s/repos/%s/pull-requests?create&sourceBranch=refs%%2Fheads%%2F%s"
                "&targetBranch=refs%%2Fheads%%2F%s" % (web, key, slug, b, t))
    return None


def options(args, names):
    """{name: value} of `--name value` pairs, plus the flags in `names` that take none."""
    out, i = {}, 0
    while i < len(args):
        a = args[i]
        if a in names and names[a]:
            if i + 1 >= len(args):
                usage()
            out[a], i = args[i + 1], i + 2
        elif a in names:
            out[a], i = True, i + 1
        else:
            usage()
    return out


def main(argv):
    if not argv:
        usage()
    cmd, rest = argv[0], argv[1:]
    if cmd == "parse":
        if rest and rest[0] == "--origin":
            o = options(rest[1:], {"--root": True})
            word = origin_url(o.get("--root", "."))
        elif len(rest) == 1:
            word = rest[0]
        else:
            usage()
        d = address_detail(word) if word else None
        if d is None or d is UNREADABLE:
            return 3
        out = {k: d[k] for k in ("family", "host", "port", "path", "transport", "port_explicit", "user")}
        out.update(kind=public_kind(d["host"]), display=redact_word(word))
        print(json.dumps(out))
        return 0
    if cmd == "redact":
        if rest == ["-"]:
            sys.stdout.write(redact(sys.stdin.read()))
        elif rest and rest[0] == "--origin":
            o = options(rest[1:], {"--root": True})
            word = origin_url(o.get("--root", "."))
            print(redact_word(word) if word else "(no remote)")
        elif len(rest) == 1:
            print(redact_word(rest[0]))
        else:
            usage()
        return 0
    if cmd == "resolve":
        o = options(rest, {"--root": True})
        print(json.dumps(resolve(o.get("--root", "."))))
        return 0
    if cmd == "pr-link":
        o = options(rest, {"--root": True, "--source": True, "--dest": True})
        if "--source" not in o or "--dest" not in o:
            usage()
        link = pr_link(resolve(o.get("--root", ".")), o["--source"], o["--dest"])
        if not link:
            return 1
        print(link)
        return 0
    usage()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
