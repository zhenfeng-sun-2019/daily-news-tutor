"""Placeholder for Month-1 Step 2: TTS synthesis & F0 pitch curve precomputation.

Only the selected `daily_practice` sentence gets audio + F0 curve to keep API and storage
costs near zero.
"""

from __future__ import annotations

from typing import Any


def attach_practice_audio_stub(digest: dict[str, Any]) -> dict[str, Any]:
    """Attach empty audio metadata fields until TTS provider is configured."""
    practice = digest.get("daily_practice")
    if isinstance(practice, dict) and "audio" not in practice:
        practice["audio"] = {
            "status": "pending_tts",
            "normal_url": None,
            "slow_url": None,
            "f0_curve_url": None,
        }
    return digest
