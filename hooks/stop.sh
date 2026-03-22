#!/usr/bin/env bash
# =============================================================================
# hooks/stop.sh
# Fires when Claude finishes a response — checks if there are pending tasks
# Returns exit 2 to keep Claude working if tasks remain
# =============================================================================

INPUT=$(cat)

# avoid infinite loops — Claude sets this when stop hook is active
STOP_HOOK_ACTIVE=$(echo "$INPUT" | jq -r '.stop_hook_active // false')
if [[ "$STOP_HOOK_ACTIVE" == "true" ]]; then
  exit 0
fi

WORKFLOW_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_FILE="$WORKFLOW_DIR/state.json"

# check for pending tasks that haven't been started
PENDING_COUNT=$(jq '[.pending_tasks[]? | select(.status == "pending")] | length' "$STATE_FILE" 2>/dev/null || echo 0)

if [[ "$PENDING_COUNT" -gt 0 ]]; then
  NEXT_TASK=$(jq -r '[.pending_tasks[]? | select(.status == "pending")][0] | "\(.type): \(.description)"' "$STATE_FILE" 2>/dev/null)
  echo "There are $PENDING_COUNT pending tasks. Next: $NEXT_TASK" >&2
  exit 2
fi

exit 0
