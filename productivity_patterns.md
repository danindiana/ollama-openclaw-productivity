# Productivity Patterns Reference

worlock dual-GPU Ollama + openclaw-housing-suite + delegate.sh

---

## Model Quick-Pick

| Task | Model | VRAM | Notes |
|------|-------|------|-------|
| Planning / reasoning | `deepseek-r1:14b` | ~9 GB | Always emits `<think>` block — strip with awk in scripts |
| Fast Q&A / pipeline analysis | `ministral-3:8b` | ~6 GB | No think block; best for scripted batch pipelines |
| Higher-quality analysis | `ministral-3:14b` | ~9 GB | Slower than :8b, noticeably more nuanced |
| Code generation (best) | `devstral:24b` | ~14 GB | Strongest code model available; use `--stream` for long outputs |
| Code (fast iteration) | `qwen2.5-coder:14b` | ~9 GB | Reliable; good for short iterative completions |
| Sysadmin / shell Q&A | `nemotron-terminal-14b` | ~9 GB | Warning: loops on abstract/meta-prompts; use deepseek-r1 for those |
| Large reasoning | `deepseek-r1:32b` | ~19 GB | Spans both GPUs; ~30-60s cold load |
| Embeddings | `nomic-embed-text` | ~274 MB | Required by openclaw index-listings; stays warm cheaply |

`OLLAMA_MAX_LOADED_MODELS=2`, `OLLAMA_KEEP_ALIVE=60m`, `OLLAMA_NUM_PARALLEL=1`

---

## delegate.sh Patterns

Define once at the top of any script:
```bash
DELEGATE="/home/jeb/Documents/claude_creations/2026-03-27_181510_1774653310_ollama-delegate/delegate.sh"
```

### Capture output (batch mode — default)
```bash
RESULT=$(printf '%s' "$PROMPT" | "$DELEGATE" --quiet ministral-3:8b -)
```

### Strip deepseek-r1 think block
```bash
RAW=$(printf '%s' "$PROMPT" | "$DELEGATE" --quiet deepseek-r1:14b -)
PLAN=$(printf '%s\n' "$RAW" | awk '/<\/think>/{found=1; next} found')
# Defensive fallback if </think> never appeared:
[[ -z "$PLAN" ]] && PLAN="$RAW"
```

### Interactive streaming (watch tokens live)
```bash
printf '%s' "$SPEC" | "$DELEGATE" --stream devstral:24b -
```

### Stdin pipe for file content (never use $() substitution for large files)
```bash
cat large_logfile.txt | "$DELEGATE" --quiet ministral-3:8b -
```

### Warm-hit batching (keep same model hot across calls)
```bash
# Good: all deepseek calls first, then switch to code model once
printf '%s' "$goal1" | "$DELEGATE" --quiet deepseek-r1:14b -
printf '%s' "$goal2" | "$DELEGATE" --quiet deepseek-r1:14b -
printf '%s' "$spec"  | "$DELEGATE" --stream devstral:24b -
```

### Wait for Ollama to be idle before loading a large model
```bash
"$DELEGATE" --wait deepseek-r1:32b "your prompt here"
```

### Check what is currently warm
```bash
curl -s http://localhost:11434/api/ps | jq '.models[] | {name, size_vram}'
```

---

## openclaw Integration Patterns

```bash
VENV="/home/jeb/Documents/claude_creations/2026-05-11T215840-openclaw-housing-suite/openclaw-housing-suite/.venv/bin/activate"
```

Always activate before any `openclaw-housing-suite` command:
```bash
source "$VENV"
```

### Search and capture JSON
```bash
openclaw-housing-suite search-rooms \
    --prompt "Austin room, pet-friendly, under \$900/mo" \
    --output-json results.json
```

### Build semantic index (accumulates across runs — persistent operator memory)
```bash
openclaw-housing-suite index-listings results.json
# Index stored at: ~/.local/share/openclaw-housing/
# Requires nomic-embed-text: ollama pull nomic-embed-text
```

> **Note:** `search-rooms` auto-indexes during the search run. Calling `index-listings`
> explicitly afterward is a safe no-op (duplicates are skipped) but redirect output
> to `/dev/null` or you'll see a redundant progress bar.

### Query the index by natural language
```bash
openclaw-housing-suite semantic-search --query "all bills paid near downtown"
openclaw-housing-suite semantic-search --query "month-to-month pet-friendly under \$800" --top-k 10
openclaw-housing-suite index-stats
```

### Extract top N listings by score (for piping to Ollama)
```bash
jq --argjson n 20 \
  '[.items | sort_by(-.score) | .[:$n] | .[]]' \
  results.json > top20.json
# Note: use --argjson (integer), not --arg (string) for slice indices
```

### Find second-chance apartment locators
```bash
openclaw-housing-suite find-locators --output-json locators.json
```

---

## GPU-Aware Workflow Tips

**Current config** (`/etc/systemd/system/ollama.service.d/override.conf`):
- `CUDA_VISIBLE_DEVICES=0,1` — both GPUs visible
- `OLLAMA_MAX_LOADED_MODELS=2` — creatui uses this for dual-model parallel summarization
- `OLLAMA_NUM_PARALLEL=1` — requests queue, no concurrent generation
- `OLLAMA_KEEP_ALIVE=60m` — warm window after last use

**Model swap cost (approximate)**:

| Model size | Cold load | Warm hit |
|------------|-----------|----------|
| 4–8 B | 5–15 s | ~0 s |
| 14 B | 15–25 s | ~0 s |
| 24 B | 25–45 s | ~0 s |
| 32 B | 30–60 s | ~0 s |

**VRAM budget:** ~26.5 GB total. `deepseek-r1:32b` (~19 GB) fits; `nemotron-terminal-32b` (~28 GB) does not.

**GPU utilization snapshot:**
```bash
nvidia-smi --query-gpu=index,name,utilization.gpu,memory.used,memory.total \
           --format=csv,noheader,nounits
```

**Ollama peek (from delegate toolkit):**
```bash
~/Documents/claude_creations/2026-03-27_181510_1774653310_ollama-delegate/peek.sh
```

---

## Known Behaviors / Gotchas (discovered during testing)

**bash printf with format strings starting with `-`**
`printf '---\n'` fails with `printf: --: invalid option` in bash — the built-in
option parser sees `--` before the format string reaches it. Always use:
```bash
printf '%s\n' '---'    # not printf '---\n'
```

**`search-rooms` auto-indexes during the search run.**
The index progress bar and "Indexed N new listings" message in search-rooms output
are from openclaw's built-in indexer, not your explicit `index-listings` call.
Calling `index-listings` right after is a safe no-op (all are "skipped as duplicates")
but redirect to `/dev/null` to suppress the redundant progress bar.

**Craigslist top-N listings often contain duplicates.**
Posters re-list the same room to stay visible — same title, slightly different URL IDs.
Filter with `unique_by(.url)` and `unique_by(.title)` — but apply BOTH before
`sort_by(-.score)`, because jq's `unique_by` always re-sorts by the dedup key,
destroying any prior order. Correct pipeline:
```jq
unique_by(.url) | unique_by(.title) | sort_by(-.score) | .[:N]
```

**delegate.sh emits WARN on model swap.**
`[ollama-delegate] WARN: Different model '...' is loaded` is informational, not an error.
The request is queued and will succeed after the swap. Add `--wait` to your call if you
need strict ordering.

**`deepseek-r1` think-block edge case.**
If the model returns a very short response without `</think>`, the awk strip idiom
produces empty output. Always add a fallback: `[[ -z "$STRIPPED" ]] && printf '%s\n' "$RAW"`.

---

## Workflow Reference Card

| Workflow | Command |
|----------|---------|
| Full search + analyze + report | `./ollama_openclaw_pipeline.sh [--top 20] [--model ministral-3:8b]` |
| Planning from stdin | `echo "goal" \| ./ollama_planning_workflow.sh` |
| Planning with streaming | `./ollama_planning_workflow.sh --stream "goal"` |
| Browse projects (TUI) | `creatui` |
| Manual room search | `source "$VENV" && openclaw-housing-suite search-rooms --prompt "..." --output-json out.json` |
| Query semantic index | `source "$VENV" && openclaw-housing-suite semantic-search --query "..."` |
| Index stats | `source "$VENV" && openclaw-housing-suite index-stats` |
| Check warm models | `curl -s localhost:11434/api/ps \| jq '.models[].name'` |
| Quick delegate | `printf '%s' "question" \| "$DELEGATE" --quiet ministral-3:8b -` |
| Peek at Ollama state | `peek.sh` |
