"""The reader of the egress guard (guard_team_egress.py, #382): the simple commands of a Bash
command text at every nesting level a shell runs, with their redirections, pipes and substitution
bodies, plus the word and host helpers the table's rows share. Pure readers: no verdict here, and
text the reader cannot parse yields nothing — it passes.
"""
import ipaddress
import json
import os
import re
import sys
# Local imports below: never write __pycache__ into the project (callers run python3 -I, not -B).
sys.dont_write_bytecode = True
from urllib.parse import urlsplit

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # python3 -I drops the script dir from sys.path

from guard_destructive_sql import SHELL_C, strip_wrappers  # noqa: E402

SHELLS_I = {"bash", "sh", "zsh", "dash", "ksh", "fish"}
SUB, PSUB = "\x01", "\x02"  # a `$(…)` / backquote body and a `<(…)` body, as `<mark><index><mark>`
MARK = re.compile(r"[\x01\x02](\d+)[\x01\x02]")
REDIR = re.compile(r"<<<|<<-?|<>|<&|>>|>&|>\||<|>")
DELIM = re.compile(r"\\?(['\"]?)([A-Za-z0-9_.-]+)\1")
LITERAL = re.compile(r"^[^$`*?\[\]{}\x01\x02]+$")
VAR = re.compile(r"\$(?:\{(\w+)\}|(\w+))")
ASSIGN = re.compile(r"^[A-Za-z_]\w*=")
LOCAL_TLDS = {"localhost", "local", "localdomain", "internal", "intranet", "lan", "home", "corp"}


class Unparsable(Exception):
    pass


# --- the reader: simple commands, their redirections, pipes and nested texts ---------------------

class Cmd:
    """One simple command. raw: its words, quotes removed (a substitution is a mark); redirs:
    (operator, target); bodies: the texts of its substitutions, by mark index; doc: its first
    here-document's body; piped: the commands of the same pipeline before it. units() adds words
    (after the wrappers), prefix (the words before them), verb, cwd and body_units."""

    def __init__(self):
        self.raw, self.redirs, self.bodies, self.doc, self.piped = [], [], [], None, []
        self.words, self.prefix, self.verb, self.cwd, self.body_units = [], [], "", None, []


def _close(text, j):
    """Index of the `)` closing a `$(` / `<(` whose body starts at <j>."""
    depth, n = 1, len(text)
    while j < n:
        c = text[j]
        if c == "\\":
            j += 2
            continue
        if c == "'":
            j = text.find("'", j + 1)
            if j < 0:
                break
        elif c == '"':
            j += 1
            while j < n and text[j] != '"':
                j = j + 2 if text[j] == "\\" else _close(text, j + 2) + 1 if text.startswith("$(", j) else j + 1
            if j >= n:
                break
        elif c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return j
        j += 1
    raise Unparsable("an unclosed substitution")


def _tick(text, j):
    """Index of the backquote closing the one at <j>."""
    k = j + 1
    while k < len(text) and text[k] != "`":
        k += 2 if text[k] == "\\" else 1
    if k >= len(text):
        raise Unparsable("an unclosed backquote")
    return k


def split(text):
    """The simple commands of <text> in order (one nesting level); Unparsable on unbalanced quotes
    or substitutions. `( … ) | x`, `{ …; } | x` and `done | x` pipe the group's last command."""
    cmds, pipe, last, docs = [], [], [], []
    cur, word, redir = Cmd(), None, None
    i, n = 0, len(text)

    def body(t, mark):
        cur.bodies.append(t)
        return "%s%d%s" % (mark, len(cur.bodies) - 1, mark)

    def end_word():
        nonlocal word, redir
        if word is None:
            return
        if redir:
            cur.redirs.append((redir, word))
        else:
            cur.raw.append(word)
        word, redir = None, None

    def end_cmd(op):
        nonlocal cur, pipe, last, redir
        end_word()
        if cur.raw in (["}"], ["done"], ["fi"], ["esac"]) or not (cur.raw or cur.redirs):
            chain = last  # a group's end: its last command feeds a following pipe
        else:
            cur.piped = pipe
            cmds.append(cur)
            chain = last = pipe + [cur]
        pipe, cur, redir = (chain if op == "|" else []), Cmd(), None

    while i < n:
        c = text[i]
        if c == "\\":
            if text[i + 1:i + 2] != "\n":
                word = (word or "") + text[i + 1:i + 2]
            i += 2
        elif c == "'" or (c == "$" and text[i + 1:i + 2] == "'"):
            k = i + 1 if c == "'" else i + 2
            start = k
            while k < n and text[k] != "'":
                k += 2 if c == "$" and text[k] == "\\" else 1
            if k >= n:
                raise Unparsable("an unclosed quote")
            word, i = (word or "") + text[start:k], k + 1
        elif c == '"':
            k, buf = i + 1, []
            while k < n and text[k] != '"':
                if text[k] == "\\" and k + 1 < n:
                    if text[k + 1] != "\n":
                        buf.append(text[k + 1] if text[k + 1] in '"\\$`' else text[k:k + 2])
                    k += 2
                elif text.startswith("$(", k) and not text.startswith("$((", k):
                    e = _close(text, k + 2)
                    buf.append(body(text[k + 2:e], SUB))
                    k = e + 1
                elif text[k] == "`":
                    e = _tick(text, k)
                    buf.append(body(text[k + 1:e], SUB))
                    k = e + 1
                else:
                    buf.append(text[k])
                    k += 1
            if k >= n:
                raise Unparsable("an unclosed quote")
            word, i = (word or "") + "".join(buf), k + 1
        elif text.startswith("$((", i):
            word, i = (word or "") + "0", _close(text, i + 2) + 1
        elif text.startswith("$(", i):
            e = _close(text, i + 2)
            word, i = (word or "") + body(text[i + 2:e], SUB), e + 1
        elif c == "`":
            e = _tick(text, i)
            word, i = (word or "") + body(text[i + 1:e], SUB), e + 1
        elif c in "<>" and text[i + 1:i + 2] == "(" and word is None:
            e = _close(text, i + 2)
            word, i = body(text[i + 2:e], PSUB), e + 1
        elif c == "#" and word is None:
            while i < n and text[i] != "\n":
                i += 1
        elif c in " \t\r":
            end_word()
            i += 1
        elif c == "\n":
            end_word()
            if cur.raw or cur.redirs or not pipe:  # a newline right after `|` continues the pipe
                end_cmd(";")
            i += 1
            for owner, delim, dash in docs:
                lines = []
                while True:
                    j = text.find("\n", i)
                    j = n if j < 0 else j
                    line, i = text[i:j], min(j + 1, n)
                    if (line.lstrip("\t") if dash else line) == delim:
                        break
                    lines.append(line)
                    if j >= n:
                        break
                if owner.doc is None:
                    owner.doc = "\n".join(lines)
            docs = []
        elif c == ";":
            end_cmd(";")
            i += 1
        elif c == "&":
            if text[i + 1:i + 2] == ">":
                end_word()
                redir = "&>>" if text[i + 2:i + 3] == ">" else "&>"
                i += len(redir)
            else:
                end_cmd("&")
                i += 2 if text[i + 1:i + 2] == "&" else 1
        elif c == "|":
            if text[i + 1:i + 2] == "|":
                end_cmd("||")
                i += 2
            else:
                end_cmd("|")
                i += 2 if text[i + 1:i + 2] == "&" else 1
        elif c == "(" and word is None:
            i += 1
        elif c == ")":
            end_cmd(")")
            i += 1
        elif c in "<>":
            if word is not None and word.isdigit():
                word = None  # the redirection's fd
            else:
                end_word()
            m = REDIR.match(text, i)
            i = m.end()
            if m.group(0) in ("<<", "<<-"):
                while i < n and text[i] in " \t":
                    i += 1
                d = DELIM.match(text, i)
                if not d:
                    raise Unparsable("a here-document without a delimiter")
                docs.append((cur, d.group(2), m.group(0) == "<<-"))
                i = d.end()
            else:
                redir = m.group(0)
        else:
            word = (word or "") + c
            i += 1
    end_cmd(";")
    return cmds


def plain(word):
    """<word> with its substitution marks blanked."""
    return MARK.sub(" ", word)


def dynamic(word):
    """True when the shell builds <word> at run time: an expansion or a substitution."""
    return "$" in word or bool(MARK.search(word))


def units(text, cwd=None, depth=0, env=None):
    """Every simple command of <text> at every nesting level a shell runs: the commands, their
    `$(…)` / backquote / `<(…)` bodies, a shell's -c string and here-document, eval's words and the
    strings of flock -c / env -S. Unparsable text yields nothing (it passes). A literal `cd` moves
    the cwd of the commands after it; any other cd makes it unknown (None). A plain `NAME=literal`
    command is written into the `$NAME` / `${NAME}` of the commands after it; a name assigned
    anything else is left as it stands."""
    out, env = [], dict(env or {})
    try:
        cmds = split(text)
    except (Unparsable, IndexError, AttributeError):
        return out

    def filled(word):
        return VAR.sub(lambda m: env.get(m.group(1) or m.group(2), m.group(0)), word)
    for c in cmds:
        if env:
            c.raw, c.redirs = [filled(w) for w in c.raw], [(op, filled(t)) for op, t in c.redirs]
        c.cwd, strings = cwd, []
        try:
            c.words = strip_wrappers(list(c.raw), strings)
        except ValueError:
            c.words = []
        k = len(c.raw) - len(c.words)
        c.prefix = c.raw[:k] if c.raw[k:] == c.words else list(c.raw)
        if "command" in c.prefix and ("-v" in c.prefix or "-V" in c.prefix):
            c.words = []  # `command -v ssh` looks a name up, it runs nothing
        c.verb = os.path.basename(c.words[0]) if c.words else ""
        out.append(c)
        for w in c.raw if not c.words and all(ASSIGN.match(x) for x in c.raw) else []:  # assignments only
            name, _, value = w.partition("=")
            if dynamic(value):
                env.pop(name, None)
            else:
                env[name] = value
        if depth < 4:
            c.body_units = [units(b, cwd, depth + 1, env) for b in c.bodies]
            nested = list(strings)
            if c.verb in SHELLS_I:
                nested += [plain(c.words[j + 1]) for j in range(1, len(c.words) - 1)
                           if SHELL_C.match(c.words[j])][:1]
                nested += [c.doc] if c.doc else []
            elif c.verb == "eval":
                nested.append(plain(" ".join(c.words[1:])))
            for group in c.body_units + [units(t, cwd, depth + 1, env) for t in nested]:
                out.extend(group)
        if c.verb in ("pushd", "popd"):
            cwd = None
        elif c.verb == "cd":
            args = [a for a in c.words[1:] if not a.startswith("-")]
            cwd = (os.path.normpath(os.path.join(cwd, os.path.expanduser(args[0])))
                   if cwd and len(args) == 1 and LITERAL.match(args[0]) else None)
    return out


def positional(args, value_opts=()):
    """The words of <args> that are no option and no value of one of <value_opts>."""
    pos, i = [], 0
    while i < len(args):
        a = args[i]
        if a == "--":
            pos.extend(args[i + 1:])
            break
        if a.startswith("-") and a != "-":
            i += 2 if a in value_opts else 1
            continue
        pos.append(a)
        i += 1
    return pos


def option_values(args, names):
    """The values of the options <names> in <args>: `--name v`, `--name=v`, `-n v`, `-nv`."""
    out = []
    for k, a in enumerate(args):
        for name in names:
            if a == name and k + 1 < len(args):
                out.append(args[k + 1])
            elif a.startswith(name + "=") or (len(name) == 2 and a.startswith(name) and len(a) > 2
                                              and not a.startswith("--")):
                out.append(a[len(name):].lstrip("="))
    return out


# --- hosts and the project's own repos ------------------------------------------------------------

def host_of(url):
    try:
        return (urlsplit(url if "://" in url else "http://" + url).hostname or "").rstrip(".").lower()
    except ValueError:
        return ""


def private_host(host):
    """localhost, a private / loopback / link-local IP literal, or a name under a local-only TLD."""
    h = (host or "").strip("[]")
    if not h or dynamic(h):
        return False
    try:
        a = ipaddress.ip_address(h)
        return a.is_private or a.is_loopback or a.is_link_local
    except ValueError:
        return h.split(".")[-1] in LOCAL_TLDS


def _json(path):
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}
