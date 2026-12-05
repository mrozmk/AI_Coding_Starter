#!/usr/bin/env bash
# Offline test of the git address core (#485): the CLI .claude/lib/git_origin.py (parse, redact,
# resolve, pr-link) over the remote forms a self-hosted platform uses, the egress guard reading
# the same core parser (.claude/hooks/lib/git_address.py), and no touched file switching
# certificate checks off. Temp repos only; nothing touches this checkout's profile.
#
# Usage: bash .claude/lib/tests/git-origin-test.sh [root]   (default: this checkout)
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
CLI="$ROOT/.claude/lib/git_origin.py"

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
FAILS=()
N=0
check() {  # check <rc> <case>
  N=$((N + 1))
  if [ "$1" -eq 0 ]; then echo "PASS $2"; else echo "FAIL [$2]"; FAILS+=("$2"); fi
}
finish() {
  [ "${#FAILS[@]}" -eq 0 ] || exit 1
  echo "git-origin-test: OK ($N checks)"
  exit 0
}
go() { python3 -I "$CLI" "$@"; }
jqe() { printf '%s\n' "$1" | jq -e "$2" > /dev/null 2>&1; }
repo() {  # repo <name> <origin url | -> [profile json] → a temp repo dir
  local d="$W/$1"
  mkdir -p "$d/.claude"
  git -C "$d" init -q
  [ "$2" = - ] || git -C "$d" remote add origin "$2"
  [ -z "${3:-}" ] || printf '%s\n' "$3" > "$d/.claude/project-profile.json"
  printf '%s' "$d"
}
resolve() { go resolve --root "$1" 2>/dev/null; }

# ---- parse ----
ok=0
o="$(go parse ssh://git@git.example.com:2222/group/sub/repo.git)" || ok=1
jqe "$o" '.family == "ssh" and .host == "git.example.com" and .port == 2222 and .path == "/group/sub/repo"
  and .transport == "ssh" and .port_explicit == true and .kind == null' || ok=1
check "$ok" "parse: ssh with a port and nested groups"

ok=0
o="$(go parse git@git.example.com:group/sub/repo.git)" || ok=1
jqe "$o" '.family == "ssh" and .host == "git.example.com" and .port == 22 and .path == "group/sub/repo"
  and .transport == "scp" and .port_explicit == false' || ok=1
check "$ok" "parse: scp-style with nested groups"

ok=0
o="$(go parse https://git.example.com:8443/group/sub/repo.git)" || ok=1
jqe "$o" '.family == "https" and .host == "git.example.com" and .port == 8443 and .path == "group/sub/repo"
  and .port_explicit == true' || ok=1
check "$ok" "parse: https with a port and nested groups"

ok=0
o="$(go parse https://ci:s3cr3t@git.example.com/group/sub/repo.git)" || ok=1
jqe "$o" '.family == "https" and .port == 443 and .path == "group/sub/repo" and .port_explicit == false
  and .user == true and .display == "https://git.example.com/group/sub/repo.git"' || ok=1
case "$o" in *s3cr3t*) ok=1 ;; esac
check "$ok" "parse: https with user info"

ok=0
o="$(go parse https://git.example.com:443/g/r.git)" || ok=1
jqe "$o" '.port == 443 and .port_explicit == true' || ok=1
check "$ok" "parse: an explicit default port is flagged"

ok=0
for u in 'ext::ssh -p 2222 h %S' 'svn://h/x' 'C:/x' 'origin' 'https://[::1]/x'; do
  o="$(go parse "$u")"; rc=$?
  [ "$rc" -eq 3 ] && [ -z "$o" ] || ok=1
done
check "$ok" "parse: unreadable and local forms exit 3"

ok=0
kind() { go parse "https://$1/o/r.git" | jq -r '.kind // "null"'; }
[ "$(kind github.com)" = github ] && [ "$(kind ssh.github.com)" = github ] \
  && [ "$(kind bitbucket.org)" = bitbucket ] && [ "$(kind gitlab.com)" = gitlab ] \
  && [ "$(kind dev.azure.com)" = azure-devops ] && [ "$(kind ssh.dev.azure.com)" = azure-devops ] \
  && [ "$(kind org.visualstudio.com)" = azure-devops ] \
  && [ "$(kind git.example.com)" = null ] && [ "$(kind gitlab.example.com)" = null ] || ok=1
check "$ok" "parse: public hosts are named, others are not"

# ---- the guard reads the same parser ----
ok=0
python3 -I -c "
import sys
sys.dont_write_bytecode = True
sys.path.insert(0, '$ROOT/.claude/hooks/lib')
import guard_team_egress_ask as g, git_address as a
assert g.git_address is a.git_address and g.UNREADABLE is a.UNREADABLE
assert a.git_address('ssh://git@git.example.com:2222/group/sub/repo.git') == ('ssh', 'git.example.com', 2222, '/group/sub/repo')
assert a.git_address('git@git.example.com:group/sub/repo.git') == ('ssh', 'git.example.com', 22, 'group/sub/repo')
assert a.git_address('https://git.example.com:8443/group/sub/repo.git') == ('https', 'git.example.com', 8443, 'group/sub/repo')
assert a.git_address('https://ci:s3cr3t@git.example.com/group/sub/repo.git') == ('https', 'git.example.com', 443, 'group/sub/repo')
" 2>/dev/null || ok=1
check "$ok" "guard: the egress guard uses the same parser"

# ---- redact ----
ok=0
[ "$(go redact https://u:p@h/x)" = "https://h/x" ] || ok=1
[ "$(go redact git@h:g/r.git)" = "git@h:g/r.git" ] || ok=1
[ "$(go redact deploy@h:g/r.git)" = "h:g/r.git" ] || ok=1
[ "$(printf 'fatal: unable to access https://u:tok@h/x/\n' | go redact -)" = "fatal: unable to access https://h/x/" ] || ok=1
[ "$(go redact https://ci:part@rest@h.example/g/r.git)" = "https://h.example/g/r.git" ] || ok=1
check "$ok" "redact: user info is removed, git@ is kept"

# ---- resolve ----
GL_WEB='{"scheme":"https","host":"git.example.com","port":8443}'
R10="$(repo r10 ssh://git@git.example.com:2222/group/sub/repo.git "{\"git_host\":\"gitlab\",\"git_web\":$GL_WEB}")"
ok=0
o="$(resolve "$R10")" || ok=1
jqe "$o" '.kind == "gitlab" and .web == "https://git.example.com:8443" and .path == "group/sub/repo"
  and .source == "profile" and .auth_ok == true' || ok=1
check "$ok" "resolve: recorded gitlab address"

ok=0
o="$(resolve "$(repo r11 git@github.com:o/r.git)")" || ok=1
jqe "$o" '.kind == "github" and .web == "https://github.com" and .path == "o/r" and .source == "public-host"' || ok=1
check "$ok" "resolve: public host needs no record"

R12="$(repo r12 git@git.example.com:group/sub/repo.git '{"git_host":"gitlab"}')"
ok=0
o="$(resolve "$R12")" || ok=1
jqe "$o" '.web == null and .auth_ok == false' || ok=1
check "$ok" "resolve: legacy self-hosted profile has no web"

R13="$(repo r13 git@git.example.com:group/sub/repo.git "{\"git_host\":\"other\",\"git_web\":$GL_WEB}")"
ok=0
o="$(resolve "$R13")" || ok=1
jqe "$o" '.kind == "other" and .web == null' || ok=1
check "$ok" "resolve: another platform"

ok=0
o="$(resolve "$(repo r14 git@git.example.com:g/r.git '{"git_host":"none","git_web":{"scheme":"https","host":"other.example.com","port":null}}')")" || ok=1
jqe "$o" '.kind == null and .web == null and .source == "none"' || ok=1
check "$ok" "resolve: an orphaned git_web is ignored"

BBDC='{"git_host":"bitbucket-dc","git_web":{"scheme":"https","host":"bb.example.com","port":null}}'
R15="$(repo r15 https://bb.example.com/scm/PROJ/repo.git "$BBDC")"
ok=0
o="$(resolve "$R15")" || ok=1
jqe "$o" '.path == "PROJ/repo" and .web == "https://bb.example.com"' || ok=1
o="$(resolve "$(repo r15s ssh://git@bb.example.com:7999/scm/repo.git "$BBDC")")" || ok=1
jqe "$o" '.path == "scm/repo"' || ok=1
check "$ok" "resolve: bitbucket-dc drops scm/"

ok=0
o="$(resolve "$(repo r15b git@bitbucket.org:o/r.git '{"git_host":"gitlab"}')")" || ok=1
jqe "$o" '.web == null and .auth_ok == false' || ok=1
check "$ok" "resolve: a recorded kind never borrows another platform's host"

ok=0
o="$(resolve "$(repo r16 git@git.example.com:g/r.git '{"git_host":"gitlab","git_web":{"scheme":"http","host":"git.example.com","port":8080}}')")"; rc=$?
[ "$rc" -eq 0 ] && jqe "$o" '.auth_ok == false and .web == "http://git.example.com:8080"' || ok=1
check "$ok" "resolve: http web address is not a token destination"

ok=0
o="$(resolve "$(repo r17 git@git.example.com:g/r.git '{"git_host":"gitlab","git_web":{"scheme":"https","host":"evil.example.net","port":null}}')")" || ok=1
jqe "$o" '.auth_ok == false' || ok=1
check "$ok" "resolve: a foreign web host is not a token destination"

ok=0
i=0
for gw in '{"scheme":"https","host":"h/x"}' '{"scheme":"ftp","host":"h"}' '{"scheme":"https","host":"u@h"}' '{"scheme":"https","host":"h","port":70000}'; do
  i=$((i + 1))
  d="$(repo "r18$i" git@git.example.com:g/r.git "{\"git_host\":\"gitlab\",\"git_web\":$gw}")"
  err="$(go resolve --root "$d" 2>&1 > /dev/null)"; rc=$?
  [ "$rc" -eq 2 ] && case "$err" in "git_origin: git_web"*) true ;; *) false ;; esac || ok=1
done
check "$ok" "resolve: an invalid git_web exits 2"

ok=0
o="$(resolve "$(repo r19 -)")"; rc=$?
[ "$rc" -eq 0 ] && jqe "$o" '.kind == null and .path == null' || ok=1
check "$ok" "resolve: no origin"

ok=0
o="$(resolve "$(repo r20a git@github.com:mrozmk/AI_Coding_Starter.git)")" || ok=1
jqe "$o" '.path == "mrozmk/AI_Coding_Starter"' || ok=1
check "$ok" "resolve: a github path keeps its spelling"

# ---- pr-link ----
ok=0
o="$(go pr-link --source 'feat/a&b' --dest main --root "$R10")" || ok=1
[ "$o" = 'https://git.example.com:8443/group/sub/repo/-/merge_requests/new?merge_request%5Bsource_branch%5D=feat%2Fa%26b&merge_request%5Btarget_branch%5D=main' ] || ok=1
check "$ok" "pr-link: gitlab keeps the port, the nested path and encodes branches"

ok=0
o="$(go pr-link --source fix/x --dest main --root "$R15")" || ok=1
[ "$o" = 'https://bb.example.com/projects/PROJ/repos/repo/pull-requests?create&sourceBranch=refs%2Fheads%2Ffix%2Fx&targetBranch=refs%2Fheads%2Fmain' ] || ok=1
check "$ok" "pr-link: bitbucket-dc project form"

ok=0
for d in "$R12" "$R13"; do
  o="$(go pr-link --source a --dest main --root "$d" 2>/dev/null)"; rc=$?
  [ "$rc" -eq 1 ] && [ -z "$o" ] || ok=1
done
check "$ok" "pr-link: no link without a web address"

# ---- certificate checks ----
ok=0
T=""
for f in .claude/hooks/lib/git_address.py .claude/lib/git_origin.py .claude/skills/pr-comments/references/pr-api.sh \
         .claude/commands/pr-create.md .claude/commands/push.md .claude/commands/setup/start.md; do
  [ -f "$ROOT/$f" ] || ok=1
  T="$T $ROOT/$f"
done
# shellcheck disable=SC2086
! grep -nE -- '--insecure|GIT_SSL_NO_VERIFY|sslVerify|verify=False|CERT_NONE|curl[^#\n]* -k( |$)' $T || ok=1
check "$ok" "no touched file switches certificate checks off"

finish
