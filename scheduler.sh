#!/usr/bin/env bash
# =============================================================================
# workflow/scheduler.sh — gh + claude + gemini unified scheduler
# =============================================================================
# Usage:
#   ./scheduler.sh                  # run once
#   ./scheduler.sh --watch          # poll loop (interval from config)
#   ./scheduler.sh --task "prompt"  # run a one-off task
#   ./scheduler.sh --route "prompt" # route to claude or gemini and run
# =============================================================================

set -euo pipefail

WORKFLOW_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_FILE="$WORKFLOW_DIR/state.json"
CONFIG_FILE="$WORKFLOW_DIR/config.json"
CONTEXT_DIR="$WORKFLOW_DIR/context"
TASKS_DIR="$WORKFLOW_DIR/tasks"
LOG_FILE="$WORKFLOW_DIR/logs/scheduler.log"
MEMORY_DIR="$HOME/.claude/projects/C--Users-patrick/memory"

mkdir -p "$WORKFLOW_DIR/logs" "$TASKS_DIR" "$CONTEXT_DIR"

# ── logging ──────────────────────────────────────────────────────────────────
log() { echo "[$(date '+%H:%M:%S')] $*" | tee -a "$LOG_FILE"; }
log_json() { echo "[$(date '+%H:%M:%S')] $*" >> "$LOG_FILE"; }

# ── state helpers ─────────────────────────────────────────────────────────────
state_get() { jq -r ".$1 // empty" "$STATE_FILE" 2>/dev/null; }
state_set() {
  local key="$1" val="$2"
  local tmp=$(mktemp)
  jq ".$key = $val" "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
}
state_append() {
  local key="$1" val="$2"
  local tmp=$(mktemp)
  jq ".$key += [$val]" "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
}
config_get() { jq -r ".$1 // empty" "$CONFIG_FILE" 2>/dev/null; }

# ── context builder ───────────────────────────────────────────────────────────
build_context() {
  local context=""

  # inject memory files if enabled
  if [[ "$(config_get 'context.inject_memory')" == "true" ]] && [[ -d "$MEMORY_DIR" ]]; then
    local memory_content=""
    for f in "$MEMORY_DIR"/*.md; do
      [[ -f "$f" ]] || continue
      local name
      name=$(basename "$f" .md)
      memory_content+="### $name\n$(cat "$f")\n\n"
    done
    if [[ -n "$memory_content" ]]; then
      context+="## Memory Context\n$memory_content\n"
    fi
  fi

  # inject pending tasks from state
  local pending
  pending=$(jq -r '.pending_tasks[]? | "- \(.type): \(.description)"' "$STATE_FILE" 2>/dev/null)
  if [[ -n "$pending" ]]; then
    context+="## Pending Tasks\n$pending\n\n"
  fi

  # inject last session summary if exists
  local last_summary
  last_summary=$(state_get 'last_summary')
  if [[ -n "$last_summary" ]]; then
    context+="## Previous Session Summary\n$last_summary\n\n"
  fi

  echo -e "$context"
}

# ── router ────────────────────────────────────────────────────────────────────
# Decides whether to use claude or gemini based on task type keyword matching
route_task() {
  local prompt="$1"
  local task_type="${2:-}"
  local lower_prompt
  lower_prompt=$(echo "$prompt $task_type" | tr '[:upper:]' '[:lower:]')

  # gemini triggers: fast / large context / scan / triage
  local gemini_keywords=("summarize" "triage" "scan" "large_file" "quick" "search" "grep" "find" "list" "overview")
  for kw in "${gemini_keywords[@]}"; do
    if echo "$lower_prompt" | grep -qw "$kw"; then
      echo "gemini"
      return
    fi
  done

  # default to claude for complex reasoning
  echo "claude"
}

# ── claude runner ─────────────────────────────────────────────────────────────
run_claude() {
  local prompt="$1"
  local task_id="${2:-}"
  local context
  context=$(build_context)

  local full_prompt
  if [[ -n "$context" ]]; then
    full_prompt="$context\n---\n$prompt"
  else
    full_prompt="$prompt"
  fi

  local model
  model=$(config_get 'routing.claude.model')
  model="${model:-sonnet}"

  local effort
  effort=$(config_get 'routing.claude.effort')
  effort="${effort:-high}"

  # check for existing session to resume
  local session_id
  session_id=$(jq -r ".sessions[\"$task_id\"] // empty" "$STATE_FILE" 2>/dev/null)

  local args=(-p "$full_prompt" --model "$model" --effort "$effort" --output-format json)

  if [[ -n "$session_id" ]]; then
    log "Resuming Claude session $session_id for task $task_id"
    args+=(--resume "$session_id")
  fi

  log "Running Claude [model=$model effort=$effort]"

  local result
  result=$(claude "${args[@]}" 2>>"$LOG_FILE") || {
    log "Claude failed — retrying without resume"
    result=$(claude -p "$full_prompt" --model "$model" --output-format json 2>>"$LOG_FILE")
  }

  local new_session_id
  new_session_id=$(echo "$result" | jq -r '.session_id // empty')
  local output
  output=$(echo "$result" | jq -r '.result // empty')

  # save session ID for future resume
  if [[ -n "$new_session_id" && -n "$task_id" ]]; then
    local tmp=$(mktemp)
    jq ".sessions[\"$task_id\"] = \"$new_session_id\"" "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
    log "Saved session $new_session_id for task $task_id"
  fi

  # update stats
  state_set 'stats.claude_calls' "$(( $(state_get 'stats.claude_calls') + 1 ))"

  echo "$output"
}

# ── gemini runner ─────────────────────────────────────────────────────────────
run_gemini() {
  local prompt="$1"
  local context
  context=$(build_context)

  local full_prompt
  if [[ -n "$context" ]]; then
    full_prompt="$context\n---\n$prompt"
  else
    full_prompt="$prompt"
  fi

  local model
  model=$(config_get 'routing.gemini.model')
  model="${model:-gemini-2.5-pro}"

  log "Running Gemini [model=$model]"

  local result
  result=$(gemini -p "$full_prompt" --model "$model" 2>>"$LOG_FILE") || {
    log "Gemini failed"
    echo ""
    return 1
  }

  state_set 'stats.gemini_calls' "$(( $(state_get 'stats.gemini_calls') + 1 ))"
  echo "$result"
}

# ── task dispatcher ───────────────────────────────────────────────────────────
dispatch() {
  local prompt="$1"
  local task_id="${2:-$(date +%s)}"
  local force_engine="${3:-}"   # "claude" | "gemini" | "" (auto)

  local engine
  if [[ -n "$force_engine" ]]; then
    engine="$force_engine"
  else
    engine=$(route_task "$prompt")
  fi

  log "Dispatching task $task_id → $engine"

  local result
  case "$engine" in
    claude) result=$(run_claude "$prompt" "$task_id") ;;
    gemini) result=$(run_gemini "$prompt") ;;
    *)      log "Unknown engine: $engine"; return 1 ;;
  esac

  # save result
  echo "$result" > "$TASKS_DIR/$task_id.result"
  state_set 'stats.tasks_completed' "$(( $(state_get 'stats.tasks_completed') + 1 ))"
  state_set 'last_run' "\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\""

  echo "$result"
}

# ── github event processor ────────────────────────────────────────────────────
process_gh_events() {
  local repos=()
  mapfile -t repos < <(config_get 'repos[]' 2>/dev/null || echo "")

  if [[ ${#repos[@]} -eq 0 ]] || [[ -z "${repos[0]}" ]]; then
    log "No repos configured — skipping gh event polling"
    return 0
  fi

  for repo in "${repos[@]}"; do
    log "Checking events for $repo"
    process_repo_events "$repo"
  done
}

process_repo_events() {
  local repo="$1"

  # check for unprocessed issues labeled "ai-task"
  local issues
  issues=$(gh issue list --repo "$repo" --label "ai-task" --json number,title,body,labels --limit 20 2>>"$LOG_FILE") || return 0

  echo "$issues" | jq -c '.[]' | while read -r issue; do
    local num title body
    num=$(echo "$issue" | jq -r '.number')
    title=$(echo "$issue" | jq -r '.title')
    body=$(echo "$issue" | jq -r '.body')

    local event_id="${repo}#${num}"

    # skip already processed
    if jq -e ".processed_events | index(\"$event_id\")" "$STATE_FILE" > /dev/null 2>&1; then
      continue
    fi

    log "Processing issue $event_id: $title"

    local prompt="GitHub Issue #$num in $repo\nTitle: $title\n\n$body\n\nPlease analyze this issue and provide a solution or implementation plan."
    local result
    result=$(dispatch "$prompt" "issue_${repo//\//_}_$num")

    # post result as comment
    if [[ -n "$result" ]] && [[ "$(config_get 'notifications.gh_comment')" == "true" ]]; then
      gh issue comment "$num" --repo "$repo" --body "**AI Analysis:**\n\n$result" 2>>"$LOG_FILE" || true

      # add processed label
      local label
      label=$(config_get 'notifications.label_processed')
      gh issue edit "$num" --repo "$repo" --add-label "${label:-ai-processed}" 2>>"$LOG_FILE" || true
    fi

    # mark as processed
    state_append 'processed_events' "\"$event_id\""
  done
}

# ── save state before compaction ──────────────────────────────────────────────
save_pre_compact_state() {
  local summary
  summary=$(run_gemini "Summarize the current work session in 3-5 bullet points. Focus on: what was accomplished, what's in progress, what's next. Be concise." 2>/dev/null || echo "State save failed")

  state_set 'last_summary' "$(echo "$summary" | jq -Rs '.')"
  log "Pre-compact state saved"
}

# ── watch mode ────────────────────────────────────────────────────────────────
watch_mode() {
  local interval_min
  interval_min=$(config_get 'schedule.interval_minutes')
  interval_min="${interval_min:-10}"
  local interval_sec=$(( interval_min * 60 ))

  log "Starting watch mode (interval: ${interval_min}m)"
  while true; do
    local hour
    hour=$(date +%H)
    local start end
    start=$(config_get 'schedule.active_hours.start')
    end=$(config_get 'schedule.active_hours.end')
    start="${start:-0}"; end="${end:-24}"

    if (( hour >= start && hour < end )); then
      process_gh_events || log "gh event processing failed"
    else
      log "Outside active hours ($start-$end), skipping"
    fi

    sleep "$interval_sec"
  done
}

# ── entry point ───────────────────────────────────────────────────────────────
main() {
  local mode="${1:-run}"

  case "$mode" in
    --watch)
      watch_mode
      ;;
    --task)
      dispatch "${2:-}" "" "claude"
      ;;
    --route)
      dispatch "${2:-}"
      ;;
    --gemini)
      run_gemini "${2:-}"
      ;;
    --claude)
      run_claude "${2:-}"
      ;;
    --save-state)
      save_pre_compact_state
      ;;
    --context)
      build_context
      ;;
    run|*)
      process_gh_events
      ;;
  esac
}

main "$@"
