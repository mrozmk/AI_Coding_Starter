#!/usr/bin/env bash
# The PR layer's dispatcher — the one entry point every caller uses: it resolves teams.pr_provider
# to the adapter .claude/lib/team-pr-<provider>.sh (team_pr_adapter, team-profile.sh) and execs it
# with the same arguments.
#
# Usage: bash .claude/lib/team-pr.sh <op> …
#   coords                                   → owner/repo (origin must match teams.github.repo)
#   state <pr> [--identity <source> <target>]
#                                            → the common state document (also for closed/merged
#                                              PRs); with --identity it refuses a fork (exit 3) and
#                                              a PR that is not active on exactly these refs (exit 3)
#   identity <pr> <source branch> <target branch>
#   readiness <pr>                           → {merge, target_sha, merge_sha, source_sha, parents_ok}
#   create --draft|--ready --head <b> --base <b> --title <t> --body-file <f>   → pr=<n>
#   publish <pr> · body-get <pr> · body-set <pr> <file>
#   prs <issue number | KEY>  → [{number,title,state,merged_at,updated_at,merge_commit,head_ref,base_ref,url,relation}]
#   files <pr>                → {pr, files, truncated}
#   merged --base <branch> --since <ISO date> → [{number,merge_commit,head_ref,base_ref,closes,merged_at,title}]
#   by-branch <b>                            → `none` or this repo's PR numbers of head <b>, any state
#   facts                     → {provider, merge_mode: push|host, deny: [TeamLead deny rules], label}
#   url                       → the host URL the prompts name
#   preflight                 → the provider's start problems, one per line (none: no output)
#   facts, url and preflight take no arguments; an adapter refuses a verb it does not implement
#   with the not-offered answer (exit 5). `prs`, `merged` and `body-get` also run on a solo profile (no teams block): they go to the github
#   adapter, which reads the repo itself.
#
# Three roots: the profile is read from $TEAM_PR_PROFILE_ROOT (the main checkout, set by the team
# callers team-mode.md §8a names) or else the working repository's top level; the adapter is the one beside this file; the
# origin and the coordinates are the working directory's.
#
# Never merges, never forces: the contract suite (team-pr-smoke.sh) greps every adapter.
#
# Exit codes: 0 ok · 2 usage/profile/provider · 3 refusal (identity, fork, conflict, ambiguous,
#   published) · 4 recoverable (network, missing merge ref, GitHub still recomputing) ·
#   5 not offered — the last stderr line starts "error: not offered — " (pr_provider none, a verb
#   the adapter does not implement, a solo profile whose origin is no github.com repo).
# A reader takes exit 5 only together with that line as not offered; any other non-zero exit, a bare 5 included (jq exits 5 on an error), is a failed read.
# Bash 3.2 compatible (macOS /bin/bash).
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/team-profile.sh"
root="${TEAM_PR_PROFILE_ROOT:-$(git rev-parse --show-toplevel)}"

die() { echo "error: $2" >&2; exit "$1"; }

pf="$root/.claude/project-profile.json"
case "${1:-}" in prs|merged|body-get) solo_op="$1" ;; *) solo_op= ;; esac
if [ -n "$solo_op" ] && ! { [ -f "$pf" ] && jq -e '.teams | type == "object"' "$pf" >/dev/null 2>&1; }; then
  prov=github  # the solo read-only path is GitHub's; the adapter repeats its own repo detection
else
  team_profile_load "$root"; prov="$TEAM_PR_PROVIDER"
fi
[ "$prov" != none ] \
  || die 5 "not offered — teams.pr_provider=none: the PR layer is off — team-pr.sh needs pr_provider=github"
a="$(team_pr_adapter "$prov")" || exit $?
exec bash "$a" "$@"
