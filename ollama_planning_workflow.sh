#!/usr/bin/env bash
# ollama_planning_workflow.sh
# Read a goal, produce a structured step-by-step plan via deepseek-r1:14b.
# Think blocks are stripped in batch mode; visible in --stream mode.
#
# Usage:
#   echo "migrate scraper to Playwright async" | ./ollama_planning_workflow.sh
#   ./ollama_planning_workflow.sh "refactor pipeline to add parallelism"
#   ./ollama_planning_workflow.sh --stream "design a nightly backup for the FAISS index"
#   ./ollama_planning_workflow.sh --model devstral:24b "write a Python class for..."

set -euo pipefail

# ── paths ─────────────────────────────────────────────────────────────────────
DELEGATE="/home/jeb/Documents/claude_creations/2026-03-27_181510_1774653310_ollama-delegate/delegate.sh"
OLLAMA_API="${OLLAMA_HOST:-http://localhost:11434}"
PLAN_MODEL="deepseek-r1:14b"
STREAM=0
GOAL_ARG=""

# ── argument parsing ──────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case "$1" in
        --stream) STREAM=1; shift ;;
        --model)  PLAN_MODEL="${2:?--model requires a model name}"; shift 2 ;;
        *)        GOAL_ARG="$1"; shift ;;
    esac
done

# Accept goal from positional arg or stdin pipe
if [[ -n "$GOAL_ARG" ]]; then
    GOAL="$GOAL_ARG"
elif [[ ! -t 0 ]]; then
    GOAL="$(cat)"
else
    printf 'Usage:\n' >&2
    printf '  echo "goal" | %s\n' "$0" >&2
    printf '  %s "goal"\n' "$0" >&2
    printf '  %s --stream "goal"\n' "$0" >&2
    exit 1
fi

[[ -z "$GOAL" ]] && { printf 'Error: empty goal\n' >&2; exit 1; }

# ── preflight ─────────────────────────────────────────────────────────────────
[[ -f "$DELEGATE" ]] \
    || { printf 'Error: delegate.sh not found: %s\n' "$DELEGATE" >&2; exit 1; }
curl -sf --max-time 5 "$OLLAMA_API/api/tags" > /dev/null \
    || { printf 'Error: Ollama not reachable at %s\n' "$OLLAMA_API" >&2; exit 1; }

# ── build prompt ──────────────────────────────────────────────────────────────
PROMPT="You are a technical planning assistant on worlock, a Linux workstation with:
- AMD Ryzen 9 5950X, 128 GB RAM
- RTX 5080 (16 GB VRAM) + RTX 3080 (10 GB VRAM) — dual-GPU Ollama at localhost:11434
- Python 3.13, Rust toolchain, bash/zsh
- openclaw-housing-suite (Craigslist room search, FAISS semantic indexing)
- delegate.sh (Ollama delegation wrapper with --stream, --wait, --quiet, stdin pipe)
- creatui (Ratatui TUI for project browsing with dual-GPU parallel summarization)
- Available Ollama models: deepseek-r1:14b, devstral:24b, qwen2.5-coder:14b, ministral-3:8b, ministral-3:14b

Produce a concise, numbered, actionable step-by-step plan for the following goal.
Each step: one sentence max. Include a verification step at the end. No preamble.

Goal: $GOAL"

# ── invoke model ──────────────────────────────────────────────────────────────
printf '\033[36m=== Plan: %s ===\033[0m\n\n' "$GOAL" >&2

if [[ "$STREAM" -eq 1 ]]; then
    # Streaming: think blocks visible in real time (useful for watching reasoning)
    printf '%s' "$PROMPT" | "$DELEGATE" --stream "$PLAN_MODEL" -
else
    # Batch: strip <think>...</think> block, print only the plan
    RAW=$(printf '%s' "$PROMPT" | "$DELEGATE" --quiet "$PLAN_MODEL" -)
    STRIPPED=$(printf '%s\n' "$RAW" | awk '/<\/think>/{found=1; next} found')
    # Defensive fallback: if awk stripped everything (no </think> emitted), print raw
    if [[ -z "$STRIPPED" ]]; then
        printf '%s\n' "$RAW"
    else
        printf '%s\n' "$STRIPPED"
    fi
fi
