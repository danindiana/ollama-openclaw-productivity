#!/usr/bin/env bash
# ollama_openclaw_pipeline.sh
# Full pipeline: openclaw room search → Ollama qualitative analysis → ranked markdown report.
#
# Usage: ./ollama_openclaw_pipeline.sh [--top N] [--model MODEL] [--prompt "query"]
#
# Defaults: top 20 listings, ministral-3:8b for analysis, Austin room search prompt.

set -euo pipefail

# ── paths ─────────────────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DELEGATE="/home/jeb/Documents/claude_creations/2026-03-27_181510_1774653310_ollama-delegate/delegate.sh"
OPENCLAW_VENV="/home/jeb/Documents/claude_creations/2026-05-11T215840-openclaw-housing-suite/openclaw-housing-suite/.venv/bin/activate"
OLLAMA_API="${OLLAMA_HOST:-http://localhost:11434}"

# ── defaults ──────────────────────────────────────────────────────────────────
TOP_N=20
ANALYSIS_MODEL="ministral-3:8b"
BATCH_SIZE=5
# shellcheck disable=SC2016
SEARCH_PROMPT='Austin TX room, converted garage, or mother-in-law suite. Month-to-month preferred. Pet-friendly for two small dogs. All bills paid or utilities included. Under $1000/month. Posted in last 14 days.'

# ── argument parsing ──────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case "$1" in
        --top)    TOP_N="${2:?--top requires N}";           shift 2 ;;
        --model)  ANALYSIS_MODEL="${2:?--model requires MODEL}"; shift 2 ;;
        --prompt) SEARCH_PROMPT="${2:?--prompt requires string}"; shift 2 ;;
        *)        printf 'Unknown arg: %s\n' "$1" >&2; exit 1 ;;
    esac
done

if ! [[ "$TOP_N" =~ ^[0-9]+$ ]] || [[ "$TOP_N" -le 0 ]]; then
    printf 'Error: --top must be a positive integer (got: %s)\n' "$TOP_N" >&2
    exit 1
fi

# ── color helpers ─────────────────────────────────────────────────────────────
G=$'\033[32m'; Y=$'\033[33m'; C=$'\033[36m'; B=$'\033[1m'; N=$'\033[0m'
log()  { printf '%s[pipeline]%s %s\n' "$C" "$N" "$*" >&2; }
ok()   { printf '%s[ok]%s %s\n'       "$G" "$N" "$*" >&2; }
warn() { printf '%s[warn]%s %s\n'     "$Y" "$N" "$*" >&2; }
die()  { printf '%s[ERROR]%s %s\n'    "$B" "$N" "$*" >&2; exit 1; }

# ── preflight ─────────────────────────────────────────────────────────────────
log "Preflight checks..."
[[ -f "$DELEGATE"      ]] || die "delegate.sh not found: $DELEGATE"
[[ -f "$OPENCLAW_VENV" ]] || die "openclaw venv not found: $OPENCLAW_VENV"
command -v jq &>/dev/null  || die "jq not found in PATH (sudo apt install jq)"
curl -sf --max-time 5 "$OLLAMA_API/api/tags" > /dev/null \
    || die "Ollama not reachable at $OLLAMA_API"
ok "All preflight checks passed"

# ── activate openclaw venv ────────────────────────────────────────────────────
log "Activating openclaw-housing-suite venv..."
# shellcheck disable=SC1090
source "$OPENCLAW_VENV"

# ── run openclaw search ───────────────────────────────────────────────────────
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
WORK_DIR="$SCRIPT_DIR/run_$TIMESTAMP"
mkdir -p "$WORK_DIR"

RAW_JSON="$WORK_DIR/rooms_raw.json"
log "Running openclaw-housing-suite search-rooms (30-90s — fetches 20 Craigslist cities)..."
openclaw-housing-suite search-rooms \
    --prompt "$SEARCH_PROMPT" \
    --output-json "$RAW_JSON"
ok "Search complete → $RAW_JSON"

TOTAL_FOUND=$(jq '.items | length' "$RAW_JSON")
log "Found $TOTAL_FOUND listings total"

# ── index listings — search-rooms auto-indexes, this is a silent no-op top-up ──
# Redirect all output: progress bars would spam if 0 new listings found (common)
if openclaw-housing-suite index-listings "$RAW_JSON" >/dev/null 2>&1; then
    ok "Semantic index updated"
else
    warn "index-listings failed (nomic-embed-text may not be pulled) — semantic-search unavailable"
fi

# ── extract top N by score, deduplicating by URL ─────────────────────────────
log "Extracting top $TOP_N listings by score (deduplicating by URL)..."
TOP_JSON="$WORK_DIR/rooms_top${TOP_N}.json"
jq --argjson n "$TOP_N" \
    '[.items | unique_by(.url) | unique_by(.title) | sort_by(-.score) | .[:$n] | .[] |
      {title, url, price, score, reasons, description, source,
       pet_friendly, month_to_month, bills_paid, internet_included}]' \
    "$RAW_JSON" > "$TOP_JSON"

ACTUAL=$(jq 'length' "$TOP_JSON")
log "Extracted $ACTUAL listings for analysis"

# ── batch analysis through Ollama ─────────────────────────────────────────────
log "Sending listings to $ANALYSIS_MODEL in batches of $BATCH_SIZE..."
ANALYSES_DIR="$WORK_DIR/analyses"
mkdir -p "$ANALYSES_DIR"

BATCH_NUM=0
for (( START=0; START<ACTUAL; START+=BATCH_SIZE )); do
    END=$(( START + BATCH_SIZE - 1 ))
    BATCH_NUM=$(( BATCH_NUM + 1 ))
    BATCH_FILE="$ANALYSES_DIR/batch_${BATCH_NUM}.txt"

    SHOWN_END=$(( END + 1 > ACTUAL ? ACTUAL : END + 1 ))
    log "Batch $BATCH_NUM: listings $((START+1))–${SHOWN_END} of $ACTUAL..."

    BATCH_TEXT=$(jq -r --argjson s "$START" --argjson e "$END" \
        '.[$s:($e+1)] | to_entries[] |
         "### Listing \(.key + 1)\n" +
         "Title: \(.value.title)\n" +
         "Price: $\(.value.price // "?")\n" +
         "Source: \(.value.source)\n" +
         "Pet-friendly: \(.value.pet_friendly)\n" +
         "Month-to-month: \(.value.month_to_month)\n" +
         "Bills paid: \(.value.bills_paid)\n" +
         "Score: \(.value.score)\n" +
         "Reasons: \(.value.reasons | join(", "))\n" +
         "URL: \(.value.url)\n"' \
        "$TOP_JSON")

    PROMPT="You are a housing analyst. Review these Austin rental listings and write a 2-3 sentence qualitative assessment for each. Note red flags, green flags, or notable features not captured by the algorithmic score. Be concise and practical.

$BATCH_TEXT"

    # --wait: let Ollama finish any active generation (e.g. nomic-embed-text from indexing)
    # before swapping to the analysis model — avoids WARN on first batch only
    printf '%s' "$PROMPT" \
        | "$DELEGATE" --quiet --wait "$ANALYSIS_MODEL" - \
        > "$BATCH_FILE"

    ok "Batch $BATCH_NUM complete → $BATCH_FILE"
done

# ── assemble final markdown report ────────────────────────────────────────────
REPORT="$SCRIPT_DIR/report_${TIMESTAMP}.md"
log "Assembling report → $REPORT"

{
    printf '# Austin Housing Search Report\n\n'
    printf '**Generated:** %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')"
    printf '**Search prompt:** %s\n' "$SEARCH_PROMPT"
    printf '**Analysis model:** %s\n' "$ANALYSIS_MODEL"
    printf '**Total listings found:** %s\n' "$TOTAL_FOUND"
    printf '**Listings analyzed:** %s\n\n' "$ACTUAL"
    printf '%s\n\n' '---'
    printf '## Top Listings (ranked by algorithmic score)\n\n'

    jq -r 'to_entries[] |
        "### \(.key + 1). \(.value.title)\n" +
        "- **Price:** $\(.value.price // "?")/mo  |  **Score:** \(.value.score)  |  **Source:** \(.value.source)\n" +
        "- Pets: \(.value.pet_friendly)  |  M2M: \(.value.month_to_month)  |  Bills paid: \(.value.bills_paid)\n" +
        "- **URL:** \(.value.url)\n" +
        "- **Scored reasons:** \(.value.reasons | join(", "))\n"' \
        "$TOP_JSON"

    printf '\n---\n\n'
    printf '## Qualitative Analysis (%s)\n\n' "$ANALYSIS_MODEL"

    for f in "$ANALYSES_DIR"/batch_*.txt; do
        [[ -f "$f" ]] || continue
        cat "$f"
        printf '\n'
    done

    printf '%s\n\n' '---'
    printf '## Query the Semantic Index\n\n'
    printf '```bash\n'
    printf 'source %s\n' "$OPENCLAW_VENV"
    printf 'openclaw-housing-suite index-stats\n'
    printf 'openclaw-housing-suite semantic-search --query "pet-friendly all bills paid"\n'
    printf 'openclaw-housing-suite semantic-search --query "month-to-month under %s800"\n' '$'
    printf '```\n'

} > "$REPORT"

ok "Report written: $REPORT"
printf '\n%sPipeline complete.%s\n' "$B" "$N"
printf '  Work dir:  %s\n' "$WORK_DIR"
printf '  Report:    %s\n\n' "$REPORT"
