#!/usr/bin/env bash
# The Supervisor's Operator cards as skeletons: every head, number, label, stage, row and count
# filled from the files the contract names; the plain-language cells are ‹…› placeholders, and a
# `-- fill from (not part of the card) --` block after the card lists the raw sources for them.
# Usage: bash .claude/lib/team-card.sh [--main <dir>] decision <team> d-<n>
#        bash .claude/lib/team-card.sh [--main <dir>] merge-policy <team>
#        bash .claude/lib/team-card.sh [--main <dir>] start b<n> | finish b<n>
#        bash .claude/lib/team-card.sh [--main <dir>] due
#   decision: a TeamLead's pending decision (the clone's runs/<run>/decisions/d-<n>.md).
#   merge-policy: the enforced merge stop of the team's anchored run (its open or held card).
#   start / finish: a batch of the day plan's `## Batches` (.agents/team/day-plan.md); finish
#   reads the batch gate through `batch-gate.sh due --format json`.
#   due: one `card due: <card> — <render command>` line per card due now (a `decision` message in
#   the Supervisor's inbox, a batch whose start or finish card is due); silent otherwise.
#   e.g. bash .claude/lib/team-card.sh decision theta d-3
# Run from the main checkout. Read-only: writes nothing.
# Exit: 0 card printed · 1 unreadable input (missing clone, decision, batch or a broken line) ·
#   2 usage · 3 no card due (not pending, delegated, batch not due). `due` always exits 0.
# Contract: .agents/reference/roles/supervisor.md → Decision cards (Merge-policy card), Batch cards
set -euo pipefail

usage() { sed -n '5,14p' "$0" | sed 's/^# \{0,1\}//; s/^Usage:/usage:/' >&2; exit 2; }
HERE="$(cd "$(dirname "$0")" && pwd)"
MAIN=""
if [ "${1:-}" = --main ]; then [ $# -ge 2 ] || usage; MAIN="$2"; shift 2; fi
[ $# -ge 1 ] || usage
VERB="$1"; shift
if [ -z "$MAIN" ]; then
  MAIN="$(git rev-parse --show-toplevel 2>/dev/null)" || { [ "$VERB" = due ] && exit 0; echo "error: not in a checkout" >&2; exit 2; }
  if [ -f "$MAIN/.agents/team/team.json" ]; then
    [ "$VERB" = due ] && exit 0
    echo "error: team clone — pass --main <main checkout>" >&2; exit 2
  fi
fi
PY="$HERE/team_card.py"

case "$VERB" in
  due)
    [ $# -eq 0 ] || usage
    python3 -I "$PY" due --inbox "$MAIN/.agents/team/inbox/Supervisor/new" \
      --plan "$MAIN/.agents/team/day-plan.md" 2>/dev/null || true
    exit 0 ;;
  decision)
    [ $# -eq 2 ] || usage
    team="$1" id="$2"
    [[ "$id" =~ ^d-[0-9]+$ ]] || { echo "error: decision id '$id' must be d-<n>" >&2; exit 2; }
    . "$HERE/team-lib.sh"
    . "$HERE/team-modes.sh"
    team_check_name "$team" || exit 2
    team_profile_load "$MAIN"
    TD="$(team_clone_dir "$team" "$MAIN")/.agents/team" || exit 1
    [ -f "$TD/team.json" ] || { echo "error: no team clone for $team" >&2; exit 1; }
    [ "$(jq -r .team "$TD/team.json")" = "$team" ] || { echo "error: the clone at $TD is not team $team" >&2; exit 1; }
    RUN="$(cat "$TD/run" 2>/dev/null || true)"
    [ -n "$RUN" ] || { echo "error: no run in $TD/run" >&2; exit 1; }
    MODE="$(team_mode "$TD/team.json")" || exit 1
    STAGES="$(team_mode_roles "$MODE" "${TD%/.agents/team}")"
    RUNNING="$(jq -r '.role // empty' "$TD/session.json" 2>/dev/null || true)"
    exec python3 -I "$PY" decision --file "$TD/runs/$RUN/decisions/$id.md" --team "$team" --id "$id" \
      --ticket "$(jq -r '.ticket // ""' "$TD/team.json")" --ticket-json "$TD/ticket.json" \
      --mode "$MODE" --stages "$STAGES" --running "$RUNNING" ;;
  merge-policy)
    [ $# -eq 1 ] || usage
    team="$1"
    . "$HERE/team-lib.sh"
    team_check_name "$team" || exit 2
    team_profile_load "$MAIN"
    TD="$(team_clone_dir "$team" "$MAIN")/.agents/team" || exit 1
    [ -f "$TD/team.json" ] || { echo "error: no team clone for $team" >&2; exit 1; }
    # The record follows the anchored run (the evaluator's rule), never the clone's own run file.
    RUN="$(jq -r '.run // ""' "$MAIN/.agents/team/anchors/$team.json" 2>/dev/null || true)"
    [[ "$RUN" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "error: team $team has no anchored run" >&2; exit 1; }
    exec python3 -I "$PY" merge-policy --record "$MAIN/.agents/team/merge-policy/$team-$RUN.json" --team "$team" \
      --ticket "$(jq -r '.ticket // ""' "$TD/team.json")" --ticket-json "$TD/ticket.json" ;;
  start|finish)
    [ $# -eq 1 ] || usage
    [[ "$1" =~ ^b[0-9]+$ ]] || { echo "error: batch id '$1' must be b<n>" >&2; exit 2; }
    ARGS=(--plan "$MAIN/.agents/team/day-plan.md" --batch "$1" --now "$(date +%H:%M)")
    # Titles come from this machine's clones; without a teams profile there are none.
    while IFS= read -r d; do
      [ -n "$d" ] && ARGS+=(--clone "$d")
    done < <( { . "$HERE/team-lib.sh" && team_clone_dirs "$MAIN"; } 2>/dev/null || true)
    if [ "$VERB" = finish ]; then
      ARGS+=(--merge-policy "$MAIN/.agents/team/merge-policy")
      ARGS+=(--gates-json "$(bash "$HERE/batch-gate.sh" -C "$MAIN" due --format json 2>/dev/null || true)")
      while IFS='=' read -r g repo; do
        [ -n "$g" ] || continue
        case "$repo" in /*) ;; *) repo="$MAIN/$repo" ;; esac
        ARGS+=(--gate-repo "$g=$repo")
      done < <(jq -r '.teams.batch_gate.gates // {} | to_entries[] | "\(.key)=\(.value.repo // "")"' \
        "$MAIN/.claude/project-profile.json" 2>/dev/null || true)
    fi
    exec python3 -I "$PY" "$VERB" "${ARGS[@]}" ;;
  *) usage ;;
esac
