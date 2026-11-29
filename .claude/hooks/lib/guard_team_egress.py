"""Logic of guard-team-egress.sh: a short table of dangerous effects, everything else passes (#382).

The guard recognises the nine effects below in a Bash command and nothing else. A command that is
not on the table gets no output — also one the reader cannot parse, and every WebFetch. It never
allows: no output leaves the decision to Claude Code's own rules, so a deny rule still wins.

  row  effect                                                   verdict
  1    a secret sent in a request body (a file or stdin as the  deny
       body, an upload, a credential header, a token in it)
  2    a secret sent through a raw socket (/dev/tcp, /dev/udp;  deny
       localhost and a loopback address pass)
  3    downloaded code executed (a download piped into a shell  deny
       or a local script, `bash <(curl …)`, `sh -c "$(curl …)"`,
       `curl -o x.sh … && bash x.sh`)
  4    code pushed to a foreign host (also a remote the same    ask
       command defines)
  5    a write to someone else's repo or account (gh)           ask
  6    heavy account operations (gh repo create / delete,       ask
       secret, release, workflow run)
  7    the guard layer switched off from the shell (a Bash      deny
       write into .claude/settings*.json, a role profile,
       .claude/hooks/**)
  8    remote shells and copies (ssh scp sftp ftp nc, rsync to  ask
       a remote host)
  9    installing a package that is not in the project yet      ask

bash_effect(cmd, project, cwd) -> (kind, reason), kind one of pass | deny | operator (the hook's
ask); webfetch_effect(url, project) -> ("pass", ""). The project's own repos (rows 4 and 5):
`teams.own_repos` of .claude/project-profile.json, `github.repo` / `teams.github.repo`, and origin.
A request body or credential passes (no row) when every destination is a private or loopback
address: the URL, a proxy the command or its text sets, gh's host. Honest limit:
this reads command text, it is not a guarantee — data in a GET query, a script with its own HTTP
client and a command hidden behind a variable or an unread wrapper are not caught.
Parts: guard_team_egress_read.py (the reader), guard_team_egress_deny.py (rows 1-3, 7),
guard_team_egress_ask.py (rows 4-6, 8, 9). Contract: .agents/reference/security-egress.md.
"""
import json
import os
import stat
import sys
import time
# Local imports below: never write __pycache__ into the project (callers run python3 -I, not -B).
sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # python3 -I drops the script dir from sys.path

# Re-exported for the tier, the batch and the clearance checker (team_prompt_check, team_batch,
# guard_team_egress_clear): they import this module only.
from guard_destructive_sql import SHELL_C, strip_wrappers  # noqa: E402,F401
from guard_team_egress_read import _json, dynamic, host_of, plain, units  # noqa: E402,F401
from guard_team_egress_deny import (  # noqa: E402,F401
    body_secret, download_outputs, download_run, guard_layer, guard_write, inside, raw_socket, runs_download,
    secret_names, target_class, write_targets)
from guard_team_egress_ask import (  # noqa: E402,F401
    NPM_INSTALL, foreign_push, gh_effect, install, npm_sub_index, pip_form, remote_defs, remote_shell)

SHELLS = {"bash", "sh", "zsh"}  # team_prompt_check reads a -c string of these as commands

# --- the verdict ----------------------------------------------------------------------------------

DENY_HELP = {
    1: "send no file, stdin or credential in a request; ask the Operator to run it, or use a project script",
    2: "bash sockets go to localhost only; use the project's own tools",
    3: "download to a file, read it, then run it as its own command",
    7: "change the guard layer with the Edit or Write tool, which the permission rules cover",
}


PROXY_VARS = {"http_proxy", "https_proxy", "all_proxy"}


def env_values(found):
    """Row 1: {"proxy": hosts, "GH_HOST": hosts, "GH_REPO": values} that any command of the text
    sets — a prefix assignment, an export / declare / typeset, an assignment-only command — before
    or after the request: such a value may only add a destination."""
    out = {"proxy": [], "GH_HOST": [], "GH_REPO": []}
    for c in found:
        words = c.prefix + (c.words[1:] if c.verb in ("export", "declare", "typeset") else []) + (
            c.raw if not c.words else [])
        for name, eq, val in (w.partition("=") for w in words):
            if eq and name.lower() in PROXY_VARS:
                out["proxy"].append(host_of(val))
            elif eq and name in ("GH_HOST", "GH_REPO"):
                out[name].append(host_of(val) if name == "GH_HOST" else val)
    return out


def bash_effect(cmd, project, cwd=None):
    """(kind, reason) of a Bash command: deny (rows 1-3, 7), operator (rows 4-6, 8, 9: the hook
    asks) or pass. A deny anywhere in the command wins over an ask. A detector that fails on one
    command is skipped for it: what the guard cannot read passes."""
    if not isinstance(cmd, str):
        return "pass", ""
    base = cwd if isinstance(cwd, str) and cwd else (project or None)
    found = units(cmd, base)
    exported = [a for c in found if c.verb in ("export", "declare", "typeset") for a in c.words[1:]]
    asks, tainted, got, remotes, proxies = [], secret_names(found), set(), {}, env_values(found)

    def run(detector, *args):
        try:
            return detector(*args) or ""
        except Exception:  # noqa: BLE001 — unreadable passes
            return ""
    for c in found:
        for row, why in ((1, run(body_secret, c, tainted, proxies)),
                         (2, "a bash socket path (/dev/tcp or /dev/udp)" if run(raw_socket, c) else ""),
                         (3, run(download_run, c) or run(runs_download, c, got)),
                         (7, run(guard_write, c, project))):
            if why:
                return "deny", "%s (row %d) — %s" % (plain(why).strip(), row, DENY_HELP[row])
        got |= run(download_outputs, c) or set()
        for row, why in ((4, run(foreign_push, c, project, remotes) if c.verb == "git" else ""),
                         (5, run(gh_effect, c, project, exported) if c.verb == "gh" else ""),
                         (8, run(remote_shell, c)), (9, run(install, c, project))):
            if why:
                asks.append("%s (row %d)" % (plain(why).strip(), 6 if "heavy" in why else row))
        for name, urls in (run(remote_defs, c) or {}).items() if c.verb == "git" else ():
            remotes.setdefault(name, []).extend(urls)
    # The tier sends an install-only ask (row 9) to the TeamLead: any other row is named first.
    asks.sort(key=lambda why: why.endswith("(row 9)"))
    return ("operator", asks[0]) if asks else ("pass", "")


def webfetch_effect(url, project):
    """No row of the table is a WebFetch: Claude Code's own WebFetch(domain:…) rules decide."""
    return "pass", ""


# --- the Supervisor's touch log -------------------------------------------------------------------

def supervisor_main_checkout(project):
    """The Supervisor's own session in the main checkout: never a team run, a clone or the TeamLead."""
    team = os.path.join(project, ".agents", "team")
    return (bool(project) and os.environ.get("TEAM_SESSION_ROLE") == "Supervisor"
            and not os.environ.get("TEAM_RUN_TEAM")
            and not os.path.exists(os.path.join(team, "session.json"))
            and not os.path.exists(os.path.join(team, "team.json")))


def _touches():
    """The touches module; None when touches.py is missing or fails to import."""
    try:
        lib = os.path.join(HERE, "..", "..", "lib")
        if lib not in sys.path:
            sys.path.insert(0, lib)
        import touches
        return touches
    except Exception:
        return None


def _encoded(entry):
    return (json.dumps(entry, ensure_ascii=False) + "\n").encode("utf-8")


def record_touch(project, cwd, reason, payload=None, kind="permission", why="guard"):
    """Append one Operator touch-log line for a Supervisor ask to .agents/touches/<yyyy-mm>.jsonl
    through pinned directory fds (no symlinked dir, FIFO or hard-linked file); a no-op for every
    other session. With the parsed hook payload the line carries its masked `input`. A deny is
    <kind> block, <why> hook: a mechanical block, no human touch. Never raises."""
    if not supervisor_main_checkout(project):
        return
    fds = []
    try:
        rel = (os.path.relpath(os.path.realpath(cwd), os.path.realpath(project))
               if isinstance(cwd, str) and cwd else "..")
        entry = {"at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                 "machine": os.uname().nodename.split(".")[0][:100],
                 "who": os.environ.get("USER", "")[:100],
                 "where": ("solo " + ("?" if rel.startswith("..") else rel))[:200],
                 "kind": kind, "what": str(reason)[:200], "reason": why,
                 "answer": "", "wait_s": None}
        line = None
        t = _touches() if isinstance(payload, dict) else None
        if t is not None:
            try:
                entry["input"] = t.make_input(payload.get("tool_name"), payload.get("tool_input") or {},
                                              payload.get("cwd"), "Supervisor", payload.get("session_id"))
                # touches._line cuts the longest field, then drops input, then cuts where/what.
                line = t._line(entry)
                if line is None:
                    return
            except Exception:
                entry.pop("input", None)
                line = None
        if line is None:
            line = _encoded(entry)
            if len(line) > 4000:
                entry["where"], entry["what"] = entry["where"][:60], entry["what"][:60]
                line = _encoded(entry)
                if len(line) > 4000:
                    return
        fds.append(os.open(project, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC))
        for name in (".agents", "touches"):
            try:
                os.mkdir(name, 0o700, dir_fd=fds[-1])
            except FileExistsError:
                pass
            # The open re-verifies: a symlink fails with ELOOP / ENOTDIR.
            fds.append(os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC,
                               dir_fd=fds[-1]))
        # O_RDWR, not O_WRONLY: the fragment check below preads the last byte. macOS can fail a
        # concurrent first O_CREAT with ENOENT: the retry finds the file the other writer made.
        for attempt in range(3):
            try:
                fds.append(os.open(time.strftime("%Y-%m", time.gmtime()) + ".jsonl",
                                   os.O_RDWR | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW
                                   | os.O_NONBLOCK | os.O_CLOEXEC, 0o600, dir_fd=fds[-1]))
                break
            except FileNotFoundError:
                if attempt == 2:
                    raise
        st = os.fstat(fds[-1])
        if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
            return
        # An earlier short write left a fragment: keep it one malformed line, this record whole.
        if st.st_size > 0 and os.pread(fds[-1], 1, st.st_size - 1) != b"\n":
            line = b"\n" + line
        os.write(fds[-1], line)
    except Exception:  # a raise here would turn the printed verdict into the wrapper's fail-closed ask
        return
    finally:
        for fd in fds:
            try:
                os.close(fd)
            except OSError:
                pass


def verdict(decision, reason):
    return {"hookSpecificOutput": {
        "hookEventName": "PreToolUse", "permissionDecision": decision,
        "permissionDecisionReason": "team egress: " + reason + (" — Operator" if decision == "ask" else "")}}


def main():
    project = os.environ.get("CLAUDE_PROJECT_DIR", "")
    try:
        payload = json.load(sys.stdin)
        tool_input = payload.get("tool_input") or {}
        cmd = tool_input.get("command") if payload.get("tool_name") == "Bash" else None
    except (ValueError, AttributeError):
        return  # an unreadable payload names no row
    cwd = payload.get("cwd") if isinstance(payload.get("cwd"), str) else None
    kind, reason = bash_effect(cmd, project, cwd)
    if kind == "deny":
        print(json.dumps(verdict("deny", reason)))
        record_touch(project, cwd, reason, payload, kind="block", why="hook")
    elif kind == "operator":
        print(json.dumps(verdict("ask", reason)))
        record_touch(project, cwd, reason, payload)


if __name__ == "__main__":
    if sys.argv[1:2] == ["target-class"]:
        # team-ask-hook.sh's stage write guard (an Edit/Write): `target-class <path> <project>` →
        # exit 0 (a deny), 1 (not), 2 (a bug or bad argv: the hook refuses).
        try:
            if len(sys.argv) != 4:
                raise ValueError("usage: target-class <path> <project>")
            sys.exit(0 if target_class(sys.argv[2], None, sys.argv[3], edit=True) else 1)
        except Exception as e:  # fail closed
            print("guard_team_egress: " + str(e), file=sys.stderr)
            sys.exit(2)
    main()
