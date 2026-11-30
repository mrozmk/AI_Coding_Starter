"""Logic of guard-destructive-sql.sh: classify the SQL a Bash command would run.

Verdicts: DROP/TRUNCATE of a table, database or schema -> deny (never by an agent); any other write
(DELETE, UPDATE, INSERT, MERGE, ALTER, CREATE, EXEC, GRANT, SELECT INTO, DROP of smaller objects) -> ask.
Covered inputs: sqlcmd -Q/-q/--query, -i/--input-file, `< file`, `cat file |`, here-docs, scripts run by
bash/sh/zsh/source/./x.sh, and the same forms nested in bash -c / tmux new-session / tmux send-keys
/ `$(…)` / backticks. A sqlcmd long option this file does not parse -> ask. A direct `sqlcmd` call
with only --version / --help / -? (and /dev/null or 2>&1 redirects) runs no query: its options are
not parsed (the command's heredocs are still scanned).
`bash|sh|zsh -n <script>` (only n/v/x option clusters, then only /dev/null or 2>&1 redirects; with
-v, which echoes the script, only /dev/null redirects anywhere in the command) does not run the
script, so it is not scanned.
A command that mentions sqlcmd or a .sql file but cannot be parsed -> ask (fail-closed). A script
that cannot be parsed is retried once with the quotes of its documentation heredocs blanked, then
classified line by line: a line that mentions sqlcmd/.sql asks when it sits in a heredoc body, does
not parse alone, is joined inside a word, pipes or feeds text into a shell or is read at the depth
limit; a line asks when it runs sqlcmd (not info-only) or passes `sqlcmd` to a verb that may run it
(a variable holding it, a lookup whose output is substituted); any mention asks when a line
declares two heredocs or an opener has no closing line; a line naming a script that does not parse
asks; a script name that cannot be found is skipped. After an unparsable script the
scan continues from the start dir with every dir a read `cd` may have left it in as a candidate,
scanning all of them; an unreadable `cd` asks. A candidate file that exists but cannot be read asks.
A command or script the two `#` readings may cut differently (an escaped blank or separator before
`#`) is also read with the pre-#230 comment rule, and the stronger of the two verdicts stands.
"""
import contextlib
import json
import os
import re
import shlex
import sys

RUNNERS = {"bash", "sh", "zsh", "source", "."}
SEPARATORS = set(";&|()!\n")
# ---- the one wrapper table both guards share (this file and guard_team_egress_read.py) ----------
# A wrapper runs the command that follows its own options (and, for some, one positional word).
WRAPPERS = {"sudo", "time", "env", "nohup", "command", "exec", "xargs", "nice", "timeout",
            "stdbuf", "flock", "watch", "chrt", "ionice", "caffeinate"}
# commands() splits on `;`/newline, so `do curl …` / `then curl …` start a command with a keyword.
KEYWORDS = {"{", "(", "!", "if", "then", "else", "elif", "do", "while", "until"}
# Wrapper options whose value is a separate word: `env -u NAME curl` must not read NAME as the verb.
# `env -S <string>` is not here: its value IS the command, split and classified like `sh -c`.
OPTION_VALUES = {
    "env": {"-u", "-C"}, "nice": {"-n"}, "timeout": {"-s", "-k"},
    "sudo": {"-u", "-g", "-h", "-p", "-C", "-D", "-r", "-t", "-U"},
    "xargs": {"-n", "-P", "-I", "-L", "-s", "-d", "-E", "-a"},
    "stdbuf": {"-i", "-o", "-e"}, "flock": {"-w", "-E"}, "watch": {"-n", "-d"},
    "ionice": {"-c", "-n", "-p"}, "caffeinate": {"-t", "-w"},
}
# Wrappers with one positional word before the command: `flock <file> cmd`, `chrt <prio> cmd`.
POSITIONAL = {"flock", "chrt"}
FIND_EXEC = {"-exec", "-execdir", "-ok", "-okdir"}
SHELL_C = re.compile(r"^-[a-zA-Z]*c[a-zA-Z]*$")  # -c, -lc, -ec


def env_string(words):
    """(string, rest) when words[0] is env's -S in a getopt spelling (`-S s`, `-Ss`, a cluster
    `-iS s`, `--split-string[=]s`), else None. A cluster that reaches -u/-C first is their value."""
    w = words[0]
    if w == "--split-string" or w.startswith("--split-string="):
        return (w[len("--split-string="):], words[1:]) if "=" in w else (" ".join(words[1:2]), words[2:])
    for i, c in enumerate(w[1:] if w[:1] == "-" and w[:2] != "--" else "", 1):
        if c in "uC":
            return None
        if c == "S":
            return (w[i + 1:], words[1:]) if w[i + 1:] else (" ".join(words[1:2]), words[2:])
    return None


def strip_wrappers(words, strings=None):
    """The words from the command a wrapper chain runs: `sudo -u x timeout 5 env A=1 curl …` →
    `curl …`; `env -S "<string>"` and `flock <file> -c "<string>"` split their string; `find …
    -exec <cmd> …` yields <cmd>. ValueError when a string to split is unparsable. <strings>, when
    given, collects text to scan as commands of its own: the flock -c string, and for env -S in any
    spelling (env_string) its string, the words after it, and both joined (`env -iS 'bash -c' 'cmd'`)
    — env's `#` / `\\c` rules are not shlex's, and the other spellings are still skipped as options
    here."""
    while words:
        head = os.path.basename(words[0])
        if words[0] in KEYWORDS:
            words = words[1:]
            continue
        if head == "find":
            ix = next((i for i, w in enumerate(words) if w in FIND_EXEC), None)
            if ix is None:
                break
            words = [w for w in words[ix + 1:] if w not in (";", "+", "{}")]
            continue
        if head not in WRAPPERS and not re.match(r"^\w+=", words[0]):
            break
        takes_value = OPTION_VALUES.get(head, set())
        words = words[1:]
        split = False
        while words and (words[0].startswith("-") or re.match(r"^\w+=", words[0])):
            found = env_string(words) if head == "env" else None
            if found and strings is not None:
                rest = shlex.join(found[1])
                strings += [found[0], rest, found[0] + " " + rest]
            if found and words[0].startswith("-S"):
                words, split = shlex.split(found[0]) + found[1], True
                break
            words = words[2:] if words[0] in takes_value else words[1:]
        if split:
            continue
        if head in POSITIONAL and words:
            words = words[1:]
        if head == "flock" and len(words) > 1 and words[0] in ("-c", "--command"):
            if strings is not None:
                strings.append(words[1])
            words = shlex.split(words[1]) + words[2:]
        if head == "timeout" and words and re.match(r"^\d", words[0]):
            words = words[1:]
    return words
OBJ = r"[\w\[#@]"

DENY = re.compile(r"\b(drop|truncate)\s+(table|database|schema)\b", re.I)
ASK = re.compile(
    r"\bdelete\s+(top\s*\(\s*\d+\s*\)\s+)?(from\s+)?" + OBJ
    + r"|\bupdate\s+(top\s*\(\s*\d+\s*\)\s+)?" + OBJ
    + r"|\binsert\s+(into\s+)?" + OBJ
    + r"|\bmerge\s+(into\s+)?" + OBJ
    + r"|\b(alter|create)\s+(table|database|schema|index|view|proc|procedure|function|trigger|type"
    r"|synonym|user|login|role|sequence|column)\b"
    + r"|\bcreate\s+(unique\s+)?((?:nonclustered|clustered)\s+)?index\b"
    + r"|\bdrop\s+(index|view|proc|procedure|function|trigger|type|synonym|user|login|role|sequence"
    r"|column|constraint)\b"
    + r"|\bexec(ute)?\s+" + OBJ
    + r"|\b(grant|revoke|deny)\s+\w"
    + r"|\bselect\b[^;]*?\binto\s+" + OBJ,
    re.I | re.S)
# Shell text outside a sqlcmd call: only the unmistakable forms, same-line whitespace, so test
# fixtures that merely contain the word ("role assignment delete\n...") stay quiet.
SHELL_DENY = re.compile(r"\b(drop|truncate)[ \t]+(table|database|schema)\b", re.I)
SHELL_ASK = re.compile(r"\bdelete[ \t]+(top\s*\(\s*\d+\s*\)[ \t]+)?from[ \t]+" + OBJ, re.I)

# String literals and quoted identifiers ([..], "..") are kept so a `--` or `/*` inside them does
# not hide the rest of the line.
SQL_PARTS = re.compile(r"'(?:[^']|'')*'|\[(?:[^\]]|\]\])*\]|\"(?:[^\"]|\"\")*\"|/\*.*?\*/|--[^\n]*",
                       re.S)
MENTIONS_SQL = re.compile(r"sqlcmd|\.sql\b", re.I)
SUBST = re.compile(r"\$\(|`|\)")
DOC_HEREDOC = re.compile(r"<<-?[ \t]*(['\"])(\w+)\1")
SCRIPT_REF = re.compile(r"\.(sh|sql)\b")
CD_WORD = re.compile(r"(^|[\s;&|(])cd\s")
COMMENT_LINE = re.compile(r"\s*(#|//)")
HEREDOC = re.compile(r"<<-?\s*['\"]?(\w+)['\"]?[^\n]*\n(.*?)^\s*\1\s*$", re.S | re.M)
# Bash's own delimiter rules, for dropping heredoc data: any word, `\`- or quote-quoted, closed by
# a line that is exactly the word (leading tabs allowed only for `<<-`).
DATA_HEREDOC = re.compile(r"<<(-)?[ \t]*\\?(['\"]?)([^\s'\"\\;&|()<>]+)\2[^\n]*\n(.*?)^(?(1)\t*)\3$",
                          re.S | re.M)
HEREDOC_OP = re.compile(r"(?<!<)<<(?!<)-?")  # a `<<<` here-string is no opener
# Verbs that never execute a word they are handed: `sqlcmd` passed to one is data, so unparsable()
# does not ask on it — outside a substitution, whose output can become a verb. No `rg`: its --pre
# runs a program.
NON_EXEC = {"echo", "printf", "cat", "tee", "chmod", "chown", "ln", "cp", "mv", "rm", "mkdir",
            "touch", "test", "[", "[[", "grep", "egrep", "fgrep", "type", "which", "hash", "export",
            "local", "declare", "readonly", "unset", ":", "true", "false"}
LOOKUP_VERBS = {"which", "type", "hash"}  # data verbs that print a path to the name they get
PIPE_TO_SHELL = re.compile(r"\|\s*(?:\S*/)?(?:bash|sh|zsh|eval|source|xargs)\b")
# A shell or source fed a here-string or a process substitution runs that text.
TEXT_TO_SHELL = re.compile(r"(?:^|[\s;&|(])(?:\S*/)?(?:bash|sh|zsh|source|\.)(?:\s+-\S+)*"
                           r"\s+(?:<<<|<\s*<?\()")
RANK = {"deny": 2, "ask": 1}
MAX_CWDS = 8


def worth_scanning(text):
    """Substituted text that may run SQL: it names sqlcmd, a .sql or a .sh file."""
    return bool(MENTIONS_SQL.search(text) or SCRIPT_REF.search(text))


def starts_sqlcmd(word):
    """True when <word>, or its first shell word, is sqlcmd (`sqlcmd`, `$B/sqlcmd`, `sqlcmd -S h`,
    `/opt/my tools/sqlcmd`, a default `${S:-sqlcmd}`): a verb handed it, or a variable holding it,
    may run it."""
    return any(os.path.basename(re.sub(r"^\$\{\w+:?[-=]|\}$", "", w)) == "sqlcmd"
               for w in [word] + word.split(None, 1)[:1])


def shell_line_verdict(line):
    """deny | ask | None for one shell line read outside a parsed sqlcmd call: a non-comment line
    that names sqlcmd and carries an unmistakable statement."""
    if COMMENT_LINE.match(line) or "sqlcmd" not in line:
        return None
    if SHELL_DENY.search(line):
        return "deny"
    if SHELL_ASK.search(line):
        return "ask"
    return None


_BASE_READING = []
_SPLITS = [0]  # `#`s the pre-#230 rule would cut where the current one does not, at any depth


@contextlib.contextmanager
def base_comment_reading():
    """Inside it strip_shell_comments applies the pre-#230 rule (a `#` right after any blank or
    separator character, escaped or not, starts a comment). Text the two rules may cut differently
    is read this way too, so no verdict ends weaker than it was."""
    _BASE_READING.append(True)
    try:
        yield
    finally:
        _BASE_READING.pop()


def in_base_reading():
    return bool(_BASE_READING)


def comment_splits():
    """A mark for needs_base_reading(): how many `#`s the two rules have cut differently so far."""
    return _SPLITS[0]


def needs_base_reading(mark):
    """True when the text read since <mark> must also be read the pre-#230 way: the two rules cut
    some `#` of it differently (nested strings included — every parse strips its own text), and
    this is not that reading already. Parsing or not does not matter: an uncovered quote can pair
    with a later one and hide the commands between them while the text still parses."""
    return not in_base_reading() and _SPLITS[0] != mark


def stronger(a, b):
    """The (decision, reason) of a and b that weighs more: deny > ask > None."""
    return b if RANK.get(b[0], 0) > RANK.get(a[0], 0) else a


def logical_lines(text):
    """<text> split at its unquoted newlines, line continuations removed: a newline inside a quoted
    string belongs to the word, it does not start a command."""
    lines, cur, quote, i = [], [], None, 0
    while i < len(text):
        c = text[i]
        if c == "\\" and quote != "'" and i + 1 < len(text):
            if text[i + 1] != "\n":
                cur.append(text[i:i + 2])
            i += 2
            continue
        if quote:
            if c == quote:
                quote = None
        elif c in "'\"":
            quote = c
        elif c == "\n":
            lines.append("".join(cur))
            cur = []
            i += 1
            continue
        cur.append(c)
        i += 1
    lines.append("".join(cur))
    return lines


def strip_shell_comments(cmd):
    """Drops `# ...` outside quotes but keeps its newline, so the command separator survives.
    A comment starts only at the beginning of a word — an escaped blank before `#` does not end
    the word (inside base_comment_reading() the pre-#230 rule applies instead)."""
    base = in_base_reading()
    out, quote, i, word_start = [], None, 0, True
    while i < len(cmd):
        c = cmd[i]
        if quote:
            if c == "\\" and quote == '"' and i + 1 < len(cmd):
                out.append(cmd[i:i + 2])
                i += 2
                continue
            if c == quote:
                quote = None
        elif c in "'\"":
            quote = c
        elif c == "\\" and i + 1 < len(cmd):
            out.append(cmd[i:i + 2])
            # `\<newline>` is a line continuation, removed before word splitting.
            if cmd[i + 1] != "\n":
                word_start = False
            i += 2
            continue
        elif c == "#" and (i == 0 or cmd[i - 1] in " \t\n;&|()"):
            if base or word_start:
                while i < len(cmd) and cmd[i] != "\n":
                    i += 1
                continue
            _SPLITS[0] += 1  # the pre-#230 rule cuts here
        word_start = not quote and c in " \t\n;&|()"
        out.append(c)
        i += 1
    return "".join(out)


def _close_paren(text, j):
    """Index of the `)` closing a `$(` whose body starts at j, or -1. The body is a fresh quoting
    context: `"$(sqlcmd -Q "x")"` — the inner quotes do not close the outer string."""
    depth, n = 1, len(text)
    while j < n:
        c = text[j]
        if c == "\\":
            j += 2
            continue
        if c == "'":
            k = text.find("'", j + 1)
            if k < 0:
                return -1
            j = k + 1
            continue
        if c == '"':
            k = j + 1
            while k < n and text[k] != '"':
                if text[k] == "\\":
                    k += 2
                    continue
                if text.startswith("$(", k):
                    e = _close_paren(text, k + 2)
                    if e < 0:
                        return -1
                    k = e + 1
                    continue
                k += 1
            if k >= n:
                return -1
            j = k + 1
            continue
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return j
        j += 1
    return -1


def substitutions(text):
    """Bodies of the top-level `$(…)` in shell text, quoting-aware (outside single quotes, also
    inside double quotes). ValueError when one that mentions SQL never closes (caller: ask)."""
    out, i, n, dq = [], 0, len(text), False
    while i < n:
        c = text[i]
        if c == "\\":
            i += 2
            continue
        if c == "'" and not dq:
            k = text.find("'", i + 1)
            if k < 0:
                break
            i = k + 1
            continue
        if c == '"':
            dq = not dq
        elif text.startswith("$(", i) and not text.startswith("$((", i):
            end = _close_paren(text, i + 2)
            if end < 0:
                if MENTIONS_SQL.search(text[i:]):
                    raise ValueError("unterminated $( around sqlcmd/.sql")
                break
            out.append(text[i + 2:end])
            i = end + 1
            continue
        i += 1
    return out


def strip_sql_comments(text):
    return SQL_PARTS.sub(lambda m: m.group(0) if m.group(0)[0] in "'[\"" else " ", text)


def tokenize(cmd):
    lex = shlex.shlex(strip_shell_comments(cmd), posix=True, punctuation_chars=";&|()!<\n")
    lex.whitespace = " \t\r"
    lex.commenters = ""
    lex.whitespace_split = True
    return list(lex)


def command_spans(tokens):
    """(index of the group's first token, group) per simple command; a `<` yields the group so far
    and keeps it going from the same start."""
    cur, start = [], None
    for i, t in enumerate(tokens):
        if t and set(t) <= SEPARATORS | {"<"}:
            if cur:
                yield start, cur
            if t != "<":
                cur, start = [], None
            else:
                cur, start = cur + ["<"], i if start is None else start
        else:
            if start is None:
                start = i
            cur.append(t)
    if cur:
        yield start, cur


def commands(tokens):
    return (cur for _, cur in command_spans(tokens))


# A bash redirection word: optional fd (`2`, `{fd}`), the operator, then an attached target or none.
REDIR = re.compile(r"^(?:[0-9]+|\{\w+\})?(&>>?|<<<|<<-?|<>|<&|>&|>>|>\||<|>)")
FD_WORD = re.compile(r"^(?:[0-9]+|\{\w+\})$")


def redirection_led(raw, words):
    """True when a redirection stands before the verb of <raw> (<words> = its strip_wrappers result):
    as the first word, as an fd word before one (`3 <f`), or anywhere in a wrapper word stripped
    (`flock </dev/null /tmp/l curl`, `X=1> /dev/null curl`). Where its target ends cannot be told
    from the tokens."""
    n = len(raw) - len(words)
    prefix = raw[:n] if n >= 0 and raw[n:] == words else []
    return (any("<" in w or ">" in w for w in prefix) or bool(words and REDIR.match(words[0]))
            or len(words) > 1 and bool(FD_WORD.match(words[0])) and bool(REDIR.match(words[1])))


def split_spans(tokens):
    """The words from the target of an operator tokenize() cuts in two — `<<`, `<<<`, `<&`, and a
    `&`/`|` right after `>`/`<` (`2>&1`, `>|f`, `{fd}>&1`) — to the next separator: commands() splits
    there and reads that target as the verb (`2>&1 curl` → `1 curl`)."""
    spans = []
    for i, t in enumerate(tokens):
        if t in ("<<", "<<<", "<&") or (
                t in ("&", "|") and i and tokens[i - 1][-1:] in ("<", ">")):
            j = next((k for k in range(i + 1, len(tokens))
                      if tokens[k] and set(tokens[k]) <= SEPARATORS), len(tokens))
            spans.append(tokens[i + 1:j])
    return spans


def unredirected(tokens, fds=True):
    """The commands of <tokens> with every redirection dropped — an operator word with its attached
    target, a bare operator with the next word, the `&`/`|` target of `2>&1` / `>|f`, and a `<`
    glued to a separator (`true;</dev/null curl`) — so a wrapper keeps its own operands:
    `flock </dev/null f -c 'curl …'` → `flock f -c 'curl …'`. <fds>: a number before a redirection
    is its fd (`3 <f`), else a word of its own (`flock 9 </dev/null -c …`) — the spacing is lost."""
    cmds, cur, drop = [], [], ""
    for i, t in enumerate(tokens):
        if t and set(t) <= SEPARATORS | {"<"}:
            glued = re.fullmatch(r"([;&|()!\n]*)(<+&?)", t)
            target = t in ("&", "|") and i and tokens[i - 1][-1:] in ("<", ">")
            if cur and not target and (not glued or glued.group(1)):
                cmds.append(cur)
                cur = []
            drop = glued.group(2) if glued else "w" if target else ""
        elif drop:
            # A spaced `<>` / `<<-` reaches here cut in two (`<` `>`, `<<` `-`): the target is next.
            drop = "w" if (drop, t) in (("<", ">"), ("<<", "-")) else ""
        elif REDIR.match(t):
            drop = "" if t[REDIR.match(t).end():] else "w"
        elif not (fds and FD_WORD.match(t) and tokens[i + 1:i + 2]
                  and tokens[i + 1][:1] in ("<", ">")):
            cur.append(t)
    return cmds + [cur] * bool(cur)


INFO_ONLY = {"--version", "--help", "-?"}
# The redirects an info-only sqlcmd call may carry, as tokenize() cuts them.
INFO_REDIRECTS = (["2>", "&", "1"], [">/dev/null"], ["2>/dev/null"], [">", "/dev/null"],
                  ["2>", "/dev/null"])


def info_only_flags(tokens):
    """One bool per group of commands(tokens) — both read command_spans(), so they align: True when
    the group's whole simple-command span is `sqlcmd`, info options only, then only /dev/null or
    2>&1 redirects, up to a real separator — no word there can carry a query or a file."""
    return [_info_only_span(tokens, start) for start, _ in command_spans(tokens)]


def _info_only_span(tokens, i):
    if tokens[i] != "sqlcmd":
        return False
    i += 1
    n = i
    while i < len(tokens) and tokens[i] in INFO_ONLY:
        i += 1
    return i > n and _redirects_then_end(tokens, i)


def _redirects_then_end(tokens, i):
    """True when tokens[i:] holds only INFO_REDIRECTS forms up to the end or a real separator."""
    while True:
        form = next((f for f in INFO_REDIRECTS if tokens[i:i + len(f)] == f), None)
        if not form:
            break
        i += len(form)
    # A bare `&` (background, or the `&` of `&>f`) is not a separator this proof accepts.
    return i == len(tokens) or tokens[i] == "&&" or bool(tokens[i]) and set(tokens[i]) <= set(";|)\n")


def separators_real(tokens, cmd):
    """True when every separator character tokenize() made a token of stands unquoted in <cmd>:
    shlex turns a quoted `"|"` into the same token as a real pipe."""
    seps = set(";&|()\n")
    in_tokens = sum(c in seps for t in tokens if t and set(t) <= SEPARATORS | {"<"} for c in t)
    text, quote, i, bare = strip_shell_comments(cmd), None, 0, 0
    while i < len(text):
        c = text[i]
        if c == "\\" and quote != "'":
            i += 2
            continue
        if quote:
            if c == quote:
                quote = None
        elif c in "'\"":
            quote = c
        elif c in seps:
            bare += 1
        i += 1
    return in_tokens == bare


def syntax_check_flags(tokens):
    """One bool per group of commands(tokens), aligned like info_only_flags(): True for
    `bash|sh|zsh -n <script>` in a proven form — the bare shell as the first word, only `-` clusters
    of n/v/x (one with n), one script word, then only the INFO_REDIRECTS forms up to a real
    separator. Any other redirect could hide a later option (`-i`, `-o exec`, `+n` re-enable
    execution)."""
    return [_syntax_check_span(tokens, start) for start, _ in command_spans(tokens)]


def _syntax_check_span(tokens, i):
    if tokens[i] not in ("bash", "sh", "zsh"):
        return False
    i += 1
    n = i
    while i < len(tokens) and re.fullmatch(r"-[nvx]+", tokens[i]):
        i += 1
    if not any("n" in w for w in tokens[n:i]) or i == len(tokens):
        return False
    # `-v` echoes the script to stderr: any redirect but /dev/null (a merge, a file, a process
    # substitution) or a `|&` anywhere in the command can hand its text to a shell.
    if any("v" in w for w in tokens[n:i]) and not _only_devnull_redirects(tokens):
        return False
    script = tokens[i]
    return (not script.startswith(("-", "+")) and not re.search(r"[<>]", script)
            and not (script and set(script) <= SEPARATORS | {"<"})
            and _redirects_then_end(tokens, i + 1))


def _only_devnull_redirects(tokens):
    for j, t in enumerate(tokens):
        if t == "|&" or t == "|" and tokens[j + 1:j + 2] == ["&"]:
            return False
        if (">" in t and t not in (">/dev/null", "2>/dev/null")
                and not (t in (">", "2>") and tokens[j + 1:j + 2] == ["/dev/null"])):
            return False
    return True


def heredocs(cmd):
    """Bodies of `<<EOF ... EOF` / `<<'EOF'` / `<<-EOF` in the raw command text."""
    return [m.group(2) for m in HEREDOC.finditer(cmd)]


def heredoc_bodies_removed(cmd):
    """<cmd> with the bodies of its heredocs dropped and their delimiter lines kept: data, not
    commands, for a line-by-line read."""
    return DATA_HEREDOC.sub(lambda m: m.group(0)[:m.start(4) - m.start()]
                            + m.group(0)[m.end(4) - m.start():], cmd)


def data_only_opener(joined, body):
    """True when the line opening heredoc <body> (a DATA_HEREDOC match in <joined>) is one simple
    command that only stores the body: a bare `cat`/`tee` with file or `>`/`>>` file words, a quoted
    delimiter, nothing after it, and no pipe, list, substitution, process substitution or `#` (a
    comment can hide the `<<`, leaving the body lines to run); no quote or backslash before the
    `<<` either (`cat \<<'EOF'` is an input redirection, not a heredoc)."""
    ls = joined.rfind("\n", 0, body.start()) + 1
    le = joined.find("\n", body.start())
    line = joined[ls:le if le >= 0 else len(joined)]
    m = DOC_HEREDOC.match(line, body.start() - ls)
    if (not m or line[m.end():].strip() or re.search(r"[|;&`#]|\$\(|[<>]\(", line)
            or re.search(r"['\"\\]", line[:body.start() - ls])):
        return False
    words = line[:m.start()].split()
    return bool(words) and words[0] in ("cat", "tee") and "<" not in line[:m.start()]


def doc_heredocs_removed(text):
    """Blanks the quotes in the bodies of documentation heredocs: a quoted delimiter (the body is
    never expanded), a bare `cat` before `<<` with nothing after the delimiter, and no SQL mention
    in that line or the body. An apostrophe in such a body breaks shlex. The lines stay, so a body
    that runs after all (`<(cat <<'X'`) is still scanned; every other heredoc is left as is."""
    lines, out, i = text.split("\n"), [], 0
    while i < len(lines):
        line = lines[i]
        out.append(line)
        i += 1
        m = DOC_HEREDOC.search(line)
        if (not m or line[m.end():].strip()
                or re.split(r"[;&|(]", line[:m.start()])[-1].split() != ["cat"]):
            continue
        end = next((j for j in range(i, len(lines)) if lines[j].strip() == m.group(2)), None)
        if end is None or any(MENTIONS_SQL.search(x) for x in lines[i - 1:end]):
            continue
        out.extend(re.sub(r"[\"'`]", " ", x) for x in lines[i:end])
        i = end
    return "\n".join(out)


class Scan:
    def __init__(self, cwd, project):
        self.cwd, self.project = cwd, project
        self.deny, self.ask = [], []
        # Other dirs an unparsable script may have left the shell in; `blind` names one whose cwd
        # effect is unknown.
        self.alt, self.blind = set(), ""
        # Evidence read only by unparsable(): sqlcmd calls that are not info-only, `sqlcmd` handed
        # as a word to a verb that may run it, and recursions skipped at the depth limit.
        self.sqlcmd_runs = self.sqlcmd_words = self.truncated = 0
        # Real paths of the script bodies being read right now (the union scan never re-enters one).
        self.reading = set()

    def state(self):
        return self.cwd, set(self.alt), self.blind

    def restore(self, state):
        self.cwd, alt, self.blind = state
        self.alt = set(alt)

    def paths(self, f):
        """Files `f` may name. With candidate dirs every hit is scanned, never only the first."""
        path = os.path.expanduser(f)
        if os.path.isabs(path):
            return [path] if os.path.exists(path) else []
        roots = [self.cwd, *sorted(self.alt), self.project]
        hits = [os.path.join(r, path) for r in roots if r and os.path.isfile(os.path.join(r, path))]
        return list(dict.fromkeys(hits)) if self.alt else hits[:1]

    def read_paths(self, f):
        """(path, body) of every file `f` may name."""
        if self.blind and not os.path.isabs(os.path.expanduser(f)):
            self.ask.append(f + " (cwd unknown after unparsable " + self.blind + ")")
        bodies = []
        for path in self.paths(f):
            try:
                with open(path, encoding="utf-8", errors="replace") as fh:
                    bodies.append((path, fh.read()))
            except OSError:
                # One readable namesake must not hide an unreadable one.
                self.ask.append(f + " (unreadable " + path + ")")
        return bodies

    def sql_file(self, f, where):
        bodies = self.read_paths(f)
        if not bodies:
            self.ask.append(where + " (unreadable " + f + ")")
        for _, body in bodies:
            self.sql(body, f)

    def sql(self, text, where):
        text = strip_sql_comments(text)
        if DENY.search(text):
            self.deny.append(where)
        elif ASK.search(text):
            self.ask.append(where)

    def shell_text(self, text, where, depth):
        """A script body: classify its sqlcmd calls fully; lines that both call sqlcmd and carry an
        unmistakable statement catch SQL assembled on the same line. Test fixtures under tests/ only
        get the first pass — they print SQL into files, they do not run it."""
        if depth < 3:
            start, mark = self.state(), comment_splits()
            if not self.parse_body(text, where, depth, start):
                self.unparsable(text, where, depth)
            if needs_base_reading(mark):
                self.base_reading(text, where, depth, start)
        if "/tests/" in where:
            return
        for line in text.splitlines():
            verdict = shell_line_verdict(line)
            if verdict == "deny":
                self.deny.append(where)
                return
            if verdict == "ask":
                self.ask.append(where)

    def parse_body(self, text, where, depth, start):
        """Reads <text> as commands, then with its doc heredocs' quotes blanked; False when neither
        parses (the state is back at <start>)."""
        for body in (text, doc_heredocs_removed(text)):
            try:
                self.command(body, where, depth + 1)
                return True
            except ValueError:
                # A pass that failed midway has already applied its `cd` lines.
                self.restore(start)
        return False

    def base_reading(self, text, where, depth, start):
        """Reads <text> again from <start> with the pre-#230 comment rule and keeps what that
        reading finds too (the stronger verdict wins); where it ends stays a candidate dir."""
        end, found = self.state(), (len(self.deny), len(self.ask))
        self.restore(start)
        with base_comment_reading():
            if not self.parse_body(text, where, depth, start):
                self.unparsable(text, where, depth)
        ends, blind = {self.cwd} | self.alt, self.blind or end[2]
        self.restore((end[0], end[1], blind))
        self.alt |= ends - {self.cwd}
        # A place both readings flagged is named once.
        self.deny[found[0]:] = [w for w in self.deny[found[0]:] if w not in self.deny[:found[0]]]
        self.ask[found[1]:] = [w for w in self.ask[found[1]:] if w not in self.ask[:found[1]]]

    def unparsable(self, text, where, depth):
        """A body shlex cannot read as a whole is classified line by line. A line that mentions
        sqlcmd/.sql asks when it sits in a heredoc body, is joined inside a word, does not parse
        alone, pipes into a shell, or is read at the depth limit; any line asks when its read runs sqlcmd (not
        info-only), hands `sqlcmd` to a verb that may run it, or hits the depth limit on
        SQL-looking text. Any mention asks when the heredocs cannot be paired. A line naming a
        script that does not parse asks; an unfound script name reads nothing. The caller always
        continues from the start dir, with every dir the lines may have reached as a candidate."""
        def ask():
            if where + " (unparsable)" not in self.ask:
                self.ask.append(where + " (unparsable)")

        start, joined = self.cwd, re.sub(r"\\\n", " ", text)
        chunks = re.sub(r"\\\n", "\x01", text).split("\n")
        bodies = list(DATA_HEREDOC.finditer(joined))
        # DATA_HEREDOC finds only the first body of a line, and an opener with no closing line runs
        # to the end of the file: bodies cannot be told from commands then.
        untrusted = (any(len(HEREDOC_OP.findall(line)) > 1 for line in joined.split("\n"))
                     or {m.start() for m in HEREDOC_OP.finditer(joined)}
                     != {m.start() for m in bodies})
        if untrusted and MENTIONS_SQL.search(text):
            ask()
        try:
            off = 0
            for i, chunk in enumerate(chunks):
                line, here = chunk.replace("\x01", " "), off
                off += len(line) + 1
                mention = MENTIONS_SQL.search(line) or MENTIONS_SQL.search(chunk.replace("\x01", ""))
                body = next((m for m in bodies if m.start(4) <= here < m.end(4)), None)
                # `echo "sqlcmd …" | bash`: the piped text runs where no word names a verb. A
                # comment pipes nothing; a trailing `|` pipes into the next line.
                code = strip_shell_comments(line)
                if code.rstrip().endswith("|") and i + 1 < len(chunks):
                    code += " " + chunks[i + 1].replace("\x01", " ")
                if mention and (body or re.search(r"\S\x01", chunk) or depth + 1 >= 3
                                or PIPE_TO_SHELL.search(code) or TEXT_TO_SHELL.search(code)):
                    ask()
                data = body is not None and data_only_opener(joined, body)
                runs, words, cut = self.sqlcmd_runs, self.sqlcmd_words, self.truncated
                found, before = (len(self.deny), len(self.ask)), {self.cwd} | self.alt
                try:
                    self.command(line, where, depth + 1)
                except ValueError:
                    if SCRIPT_REF.search(line):
                        ask()
                        return
                    if CD_WORD.search(line):
                        self.blind = self.blind or where
                    if mention:
                        ask()
                else:
                    if not data and (self.sqlcmd_runs > runs or self.sqlcmd_words > words
                                     or self.truncated > cut):
                        ask()
                if data:
                    # A documentation body is never run: a sqlcmd DROP quoted there is no deny.
                    del self.deny[found[0]:], self.ask[found[1]:]
                self.widen(before, where)
            # Line reading can apply a heredoc's literal `cd` or skip `then bash x.sh`, so every
            # named script is also scanned from the starting directory (fail-closed union).
            self.rebase(start)
            for f in dict.fromkeys(re.findall(r"[\w./~-]+\.sh\b", joined)):
                hits = [os.path.realpath(p) for p in self.paths(f)]
                if hits and set(hits) <= self.reading:
                    continue
                before = {self.cwd} | self.alt
                self.script(f, depth + 1)
                self.widen(before, where)
        finally:
            self.rebase(start)

    def widen(self, before, where):
        """A line read on its own may be a heredoc's literal text, so a `cd` it applied may never
        run — the dirs before it stay candidates."""
        if ({self.cwd} | self.alt) != before:
            self.alt |= before
            self.alt.discard(self.cwd)
        if len(self.alt) > MAX_CWDS:
            self.blind = self.blind or where
            self.alt = set(sorted(self.alt)[:MAX_CWDS])

    def rebase(self, start):
        """The caller continues from the start dir; where the fallback ended stays a candidate."""
        if self.cwd != start:
            self.alt.add(self.cwd)
            self.cwd = start
        self.alt.discard(start)

    def sqlcmd(self, words, where, cmd):
        i = 1
        while i < len(words):
            w = words[i]
            if w in ("-Q", "-q", "--query") and i + 1 < len(words):
                self.sql(words[i + 1], where + " -Q")
                i += 1
            elif w.startswith("--query="):
                self.sql(w[len("--query="):], where + " -Q")
            elif w.startswith("--input-file="):
                self.sql_file(w[len("--input-file="):], where)
            elif w in ("-i", "--input-file", "<") and i + 1 < len(words):
                self.sql_file(words[i + 1], where)
                i += 1
            elif w.startswith(("-Q", "-q")) and len(w) > 2:
                self.sql(w[2:], where + " -Q")
            elif w.startswith("-i") and len(w) > 2:
                self.sql_file(w[2:], where)
            elif w.startswith("--"):
                # A long option this parser does not know may carry the statement: ask, never allow.
                self.ask.append(where + " (unparsed option " + w.split("=", 1)[0] + ")")
            i += 1
        for body in heredocs(cmd):
            self.sql(body, where + " <<heredoc")

    def descend(self, text, where, depth):
        """Scans <text> one level down, or records that the depth limit skipped SQL-looking text."""
        if depth < 3:
            self.command(text, where, depth + 1)
        else:
            self.truncated += worth_scanning(text)

    def command(self, cmd, where, depth, substituted=False):
        """<substituted>: <cmd> is the text of a `$(…)` or backticks, whose output may become a verb."""
        if depth < 3:
            # Before tokenizing: shlex reads `"$(sqlcmd -Q "x")"` as two strings and splits x.
            for body in substitutions(strip_shell_comments(cmd)):
                if worth_scanning(body):
                    self.command(body, where + " subst", depth + 1, True)
        else:
            try:
                self.truncated += any(worth_scanning(b) for b in substitutions(strip_shell_comments(cmd)))
            except ValueError:
                self.truncated += 1
        tokens = tokenize(cmd)
        real = separators_real(tokens, cmd)
        piped_file = None
        for raw, info_only, syntax_only in zip(commands(tokens), info_only_flags(tokens),
                                               syntax_check_flags(tokens)):
            words = strip_wrappers(raw)
            if depth < 3:
                # `$(…)`/backticks inside a quoted word or glued to it: scan the substituted text.
                for k, w in enumerate(raw):
                    # `$(…)` is read from the raw text above; backticks only here.
                    if "`" in w and worth_scanning(w):
                        self.command(SUBST.sub(" ; ", w), where + " subst", depth + 1, True)
                    if "`" in w:
                        # An unquoted backtick spans words: `echo `sqlcmd -Q "…"`` runs the tail.
                        tail = shlex.join([w.split("`", 1)[1]] + raw[k + 1:])
                        if worth_scanning(tail):
                            self.command(tail, where + " subst", depth + 1, True)
            else:
                self.truncated += any("`" in w and worth_scanning(w) for w in raw)
            # `S=sqlcmd` or `S="sqlcmd -S h"`, then `$S -Q …`: the variable runs it where the scanner
            # cannot follow.
            self.sqlcmd_words += sum(starts_sqlcmd(m.group(1))
                                     for m in (re.match(r"^\w+=(.*)$", w, re.S) for w in raw) if m)
            if not words:
                continue
            verb = os.path.basename(words[0].lstrip("`"))
            # A literal `command -v sqlcmd` only looks it up — unless its output is substituted.
            # `if command -v sqlcmd …`: the lookup may follow keywords.
            k = next((j for j, w in enumerate(raw) if w not in KEYWORDS), len(raw))
            lookup = (raw[k:k + 1] == ["command"] and raw[k + 1:k + 2] in (["-v"], ["-V"])
                      and not substituted)
            # A data verb's word is data, except a lookup's whose output a substitution may run.
            data = words[0] in NON_EXEC and not (substituted and words[0] in LOOKUP_VERBS)
            # `"${S:-sqlcmd}" -Q …` runs it as the verb itself.
            if verb != "sqlcmd" and (starts_sqlcmd(words[0]) or not data and not lookup
                                     and any(starts_sqlcmd(w) for w in words[1:])):
                self.sqlcmd_words += 1
            if verb == "cd" and len(words) > 1:
                d = os.path.expanduser(words[1])
                self.cwd = os.path.join(self.cwd, d)
                self.alt = {os.path.join(c, d) for c in self.alt} - {self.cwd}
            elif verb == "sqlcmd" and lookup:
                pass
            elif verb == "sqlcmd":
                if piped_file:
                    words = words + ["<", piped_file]
                # An info-only call runs no query: its options are not parsed and it is no run.
                quiet = real and info_only and "<" not in words
                self.sqlcmd(words[:1] if quiet else words, where + " sqlcmd", cmd)
                self.sqlcmd_runs += not quiet
            elif verb == "cat" and len(words) > 1 and words[1].endswith(".sql"):
                piped_file = words[1]
                continue
            elif words[0].endswith(".sh") and "/" in words[0]:
                self.script(words[0], depth)
            elif verb in RUNNERS:
                nested = [w for w in words[1:] if w.endswith((".sh", ".sql"))][:1]
                # A syntax check reads its script and runs nothing of it.
                if not (real and syntax_only and raw[0] == verb):
                    for f in nested:
                        self.script(f, depth)
                flag = next((i for i, w in enumerate(words[1:-1], 1) if SHELL_C.match(w)), 0)
                if flag:
                    self.descend(words[flag + 1], where + " " + verb + " " + words[flag], depth)
            elif verb == "tmux":
                for w in words[1:]:
                    if MENTIONS_SQL.search(w):
                        self.descend(w, where + " tmux", depth)
            piped_file = None

    def script(self, f, depth):
        # Every namesake starts from the caller's dirs and any of their end dirs may be the real
        # one, so all stay candidates.
        start, ends = self.state(), set()
        for path, body in self.read_paths(f):
            self.restore((start[0], start[1], self.blind))
            real = os.path.realpath(path)
            outer = real in self.reading
            self.reading.add(real)
            try:
                if f.endswith(".sql"):
                    self.sql(body, f)
                else:
                    self.shell_text(body, f, depth)
            finally:
                if not outer:
                    self.reading.discard(real)
            ends |= {self.cwd} | self.alt
        if ends:
            self.alt = ends - {self.cwd}


def deny_verdict(where):
    """The deny tuple of classify(): the places that carry a DROP/TRUNCATE."""
    return "deny", ("DROP/TRUNCATE of a table, database or schema in: " + ", ".join(where)
                    + " — never run by an agent; hand the statement to the Operator.")


def ask_verdict(where):
    return "ask", ("SQL write in: " + ", ".join(where) + " — Operator must approve this run (ask).")


def unparsable_command(cmd, cwd, project):
    """A command shlex cannot read as a whole: bash still runs every line before the one it fails
    on, so an unparsable tail must not demote what a line runs. Each logical line (comments and
    heredoc bodies dropped — data, not commands; a newline inside quotes does not split) is scanned
    on its own; a line that does not parse by itself adds nothing here (the ask below covers it)."""
    lines = logical_lines(strip_shell_comments(heredoc_bodies_removed(cmd)))
    scan = Scan(cwd, project)
    for line in lines:
        try:
            scan.command(line, "command (unparsable)", 0)
        except ValueError:
            pass
    if scan.deny:
        return deny_verdict(scan.deny)
    if MENTIONS_SQL.search(cmd):
        return "ask", "Destructive-SQL guard could not parse a command that mentions sqlcmd/.sql"
    if scan.ask:
        return ask_verdict(scan.ask)
    return None, ""


def classify(cmd, cwd, project):
    """Returns (decision, reason) with decision in deny | ask | None."""
    scan, mark = Scan(cwd, project), comment_splits()
    try:
        scan.command(cmd, "command", 0)
        verdict = (deny_verdict(scan.deny) if scan.deny else ask_verdict(scan.ask) if scan.ask
                   else (None, ""))
    except ValueError:
        verdict = unparsable_command(cmd, cwd, project)
    if verdict[0] == "deny" or not needs_base_reading(mark):
        return verdict
    with base_comment_reading():
        return stronger(verdict, classify(cmd, cwd, project))


def main():
    try:
        payload = json.load(sys.stdin)
        cmd = (payload.get("tool_input") or {}).get("command") or ""
    except (ValueError, AttributeError):
        # Fail closed: rc 2 tells the hook wrapper the payload itself was unreadable.
        print("guard-destructive-sql: unreadable hook payload", file=sys.stderr)
        sys.exit(2)
    cwd = payload.get("cwd") or os.getcwd()
    project = os.environ.get("CLAUDE_PROJECT_DIR", "")
    decision, reason = classify(cmd, cwd, project)
    if decision:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": decision,
            "permissionDecisionReason": reason}}))


if __name__ == "__main__":
    main()
