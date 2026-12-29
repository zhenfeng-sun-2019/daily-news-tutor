"""Generate standard news-anchor TTS audio and word timestamps for daily_practice.

Uses Microsoft Edge neural voices via `edge-tts` for zero-cost V1 prototyping
(no extra API key required). Default voice `zh-CN-YunyangNeural` is a clear
Mandarin news-anchor style voice. Override with env var `TTS_VOICE`.

Audio files overwrite `data/audio/latest-*.mp3` and timing metadata overwrites
`data/audio/latest-timings.json` each run so the Git repository stays compact.
"""

from __future__ import annotations

import asyncio
import inspect
import json
import os
from pathlib import Path
from typing import Any

DEFAULT_VOICE = "zh-CN-YunyangNeural"
TICKS_PER_SECOND = 10_000_000


async def _synthesize_with_timings(
    text: str, output_path: Path, voice: str, rate: str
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


def generate_practice_audio(digest: dict[str, Any], data_dir: Path) -> dict[str, Any]:
    """Synthesize normal/slow audio for `sentence + summary`, plus summary-only,
    along with word/sentence boundary timestamps for synced text highlighting.
    """
    practice = digest.get("daily_practice")
    if not isinstance(practice, dict):
        return digest

    sentence = (practice.get("sentence") or "").strip()
    summary = (practice.get("summary") or "").strip()
    if not sentence and not summary:
        practice["audio"] = {
            "status": "skipped_empty",
            "voice": None,
            "normal_url": None,
            "slow_url": None,
            "summary_url": None,
            "timings_url": None,
            "f0_curve_url": None,
        }
        return digest

    full_text = f"{sentence}\n\n{summary}" if (sentence and summary) else (sentence or summary)
    voice = os.getenv("TTS_VOICE", DEFAULT_VOICE).strip() or DEFAULT_VOICE
    audio_dir = data_dir / "audio"

    normal_rel = "audio/latest-normal.mp3"
    slow_rel = "audio/latest-slow.mp3"
    summary_rel = "audio/latest-summary.mp3" if summary else None
    timings_rel = "audio/latest-timings.json"

    try:
        normal_timing = asyncio.run(
            _synthesize_with_timings(full_text, audio_dir / "latest-normal.mp3", voice, "+0%")
        )
        slow_timing = asyncio.run(
            _synthesize_with_timings(full_text, audio_dir / "latest-slow.mp3", voice, "-25%")
        )
        timings_payload: dict[str, Any] = {
            "voice": voice,
            "normal": normal_timing,
            "slow": slow_timing,
        }
        if summary:
            timings_payload["summary"] = asyncio.run(
                _synthesize_with_timings(summary, audio_dir / "latest-summary.mp3", voice, "+0%")
            )

        timings_path = audio_dir / "latest-timings.json"
        timings_path.parent.mkdir(parents=True, exist_ok=True)
        timings_path.write_text(
            json.dumps(timings_payload, ensure_ascii=False, separators=(",", ":")),
            encoding="utf-8",
        )

        practice["audio"] = {
            "status": "ready",
            "voice": voice,
            "normal_url": normal_rel,
            "slow_url": slow_rel,
            "summary_url": summary_rel,
            "timings_url": timings_rel,
            "f0_curve_url": None,  # Planned for Month 2 (on-device F0 comparison)
        }
        print(
            "[info] Generated TTS audio + timings "
            f"(normal={normal_timing['boundary']}:{len(normal_timing['events'])}, "
            f"slow={slow_timing['boundary']}:{len(slow_timing['events'])}) "
            f"using {voice} in {audio_dir}"
        )
    except Exception as exc:
        print(f"[warn] TTS generation failed ({exc}); continuing without audio.")
        practice["audio"] = {
            "status": "tts_failed",
            "voice": voice,
            "error": str(exc)[:200],
            "normal_url": None,
            "slow_url": None,
            "summary_url": None,
            "timings_url": None,
            "f0_curve_url": None,
        }

    return digest


def attach_practice_audio_stub(digest: dict[str, Any]) -> dict[str, Any]:
    """Keep stub helper for --mock mode (no network TTS call)."""
    practice = digest.get("daily_practice")
    if isinstance(practice, dict) and "audio" not in practice:
        practice["audio"] = {
            "status": "pending_tts",
            "voice": None,
            "normal_url": None,
            "slow_url": None,
            "summary_url": None,
            "timings_url": None,
            "f0_curve_url": None,
        }
    return digest
