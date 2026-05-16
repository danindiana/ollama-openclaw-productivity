# ollama-openclaw-productivity

**Host:** worlock (RTX 5080 + RTX 3080, ~26.5 GB VRAM combined)

Productivity workflow scripts wiring dual-GPU local Ollama inference,
[openclaw-housing-suite](https://github.com/danindiana/openclaw-housing-suite)
(Craigslist room search + FAISS semantic index), and the
[ollama-delegate](https://github.com/danindiana/ollama-delegate) toolkit together.
No cloud services required — all inference on-device.

---

## Scripts

| File | Purpose |
|------|---------|
| `ollama_openclaw_pipeline.sh` | Full pipeline: Craigslist search → URL+title dedup → batched Ollama analysis → ranked markdown report |
| `ollama_planning_workflow.sh` | deepseek-r1:14b structured planning from a goal (stdin or positional arg); strips `<think>` blocks |
| `productivity_patterns.md` | Reference doc: model selection, delegate.sh patterns, openclaw integration, GPU tips, known gotchas |

---

## Dependencies (worlock paths)

| Component | Path |
|-----------|------|
| delegate.sh | `~/Documents/claude_creations/2026-03-27_181510_1774653310_ollama-delegate/delegate.sh` |
| openclaw venv | `~/Documents/claude_creations/2026-05-11T215840-openclaw-housing-suite/openclaw-housing-suite/.venv` |
| creatui | `/usr/local/bin/creatui` |
| Ollama API | `http://localhost:11434` |

---

## Quick Start

```bash
chmod +x ollama_openclaw_pipeline.sh ollama_planning_workflow.sh
```

### Full pipeline (search + analyze + report)
```bash
./ollama_openclaw_pipeline.sh
# Output: report_YYYYMMDD_HHMMSS.md in this directory
```

Flags:
```
--top N        Analyze top N deduplicated listings (default: 20)
--model MODEL  Ollama model for analysis (default: ministral-3:8b)
--prompt "..."  Override the room-search query
```

Smoke test — 5 listings, one Ollama batch call, ~60s total:
```bash
./ollama_openclaw_pipeline.sh --top 5
```

### Plan a task with deepseek-r1:14b
```bash
echo "migrate the openclaw scraper to Playwright async" \
  | ./ollama_planning_workflow.sh

# Watch reasoning chain live:
./ollama_planning_workflow.sh --stream "design a nightly backup for the FAISS index"

# Override model:
./ollama_planning_workflow.sh --model devstral:24b "write a Python class for..."
```

### Query the semantic housing index
The index accumulates across pipeline runs at `~/.local/share/openclaw-housing/`.
```bash
source ~/Documents/claude_creations/2026-05-11T215840-openclaw-housing-suite/openclaw-housing-suite/.venv/bin/activate
openclaw-housing-suite index-stats
openclaw-housing-suite semantic-search --query "pet-friendly all bills paid under \$900"
openclaw-housing-suite semantic-search --query "month-to-month studio Austin"
```

### Browse all claude_creations projects
```bash
creatui
```

---

## Requirements Check

```bash
# Ollama reachable
curl -sf http://localhost:11434/api/tags | jq '.models | length'

# Which models are warm
curl -s http://localhost:11434/api/ps | jq '.models[].name'

# openclaw venv intact
source ~/Documents/claude_creations/2026-05-11T215840-openclaw-housing-suite/openclaw-housing-suite/.venv/bin/activate && openclaw-housing-suite --help

# nomic-embed-text for semantic index (pull if missing)
ollama list | grep nomic-embed-text || ollama pull nomic-embed-text
```

---

## What the pipeline produces

```
run_YYYYMMDD_HHMMSS/
  rooms_raw.json        All 1498 listings from 20 Craigslist cities
  rooms_topN.json       Top N deduplicated (by URL + title) listings
  analyses/
    batch_1.txt         Ollama qualitative analysis for listings 1–5
    batch_2.txt         ...
report_YYYYMMDD_HHMMSS.md   Final ranked report with scores + AI commentary
```

---

## Known gotchas

See `productivity_patterns.md` § "Known Behaviors / Gotchas" for full details.

Quick summary:
- `search-rooms` auto-indexes during the run — explicit `index-listings` call is a silent no-op
- `jq unique_by` re-sorts by the dedup key — always dedup before `sort_by(-.score)`
- `printf '---\n'` fails in bash — use `printf '%s\n' '---'`
- Add `--wait` to `delegate.sh` calls after heavy indexing to let Ollama finish model swap
- deepseek-r1 `<think>` stripping needs an empty-output fallback
