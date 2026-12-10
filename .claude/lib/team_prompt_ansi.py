"""ANSI-C $'…' words for the team prompt check (team_prompt_check.py): the four simple escapes
\\t, \\n, \\\\ and \\' are decoded into a plain single-quoted word, so the checks read what bash
runs; any other escape, or a $'…' where bash may read it otherwise, leaves the command as it is
and the check refuses it."""
import re

# The decoded escapes; None = the caller's newline. Any other one is refused.
ANSI_C_SIMPLE = {"t": "\t", "n": None, "\\": "\\", "'": "'"}
ANSI_C_INNER = re.compile(r"\$'[^']*\\")
CONTINUATION = re.compile(r"(\\\\)|\\\n")  # sub(r"\1"): an escaped backslash ends no line
NEWLINE_MARK = "\x00"  # a decoded newline in lex_text(); canonical() maps it back in each word


def ansi_c_plain(cmd, newline="\n"):
    """`cmd` with every top-level $'…' rewritten as a plain single-quoted word of its decoded body
    (`\\n` → `newline`) and its line continuations removed where bash removes them — the text
    canonical() lexes —, or `cmd` unchanged when no body holds a backslash, a body holds an escape
    beyond ANSI_C_SIMPLE, is unclosed or decodes into a backslash $'…' (a nested string), or a
    backslash $'…' may sit where bash reads it otherwise (inside "…", backticks or a comment, a
    here-document, a command substitution inside "…")."""
    if newline != "\n" and newline in cmd:
        return cmd
    out, i, n, dq, escaped, ws = [], 0, len(cmd), False, False, True
    while i < n:
        # ws: at a word start, as strip_shell_comments reads it (`\ #` and `a\;#` are no comment).
        ch, at_ws, ws = cmd[i], ws, False
        if ch == "`" or (dq and cmd.startswith("$(", i)):
            return cmd
        if ch == "\\":
            if cmd[i + 1:i + 2] == "\n":
                ws = at_ws  # a line continuation: removed, the word start stays
            else:
                out.append(cmd[i:i + 2])
            i += 2
        elif dq:
            if ANSI_C_INNER.match(cmd, i):
                return cmd
            dq = ch != '"'
            out.append(ch)
            i += 1
        elif ch == "'":
            j = cmd.find("'", i + 1)
            if j < 0:
                return cmd
            out.append(cmd[i:j + 1])
            i = j + 1
        elif ch == "#" and at_ws:
            j = cmd.find("\n", i)
            j = n if j < 0 else j
            if ANSI_C_INNER.search(cmd, i, j):  # fail closed: a raw lexer may read it as code
                return cmd
            out.append(cmd[i:j])
            i = j
        elif cmd.startswith("<<", i):
            return cmd
        elif cmd.startswith("$$", i):
            out.append("$$")
            i += 2
        elif cmd.startswith("$'", i):
            body, j = [], i + 2
            while j < n and cmd[j] != "'":
                if cmd[j] == "\\":
                    esc = cmd[j + 1:j + 2]
                    if esc not in ANSI_C_SIMPLE:
                        return cmd
                    body.append(ANSI_C_SIMPLE[esc] or newline)
                    escaped, j = True, j + 2
                else:
                    body.append(cmd[j])
                    j += 1
            decoded = "".join(body)
            if j >= n or ANSI_C_INNER.search(decoded):  # a nested $'…' (bash -c, eval, flock -c)
                return cmd
            # Always quoted: a bare decoded word would join its neighbours (`$v$'s'` → `$vs`).
            out.append("'" + decoded.replace("'", "'\"'\"'") + "'")
            i = j + 1
        elif cmd.startswith('$"', i):
            dq = True
            out.append('"')
            i += 2
        else:
            dq = ch == '"'
            ws = ch in " \t\n;&|()"
            out.append(ch)
            i += 1
    return "".join(out) if escaped else cmd


def lex_text(cmd, decode=True):
    """canonical()'s text before lexing: the decoded one (a decoded newline as NUL, so the ` ; `
    split of real newlines leaves it inside its word), else the raw one without its line
    continuations and with the `$` of $'…' and $"…" dropped; None when an ANSI-C escape cannot be
    checked."""
    plain = ansi_c_plain(cmd, NEWLINE_MARK) if decode else cmd
    if plain != cmd:
        return plain
    text = CONTINUATION.sub(r"\1", cmd)
    if ANSI_C_INNER.search(text):
        return None
    return re.sub(r"\$(?=['\"])", "", text)
