"""Generate standard news-anchor TTS audio for the daily_practice item.

Uses Microsoft Edge neural voices via `edge-tts` for zero-cost V1 prototyping
(no extra API key required). Default voice `zh-CN-YunyangNeural` is a clear
Mandarin news-anchor style voice. Override with env var `TTS_VOICE`.

Audio files overwrite `data/audio/latest-*.mp3` each run so the Git repository
stays compact.
"""

from __future__ import annotations

import asyncio
import os
from pathlib import Path
from typing import Any

DEFAULT_VOICE = "zh-CN-YunyangNeural"


async def _synthesize(text: str, output_path: Path, voice: str, rate: str) -> None:
    import edge_tts

    output_path.parent.mkdir(parents=True, exist_ok=True)
    communicator = edge_tts.Communicate(text=text, voice=voice, rate=rate)
    await communicator.save(str(output_path))


def generate_practice_audio(digest: dict[str, Any], data_dir: Path) -> dict[str, Any]:
    """Synthesize normal/slow audio for `sentence + summary`, plus summary-only."""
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
            "f0_curve_url": None,
        }
        return digest

    full_text = f"{sentence}\n\n{summary}" if (sentence and summary) else (sentence or summary)
    voice = os.getenv("TTS_VOICE", DEFAULT_VOICE).strip() or DEFAULT_VOICE
    audio_dir = data_dir / "audio"

    normal_rel = "audio/latest-normal.mp3"
    slow_rel = "audio/latest-slow.mp3"
    summary_rel = "audio/latest-summary.mp3" if summary else None

    try:
        asyncio.run(_synthesize(full_text, audio_dir / "latest-normal.mp3", voice, "+0%"))
        asyncio.run(_synthesize(full_text, audio_dir / "latest-slow.mp3", voice, "-25%"))
        if summary:
            asyncio.run(_synthesize(summary, audio_dir / "latest-summary.mp3", voice, "+0%"))

        practice["audio"] = {
            "status": "ready",
            "voice": voice,
            "normal_url": normal_rel,
            "slow_url": slow_rel,
            "summary_url": summary_rel,
            "f0_curve_url": None,  # Planned for Month 2 (on-device F0 comparison)
        }
        print(f"[info] Generated TTS audio (full sentence + summary) using {voice} in {audio_dir}")
    except Exception as exc:
        print(f"[warn] TTS generation failed ({exc}); continuing without audio.")
        practice["audio"] = {
            "status": "tts_failed",
            "voice": voice,
            "error": str(exc)[:200],
            "normal_url": None,
            "slow_url": None,
            "summary_url": None,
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
            "f0_curve_url": None,
        }
    return digest
