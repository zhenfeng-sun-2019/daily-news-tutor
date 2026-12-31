"""Generate standard news-anchor TTS audio and word timestamps for each domain card.

Uses Microsoft Edge neural voices via `edge-tts` for zero-cost V1 prototyping
(no extra API key required). Default voices:
  - zh: `zh-CN-YunyangNeural` (override via `TTS_VOICE`)
  - ja: `ja-JP-KeitaNeural` (override via `TTS_VOICE_JA`)
  - en: `en-US-AndrewNeural` (override via `TTS_VOICE_EN`)

Generates **1 MP3 per domain** (`<data_dir>/audio/<domain>.mp3`, reading
`sentence + summary` at normal speed) plus `<data_dir>/audio/<domain>-timings.json`.
"""

from __future__ import annotations

import asyncio
import inspect
import json
import os
from pathlib import Path
from typing import Any

DEFAULT_VOICE = "zh-CN-YunyangNeural"
DEFAULT_VOICE_JA = "ja-JP-KeitaNeural"
DEFAULT_VOICE_EN = "en-US-AndrewNeural"
TICKS_PER_SECOND = 10_000_000


async def _synthesize_with_timings(
    text: str, output_path: Path, voice: str, rate: str = "+0%"
) -> dict[str, Any]:
    import edge_tts

    output_path.parent.mkdir(parents=True, exist_ok=True)
    kwargs: dict[str, Any] = {"text": text, "voice": voice, "rate": rate}
    if "boundary" in inspect.signature(edge_tts.Communicate.__init__).parameters:
        kwargs["boundary"] = "WordBoundary"

    communicator = edge_tts.Communicate(**kwargs)
    word_events: list[dict[str, Any]] = []
    sentence_events: list[dict[str, Any]] = []

    with open(output_path, "wb") as f:
        async for chunk in communicator.stream():
            ctype = chunk.get("type")
            if ctype == "audio":
                f.write(chunk["data"])
            elif ctype in ("WordBoundary", "SentenceBoundary"):
                event = {
                    "t": round(float(chunk.get("offset", 0)) / TICKS_PER_SECOND, 3),
                    "d": round(float(chunk.get("duration", 0)) / TICKS_PER_SECOND, 3),
                    "text": chunk.get("text", ""),
                }
                if ctype == "WordBoundary":
                    word_events.append(event)
                else:
                    sentence_events.append(event)

    if word_events:
        return {"boundary": "WordBoundary", "events": word_events}
    return {"boundary": "SentenceBoundary", "events": sentence_events}


def _build_item_audio(
    item: dict[str, Any], prefix: str, audio_dir: Path, voice: str
) -> dict[str, Any]:
    sentence = (item.get("sentence") or item.get("headline") or "").strip()
    summary = (item.get("summary") or item.get("digest") or "").strip()
    if not sentence and not summary:
        return {
            "status": "skipped_empty",
            "voice": None,
            "audio_url": None,
            "timings_url": None,
            "f0_curve_url": None,
        }

    full_text = f"{sentence}\n\n{summary}" if (sentence and summary) else (sentence or summary)
    audio_rel = f"audio/{prefix}.mp3"
    timings_rel = f"audio/{prefix}-timings.json"

    try:
        timing = asyncio.run(
            _synthesize_with_timings(full_text, audio_dir / f"{prefix}.mp3", voice, "+0%")
        )
        timings_payload: dict[str, Any] = {
            "voice": voice,
            "normal": timing,
        }

        timings_path = audio_dir / f"{prefix}-timings.json"
        timings_path.parent.mkdir(parents=True, exist_ok=True)
        timings_path.write_text(
            json.dumps(timings_payload, ensure_ascii=False, separators=(",", ":")),
            encoding="utf-8",
        )

        print(
            f"[info] Generated TTS audio + timings for [{prefix}] "
            f"({timing['boundary']}:{len(timing['events'])}) using {voice}"
        )
        return {
            "status": "ready",
            "voice": voice,
            "audio_url": audio_rel,
            "timings_url": timings_rel,
            "f0_curve_url": None,
        }
    except Exception as exc:
        print(f"[warn] TTS generation failed for [{prefix}] ({exc}); continuing without audio.")
        return {
            "status": "tts_failed",
            "voice": voice,
            "error": str(exc)[:200],
            "audio_url": None,
            "timings_url": None,
            "f0_curve_url": None,
        }


def generate_practice_audio(
    digest: dict[str, Any], data_dir: Path, lang: str = "zh"
) -> dict[str, Any]:
    """Synthesize 1 MP3 + timings JSON for the top item in every domain."""
    if lang == "ja":
        voice = os.getenv("TTS_VOICE_JA", DEFAULT_VOICE_JA).strip() or DEFAULT_VOICE_JA
    elif lang == "en":
        voice = os.getenv("TTS_VOICE_EN", DEFAULT_VOICE_EN).strip() or DEFAULT_VOICE_EN
    else:
        voice = os.getenv("TTS_VOICE", DEFAULT_VOICE).strip() or DEFAULT_VOICE
    audio_dir = data_dir / "audio"

    # Remove stale legacy multi-rate files if present
    for old in audio_dir.glob("*-slow.mp3"):
        old.unlink(missing_ok=True)
    for old in audio_dir.glob("*-summary.mp3"):
        old.unlink(missing_ok=True)
    for old in audio_dir.glob("*-normal.mp3"):
        old.unlink(missing_ok=True)

    domains = digest.get("domains")
    if isinstance(domains, dict):
        for domain_key, items in domains.items():
            if isinstance(items, list) and items and isinstance(items[0], dict):
                items[0]["audio"] = _build_item_audio(items[0], str(domain_key), audio_dir, voice)

    return digest


def attach_practice_audio_stub(digest: dict[str, Any]) -> dict[str, Any]:
    """Keep stub helper for --mock mode (no network TTS call)."""
    domains = digest.get("domains")
    if isinstance(domains, dict):
        for items in domains.values():
            if isinstance(items, list) and items and isinstance(items[0], dict):
                items[0].setdefault(
                    "audio",
                    {
                        "status": "pending_tts",
                        "voice": None,
                        "audio_url": None,
                        "timings_url": None,
                        "f0_curve_url": None,
                    },
                )
    return digest
