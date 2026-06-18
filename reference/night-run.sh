#!/usr/bin/env bash
# REFERENCE SKELETON — not a working script. Shows the night-shift essence:
# 3-phase model tiering + resume-by-artifact + push-to-Telegram delivery.
# Triggered by cron at a few slots overnight. Fill in <PLACEHOLDERS>.
set -uo pipefail

WORKSPACE="$HOME/workspace"
INBOX="$WORKSPACE/<path>/jobs/queue"        # daytime: you drop briefs here (markdown)
RT="$HOME/night-shift-runtime"              # runtime state, OUTSIDE git
QUEUE="$RT/queue"; DONE="$RT/done"; OUT="$RT/output"; LOG="$RT/logs"
LOCK="$RT/run.lock"
TG="<path>/tg-send.sh"                       # your helper: `tg-send text|doc ...`
MAX_ATTEMPTS=3

# The cost lever: heavy gather/scrape on a CHEAP model; synthesis on an
# EXPENSIVE one that reads ONLY distilled notes (small context = cheap absolute).
MODEL_GATHER="${MODEL_GATHER:-sonnet}"
MODEL_SYNTH="${MODEL_SYNTH:-opus}"
MODEL_WRITE="${MODEL_WRITE:-sonnet}"
PERM="--dangerously-skip-permissions"

# Auth for headless claude. cron does NOT load systemd EnvironmentFile, so export
# your key/token explicitly here (e.g. read CLAUDE_CODE_OAUTH_TOKEN from a file).
# export CLAUDE_CODE_OAUTH_TOKEN="$(cat <secret-file>)"   # or ANTHROPIC_API_KEY

mkdir -p "$QUEUE" "$DONE" "$OUT" "$LOG"

# 1. Single run at a time — no slot overlap.
exec 9>"$LOCK"; flock -n 9 || { echo "already running"; exit 0; }

# 2. Fresh inbox, then copy not-yet-done briefs into the runtime queue.
cd "$WORKSPACE" && git pull --ff-only origin main >/dev/null 2>&1 || true
for spec in "$INBOX"/*.md; do
  [ -e "$spec" ] || continue
  slug="$(basename "$spec" .md)"
  [ -e "$DONE/$slug" ] && continue
  cp -n "$spec" "$QUEUE/$slug.md"
done

# 3. Oldest job + attempt counter.
job="$(ls -1 "$QUEUE"/*.md 2>/dev/null | sort | head -1)"
[ -z "$job" ] && { echo "queue empty"; exit 0; }
slug="$(basename "$job" .md)"
att="$(cat "$QUEUE/.$slug.attempts" 2>/dev/null || echo 0)"; att=$((att+1))
echo "$att" > "$QUEUE/.$slug.attempts"

notes="$OUT/$slug.notes.md"     # phase 1 artifact
synth="$OUT/$slug.synth.md"     # phase 2 artifact
report="$OUT/$slug.md"          # phase 3 artifact
log="$LOG/$slug.log"

run_phase() {  # $1=model $2=timeout $3=prompt
  timeout "$2" claude -p "$3" --model "$1" $PERM >>"$log" 2>&1
}

# 4. Pipeline with resume-by-artifact: a phase whose output already exists is skipped,
#    so a crashed run continues in the next cron slot instead of restarting.
code=0
[ -s "$notes" ] || { run_phase "$MODEL_GATHER" 75m \
  "GATHER phase. Read brief: $job. Do ALL search/scrape along its axes. Do NOT write the
   final report. Write raw structured notes (facts, numbers, source + confidence each) to $notes."; code=$?; }

[ "$code" -eq 0 ] && [ -s "$notes" ] && [ ! -s "$synth" ] && { run_phase "$MODEL_SYNTH" 30m \
  "SYNTHESIS phase. Read brief $job and notes $notes. NO new searches. Verify shaky numbers,
   drop promo sources, build conclusions. Write structured synthesis to $synth."; code=$?; }

[ "$code" -eq 0 ] && [ -s "$synth" ] && { run_phase "$MODEL_WRITE" 20m \
  "WRITE phase. Read $job, $notes, $synth. Compose the FINAL report to $report.
   Print as the LAST stdout line exactly: SUMMARY: <2-3 sentences>"; code=$?; }

# 5. Success = final phase ok + non-empty report + a SUMMARY line.
summary="$([ "$code" -eq 0 ] && [ -s "$report" ] && grep -m1 '^SUMMARY:' "$log" | sed 's/^SUMMARY:[[:space:]]*//')"

if [ -n "$summary" ]; then
  touch "$DONE/$slug"; rm -f "$job" "$QUEUE/.$slug.attempts" "$notes" "$synth"
  "$TG" text "✅ Done: $slug
$summary"
  "$TG" doc "$report" "Full report: $slug"
else
  # Keep notes/synth — next slot resumes from where this died.
  [ "$att" -ge "$MAX_ATTEMPTS" ] && { touch "$DONE/$slug"; rm -f "$job" "$QUEUE/.$slug.attempts"; \
    "$TG" text "❌ $slug failed ($att/$MAX_ATTEMPTS, final)"; } \
  || "$TG" text "⚠️ $slug failed (attempt $att/$MAX_ATTEMPTS). Retrying next slot."
fi

# --- cron (crontab, with TZ set to your zone) --------------------------------
#   30 23 * * *  /path/night-run.sh   # primary
#    0  2 * * *  /path/night-run.sh   # retry / 2nd job
#   10  4 * * *  /path/night-run.sh   # safety net — just AFTER subscription token refresh
