#!/usr/bin/env bash
# =============================================================================
# hooks/session-start.sh
# Fires on SessionStart — injects workflow state + memory into the session
# Also handles post-compaction re-injection (matcher: "compact")
# =============================================================================

WORKFLOW_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_FILE="$WORKFLOW_DIR/state.json"
MEMORY_DIR="$HOME/.claude/projects/C--Users-patrick/memory"

# build the context injection message
CONTEXT=""

# load memory files
if [[ -d "$MEMORY_DIR" ]]; then
  for f in "$MEMORY_DIR"/*.md; do
    [[ -f "$f" ]] || continue
    NAME=$(basename "$f" .md)
    CONTENT=$(cat "$f")
    CONTEXT+="[$NAME]\n$CONTENT\n\n"
  done
fi

# inject previous session summary if exists
LAST_SUMMARY=$(jq -r '.last_summary // empty' "$STATE_FILE" 2>/dev/null)
if [[ -n "$LAST_SUMMARY" ]]; then
  CONTEXT+="[Previous Session Summary]\n$LAST_SUMMARY\n\n"
fi

# inject pending tasks
PENDING=$(jq -r '.pending_tasks[]? | "• \(.type): \(.description)"' "$STATE_FILE" 2>/dev/null)
if [[ -n "$PENDING" ]]; then
  CONTEXT+="[Pending Tasks]\n$PENDING\n\n"
fi

# inject stats
STATS=$(jq -r '"claude_calls=\(.stats.claude_calls) gemini_calls=\(.stats.gemini_calls) tasks_completed=\(.stats.tasks_completed)"' "$STATE_FILE" 2>/dev/null)
if [[ -n "$STATS" ]]; then
  CONTEXT+="[Session Stats] $STATS\n"
fi

if [[ -n "$CONTEXT" ]]; then
  echo -e "$CONTEXT"
fi

exit 0
