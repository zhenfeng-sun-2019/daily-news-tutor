# daily-news-tutor

A privacy-first, zero-server **AI Daily News Digest & Mandarin/Japanese Shadowing** application.

> **Core design principle:** *Cloud AI prepares today's lesson. Local AI evaluates your voice.*

---

## Overview

`daily-news-tutor` turns daily information overload into a calm, 3-minute habit:
1. **Concise Daily Digest** — Automatically aggregates neutral, non-political Chinese news from verified RSS feeds and summarizes the day's key facts in plain Chinese.
2. **Daily Reading & Shadowing Practice** — Picks 1 headline per day, generates a short core sentence plus a ~300-character pure Chinese summary, and synthesizes standard news-anchor audio (normal speed, slow speed, and full summary).
3. **Privacy-First Roadmap** — Audio evaluation (pronunciation, F0 pitch curve, DTW tone comparison) is designed to run **100% on-device** so learner voice recordings never leave the user's phone.

### Daily Content Quota (V1)
- **Top 5 Hottest News** (`top_5_news`) — 30-second overview of the day
- **Domain Picks** (`domains`) — up to 3 items per active domain (`business`, `lifestyle`, `culture_sports`; `tech_ai` slot reserved)
- **Top 5 Trending Keywords** (`top_5_keywords`) — each paired with a 1-sentence plain explanation
- **1 Daily Practice Card** (`daily_practice`) — 1 short core sentence (15–25 chars), ~300-char pure Chinese summary (no pinyin/Japanese/English glosses), 1 pronunciation tip, and 3 MP3 audio tracks

---

## Tech & Data Stack

| Layer | Technology | Purpose |
| --- | --- | --- |
| **Language & Runtime** | Python 3.11 | Pipeline orchestration, RSS ingestion, AI curation, TTS generation |
| **RSS & Parsing** | `feedparser`, `requests`, `PyYAML` | Fetch XML feeds, strip HTML tags, deduplicate, enforce 72-hour freshness filter |
| **LLM SDK (Primary)** | `google-genai` | Structured JSON curation, 2-layer content filtering, rewriting, and summary generation |
| **LLM SDK (Optional)** | `openai` | Optional OpenAI-compatible provider switch via `LLM_PROVIDER=openai` |
| **TTS Engine (V1)** | `edge-tts` | Zero-cost neural news-anchor Mandarin speech synthesis (no extra API key required) |
| **Config & Env** | `python-dotenv` | Local `.env` loading (`.env` is gitignored) |
| **Automation & CI** | GitHub Actions | Scheduled twice-daily batch runs (`06:00` and `17:00` JST) + manual `workflow_dispatch` |
| **Data & Audio Storage (V1)** | Git-backed static files (`data/`) | Zero-server JSON (`latest.json`, `archive/`, `debug_raw.json`) and overwritten `audio/latest-*.mp3` |
| **Viewer Frontend (V1)** | Vanilla HTML / CSS / JS (`viewer/index.html`) | Zero-dependency responsive viewer reading from GitHub raw or local `data/`, with audio bar and hidden `Debug` drawer |

*(V1 uses GitHub repository storage for \$0 fixed server cost. Storage is intentionally decoupled so Cloudflare R2, Alibaba Cloud OSS, or Tencent COS can be plugged in later for commercial scale or direct China mainland delivery.)*

---

## APIs & External Data Sources

### 1. News Sources (Verified Live China News HTTPS RSS)
Only titles and short snippets are read (no full-article scraping). Political, diplomatic, military, and sensitive hard-news channels are excluded at the source level.

| Domain | Feed Name | Endpoint |
| --- | --- | --- |
| `business` | 中国新闻网-财经 | `https://www.chinanews.com.cn/rss/finance.xml` |
| `lifestyle` | 中国新闻网-生活 | `https://www.chinanews.com.cn/rss/life.xml` |
| `lifestyle` | 中国新闻网-教育 | `https://www.chinanews.com.cn/rss/edu.xml` |
| `culture_sports` | 中国新闻网-文娱 | `https://www.chinanews.com.cn/rss/culture.xml` |
| `culture_sports` | 中国新闻网-体育 | `https://www.chinanews.com.cn/rss/sports.xml` |

*Feeds tested and excluded during verification (2026-12-28):* Xinhuanet legacy XML feeds (missing `pubDate`, stale archive entries), China News health feed (`jk.xml`, frozen at 2026-03-06), EEO official feeds (`404` / GB18030 without `pubDate`), and public `rsshub.app` routes (`403 Forbidden`).

### 2. LLM API
- **Primary:** Google **Gemini API** (via Google AI Studio, `GEMINI_API_KEY` stored in GitHub Repository Secrets)
  - Default model: `gemini-3.5-flash-lite` (migrated from deprecated `gemini-2.5-flash`)
  - Built-in resilience: exponential backoff retry (`4s → 12s`) on transient `503 / 429 / UNAVAILABLE / RESOURCE_EXHAUSTED` errors, plus automatic fallback chain: `gemini-3.5-flash-lite` → `gemini-3.1-flash-lite` → `gemini-3.8-flash`
- **Optional:** Any OpenAI-compatible API (`LLM_PROVIDER=openai`, `OPENAI_API_KEY`, `OPENAI_MODEL`, `OPENAI_BASE_URL`)

### 3. Text-to-Speech (TTS) API
- **V1:** Microsoft Edge Neural TTS via `edge-tts`
  - Default voice: `zh-CN-YunyangNeural` (standard Mandarin news-anchor voice; configurable via `TTS_VOICE`)
  - Generated files (overwritten each run to keep the repo small):
    - `data/audio/latest-normal.mp3` — core practice sentence (`+0%` rate)
    - `data/audio/latest-slow.mp3` — core practice sentence (`-25%` rate)
    - `data/audio/latest-summary.mp3` — ~300-character pure Chinese summary (`+0%` rate)
- *Commercial upgrade path:* Replace `_synthesize()` in `scripts/audio_f0.py` with a licensed commercial TTS API (e.g., Azure Speech Services, Gemini TTS, or ElevenLabs).

---

## Content Compliance & Copyright Safeguards

1. **No full-article scraping** — consumes only RSS headlines and short snippets.
2. **Original rewriting** — LLM synthesizes new, concise plain-Chinese summaries and practice sentences rather than copying verbatim source text, while retaining clickable source links.
3. **Two-layer filtering** — whitelisted non-political feeds + strict LLM semantic filtering (excludes politics, diplomacy, military, religion, ideology, sensitive controversies, major disasters, and strongly negative news).
4. **Secret hygiene** — `.env` is ignored by `.gitignore`; cloud keys live exclusively in GitHub Actions encrypted **Repository secrets**.

---

## Project Structure

```text
daily-news-tutor/
├── .github/workflows/daily.yml   # Twice-daily schedule (06:00 & 17:00 JST) + manual trigger
├── config/
│   └── sources.yaml              # Whitelisted RSS feeds & freshness rules (max_age_hours: 72)
├── scripts/
│   ├── fetch_rss.py              # RSS fetching, HTML stripping, deduplication, freshness check
│   ├── curate_ai.py              # Filtering, original summaries, retry/fallback LLM client
│   ├── audio_f0.py               # Standard/slow/summary TTS generation (F0 curve planned next)
│   └── main.py                   # Pipeline entry point & JSON validation/output
├── data/
│   ├── latest.json               # Latest daily digest (read by viewer & future mobile app)
│   ├── debug_raw.json            # Full raw RSS candidates for the hidden Debug drawer
│   ├── archive/                  # Daily JSON snapshots (YYYY-MM-DD.json)
│   └── audio/                    # latest-normal.mp3, latest-slow.mp3, latest-summary.mp3
├── viewer/
│   └── index.html                # Local/GitHub viewer with audio bar & hidden Debug menu
├── .env.example
├── .gitignore
└── requirements.txt
```

---

## Quick Start

### Local Testing

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

# 1. Test RSS fetching only (no API key required)
python scripts/main.py --mock

# 2. Run full pipeline (RSS -> Gemini -> TTS)
cp .env.example .env
# Add your GEMINI_API_KEY in .env
python scripts/main.py
```

Open `viewer/index.html` in a browser:
- Select **`GitHub 最新`** to pull directly from `raw.githubusercontent.com`.
- Select **`本地 data/`** when testing local runs (if `file://` blocks `fetch`, run `python3 -m http.server 8000` in the repo root and open `http://localhost:8000/viewer/`).
- Click **`Debug`** (top-right dashed button) to open the hidden drawer displaying all raw RSS candidates, domain counts, timestamps, and original source links.

### GitHub Actions Schedule
- **Morning edition:** `0 21 * * *` (UTC `21:00` = **06:00 JST** / 05:00 CST)
- **Evening edition:** `0 8 * * *` (UTC `08:00` = **17:00 JST** / 16:00 CST)
- **Manual trigger:** Actions → **Daily News Digest** → **Run workflow**

Required Repository Secret: `GEMINI_API_KEY` (set under **Settings → Secrets and variables → Actions → Secrets**, not `Variables`).

---

## 2026-12-28 Build Log

Summary of everything completed and verified on Day 1:

1. **Architecture & Product Scope** — Finalized the dual-value concept (*anti-information-overload news digest + daily 1-item shadowing practice*), prioritized Mandarin Chinese and Japanese (dropping English for V1), set the `5 + 3×4 + 5 + 1` daily quota, and adopted a zero-server V1 approach.
2. **Repository & Pipeline Scaffolding** — Initialized `daily-news-tutor` with modular scripts (`fetch_rss.py`, `curate_ai.py`, `audio_f0.py`, `main.py`), YAML config, `.gitignore`, `.env.example`, and GitHub Actions workflow.
3. **Live RSS Audit & Hardening** — Tested candidate Chinese news and finance feeds live; kept 5 active HTTPS China News feeds, removed stale/404/GB18030/403 sources, and added a strict **72-hour freshness filter** (`max_age_hours: 72`).
4. **LLM Integration & Migration** — Connected Gemini API via `google-genai`, verified `.env` is ignored by Git, migrated the default model from deprecated `gemini-2.5-flash` to `gemini-3.5-flash-lite`, and confirmed live JSON curation locally and in GitHub Actions (passing in 37s).
5. **Cloud Scheduling & Reliability** — Moved `GEMINI_API_KEY` into Repository Secrets, configured twice-daily JST scheduling (`06:00` and `17:00`), added timestamped bot commits (`YYYY-MM-DD-HHMM`), and implemented exponential backoff retry plus automatic fallback (`gemini-3.5-flash-lite` → `gemini-3.1-flash-lite` → `gemini-3.8-flash`) for transient `503/429` outages.
6. **Viewer UI & Hidden Debug Drawer** — Built `viewer/index.html` syncing directly from GitHub or local `data/`, and split raw RSS candidates into `data/debug_raw.json` accessible via a subtle right-hand `Debug` drawer.
7. **Practice Card Refinement** — Removed pinyin, Japanese, and English glosses from the `每日跟读一题` card and replaced them with a clean ~300-character pure Chinese summary (`summary`); fixed pill badge sizing.
8. **News-Anchor TTS Integration** — Implemented `scripts/audio_f0.py` using `edge-tts` (`zh-CN-YunyangNeural`) to generate `latest-normal.mp3`, `latest-slow.mp3`, and `latest-summary.mp3`, and added playback controls (**标准读法 / 慢速跟读 / 朗读总结**) to `viewer/index.html`.

---

## 3-Month Roadmap

- **Month 1 (Jan 2027)** — Stabilize daily Chinese digest + TTS pipeline; add precomputed baseline **F0 pitch curve** and a verified live `tech_ai` RSS feed; optionally upgrade Actions versions (`checkout` / `setup-python`) to clear the Node.js 20 deprecation notice.
- **Month 2 (Feb 2027)** — Build **100% on-device voice evaluation prototype** (YIN/pYIN F0 extraction, speaker pitch normalization, DTW contour alignment, lightweight local phoneme/mora alignment for Chinese tones and Japanese pitch accent).
- **Month 3 (Mar 2027)** — Minimal single-screen mobile app (no login, local-first preferences & streaks), 3-color highlighting + overlaid pitch curve UI, structured-metric AI coach feedback, and 2 weeks of daily self-use.
