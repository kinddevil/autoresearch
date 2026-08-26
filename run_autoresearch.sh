#!/usr/bin/env bash
#
# run_autoresearch.sh — launch an autonomous LLM agent on the 1BRC
# performance-tuning program defined in program.md.
#
# Usage:
#   ./run_autoresearch.sh --track java            # tune the Java implementation
#   ./run_autoresearch.sh --track rust            # tune the Rust implementation
#   ./run_autoresearch.sh --track rust --tag aug25 --rows 100000000
#
# Options:
#   --track java|rust   (required) which implementation the agent tunes
#   --tag <tag>         run tag; default: today's date, e.g. aug25
#   --rows <n>          rows to generate if measurements.txt is missing
#                       (default 1000000000; ~13 GB and a few minutes)
#   --agent <cmd>       agent CLI to launch (default: claude)
#   --dry-run           do the preflight only, print the kickoff prompt, don't launch
#
set -euo pipefail

AUTORESEARCH_DIR="$(cd "$(dirname "$0")" && pwd)"
ONEBRC_DIR="/Users/yichen/project/llm/1brc"
PROGRAM_MD="$AUTORESEARCH_DIR/program.md"

TRACK=""
TAG="$(date +%b%d | tr '[:upper:]' '[:lower:]')"   # e.g. aug25
ROWS=1000000000
AGENT="claude"
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --track)   TRACK="$2"; shift 2 ;;
    --tag)     TAG="$2"; shift 2 ;;
    --rows)    ROWS="$2"; shift 2 ;;
    --agent)   AGENT="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) grep '^#' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)"; exit 1 ;;
  esac
done

if [[ "$TRACK" != "java" && "$TRACK" != "rust" ]]; then
  echo "Error: --track must be 'java' or 'rust'"; exit 1
fi

BRANCH="autoresearch/${TAG}-${TRACK}"
echo "== autoresearch 1BRC =="
echo "   track:   $TRACK"
echo "   branch:  $BRANCH"
echo "   target:  $ONEBRC_DIR"
echo

# ---------- preflight ----------
cd "$ONEBRC_DIR"

[[ -f "$PROGRAM_MD" ]] || { echo "Error: $PROGRAM_MD not found"; exit 1; }
command -v java >/dev/null || { echo "Error: java not on PATH"; exit 1; }
if [[ "$TRACK" == "rust" ]]; then
  command -v cargo >/dev/null || { echo "Error: cargo not on PATH"; exit 1; }
fi

if ! git diff --quiet || ! git diff --cached --quiet; then
  echo "Error: 1brc working tree is dirty — commit or stash first."; exit 1
fi
if git rev-parse --verify --quiet "$BRANCH" >/dev/null; then
  echo "Error: branch $BRANCH already exists — pick a different --tag."; exit 1
fi

echo "-- building 1brc (./mvnw clean verify) ..."
./mvnw -q clean verify

if [[ ! -f measurements.txt ]]; then
  echo "-- generating measurements.txt ($ROWS rows) ..."
  ./create_measurements.sh "$ROWS"
else
  echo "-- measurements.txt exists ($(du -h measurements.txt | cut -f1))"
fi

if [[ ! -f expected_output.txt ]]; then
  echo "-- creating correctness reference (naive baseline, slow) ..."
  ./calculate_average.sh > expected_output.txt
else
  echo "-- expected_output.txt exists"
fi

git checkout -b "$BRANCH"
[[ -f results.tsv ]] || printf 'commit\tbest_seconds\tavg_seconds\tstatus\tdescription\n' > results.tsv
echo "-- branch $BRANCH created, results.tsv initialized"

# ---------- launch agent ----------
PROMPT="Read ${PROGRAM_MD} and follow it exactly. Setup is already done for you:
- track: ${TRACK}
- branch: ${BRANCH} (already created and checked out in ${ONEBRC_DIR})
- measurements.txt, expected_output.txt, and results.tsv already exist.
Complete the remaining setup steps yourself: the track-specific scaffolding
(step 6) and initializing the tracked EXPERIMENTS.md journal (step 8).
Establish the baseline, then enter the experiment loop. Do not ask for
confirmation — run autonomously until interrupted."

LOG="$ONEBRC_DIR/autoresearch_${TAG}_${TRACK}.log"

if [[ "$DRY_RUN" == "1" ]]; then
  echo; echo "-- dry run: would launch '$AGENT' in $ONEBRC_DIR with prompt:"
  echo; echo "$PROMPT"
  exit 0
fi

echo
echo "-- launching agent ($AGENT); log: $LOG"
echo "   stop it anytime with Ctrl+C — progress persists in results.tsv and git."
echo

# --dangerously-skip-permissions: required for unattended looping (the agent
# edits code, commits, and runs builds all night). Only use on a machine and
# repo you trust it with.
exec "$AGENT" --dangerously-skip-permissions \
  --add-dir "$AUTORESEARCH_DIR" \
  -p "$PROMPT" \
  2>&1 | tee "$LOG"
