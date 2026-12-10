"""May a human answer this permission request? (#517, team_prompt_check.py --delegable).

Imported by the checker, never run: every function takes the checker module `c` (its Refuse,
parsers and rule matchers), as team_prompt_authority does. Under the Operator's `delegate
everything` grant the Supervisor answers an operator-tier ask as their delegate only when a human
may approve it at all: its tier is lead (a lead-tier ask the lead escalated human-only), or
operator with a cause on the allow-list below — and no command of it carries a hard refusal, each
command checked in full (team_prompt_authority.human_causes stops at its first raise, which can
hide a later one). Any failure is a no.
Contract: .agents/reference/team-lead.md §7
"""
import json

import guard_destructive_sql
import team_prompt_authority

# Every cause string the checker produces, and its place:
#   allowed — "refuse (outside clone): <path> — Operator", "refuse (settings): <file> edit — Operator"
#     (the " — Operator" suffix), "settings edit: …", "merge: gh pr merge", "irreversible delete
#     outside the clone: …" / "… inside the git dir: …", "production ask: <rule>", "egress: <row>"
#     (an ask row of the egress guard, "egress: git remote add|set-url");
#   never — "egress: guard failed (…)", "refuse (egress denied): …", "refuse (egress): …",
#     "refuse (<deny|ask>): …" (the SQL guard), "refuse (<tier>-tier): … matches …" (a deny rule),
#     "refuse: rm -r of the clone root or its .git — never", "refuse: ANSI-C escapes …",
#     "refuse: command quoting cannot be parsed", "refuse: clone policy unreadable …",
#     "refuse: could not read the command behind the prompt …", and any cause not listed here.
CAUSE_ALLOW_PREFIX = ("settings edit: ", "merge: ", "irreversible delete ", "production ask: ", "egress: ")
CAUSE_SUFFIX_PREFIX = ("refuse (outside clone): ", "refuse (settings): ")
# The prefix of a confirmed hard refusal's reason (#578): mandate_ask_class reads it as class no-tool.
REFUSED = "refused: "


def cause_delegable(cause):
    """True when a human may approve a request whose operator-tier cause is <cause>."""
    cause = str(cause or "")
    if cause.startswith("egress: guard failed"):
        return False
    if cause.startswith(CAUSE_SUFFIX_PREFIX):
        return cause.endswith(" — Operator")
    return cause.startswith(CAUSE_ALLOW_PREFIX)


def hard_refusals(c, root, extra, tool, cmds, inp, cwd):
    """Every never-waived refusal of the request, each command checked in full: an unparseable
    command, the SQL guard, a deny rule match, an egress deny, a recursive rm of the clone root.
    An unreadable policy refuses nothing: it is an unknown, not a refusal of the request (#578)."""
    out = []
    try:
        tiered = c.rules(root, extra)
    except c.Refuse:
        return []
    bash = tool == "Bash"
    for cmd in cmds:
        try:
            c.canonical(cmd)
        except c.Refuse as e:
            out.append(str(e))
            continue
        plain = c.ansi_c_plain(cmd)
        decision, reason = guard_destructive_sql.classify(plain, cwd or root, root)
        if decision:
            out.append("refuse (%s): %s" % (decision, reason))
        first = next((f for f in c.matches(cmd, tiered, bash) if f[0] == "deny"), None)
        if first:
            out.append(str(c.tier_refusal(*first)))
        if bash:
            try:
                team_prompt_authority.delete_causes(c, root, cmd, cwd)
            except c.Refuse as e:
                out.append(str(e))
            kind, why = c.guard_team_egress.bash_effect(plain, root, cwd)
            if kind == "deny":
                out.append("refuse (egress denied): %s" % why)
    if tool == "WebFetch":
        kind, why = c.guard_team_egress.webfetch_effect((inp or {}).get("url"), root)
        if kind == "deny":
            out.append("refuse (egress denied): %s" % why)
    return out


def delegable(c, root, main, extra, path):
    """(True, "") when a human may approve the request filed in <path> ({tool_name, tool_input,
    cwd}); else (False, reason). A confirmed hard refusal reads `refused: <cause>` (#578: the one
    reason that names a missing tool, class no-tool); every other no keeps its plain reason."""
    try:
        parts = team_prompt_authority.input_tier_parts(c, root, main, extra, path)
        if parts is None:
            return False, "the request cannot be read"
        kind, why = parts[0], parts[1]
        if kind == "class":
            return False, "a class request (the hook answers it)"
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
        tool, inp = data.get("tool_name"), dict(data.get("tool_input") or {})
        cwd = data.get("cwd") if isinstance(data.get("cwd"), str) and data.get("cwd") else root
        cmd = inp.get("command") if isinstance(inp.get("command"), str) else ""
        hard = hard_refusals(c, root, extra, tool, [cmd] if tool == "Bash" else [], inp, cwd)
        if kind == "operator" and not cause_delegable(why):
            return False, REFUSED + str(why) if hard else str(why)
        if hard:
            return False, REFUSED + str(hard[0])
        try:
            c.rules(root, extra)
        except c.Refuse as e:  # an unreadable policy: no refusal, and never delegable (#578)
            return False, str(e)
        return True, ""
    except Exception as e:  # noqa: BLE001 — never delegable from a failure
        return False, "checker failed (%s)" % e.__class__.__name__


def cli(c, o):
    """The checker's --delegable-cause and --delegable modes: one line `delegable: yes` or
    `delegable: no — <reason>`, exit 0."""
    if o["delegable_cause"] is not None:
        ok, why = cause_delegable(o["delegable_cause"]), o["delegable_cause"]
    else:
        ok, why = delegable(c, o["root"], o["main"] or o["root"], o["extra"], o["input_json"])
    print("delegable: yes" if ok else "delegable: no — %s" % why)
    return 0
