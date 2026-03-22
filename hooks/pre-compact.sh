#!/usr/bin/env bash
# =============================================================================
# hooks/pre-compact.sh
# Fires before context compaction — saves a summary so it can be re-injected
# after compaction via the SessionStart(compact) hook
# =============================================================================

WORKFLOW_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_FILE="$WORKFLOW_DIR/state.json"

INPUT=$(cat)
TRANSCRIPT_PATH=$(echo "$INPUT" | jq -r '.transcript_path // empty')

# use gemini for fast summarization (cheap + large context window)
if [[ -n "$TRANSCRIPT_PATH" ]] && command -v gemini &>/dev/null; then
  SUMMARY=$(tail -c 20000 "$TRANSCRIPT_PATH" \
    | gemini -p "Summarize this conversation in 5 bullet points. Focus on: what was built, key decisions, current state, what's next. Be extremely concise." \
    2>/dev/null) || SUMMARY="Context compacted — summary unavailable"
else
  SUMMARY="Context compacted at $(date '+%Y-%m-%d %H:%M')"
fi

# save to state
TMP=$(mktemp)
jq ".last_summary = $(echo "$SUMMARY" | jq -Rs '.')" "$STATE_FILE" > "$TMP" \
  && mv "$TMP" "$STATE_FILE"

exit 0
