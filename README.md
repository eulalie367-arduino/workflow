# Workflow Scheduler

Unified `gh` + `claude` + `gemini` automation system.

## Architecture

```
scheduler.sh              ← main entry point
  ├── gh event polling    ← watches repos for ai-task labeled issues
  ├── route_task()        ← auto-routes to claude or gemini
  ├── run_claude()        ← claude -p with session resume + memory injection
  └── run_gemini()        ← gemini -p for fast/large-context tasks

hooks/
  ├── session-start.sh   ← injects memory + state on every session start
  ├── pre-compact.sh     ← saves summary via gemini before context wiped
  └── stop.sh            ← keeps claude working if pending tasks remain
```

## Quick Start

```bash
# one-off task → auto-routed
./scheduler.sh --route "review the auth module for security issues"

# force claude
./scheduler.sh --claude "design the API for the new feature"

# force gemini (fast, large context)
./scheduler.sh --gemini "summarize all files in src/"

# watch mode (polls gh + runs tasks on interval)
./scheduler.sh --watch

# check what context would be injected
./scheduler.sh --context
```

## Routing Rules

| Keyword in prompt | Engine |
|-------------------|--------|
| summarize, triage, scan, search, list, overview | gemini |
| everything else (code review, debug, refactor, architecture) | claude |

Override with `--claude` or `--gemini` flags.

## GitHub Integration

Add repos to `config.json`:
```json
{ "repos": ["owner/repo1", "owner/repo2"] }
```

Label any issue with `ai-task` → scheduler picks it up, dispatches to claude/gemini, posts result as comment, adds `ai-processed` label.

## Session Continuity (solving "running out of time")

Three mechanisms work together:
1. **`pre-compact.sh` hook** — before Claude's context gets wiped, gemini summarizes the session and saves to `state.json`
2. **`session-start.sh` hook** — on every new/resumed session, injects memory files + last summary + pending tasks
3. **`--resume <id>` in `run_claude()`** — saves session IDs per task, resumes the same conversation thread

## Windows Task Scheduler

```powershell
# Run once as Administrator:
powershell -ExecutionPolicy Bypass -File register-task.ps1
```

Runs `scheduler.sh` every 10 minutes. Adjust interval in `config.json`.

## Files

| File | Purpose |
|------|---------|
| `config.json` | repos, routing rules, schedule, notification settings |
| `state.json` | session IDs, processed events, stats, last summary |
| `tasks/<id>.result` | output from each dispatched task |
| `logs/scheduler.log` | execution log |
