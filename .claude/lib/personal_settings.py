"""A developer's trust level and local settings (#639) — the ONLY reader and writer of
.claude/personal.local.json ({"level": 0-4}, per clone, git-ignored). team_merge_policy.py imports it:
a level of 3 or lower makes every ready team merge on this machine stop on the merge-policy card.

Usage: python3 -I .claude/lib/personal_settings.py show [--root D]
       python3 -I .claude/lib/personal_settings.py set --level 0|1|2|3|4|default [--root D]
       python3 -I .claude/lib/personal_settings.py alerts [--ring <csv>|none] [--wait <minutes>] [--root D]
       python3 -I .claude/lib/personal_settings.py machine --text-file F [--root D]
  show     the effective level, its source, the repo's level and minimum, how team merges ask and the
           solo path, as key=value lines, then one `note: …` line per drift
  set      writes the level file and pr_open / solo_merge of .claude/pr.local.json, checks the result
           with pr-delivery.sh and the team layer, and restores everything when a check fails;
           `default` removes them again
  alerts   alerts.ring and alerts.supervisor_wait_min of ~/.agent-comms/notify.json, nothing else
  machine  the body of `## This machine` in .agents/memory/user-profile.md

The main checkout's file counts: a linked worktree reads its primary worktree, a team clone the main
checkout its runner recorded. The writers refuse in a role session, a team or worker clone and a
linked worktree. The solo keys are resolved by pr-delivery.sh alone.
Exit: 0 ok · 2 refused or usage — `error: <what> — repair: <how>` on stderr, nothing on stdout.
"""
import json
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
LEVEL_REL = ".claude/personal.local.json"
PR_REL = ".claude/pr.local.json"
PROFILE_REL = ".claude/project-profile.json"
USER_REL = ".agents/memory/user-profile.md"
MACHINE = "## This machine"
RING = ("Supervisor", "Advisor", "TeamLead", "stage")
GIT_LOCATION = ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
                "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE", "GIT_PREFIX")
SOLO = {0: ("prepare", False, False), 1: ("open", True, False), 2: ("open-merge", True, True),
        3: ("open-merge", True, True), 4: ("open-merge", True, True)}
USAGE = ("personal_settings.py show | set --level 0|1|2|3|4|default | alerts [--ring <csv>|none] [--wait <n>] | "
         "machine --text-file <file>, each with an optional --root <dir>")


class Refused(Exception):
    def __init__(self, what, repair):
        super().__init__("%s — repair: %s" % (" ".join(what.split()), " ".join(repair.split())))


# ---- git and the checkouts ------------------------------------------------------------------------

def clean_env():
    return {k: v for k, v in os.environ.items() if k not in GIT_LOCATION}


def git(d, *args):
    """→ (exit code, stripped stdout) of git in <d>, never redirected by an inherited GIT_DIR."""
    r = subprocess.run(["git", "-C", d, *args], capture_output=True, text=True, env=clean_env())
    return r.returncode, r.stdout.strip()


def toplevel(d):
    rc, out = git(d, "rev-parse", "--show-toplevel")
    return out if rc == 0 and out else None


def git_dirs(d):
    """→ (git dir, common dir), both canonical."""
    rc, out = git(d, "rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir")
    got = out.split("\n")
    if rc != 0 or len(got) != 2:
        raise Refused("the git directory of %s cannot be read" % d, "run it inside the repository")
    return os.path.realpath(got[0]), os.path.realpath(got[1])


def read_json(path):
    """→ the JSON object at path, {} when it is absent, unreadable or no object."""
    try:
        with open(path, encoding="utf-8") as fh:
            d = json.load(fh)
    except (OSError, ValueError):
        return {}
    return d if isinstance(d, dict) else {}


def main_root(root):
    """→ the main checkout whose personal file counts for <root>; Refused when it cannot be established."""
    top = toplevel(root)
    if not top:
        raise Refused("%s is not inside a git repository" % root, "run it inside the project")
    common = git_dirs(top)[1]
    main = os.path.dirname(common) if os.path.basename(common) == ".git" else top
    team_json = os.path.join(main, ".agents/team/team.json")
    if not os.path.lexists(team_json):
        return main
    lost = "the main checkout of the team clone %s cannot be established" % main
    repair = "run it from the main checkout, or relaunch the team so its runner records main_root"
    team = read_json(team_json).get("team")
    found = read_json(os.path.join(main, ".agents/team/teamlead.json")).get("main_root") or os.environ.get("HARNESS_MAIN")
    if not (isinstance(team, str) and re.fullmatch(r"[a-z0-9][a-z0-9-]*", team) and isinstance(found, str)
            and os.path.isdir(found) and not os.path.lexists(os.path.join(found, ".agents/team/team.json"))):
        raise Refused(lost, repair)
    if read_json(os.path.join(found, ".agents/team/anchors/%s.json" % team)).get("clone") != os.path.realpath(main):
        raise Refused(lost + " (no anchor of team %s in %s names it)" % (team, found), repair)
    return os.path.realpath(found)


# ---- local files, strictly ------------------------------------------------------------------------

def is_tracked(main, rel):
    return git(main, "ls-files", "--error-unmatch", "--", rel)[0] == 0


def is_ignored(main, rel):
    return git(main, "check-ignore", "-q", "--", rel)[0] == 0


def check_target(main, rel):
    """A per-clone file: under real directories, absent or a regular file, never tracked."""
    path, fix = os.path.join(main, rel), "fix or delete %s" % rel
    parent = os.path.dirname(rel)
    if os.path.realpath(os.path.join(main, parent)) != os.path.join(os.path.realpath(main), parent):
        raise Refused("%s is reached through a symbolic link, so %s is not used" % (parent, rel), fix + " inside a real directory")
    if os.path.islink(path):
        raise Refused("%s is a symbolic link" % rel, "replace it with a regular file, or delete it")
    if os.path.lexists(path) and not os.path.isfile(path):
        raise Refused("%s is not a regular file" % rel, fix)
    if is_tracked(main, rel):
        raise Refused("%s is tracked by git (it is per clone)" % rel, "git rm --cached %s, commit, keep the file local" % rel)


def one_object(raw, name, repair):
    """→ the one JSON object in <raw>; a repeated key is refused."""
    def pairs(items):
        seen = {}
        for k, v in items:
            if k in seen:
                raise Refused("%s repeats the key %s" % (name, k), repair)
            seen[k] = v
        return seen
    try:
        d = json.loads(raw.decode("utf-8"), object_pairs_hook=pairs)
    except (ValueError, RecursionError):
        d = None
    if not isinstance(d, dict):
        raise Refused("%s is not one JSON object" % name, repair)
    return d


def read_bytes(path, name):
    try:
        with open(path, "rb") as fh:
            return fh.read()
    except OSError as e:
        raise Refused("%s cannot be read (%s)" % (name, e.strerror), "fix its permissions")


def stored_level(main):
    """→ the level stored in <main>, None without a file (no git call then); Refused when it is malformed."""
    path = os.path.join(main, LEVEL_REL)
    if not os.path.lexists(path):
        return None
    repair = "choose a level with /setup:personal in the main checkout, or delete %s" % LEVEL_REL
    check_target(main, LEVEL_REL)
    if not is_ignored(main, LEVEL_REL):
        raise Refused("%s is not ignored by git" % LEVEL_REL, "add %s to .gitignore" % LEVEL_REL)
    d = one_object(read_bytes(path, LEVEL_REL), LEVEL_REL, repair)
    extra = [k for k in d if k != "level"]
    if extra:
        raise Refused("%s holds the unknown key %s (only level)" % (LEVEL_REL, extra[0]), repair)
    n = d.get("level")
    if isinstance(n, bool) or not isinstance(n, int) or not 0 <= n <= 4:
        raise Refused("%s: level must be a whole number from 0 to 4" % LEVEL_REL, repair)
    return n


def brake(root):
    """→ the stored level when it stops team merges (3 or lower), else None."""
    n = stored_level(main_root(root))
    return n if n is not None and n <= 3 else None


def write_atomic(path, data, mode=None):
    """Writes through a temporary file beside <path>; keeps an existing file's mode, else <mode> (0644)."""
    if os.path.exists(path):
        mode = os.stat(path).st_mode & 0o777
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".personal-", suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
        os.chmod(tmp, 0o644 if mode is None else mode)
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise


def dump(d):
    return (json.dumps(d, ensure_ascii=False) + "\n").encode("utf-8")


class Undo:
    """The previous bytes (or absence) of each file, put back when a later check fails."""

    def __init__(self, *paths):
        self.was = [(p, read_bytes(p, p) if os.path.exists(p) else None) for p in paths]

    def restore(self):
        for path, data in self.was:
            if data is not None:
                write_atomic(path, data)
            elif os.path.lexists(path):
                os.unlink(path)


# ---- the facts a level rests on -------------------------------------------------------------------

def delivery(root):
    """→ pr-delivery.sh's `show` lines as a dict; its refusal is ours. It gets the caller's real
    environment: with a GIT_DIR set it refuses, as it does for every other caller."""
    r = subprocess.run(["bash", os.path.join(HERE, "pr-delivery.sh"), "show", "--root", root], capture_output=True, text=True)
    if r.returncode != 0:
        msg = (r.stderr.strip().splitlines() or ["pr-delivery.sh failed"])[0]
        what, _, repair = msg[len("error: "):].partition(" — repair: ") if msg.startswith("error: ") else (msg, "", "")
        raise Refused(what, repair or "run bash .claude/lib/pr-delivery.sh show")
    return dict(line.split("=", 1) for line in r.stdout.splitlines() if "=" in line)


def repo_delivery(main):
    """The same resolver over a copy of the profile alone: the local file cannot take part."""
    with tempfile.TemporaryDirectory() as tmp:
        os.mkdir(os.path.join(tmp, ".claude"))
        src = os.path.join(main, PROFILE_REL)
        if os.path.exists(src):
            with open(os.path.join(tmp, PROFILE_REL), "wb") as fh:
                fh.write(read_bytes(src, PROFILE_REL))
        return delivery(tmp)


def dig(d, *keys):
    for k in keys:
        d = d.get(k) if isinstance(d, dict) else None
    return d


def trunk_value(main, key):
    """→ (value or None when absent, trunk label) at the verified trunk, read offline; Refused when unreadable."""
    r = subprocess.run([sys.executable, "-I", "-B", os.path.join(HERE, "trunk-trust", "trunk_trust.py"), "value", "--offline",
                        "--root", main, "--path", PROFILE_REL, "--key", key], capture_output=True, text=True, env=clean_env())
    got = r.stdout.splitlines()
    if r.returncode != 0 or len(got) != 2:
        what, _, repair = (r.stderr.strip().splitlines() or ["the trunk read failed"])[0].partition(" — repair: ")
        raise Refused(what, repair or "git fetch origin")
    return (None if got[0] == "absent" else json.loads(got[0])), got[1]


class Minimum:
    """The repo minimum: 3 when the trunk or the working tree asks for every team merge, else none."""

    def __init__(self, main):
        self.on, self.source, self.repair, self.absent, self.prompts, self.notes = False, "", "", False, False, []
        self.rule = False  # the minimum comes from the always-ask rule, not from team_merge
        path = os.path.join(main, PROFILE_REL)
        prof = one_object(read_bytes(path, PROFILE_REL), PROFILE_REL, "fix the file, or run /setup:start --rerun") \
            if os.path.exists(path) else {}
        places = []
        try:
            tm, label = trunk_value(main, "workflow.team_merge")
            places.append((tm, trunk_value(main, "teams.policy.merge")[0], "at " + label.split(" ")[0]))
        except Refused as e:
            self.notes.append("the trunk was not read, the working tree alone decides the repo minimum (%s)" % e)
        places.append((dig(prof, "workflow", "team_merge"), dig(prof, "teams", "policy", "merge"), "in the working tree"))
        for team_merge, merge, where in places:
            if dig(merge, "mode") == "enforce" and dig(merge, "rules", "always-ask") is True:
                self.ask("teams.policy.merge always-ask under enforce %s" % where,
                         "change the always-ask rule of teams.policy.merge on the trunk", rule=True)
            if team_merge not in ("auto", "policy"):
                self.prompts = True
                self.absent = self.absent or team_merge is None
                self.ask("workflow.team_merge %s %s" % ("not recorded" if team_merge is None else json.dumps(team_merge), where),
                         "/setup:start --rerun (who merges the team PRs)")

    def ask(self, source, repair, rule=False):
        if not self.on:
            self.on, self.source, self.repair, self.rule = True, source, repair, rule


OLD_LAYER = "brake not active — run /setup:teams"


def always_ask(main):
    """→ the installed team layer's own answer (yes — <source> | no | error — <reason>), "old" when it
    does not know the question, None without a team layer."""
    script = os.path.join(main, ".claude/lib/team-merge-policy.sh")
    if not os.path.isfile(script):
        return None
    r = subprocess.run(["bash", script, "--always-ask"], capture_output=True, text=True, cwd=main, env=clean_env(),
                       stdin=subprocess.DEVNULL)
    out = r.stdout.strip()
    return out if r.returncode == 0 and re.fullmatch(r"no|(yes|error) — .+", out) else "old"


def asks_line(answer, wanted, prompts):
    """<wanted>: a rule or a stored level asks for the card, so an old layer is a missing brake."""
    if answer is None:
        return "no team layer installed"
    if answer.startswith("error — "):
        return answer
    if answer == "old" and wanted:
        return OLD_LAYER
    how = (["card — " + answer[len("yes — "):]] if answer.startswith("yes — ") else []) + (["script prompts"] if prompts else [])
    return " and ".join(how) or "no"


def derived(path, asks):
    if path == "direct-push":
        return "3" if asks else "4"
    return {("prepare", True): "0", ("open", True): "1", ("open-merge", True): "3", ("open-merge", False): "4"}.get((path, asks), "custom")


def show(main):
    """→ the `show` lines of the main checkout."""
    stored, low = stored_level(main), Minimum(main)
    if stored == 4 and low.on:
        raise Refused("%s stores level 4, looser than the repo minimum 3 (%s)" % (LEVEL_REL, low.source),
                      "choose level 3 or lower with /setup:personal, or " + low.repair)
    solo, repo = delivery(main), repo_delivery(main)
    path, notes = solo["path"], list(low.notes)
    team, direct = path == "team", path == "direct-push"
    wanted = (stored is not None and stored <= 3) or low.rule
    asks = asks_line(always_ask(main), wanted, low.prompts)
    if stored is not None:
        level, source = str(stored), "personal"
        want = "direct-push" if direct else SOLO[stored][0]
        if not team and path != want:
            notes.append("the solo path is %s, level %d expects %s — choose the level again with /setup:personal" % (path, stored, want))
        if stored <= 3 and asks != "no team layer installed" and not asks.startswith("card — "):
            notes.append("level %d expects team merges to stop on the card, but: %s" % (stored, asks))
    else:
        level = "custom" if team else derived(path, low.on)
        keys = [] if team or direct else [solo["pr_open_source"], solo["solo_merge_source"]]
        source = "personal" if "local" in keys else \
            "repo default (not recorded)" if "default" in keys or low.absent else "repo default"
    if team:
        notes.append("the main checkout is on a team's branch (%s) — switch to the trunk to see the solo half" % solo["reason"])
    if direct:
        notes.append("the repo pushes straight to its branch (pr_required false) — pr_open and solo_merge have no effect")
    elif solo["pr_open"] == "true" and solo["pr_open_unasked"] == "true":
        notes.append("pr_open_unasked is on — a solo PR opens without the Create question once the trunk records it too")
    return ["level=" + level, "level_source=" + source, "repo_level=" + derived(repo["path"], low.on),
            "repo_minimum=" + ("3" if low.on else "none"), "repo_minimum_source=" + (low.source or "none"),
            "team_merge_asks=" + asks, "solo_path=" + path] \
        + ["%s=%s" % (k, solo[k]) for k in ("pr_open", "pr_open_source", "solo_merge", "solo_merge_source", "pr_open_unasked")] \
        + ["note: " + n for n in notes]


# ---- the writers ----------------------------------------------------------------------------------

def writable_root(root):
    """→ the main checkout to write in. The level is the brake on role sessions and clones, so none of
    them may write it: the caller's directory and --root are each checked on their own."""
    repair = "run it yourself in the main checkout"
    if os.environ.get("TEAM_SESSION_ROLE"):
        raise Refused("a role session (%s) does not change personal settings" % os.environ["TEAM_SESSION_ROLE"], repair)
    for d in (os.getcwd(), root):
        top = toplevel(d)
        if not top:
            continue
        own, common = git_dirs(top)
        what = "a linked worktree" if own != common else \
            "a team clone" if any(os.path.lexists(os.path.join(top, ".agents/team", f)) for f in ("team.json", "session.json")) else \
            "a worker clone" if os.path.lexists(os.path.join(own, "team-worker/provisioned.json")) else None
        if what:
            raise Refused("%s is %s, personal settings are not changed there" % (top, what), repair)
    top = toplevel(root)
    if not top:
        raise Refused("%s is not inside a git repository" % root, "run it in the project's main checkout")
    return top


def set_level(main, level):
    """<level>: 0-4, or None for `default`. Every check that can run before a write runs before it."""
    level_file, pr_file = os.path.join(main, LEVEL_REL), os.path.join(main, PR_REL)
    check_target(main, LEVEL_REL)
    check_target(main, PR_REL)
    if level == 4:
        low = Minimum(main)
        if low.on:
            raise Refused("level 4 is looser than the repo minimum 3 (%s)" % low.source, low.repair)
    exclude = git(main, "rev-parse", "--path-format=absolute", "--git-path", "info/exclude")[1]
    if not exclude:
        raise Refused("git names no info/exclude for %s" % main, "run it in the project's main checkout")
    undo = Undo(level_file, pr_file, exclude)
    try:
        ignore(main, exclude, [r for r in (LEVEL_REL, PR_REL) if level is not None or os.path.exists(os.path.join(main, r))])
        now = delivery(main)
        if now["context"] != "solo":
            raise Refused("the checkout answers as %s (%s), not as a solo session" % (now["context"], now["reason"]),
                          "switch the main checkout to the trunk and rerun")
        local = one_object(read_bytes(pr_file, PR_REL), PR_REL, "fix or delete " + PR_REL) if os.path.exists(pr_file) else {}
        if level is None:
            local = {k: v for k, v in local.items() if k not in ("pr_open", "solo_merge")}
        else:
            local.update(pr_open=SOLO[level][1], solo_merge=SOLO[level][2])
        if local:
            write_atomic(pr_file, dump(local))
        elif os.path.exists(pr_file):
            os.unlink(pr_file)
        if level is not None:
            got = delivery(main)
            want = "direct-push" if got["pr_required"] == "false" else SOLO[level][0]
            if got["path"] != want:
                raise Refused("pr-delivery.sh reports the path %s, level %d needs %s" % (got["path"], level, want),
                              "run bash .claude/lib/pr-delivery.sh show")
            write_atomic(level_file, dump({"level": level}))
            if level <= 3:
                check_brake(main)
        elif os.path.exists(level_file):
            os.unlink(level_file)
        return show(main)
    except BaseException:
        undo.restore()
        raise


def ignore(main, exclude, rels):
    """A line in the clone's info/exclude for each file git does not ignore; never the tracked .gitignore."""
    missing = [r for r in rels if not is_ignored(main, r)]
    if not missing:
        return
    os.makedirs(os.path.dirname(exclude), exist_ok=True)
    old = read_bytes(exclude, exclude) if os.path.exists(exclude) else b""
    write_atomic(exclude, old + (b"\n" if old and not old.endswith(b"\n") else b"") + "".join(r + "\n" for r in missing).encode())
    for r in missing:
        if not is_ignored(main, r):
            raise Refused("%s stays visible to git (a rule in .gitignore un-ignores it)" % r, "add %s to .gitignore" % r)


def check_brake(main):
    answer = always_ask(main)
    if answer == "old":
        raise Refused("the installed team layer cannot stop team merges on this level", "run /setup:teams first, then choose the level again")
    if answer is not None and not answer.startswith("yes — "):
        raise Refused("the team layer does not report the brake (%s)" % answer, "fix the named cause, then choose the level again")


def alerts(main, ring, wait):
    path, name = os.path.expanduser("~/.agent-comms/notify.json"), "~/.agent-comms/notify.json"
    repair = "fix or delete " + name
    if os.path.lexists(path) and (os.path.islink(path) or not os.path.isfile(path)):
        raise Refused("%s is not a regular file" % name, repair)
    conf = one_object(read_bytes(path, name), name, repair) if os.path.exists(path) else {"version": 1}
    version = conf.get("version")
    if isinstance(version, bool) or version != 1:
        raise Refused("%s has version %s, expected 1" % (name, json.dumps(version)), repair)
    block = conf.setdefault("alerts", {})
    if not isinstance(block, dict):
        raise Refused("alerts in %s is not an object" % name, repair)
    if ring is not None:
        block["ring"] = ring
    if wait is not None:
        block["supervisor_wait_min"] = wait
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    undo = Undo(path)
    try:
        write_atomic(path, dump(conf), 0o600)
        script = os.path.join(main, ".claude/lib/notify.sh")
        if os.path.isfile(script):
            r = subprocess.run(["bash", script, "alerts"], capture_output=True, text=True, stdin=subprocess.DEVNULL)
            m = re.fullmatch(r"state=ok ring=(\S*) wait=([0-9]+)", r.stdout.strip())
            if r.returncode != 0 or not m or (ring is not None and m.group(1) != ",".join(ring)) \
                    or (wait is not None and int(m.group(2)) != wait):
                raise Refused("notify.sh does not accept the new alerts (%s)" % (r.stdout.strip() or r.stderr.strip() or "no answer"),
                              "check the alerts block of %s with bash .claude/lib/notify.sh --check" % name)
    except BaseException:
        undo.restore()
        raise
    return ["alerts=%s" % json.dumps(block, ensure_ascii=False)]


def machine(main, text_file):
    text = read_bytes(text_file, text_file).decode("utf-8", "replace").strip("\n")
    if any(line.startswith(("# ", "## ")) for line in text.splitlines()):
        raise Refused("the text holds a `#` or `##` heading, which would end the section", "use ### or plain lines")
    check_target(main, USER_REL)
    if not is_ignored(main, USER_REL):
        raise Refused("%s is not ignored by git" % USER_REL, "add %s to .gitignore" % USER_REL)
    path = os.path.join(main, USER_REL)
    src = path if os.path.exists(path) else path + ".example"
    old = read_bytes(src, src).decode("utf-8") if os.path.exists(src) else "# User Profile\n"
    lines = populated(old.splitlines())
    at = next((i for i, line in enumerate(lines) if line.rstrip() == MACHINE), None)
    if at is None:
        head, tail = lines, []
        while head and not head[-1].strip():
            head = head[:-1]
        head = head + ["", MACHINE]
    else:
        end = next((i for i in range(at + 1, len(lines)) if lines[i].startswith("## ")), len(lines))
        head, tail = lines[:at + 1], lines[end:]
    body = [""] + (text.splitlines() + ([""] if tail else []) if text else [])
    write_atomic(path, ("\n".join(head + body + tail).rstrip("\n") + "\n").encode("utf-8"))
    return ["machine=%s" % USER_REL]


def populated(lines):
    """→ the lines with `status: populated` in the frontmatter (an `empty` profile is skipped by its readers)."""
    end = next((i for i in range(1, len(lines)) if lines[i].rstrip() == "---"), None) if lines and lines[0].rstrip() == "---" else None
    if end is None:
        return ["---", "status: populated", "---", ""] + lines
    front = [line for line in lines[1:end] if not line.startswith("status:")]
    return ["---", "status: populated"] + front + lines[end:]


# ---- the command line -----------------------------------------------------------------------------

def options(argv, *names):
    """→ {option: value} of `--name value` pairs, each named at most once."""
    got = {}
    for i in range(0, len(argv), 2):
        if argv[i] not in names or argv[i] in got or i + 1 >= len(argv):
            raise Refused("unknown, repeated or incomplete option %s" % argv[i], USAGE)
        got[argv[i]] = argv[i + 1]
    return got


def run(argv):
    op = argv[0] if argv else ""
    if op == "show":
        opts = options(argv[1:], "--root")
        return show(main_root(opts.get("--root") or os.getcwd()))
    if op == "set":
        opts = options(argv[1:], "--level", "--root")
        want = opts.get("--level")
        if want == "5":
            raise Refused("level 5 is never stored", "type /delegate and pick No human needed")
        if want not in ("0", "1", "2", "3", "4", "default"):
            raise Refused("--level %s is no level" % (want or "(none)"), "choose 0, 1, 2, 3, 4 or default")
        return set_level(writable_root(opts.get("--root") or os.getcwd()), None if want == "default" else int(want))
    if op == "alerts":
        opts = options(argv[1:], "--ring", "--wait", "--root")
        ring, wait = opts.get("--ring"), opts.get("--wait")
        if ring is None and wait is None:
            raise Refused("alerts needs --ring or --wait", USAGE)
        if ring is not None:
            ring = [] if ring == "none" else ring.split(",")
            if len(set(ring)) != len(ring) or any(r not in RING for r in ring):
                raise Refused("--ring takes distinct names", "use %s, or none" % ", ".join(RING))
        if wait is not None and not re.fullmatch(r"[0-9]{1,6}", wait):
            raise Refused("--wait %s is no number of minutes" % wait, "use a whole number from 0 (off) to 999999")
        return alerts(writable_root(opts.get("--root") or os.getcwd()), ring, None if wait is None else int(wait))
    if op == "machine":
        opts = options(argv[1:], "--text-file", "--root")
        if "--text-file" not in opts:
            raise Refused("machine needs --text-file", USAGE)
        return machine(writable_root(opts.get("--root") or os.getcwd()), opts["--text-file"])
    raise Refused("unknown operation %s" % (op or "(none)"), USAGE)


def main(argv):
    try:
        lines = run(argv)
    except Refused as e:
        print("error: %s" % e, file=sys.stderr)
        return 2
    except (OSError, UnicodeDecodeError) as e:
        print("error: %s — repair: check the file and its permissions" % " ".join(str(e).split()), file=sys.stderr)
        return 2
    print("\n".join(lines))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
