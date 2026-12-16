#!/usr/bin/env bash
# Smoke test for .claude/hooks/guard-destructive-sql.sh: run from the repo root.
# Expected verdicts: deny (DROP/TRUNCATE table/database/schema), ask (other writes), none.
set -uo pipefail
H="$PWD/.claude/hooks/guard-destructive-sql.sh"; fail=0
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
mkdir -p "$D/with space" "$D/other" "$D/r/sub"
printf 'sqlcmd -Q "DELETE FROM dbo.X WHERE Id=1"\n' > "$D/del.sh"
printf 'DROP TABLE dbo.Old;\n' > "$D/drop.sql"
printf 'DROP\n  TABLE dbo.Old;\n' > "$D/multiline.sql"
printf 'TRUNCATE TABLE dbo.Log;\n' > "$D/trunc.sql"
printf 'DROP TABLE dbo.Old;\n' > "$D/with space/x.sql"
printf -- '-- DROP TABLE dbo.Old;\n/* DELETE FROM dbo.X */\nSELECT 1;\n' > "$D/commented.sql"
printf 'SELECT COUNT(*) FROM dbo.X;\n' > "$D/read.sql"
printf 'SELECT 1;\n' > "$D/other/drop.sql"
printf 'sqlcmd -Q "DROP TABLE dbo.Old"\n' > "$D/other/del.sh"
printf 'echo read-only\n' > "$D/r/del.sh"
printf 'sqlcmd -Q "DROP TABLE dbo.Old"\n' > "$D/r/sub/del.sh"
printf 'DROP -- explanation\nTABLE dbo.TestFixture;\n' > "$D/inline.sql"
printf "PRINT '--'; DROP TABLE dbo.X;\n" > "$D/quoted-dashes.sql"
printf 'SELECT 1 AS [x--]; DROP TABLE t;\n' > "$D/bracket-dashes.sql"
printf 'SELECT 1 AS [a]]--b]; DROP TABLE t;\n' > "$D/bracket-escaped.sql"
printf 'SELECT 1 AS "x/*"; DROP TABLE t; -- */\n' > "$D/dquote-block.sql"
printf 'SELECT [x] -- DROP TABLE t\n/* [ */ SELECT "y";\n' > "$D/ident-then-comment.sql"
printf 'git checkout -- f; sqlcmd -Q "DELETE FROM dbo.X"\n' > "$D/dashes.sh"
printf 'UPDATE dbo.X SET A=1 WHERE Id=1;\n' > "$D/update.sql"
printf 'INSERT INTO dbo.X (A) VALUES (1);\n' > "$D/insert.sql"
printf 'DELETE dbo.X WHERE Id=1;\n' > "$D/delete-nofrom.sql"
printf 'DELETE\nFROM dbo.X WHERE Id=1;\n' > "$D/delete-multiline.sql"
printf 'DROP INDEX IX_X ON dbo.X;\n' > "$D/drop-index.sql"
printf 'CREATE UNIQUE NONCLUSTERED INDEX IX_X ON dbo.X (A);\n' > "$D/create-nonclustered-index.sql"
printf 'DROP DATABASE Old;\n' > "$D/drop-db.sql"
printf 'SELECT * INTO dbo.Copy FROM dbo.X;\n' > "$D/select-into.sql"
printf 'EXEC dbo.usp_Fix 1;\n' > "$D/exec.sql"
printf "EXPECTED=\$'role assignment delete\\nrole assignment delete\nrole definition delete'\ngrep -E \"role assignment delete|delete-policy\" log\n" > "$D/fixture.sh"
printf 'sqlcmd -S s -d db <<EOF\nUPDATE dbo.X SET A=1;\nEOF\n' > "$D/heredoc.sh"
printf 'az webapp update -n x; az group create -n y; exec bash\n' > "$D/az-words.sh"
printf 'SQL="DROP TABLE dbo.X"; sqlcmd -Q "$SQL"\n' > "$D/dynamic.sh"
# an apostrophe in a heredoc body breaks shlex; only quoted `cat` doc heredocs are dropped.
printf "cat <<'EOF'\nIt's the docs\nEOF\necho ok\n" > "$D/doc-heredoc.sh"
printf "cat <<'EOF'\nIt's the docs\nEOF\nsqlcmd -Q \"delete from T\"\n" > "$D/doc-heredoc-sql.sh"
printf "cat <<EOF\nIt's \$(bash ./x.sh)\nEOF\n" > "$D/unquoted-heredoc.sh"
printf "bash <<'EOF'\nit's run\nEOF\n" > "$D/bash-heredoc.sh"
printf "cat <<'EOF' | bash\nit's run\nEOF\n" > "$D/cat-pipe-heredoc.sh"
printf 'sqlcmd -Q "delete from T"\n' > "$D/danger.sh"
printf "bash < <(cat <<'RUN'\nit's run\nbash ./danger.sh\nRUN\n)\n" > "$D/procsub-heredoc.sh"
printf 'sqlcmd -S s <<EOF\ndelete from T\nEOF\n' > "$D/sqlcmd-heredoc.sh"
printf 'cReAtE uNiQuE nOnClUsTeReD iNdEx IX_X ON dbo.X (A);\n' > "$D/index-case.sql"
printf 'CREATE\nUNIQUE\nNONCLUSTERED\nINDEX IX_X ON dbo.X (A);\n' > "$D/index-newline.sql"
printf 'SELECT create_date, [index] AS [unique] FROM sys.objects;\n' > "$D/index-select.sql"
printf -- '-- CREATE UNIQUE NONCLUSTERED INDEX IX_X ON dbo.X (A);\nSELECT 1;\n' > "$D/index-comment.sql"
printf 'CREATE UNIQUE INDEX IX_X ON dbo.X (A);\nDROP TABLE dbo.Old;\n' > "$D/index-drop.sql"
# A construct shlex cannot parse (reduced from a real helper script).
U='X="$X $(sed -n '\''s/"t" *: *"\([^"]*\)"/\1/p'\'' f)"'
printf '%s\necho ok\n' "$U" > "$D/unparsable.sh"
printf '%s\nsqlcmd -Q "SELECT 1"\n' "$U" > "$D/unparsable-select.sh"
printf '%s\nsqlcmd -Q "DELETE FROM dbo.X"\n' "$U" > "$D/unparsable-delete.sh"
printf '%s\nsqlcmd -Q "DROP TABLE dbo.X"\n' "$U" > "$D/unparsable-drop.sh"
printf '%s\nbash ./del.sh\n' "$U" > "$D/unparsable-nested.sh"
printf '%s\nbash \\\n  ./del.sh\n' "$U" > "$D/unparsable-continued.sh"
printf '%s\necho "x ./tool.sh\n' "$U" > "$D/unparsable-ref.sh"
printf '%s\ncd sub\nbash del.sh\n' "$U" > "$D/r/unparsable-cd.sh"
printf 'cd sub\nbash -c "echo it'\''s ok"\nbash del.sh\n' > "$D/r/retry-cd.sh"
printf 'sqlcmd -Q "DROP TABLE dbo.Old"\n' > "$D/r/drop.sh"
printf 'echo read-only\n' > "$D/r/sub/drop.sh"
printf "%s\ncat <<'EOF'\ncd sub\nEOF\nbash ./drop.sh\n" "$U" > "$D/r/unparsable-heredoc-cd.sh"
printf '%s\nif true; then bash ./drop.sh; fi\n' "$U" > "$D/r/unparsable-then.sh"
printf "cat <<EOF\n# \$(sqlcmd -Q \"UPDATE dbo.X SET A=1\")\nIt's text\nEOF\n" > "$D/heredoc-hash.sh"
printf '%s\n' 'sqlcmd -i drop.sql' "echo a\\ #'" > "$D/tail-unparsable.sh"
printf '%s\n' 'cat <<EOF' "a\\ #'" EOF 'sqlcmd -i drop.sql' 'cat <<EOF' "b\\ #'" EOF \
  > "$D/two-heredocs.sh"
# The caller continues after an unparsable script; cwd != project in every case.
mkdir -p "$D/a" "$D/b/sub" "$D/c/sub" "$D/n/sub" "$D/e/sub" "$D/i/sub" "$D/t/other/sub" \
  "$D/f" "$D/k" "$D/g/sub"
DEL='sqlcmd -Q "DELETE FROM dbo.X"'; DROP='sqlcmd -Q "DROP TABLE dbo.X"'; RO='echo read-only'
printf '%s\ncat <<EOF\ncd nowhere\nEOF\n' "$U" > "$D/a/u.sh"
printf '%s\n' "$DEL" > "$D/a/del.sh"
printf '%s\ncd sub\n' "$U" > "$D/b/s.sh"
printf '%s\n' "$DROP" > "$D/b/sub/del.sh"
printf '%s\ncd sub\n' "$U" > "$D/c/s.sh"
printf '%s\n' "$DEL" > "$D/c/del.sh"
printf '%s\n' "$DROP" > "$D/c/sub/del.sh"
printf '%s\ncat <<EOF\ncd sub\nEOF\n' "$U" > "$D/n/u.sh"
printf '%s\n' "$DROP" > "$D/n/del.sh"
printf '%s\n' "$DEL" > "$D/n/sub/del.sh"
printf '%s\ncd sub\necho "x ./t.sh\n' "$U" > "$D/e/s.sh"
printf '%s\n' "$DROP" > "$D/e/del.sh"
printf '%s\n' "$RO" > "$D/e/sub/del.sh"
printf '%s\ncat <<EOF\ncd nowhere\nEOF\ncd sub\nbash del.sh\n' "$U" > "$D/i/u.sh"
printf '%s\n' "$DROP" > "$D/i/sub/del.sh"
printf '%s\ncd other\n' "$U" > "$D/t/s.sh"
cp "$D/r/retry-cd.sh" "$D/t/other/retry.sh"
printf '%s\n' "$DROP" > "$D/t/other/sub/del.sh"
# Only the `cd` form of U: two unbalanced lines together would parse as a whole.
printf '%s\necho ok\n' "${U/X=/cd }" > "$D/f/s.sh"
printf '%s\n' "$RO" > "$D/f/ok.sh"
printf '%s\ncat <<EOF\ncd a\ncd b\ncd c\ncd d\nEOF\n' "$U" > "$D/k/u.sh"
printf '%s\n' "$RO" > "$D/k/ok.sh"
printf '%s\n(cd sub && echo ok)\n' "$U" > "$D/g/u.sh"
mkdir -p "$D/h/sub" "$D/m/sub"
printf '%s\ncd sub\n# helper: y.sh\n' "$U" > "$D/h/u.sh"
printf 'cd other\n' > "$D/h/sub/y.sh"
printf '%s\n' "$DROP" > "$D/h/sub/del.sh"
printf '%s\ncd sub\n' "$U" > "$D/m/s.sh"
printf 'cd x\n' > "$D/m/y.sh"
printf 'bash del.sh\n' > "$D/m/sub/y.sh"
printf '%s\n' "$DROP" > "$D/m/sub/del.sh"
printf "bash <<'EOF'\nit's run\nEOF\nsqlcmd -Q \"SELECT 1\"\n" > "$D/bash-heredoc-sql.sh"
printf "cat <<'EOF' | bash\nit's run\nEOF\nsqlcmd -Q \"SELECT 1\"\n" > "$D/cat-pipe-heredoc-sql.sh"
# A script name with a space inside $(…), and an unreadable namesake among candidate dirs.
mkdir -p "$D/sp/with space" "$D/ur/sub"
printf '%s\n' "$DROP" > "$D/sp/with space/danger.sh"
printf '%s\necho "$(bash '\''./with space/danger.sh'\'')"\n' "$U" > "$D/sp/u.sh"
printf '%s\ncd sub\n' "$U" > "$D/ur/s.sh"
printf 'SELECT 1;\n' > "$D/ur/drop.sql"
printf 'DROP TABLE dbo.X;\n' > "$D/ur/sub/drop.sql"
chmod 000 "$D/ur/sub/drop.sql"
run() { # <expected: deny|ask|none> <description> <command> [cwd]
  out=$(jq -n --arg c "$3" --arg w "${4:-$D}" '{tool_name:"Bash",cwd:$w,tool_input:{command:$c}}' \
    | (cd /tmp && CLAUDE_PROJECT_DIR=/nonexistent bash "$H"))
  got=none
  if [ -n "$out" ]; then
    got=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // "invalid"' \
      2>/dev/null || echo invalid)
  fi
  if [ "$got" = "$1" ]; then echo "PASS $2"; else echo "FAIL $2 (got $got, expected $1)"; fail=1; fi
}
# --- deny: DROP/TRUNCATE of table/database/schema, every input form
run deny "sqlcmd -i with DROP"            "sqlcmd -S s -d db -i \"$D/drop.sql\""
run deny "sqlcmd -Q inline DROP"          "sqlcmd -S s -Q \"DROP TABLE dbo.X\""
run deny "sqlcmd -Q mixed case"           "sqlcmd -S s -Q \"Drop Table dbo.X\""
run deny "sqlcmd --input-file"            "sqlcmd --input-file drop.sql"
run deny "sqlcmd < redirect"              "sqlcmd -S s < drop.sql"
run deny "cat file | sqlcmd"              "cat drop.sql | sqlcmd -S s"
run deny "heredoc DROP"                   "sqlcmd -S s <<EOF
DROP TABLE dbo.X;
EOF"
run deny "bash -c nested"                 "bash -c 'sqlcmd -Q \"DROP TABLE dbo.X\"'"
run deny "tmux new-session nested"        "tmux new-session -d -s x 'sqlcmd -Q \"DROP TABLE dbo.X\"'"
run deny "script with DROP -Q"            "bash other/del.sh"
run deny "DROP DATABASE"                  "sqlcmd -i drop-db.sql"
run deny "TRUNCATE in sql file"           "sqlcmd -i trunc.sql"
run deny "multiline DROP TABLE"           "sqlcmd -i multiline.sql"
run deny "quoted path with spaces"        "sqlcmd -i \"$D/with space/x.sql\""
run deny "inline -- comment inside DROP"  "sqlcmd -i inline.sql"
run deny "-- inside SQL string literal"   "sqlcmd -i quoted-dashes.sql"
run deny "-- inside a [quoted identifier]" "sqlcmd -i bracket-dashes.sql"
run deny "]] escape inside [identifier]"  "sqlcmd -i bracket-escaped.sql"
run deny "/* inside a \"quoted identifier\"" "sqlcmd -i dquote-block.sql"
run deny "cd before relative script"      "cd sub && bash del.sh" "$D/r"
run deny "trailing semicolon"             "sqlcmd -i drop.sql; echo done"
# --- ask: other writes
run ask  "bash script with DELETE"        "bash $D/del.sh"
run ask  "relative path from payload cwd" "bash del.sh"
run ask  "operator ! bash form"           "! bash del.sh"
run ask  "chained after &&"               "cd $D && bash del.sh"
run ask  "dot-slash script"               "./del.sh"
run ask  "newline-separated command"      "echo ready
bash other/../del.sh"
run ask  "-- in shell script not comment" "bash dashes.sh"
run ask  "UPDATE via -i"                  "sqlcmd -i update.sql"
run ask  "INSERT via -i"                  "sqlcmd -i insert.sql"
run ask  "DELETE without FROM"            "sqlcmd -i delete-nofrom.sql"
run ask  "DELETE multiline"               "sqlcmd -i delete-multiline.sql"
run ask  "DROP INDEX is ask, not deny"    "sqlcmd -i drop-index.sql"
run ask  "CREATE with index modifiers"    "sqlcmd -i create-nonclustered-index.sql"
run ask  "SELECT INTO"                    "sqlcmd -i select-into.sql"
run ask  "EXEC procedure"                 "sqlcmd -i exec.sql"
run ask  "UPDATE inline mixed case"       "sqlcmd -Q \"uPdAtE dbo.X SET A=1\""
run ask  "UPDATE inline with tab"         "sqlcmd -Q \"UPDATE	dbo.X SET A=1\""
run ask  "heredoc UPDATE in script"       "bash heredoc.sh"
run ask  "unreadable -i file"             "sqlcmd -i nope.sql"
run ask  "unparsable sqlcmd command"      "sqlcmd -Q \"DROP TABLE x"
# --- none
run none "fixture: delete at eol"    "bash fixture.sh"
run none "az words in shell are not SQL"  "bash az-words.sh"
run none "payload cwd decides the file"   "sqlcmd -i drop.sql" "$D/other"
run none "comments after quoted identifiers" "sqlcmd -i ident-then-comment.sql"
run none "cat of destructive file"        "cat drop.sql"
run none "comment-only DROP ignored"      "sqlcmd -i commented.sql"
run none "read-only sql passes"           "sqlcmd -i read.sql"
run none "read-only inline passes"        "sqlcmd -Q \"SELECT 1\""
run none "missing script passes"          "bash nope.sh"
run none "no script named passes"         "git status"
run none "unparsable non-sql passes"      "echo \"unbalanced"
run deny "dynamic SQL built on the sqlcmd line" "bash dynamic.sh"
run none "doc heredoc with an apostrophe"  "bash doc-heredoc.sh"
run ask  "doc heredoc plus sqlcmd delete"  "bash doc-heredoc-sql.sh"
run ask  "unquoted heredoc stays unparsable" "bash unquoted-heredoc.sh"
run none "bash heredoc without SQL passes" "bash bash-heredoc.sh"
run none "cat heredoc to bash without SQL passes" "bash cat-pipe-heredoc.sh"
run ask  "bash heredoc + sqlcmd stays unparsable" "bash bash-heredoc-sql.sh"
run ask  "cat heredoc to bash + sqlcmd stays" "bash cat-pipe-heredoc-sql.sh"
run ask  "cat heredoc run via <( ) scanned" "bash procsub-heredoc.sh"
run ask  "sqlcmd heredoc delete"           "bash sqlcmd-heredoc.sh"
run none "team-run.sh status"   "bash .claude/lib/team-run.sh alfa status" "$PWD"
# --- CREATE ... INDEX forms
n=0
for unique in "" "UNIQUE "; do
  for kind in "" "CLUSTERED " "NONCLUSTERED "; do
    stmt="CREATE ${unique}${kind}INDEX IX_X ON dbo.X (A)"
    n=$((n + 1))
    printf '%s;\n' "$stmt" > "$D/index-$n.sql"
    run ask "-i $stmt" "sqlcmd -i index-$n.sql"
    run ask "-Q $stmt" "sqlcmd -Q \"$stmt\""
  done
done
run ask  "index mixed case -i"            "sqlcmd -i index-case.sql"
run ask  "index mixed case -Q"            "sqlcmd -Q \"cReAtE uNiQuE cLuStErEd iNdEx IX_X ON dbo.X (A)\""
run ask  "index newlines -i"              "sqlcmd -i index-newline.sql"
run ask  "index newlines -Q"              "sqlcmd -Q \"CREATE
UNIQUE
NONCLUSTERED
INDEX IX_X ON dbo.X (A)\""
run none "SELECT with the words -i"       "sqlcmd -i index-select.sql"
run none "SELECT with the words -Q"       "sqlcmd -Q \"SELECT create_date, [index] AS [unique] FROM sys.objects\""
run none "CREATE INDEX in a comment -i"   "sqlcmd -i index-comment.sql"
run none "CREATE INDEX in a comment -Q"   "sqlcmd -Q \"/* CREATE UNIQUE INDEX IX_X ON dbo.X (A) */ SELECT 1\""
run deny "CREATE INDEX plus DROP TABLE -i" "sqlcmd -i index-drop.sql"
run deny "CREATE INDEX plus DROP TABLE -Q" "sqlcmd -Q \"CREATE INDEX IX_X ON dbo.X (A); DROP TABLE dbo.Old\""
# The shared wrapper table and shell -c flag forms (S5)
run deny "bash -lc nests sqlcmd"            "bash -lc \"sqlcmd -Q 'DROP TABLE t'\""
run deny "timeout with a duration"          "timeout 5 sqlcmd -Q \"DROP TABLE t\""
run deny "env with an option"               "env -i sqlcmd -Q \"DROP TABLE t\""
run deny "env -S splits its string"         "env -S \"sqlcmd -Q 'DROP TABLE t'\""
run deny "--split-string comment then sqlcmd" "env --split-string=\"# c\" sqlcmd -Q \"DROP TABLE t\""
run deny "unsplittable --split-string skipped" "env --split-string=\"'\"; sql''cmd -Q \"DROP TABLE t\""
run deny "nested bad env -S in --split-string" "env --split-string=\"env -S \\\"'\\\"\"; sql''cmd -Q \"DROP TABLE t\""
run deny "nested bad flock -c in --split-string" "env --split-string=\"flock l -c \\\"'\\\"\"; sql''cmd -Q \"DROP TABLE t\""
run ask  "stdbuf wrapper"                   "stdbuf -o0 sqlcmd -Q \"DELETE FROM dbo.X WHERE Id=1\""
run none "a wrapped read"                   "timeout 5 sqlcmd -Q \"SELECT 1\""
# Command substitution and sqlcmd long options (R1)
run deny "backtick glued to the verb"       'echo `sqlcmd -S h -Q "DROP TABLE t"`'
run deny "backtick as the first word"       '`sqlcmd -S h -Q "DROP TABLE t"`'
run deny "backtick in an assignment"        'x=`sqlcmd -Q "DROP TABLE t"`'
run deny "backtick inside double quotes"    "echo \"\`sqlcmd -Q 'DROP TABLE t'\`\""
run deny "\$() inside double quotes"         "echo \"\$(sqlcmd -Q 'DROP TABLE t')\""
run deny "\$() in double quotes, inner double quotes" 'x="$(sqlcmd -S h -Q "DROP TABLE t")"'
run deny "nested \$() in double quotes"      'echo "$(echo "$(sqlcmd -Q "DROP TABLE t")")"'
run ask  "\$() in double quotes with a write" 'x="$(sqlcmd -Q "DELETE FROM dbo.X")"'
run none "\$() in double quotes with a read"  'x="$(sqlcmd -Q "SELECT 1")"'
run none "\$() in single quotes is text"      "echo '\$(sqlcmd -Q \"DROP TABLE t\")'"
run ask  "unterminated \$() around sqlcmd"    'x="$(sqlcmd -Q "DROP TABLE t"'
run ask  "unterminated \$() inside one string" "echo \"\$(sqlcmd -Q 'DROP TABLE t'\""
run deny "a ) inside the inner quotes"        'x="$(sqlcmd -Q "DROP TABLE t /* ) */")"'
run ask  "backtick with a write"            'echo `sqlcmd -Q "DELETE FROM dbo.X"`'
run none "backtick with a read"             'echo `sqlcmd -Q "SELECT 1"`'
run none "backtick without sqlcmd"          'echo `date`'
run deny "--query value"                    'sqlcmd -S h --query "DROP TABLE t"'
run deny "--query=value"                    'sqlcmd -S h --query="DROP TABLE t"'
run ask  "--query=value with a write"       'sqlcmd --query="DELETE FROM dbo.X"'
run deny "--input-file=file"                "sqlcmd --input-file=drop.sql"
run ask  "unparsed long option asks"        'sqlcmd -S h --format vert -Q "SELECT 1"'
# --- #409: info-only sqlcmd and shell syntax checks
LIB="$PWD/.claude/hooks/lib"
run_none() { # <description> <command> [cwd]: the hook stays silent and classify() itself says (None, "")
  run none "$@"
  # The hook wrapper can print nothing on a crash, which run() reads as none.
  if python3 -I -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import guard_destructive_sql as g
sys.exit(0 if g.classify(sys.argv[2], sys.argv[3], "/nonexistent") == (None, "") else 1)' \
      "$LIB" "$2" "${3:-$D}"; then echo "PASS direct: $1"; else echo "FAIL direct: $1"; fail=1; fi
}
run_none "sqlcmd --version"                 'sqlcmd --version'
run_none "sqlcmd --help"                    'sqlcmd --help'
run_none "sqlcmd -?"                        'sqlcmd -?'
run_none "real form: version to head"       'sqlcmd --version 2>&1 | head -2'
run_none "real form: version and help piped" 'sqlcmd --version 2>&1 | head -3; sqlcmd --help 2>&1 | rg -n -- "-h|headers|-W|-m|error" | head -20'
run_none "attached dev-null redirect"       'sqlcmd --help >/dev/null'
run ask  "info option plus a DELETE"        'sqlcmd --version -Q "DELETE FROM dbo.X"'
run deny "info option plus a DROP"          'sqlcmd --help -Q "DROP TABLE dbo.X"'
run deny "info option with a stdin DROP"    'sqlcmd --version < drop.sql'
run ask  "option after a stderr redirect"   'sqlcmd --version 2>&1 --format vert'
run ask  "info option with a here-string"   'sqlcmd --version <<< "SELECT 1"'
run ask  "quoted redirect character"        'sqlcmd --version ">" --format vert'
run ask  "option after a combined redirect" 'sqlcmd --version &>log --format vert'
run ask  "info option through xargs"        'echo x | xargs sqlcmd --version'
run ask  "quoted pipe after an info option" 'sqlcmd --help "|" --format vert'
run ask  "quoted semicolon after an info option" 'sqlcmd --help ";" --format vert'
run ask  "real pipe then an option keeps its own ask" 'sqlcmd --help | sqlcmd --format vert'
run_none "syntax check of a DELETE script"  'bash -n del.sh'
run_none "sh syntax check of a DELETE script" 'sh -n del.sh'
run_none "zsh syntax check of a DELETE script" 'zsh -n del.sh'
run_none "verbose syntax check cluster"     'bash -nv del.sh'
run_none "syntax check with a separate -x"  'bash -n -x del.sh'
run_none "syntax check of a DROP wrapper"   'bash -n other/del.sh'
run_none "syntax check with stderr merged"  'bash -n del.sh 2>&1'
run_none "syntax check piped to head"       'bash -n del.sh 2>&1 | head -5'
run_none "syntax check piped to tail"       'bash -n other/del.sh 2>&1 | tail -3'
run_none "syntax check with output discarded" 'bash -n del.sh >/dev/null 2>&1'
run_none "syntax check with stderr discarded" 'sh -n del.sh 2>/dev/null'
run ask  "merged syntax check then run"     'bash -n del.sh 2>&1 && bash del.sh'
run deny "merged syntax check then run a DROP" 'bash -n other/del.sh 2>&1 && bash other/del.sh'
run ask  "syntax check redirected to a file keeps the scan" 'bash -n del.sh >log'
run ask  "syntax check with a combined redirect keeps the scan" 'bash -n del.sh &>log'
run ask  "syntax check in the background keeps the scan" 'bash -n del.sh 2>&1 &'
run ask  "word after the redirect keeps the scan" 'bash -n del.sh 2>&1 -i'
run ask  "quoted redirect after the script keeps the scan" 'bash -n del.sh "2>&1"'
run deny "verbose syntax check piped to a shell" 'bash -nv other/del.sh 2>&1 | bash'
run deny "verbose syntax check in a subshell piped to a shell" '(bash -nv other/del.sh) 2>&1 | bash'
run deny "verbose syntax check output evaluated" 'eval "$(bash -nv other/del.sh 2>&1)"'
run deny "verbose syntax check of a subshell into a process substitution" '(bash -nv other/del.sh) 2> >(bash)'
run_none "verbose syntax check with output discarded" 'bash -nv del.sh >/dev/null 2>/dev/null'
run ask  "redirect between options keeps the scan" 'bash -n >/dev/null -i del.sh'
run ask  "interactive flag keeps the scan"  'bash -in del.sh'
run ask  "named option keeps the scan"      'zsh -n -o exec del.sh'
run ask  "-o option keeps the scan"         'bash -o pipefail -n del.sh'
run ask  "syntax check then run"            'bash -n del.sh && bash del.sh'
run deny "syntax check then run a DROP"     'bash -n other/del.sh && bash other/del.sh'
run ask  "-n after the script is its argument" 'bash del.sh -n'
run ask  "+n cancels noexec"                'bash -n +n del.sh'
run ask  "+o noexec cancels noexec"         'bash -n +o noexec del.sh'
run ask  "-n with -c keeps the scan"        "bash -n -c 'sqlcmd -Q \"DELETE FROM dbo.X\"'"
# An unreadable payload fails closed (S9): ask, never silence.
for bad in 'not json' '[1,2]'; do
  out=$(printf '%s' "$bad" | (cd /tmp && CLAUDE_PROJECT_DIR=/nonexistent bash "$H"))
  got=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // "none"' 2>/dev/null || echo none)
  if [ "$got" = ask ]; then echo "PASS unreadable payload $bad asks"
  else echo "FAIL unreadable payload $bad (got $got, expected ask)"; fail=1; fi
done
# --- Unparsable scripts ask only where a line shows SQL or names a script that does not parse
run none "unparsable script without SQL"        "bash unparsable.sh"
run ask  "unparsable + read-only sqlcmd"        "bash unparsable-select.sh"
run ask  "unparsable + sqlcmd DELETE"           "bash unparsable-delete.sh"
run deny "unparsable + sqlcmd DROP TABLE"       "bash unparsable-drop.sh"
run ask  "unparsable + nested SQL script"       "bash unparsable-nested.sh"
run ask  "unparsable + continued nested call"   "bash unparsable-continued.sh"
run ask  "unparsable line naming a script"      "bash unparsable-ref.sh"
run deny "unparsable + cd before nested script" "bash unparsable-cd.sh" "$D/r"
run ask  "sqlcmd on a # line of an expanding heredoc" "bash heredoc-hash.sh"
run deny "cd not re-applied by a retried pass" "bash retry-cd.sh" "$D/r"
run deny "unparsable + literal cd in a heredoc"  "bash unparsable-heredoc-cd.sh" "$D/r"
run deny "unparsable + script after then"        "bash unparsable-then.sh" "$D/r"
# --- After an unparsable script cwd is restored and every possible dir is scanned
run ask  "A: literal heredoc cd, then caller script"  "bash u.sh && bash del.sh" "$D/a"
run deny "B: real cd in a sourced script"             "source s.sh && bash del.sh" "$D/b"
run deny "namesake: sub DROP beats caller DELETE"     "source s.sh && bash del.sh" "$D/c"
run deny "namesake: caller DROP beats sub DELETE"     "bash u.sh && bash del.sh" "$D/n"
run deny "early return restores cwd"                  "bash s.sh && bash del.sh" "$D/e"
run deny "literal then real cd inside the fallback"   "bash u.sh" "$D/i"
run deny "retry keeps candidate dirs unshifted"       "source s.sh && bash retry.sh" "$D/t"
run ask  "unreadable cd line asks for later scripts"  "bash s.sh && bash ok.sh" "$D/f"
run ask  "too many candidate dirs ask"                "bash u.sh && bash ok.sh" "$D/k"
run none "target: subshell cd alone"                  "bash u.sh" "$D/g"
run none "target: no cd, harmless chain"              "bash unparsable.sh && bash r/del.sh"
run deny "re-scanned helper keeps the real cd dir"    "source u.sh && bash del.sh" "$D/h"
run deny "namesakes each start from the caller dirs"  "source s.sh && bash y.sh" "$D/m"
run deny "joined -Qtext"                              "sqlcmd -Q\"DROP TABLE dbo.X\""
run deny "joined -ifile"                              "sqlcmd -idrop.sql"
# --- Hardening found while merging
run deny "script with a space in \$() of an unparsable script" "bash u.sh" "$D/sp"
run deny "script with a space in \$()"            "echo \"\$(bash './with space/danger.sh')\"" "$D/sp"
run ask  "unreadable namesake among candidate dirs" "source s.sh && sqlcmd -i drop.sql" "$D/ur"
# --- #230: an escaped blank before `#` keeps the rest of the line visible; DROP stays deny
run deny "escaped blank before # in a parsable command"  "sqlcmd -Q \"DROP TABLE dbo.X\"; echo x\\ # note"
run deny "escaped blank uncovers an unclosed quote"     "sqlcmd -Q \"DROP TABLE dbo.X\"; echo a\\ #'"
# bash runs the lines before the one it fails on: an unparsable tail keeps a script's DROP deny
run deny "unparsable tail after a script with DROP"      $'bash other/del.sh\necho a\\ #\''
run deny "unparsable tail after a continued sqlcmd line" $'sqlcmd -Q \\\n"DROP TABLE dbo.X"; echo a\\ #\''
# ... while a heredoc body that quotes a DROP is data: an unparsable command stays ask
run ask  "cat heredoc quoting a DROP, apostrophe"        $'cat > msg.txt <<\'EOF\'\nfix: keep sqlcmd -Q "DROP TABLE dbo.X" denied when it\'s a tail\nEOF'
run ask  "tee heredoc with a sqlcmd DROP line"           $'tee msg.txt <<\'EOF\'\nIt\'s the note.\nsqlcmd -Q "DROP TABLE dbo.X"\nEOF'
# ... and the pre-#230 reading's deny is kept when the uncovered tail does not parse
run deny "sqlcmd heredoc DROP before an unparsable tail" $'sqlcmd <<EOF\nDROP TABLE dbo.X\nEOF\necho a\\ #\''
run deny "quoted newline in a DROP before the tail"      $'sqlcmd -Q "DROP\nTABLE dbo.X"\necho a\\ #\''
run deny "script whose tail turns unparsable"            "bash tail-unparsable.sh"
# ... and when an uncovered quote pairs with a later one: the text parses but hides the commands
run deny "uncovered quotes pair across heredocs"         $'cat <<EOF\na\\ #\'\nEOF\nsqlcmd -Q "DROP TABLE dbo.X"\ncat <<EOF\nb\\ #\'\nEOF'
run deny "script whose uncovered quotes pair"            "bash two-heredocs.sh"
run deny "uncovered quotes pair inside bash -c"          $'bash -c \'cat <<EOF\na\\\'\' #\'"\'"\'\nEOF\nsqlcmd -Q "DROP TABLE dbo.X"\ncat <<EOF\nb\\\'\' #\'"\'"\'\nEOF\''
# an unparsable command is read by logical lines: a newline inside quotes starts no command
run ask  "DROP in a multi-line quoted string"            $'printf %s \'Test plan:\nsqlcmd -Q "DROP TABLE dbo.X" is denied\n\' && echo it\'s'
run deny "DROP after a closed multi-line quote"          $'echo "a\nb"\nsqlcmd -Q "DROP TABLE dbo.X"\necho it\'s'
run ask  "backslash-quoted heredoc with a DROP line"     $'tee msg.txt <<\\EOF\nIt\'s the note.\nsqlcmd -Q "DROP TABLE dbo.X"\nEOF'
run ask  "hyphenated heredoc delimiter with a DROP line" $'cat > msg.txt <<\'END-NOTE\'\nfix: keep sqlcmd -Q "DROP TABLE dbo.X" denied when it\'s a tail\nEND-NOTE'
run ask  "indented delimiter lookalike in a heredoc"     $'cat > msg.txt <<\'EOF\'\n  EOF\nsqlcmd -Q "DROP TABLE dbo.X"\nit\'s\nEOF'
run none "<<\\EOF body of a cat is not sqlcmd input"     $'sqlcmd -Q "SELECT 1"; cat <<\\EOF\nDROP TABLE dbo.X\nEOF'
# --- #409: an unparsable script asks only where a line shows SQL
# The stub-test shape: a smoke script that puts a stub sqlcmd on PATH and never runs it; the sed
# line does not parse, so the whole body takes the line-by-line path.
mkdir -p "$D/tests"
cat > "$D/tt.sh" <<'FIX'
#!/usr/bin/env bash
# Offline smoke: puts a stub sqlcmd on PATH, never runs it.
# Usage:
#   bash tt.sh [all]
T="$(mktemp -d)"; PERMS=/nonexistent
. "$PERMS/lib/denial.sh"
mkdir -p "$T/bin"; printf '#!/bin/sh\nexit 0\n' > "$T/bin/sqlcmd"; chmod +x "$T/bin/sqlcmd"
command -v sqlcmd >/dev/null || true
bad="$(awk '/(^|[[:space:]])(az|sqlcmd)[[:space:]]/ \
  && $1 != "echo"' "$T/st.txt")"
echo "CREATE TABLE x (a int);" > "$T/b.sql"
s="$(sed -E -e 's/--.*$//' -e "s/N?'[^']*'//g" "$1")"
echo "usage: smoke.sh [all]"
FIX
cp "$D/tt.sh" "$D/tests/tt.sh"
twin() { # <file> <line>…: the stub-test shape plus the given lines
  { cat "$D/tt.sh"; printf '%s\n' "${@:2}"; } > "$D/$1"
}
UPD='sqlcmd -Q "UPDATE dbo.X SET A=1"'; SEL='sqlcmd -Q "SELECT 1"'; DRP='sqlcmd -Q "DROP TABLE dbo.X"'
twin tt-upd.sh "$UPD"
twin tt-sel.sh "$SEL"
twin tt-hd.sh 'sqlcmd -S s <<EOF' 'UPDATE dbo.X SET A=1' 'EOF'
twin tt-cont.sh 'sqlcmd -S s \' '  -Q "UPDATE dbo.X SET A=1"'
twin tt-bad.sh "x=\"\$(sqlcmd -Q 'SELECT 1'"
twin tt-pipe.sh "printf 'UPDATE dbo.X SET A=1\\n' |" 'sqlcmd -S s'
twin tt-drop.sh "$DRP"
twin tt-fwd.sh 'nt_attempt write sql -- sqlcmd -S s -i x.sql'
twin tt-mid.sh 'sql\' 'cmd -Q "SELECT 1"'
twin tt-two.sh 'cat <<A <<B' 'a' 'A' "# \$($UPD)" 'B'
twin tt-eof.sh 'cat <<EOF' "# \$($UPD)"
twin tt-eofhs.sh 'grep -q x <<< "$s"' 'cat <<EOF' "# \$($UPD)"
twin tt-var.sh 'S=sqlcmd' '"$S" -Q "UPDATE dbo.X SET A=1"'
twin tt-rgpre.sh 'rg --pre ./helper sqlcmd f'
twin tt-sqlq.sh "sql''cmd -S s"
twin tt-subst.sh "x=\"\$(bash -c \"bash -c 'bash -c \\\"sqlcmd -S s\\\"'\")\""
twin tt-lkp.sh '"$(command -v sqlcmd)" -S s'
twin tt-pipero.sh 'cat read.sql | sqlcmd -?'
twin sp/tt-pipedoc.sh "cat <<'EOF' | bash" "bash './with space/danger.sh'" 'EOF'
twin sp/tt-procsub.sh "tee >(bash) <<'EOF'" "bash './with space/danger.sh'" 'EOF'
twin sp/tt-hashdoc.sh "cat # <<'EOF'" "bash './with space/danger.sh'" 'EOF'
twin tt-var2.sh 'S="sqlcmd -S s"' '$S -Q "UPDATE dbo.X SET A=1"'
twin tt-eval.sh "eval \"sqlcmd -Q 'UPDATE dbo.X SET A=1'\""
twin tt-which.sh 'S=$(which sqlcmd)' '"$S" -Q "UPDATE dbo.X SET A=1"'
twin tt-grep.sh 'n="$(grep -c sqlcmd notes.txt)"'
twin tests/tt-echobash.sh "echo \"sqlcmd -Q 'DROP TABLE dbo.X'\" | bash"
twin tests/tt-echobash2.sh "echo \"sqlcmd -Q 'DROP TABLE dbo.X'\" |" 'bash'
twin tt-pipecomment.sh '# sqlcmd output | bash is never used here'
twin tt-lookups.sh 'command -v az sqlcmd >/dev/null || exit 1'
twin sp/tt-escdoc.sh "cat \\<<'EOF'" "bash './with space/danger.sh'" 'EOF'
twin tt-vardef.sh 'SQLCMD="${SQLCMD:-/opt/mssql-tools18/bin/sqlcmd}"' '"$SQLCMD" -S h -Q "UPDATE dbo.X SET A=1"'
twin tt-herestr.sh "bash <<< \"sqlcmd -Q 'UPDATE dbo.X SET A=1'\""
twin tt-procin.sh "bash <(echo \"sqlcmd -Q 'UPDATE dbo.X SET A=1'\")"
twin tt-iflookup.sh 'if command -v sqlcmd >/dev/null 2>&1; then echo ok; fi'
twin tt-shs.sh "bash -s <<< \"sqlcmd -Q 'UPDATE dbo.X SET A=1'\""
twin tt-spath.sh 'S="/opt/my tools/sqlcmd"' '"$S" -Q "UPDATE dbo.X SET A=1"'
twin tt-defverb.sh '"${SQLCMD:-sqlcmd}" -Q "UPDATE dbo.X SET A=1"'
twin tests/tt-doc.sh "tee notes.md <<'EOF'" "$DRP" 'EOF'
twin tests/tt-docdrop.sh "tee notes.md <<'EOF'" "$DRP" 'EOF' "$DRP"
twin tests/tt-seldrop.sh "$SEL" "$DRP"
twin tests/tt-dropsel.sh "$DRP" "$SEL"
printf 'bash ./deep2.sh\n' > "$D/deep1.sh"
printf 'bash ./tt-sel.sh\n' > "$D/deep2.sh"
printf '%s\n. "$X/lib/none.sh"\n' "$U" > "$D/tt-unres.sh"
run_none "stub-test shape"                   "bash tt.sh"
run_none "stub-test shape under tests/"      "bash ./tests/tt.sh"
run ask  "stub-test + upd"                   "bash tt-upd.sh"
run ask  "stub-test + sel"                   "bash tt-sel.sh"
run ask  "stub-test + hd"                    "bash tt-hd.sh"
run ask  "stub-test + cont"                  "bash tt-cont.sh"
run ask  "stub-test + bad"                   "bash tt-bad.sh"
run ask  "stub-test + pipe"                  "bash tt-pipe.sh"
run ask  "stub-test + fwd"                   "bash tt-fwd.sh"
run ask  "stub-test + mid"                   "bash tt-mid.sh"
run ask  "stub-test + two"                   "bash tt-two.sh"
run ask  "stub-test + eof"                   "bash tt-eof.sh"
run ask  "stub-test + eofhs"                 "bash tt-eofhs.sh"
run ask  "stub-test + rgpre"                 "bash tt-rgpre.sh"
run ask  "stub-test + var"                   "bash tt-var.sh"
run ask  "stub-test + sqlq"                  "bash tt-sqlq.sh"
run ask  "stub-test + subst"                 "bash tt-subst.sh"
run ask  "stub-test + lkp"                   "bash tt-lkp.sh"
run ask  "stub-test + pipero"                "bash tt-pipero.sh"
run ask  "stub-test + deep"                  "bash deep1.sh"
run ask  "stub-test + doc"                   "bash ./tests/tt-doc.sh"
run deny "stub-test + drop"                  "bash tt-drop.sh"
run deny "stub-test + docdrop"               "bash ./tests/tt-docdrop.sh"
run deny "stub-test + select then drop"      "bash ./tests/tt-seldrop.sh"
run deny "stub-test + drop then select"      "bash ./tests/tt-dropsel.sh"
run deny "stub-test + pipedoc"               "bash tt-pipedoc.sh" "$D/sp"
run deny "stub-test + output process substitution on a heredoc" "bash tt-procsub.sh" "$D/sp"
run deny "stub-test + heredoc opener behind a comment" "bash tt-hashdoc.sh" "$D/sp"
run ask  "stub-test + variable holding a sqlcmd command" "bash tt-var2.sh"
run ask  "stub-test + eval of a sqlcmd string" "bash tt-eval.sh"
run ask  "stub-test + which lookup substituted" "bash tt-which.sh"
run_none "stub-test + grep count of a mention substituted" "bash tt-grep.sh"
run ask  "stub-test + sqlcmd text piped to a shell" "bash ./tests/tt-echobash.sh"
run ask  "stub-test + sqlcmd text piped to a shell on the next line" "bash ./tests/tt-echobash2.sh"
run_none "stub-test + pipe to a shell inside a comment" "bash tt-pipecomment.sh"
run_none "stub-test + lookup of several tools" "bash tt-lookups.sh"
run deny "stub-test + escaped heredoc opener" "bash tt-escdoc.sh" "$D/sp"
run ask  "stub-test + variable defaulting to sqlcmd" "bash tt-vardef.sh"
run ask  "stub-test + sqlcmd text in a here-string to a shell" "bash tt-herestr.sh"
run ask  "stub-test + sqlcmd text in a process substitution to a shell" "bash tt-procin.sh"
run_none "stub-test + lookup inside an if" "bash tt-iflookup.sh"
run ask  "stub-test + sqlcmd text in a here-string to a shell with options" "bash tt-shs.sh"
run ask  "stub-test + variable holding a sqlcmd path with a space" "bash tt-spath.sh"
run ask  "stub-test + default expansion as the verb" "bash tt-defverb.sh"
run_none "unresolvable script name in an unparsable script" "bash tt-unres.sh"
# --- The repo's own TeamLead Bash guard parses cleanly: checking or running it never asks
R="${H%/.claude/hooks/guard-destructive-sql.sh}"
run none "syntax check of the lead runner naming the lead guard" "bash -n .claude/lib/team-run-lead.sh" "$R"
run none "syntax check of the lead guard"                        "bash -n .claude/hooks/guard-teamlead-bash.sh" "$R"
run none "direct run of the lead guard"                          "bash .claude/hooks/guard-teamlead-bash.sh" "$R"
# --- #635: a local run of a harness test is no SQL client call
T635="$R/.claude/lib/tests"
mkdir -p "$D/wt/.claude/lib/tests"
for t in team-ask-test.sh delegate-status-test.sh; do
  if [ -f "$T635/$t" ]; then cp "$T635/$t" "$D/wt/.claude/lib/tests/$t"
  else echo 'FAIL #635 a pinned harness test is missing'; fail=1; fi
done
if cmp -s "$T635/team-ask-test.sh" "$D/wt/.claude/lib/tests/team-ask-test.sh" \
  && cmp -s "$T635/delegate-status-test.sh" "$D/wt/.claude/lib/tests/delegate-status-test.sh"; then
  echo 'PASS #635 starter-worktree-shaped copies match'
else echo 'FAIL #635 starter-worktree-shaped copies differ'; fail=1; fi
run_none '#635 team-ask-test relative' 'bash .claude/lib/tests/team-ask-test.sh' "$R"
run_none '#635 team-ask-test absolute' "bash \"$T635/team-ask-test.sh\"" "$R"
run_none '#635 team-ask-test with fixture HOME and TMPDIR, output to a file' \
  "HOME=\"\$(mktemp -d)\" TMPDIR=\"\$(mktemp -d)\" bash \"$T635/team-ask-test.sh\" > \"\$TMPDIR/o.log\" 2>&1" "$R"
run_none '#635 team-ask-test in a starter-worktree-shaped root' "bash \"$D/wt/.claude/lib/tests/team-ask-test.sh\"" "$R"
run_none '#635 delegate-status-test relative' 'bash .claude/lib/tests/delegate-status-test.sh' "$R"
run_none '#635 delegate-status-test absolute' "bash \"$T635/delegate-status-test.sh\"" "$R"
run_none '#635 delegate-status-test with fixture HOME and TMPDIR, output to a file' \
  "HOME=\"\$(mktemp -d)\" TMPDIR=\"\$(mktemp -d)\" bash \"$T635/delegate-status-test.sh\" > \"\$TMPDIR/o.log\" 2>&1" "$R"
run_none '#635 delegate-status-test in a starter-worktree-shaped root' "bash \"$D/wt/.claude/lib/tests/delegate-status-test.sh\"" "$R"
# --- #635: no path relief: an unparsable harness-test-shaped script that writes still asks
printf '%s\nsqlcmd -S s -Q "DELETE FROM dbo.X"\n' "$U" > "$D/wt/.claude/lib/tests/uw-delete.sh"
printf '%s\nsqlcmd -S s <<EOF\nUPDATE dbo.X SET A=1\nEOF\n' "$U" > "$D/wt/.claude/lib/tests/uw-stdin.sh"
printf '%s\nS=sqlcmd; "$S" -Q "UPDATE dbo.X SET A=1"\n' "$U" > "$D/wt/.claude/lib/tests/uw-var.sh"
printf '%s\nsqlcmd -S s -Q "DROP TABLE dbo.X"\n' "$U" > "$D/wt/.claude/lib/tests/uw-drop.sh"
run ask '#635 unparsable harness-test-shaped script with a DELETE asks' 'bash .claude/lib/tests/uw-delete.sh' "$D/wt"
run ask '#635 unparsable harness-test-shaped script with a stdin-fed UPDATE asks' 'bash .claude/lib/tests/uw-stdin.sh' "$D/wt"
run ask '#635 unparsable harness-test-shaped script with a variable-held client asks' 'bash .claude/lib/tests/uw-var.sh' "$D/wt"
run deny '#635 unparsable harness-test-shaped script with a DROP is denied' 'bash .claude/lib/tests/uw-drop.sh' "$D/wt"
exit $fail
