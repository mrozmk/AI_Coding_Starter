"""Test driver of the egress guard's table (#382): no network.

python3 -I egress_classify_driver.py table <project> <table file>
    one verdict per line of the table (fixtures/guard-table.txt: `<expect>|<command>`, expect
    deny<row> | ask<row> | none, `\\n` a newline, `@P@` the project); prints `FAIL …` per mismatch
    and `table: <n> rows, <f> failed`; exit 1 on any mismatch.
python3 -I egress_classify_driver.py one <project> <command> [@cwd=<dir>]
    prints `<kind>\\t<reason>` of one Bash command.
"""
import os
import re
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "hooks", "lib"))

import guard_team_egress as g  # noqa: E402


def got_of(kind, reason):
    if kind == "pass":
        return "none"
    row = re.search(r"\(row (\d)\)", reason)
    return ("deny" if kind == "deny" else "ask") + (row.group(1) if row else "?")


def main(argv):
    mode, project = argv[1], argv[2]
    os.environ["CLAUDE_PROJECT_DIR"] = project
    if mode == "one":
        cwd = next((a[5:] for a in argv[4:] if a.startswith("@cwd=")), None)
        print("\t".join(g.bash_effect(argv[3], project, cwd)))
        return 0
    rows = failed = 0
    with open(argv[3], encoding="utf-8") as fh:
        for line in fh:
            line = line.rstrip("\n")
            if not line or line.startswith("#"):
                continue
            expect, cmd = line.split("|", 1)
            cmd = cmd.replace("\\n", "\n").replace("@P@", project)
            kind, reason = g.bash_effect(cmd, project, project)
            rows += 1
            if got_of(kind, reason) != expect:
                failed += 1
                print("FAIL expected %s, got %s (%s): %s" % (expect, got_of(kind, reason), reason, line))
    print("table: %d rows, %d failed" % (rows, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
