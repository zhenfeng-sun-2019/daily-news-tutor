"""Entry point for daily-news-tutor content pipeline (zh, ja, & en)."""

from __future__ import annotations

import argparse
import json
from datetime import datetime, timezone
from pathlib import Path

from dotenv import load_dotenv

from audio_f0 import attach_practice_audio_stub, generate_practice_audio
from curate_ai import curate_daily_digest
from fetch_rss import fetch_all_candidates

ROOT_DIR = Path(__file__).resolve().parent.parent
DATA_DIR = ROOT_DIR / "data"

CONFIG_MAP = {
    "zh": "sources.yaml",
    "ja": "sources_ja.yaml",
    "en": "sources_en.yaml",
}


def write_json(path: Path, payload: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8") as f:
        json.dump(payload, f, ensure_ascii=False, indent=2)


def validate_digest(digest: dict) -> None:
    required_keys = ["date", "domains"]
    missing = [key for key in required_keys if key not in digest]
    if missing:
        raise ValueError(f"Generated digest is missing required keys: {missing}")
    if not isinstance(digest.get("domains"), dict):
        raise ValueError("Generated digest field 'domains' must be an object.")


def build_debug_raw(candidates: dict, date_str: str) -> dict:
    """Save the raw fetched RSS candidate list separately for the hidden Debug Menu."""
    counts = {k: len(v.get("candidates", [])) for k, v in candidates.items()}
    return {
        "date": date_str,
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "total_candidates": sum(counts.values()),
        "counts_by_domain": counts,
        "domains": candidates,
    }


def main() -> None:
    load_dotenv(ROOT_DIR / ".env")

    parser = argparse.ArgumentParser(description="Generate daily zh/ja/en news digest + shadowing lessons.")
    parser.add_argument("--date", default=datetime.now(timezone.utc).strftime("%Y-%m-%d"), help="UTC date (YYYY-MM-DD)")
    parser.add_argument("--lang", choices=["zh", "ja", "en"], default="zh", help="Language pipeline to run (zh, ja, or en).")
    parser.add_argument("--mock", action="store_true", help="Skip LLM API call and generate a mock digest from live RSS.")
    args = parser.parse_args()

    config_path = ROOT_DIR / "config" / CONFIG_MAP[args.lang]
    out_dir = DATA_DIR if args.lang == "zh" else (DATA_DIR / args.lang)
    archive_dir = out_dir / "archive"

    print(f"[info] Starting pipeline for {args.date} (lang={args.lang}, mock={args.mock})")
    candidates = fetch_all_candidates(config_path)
    digest = curate_daily_digest(candidates, date_str=args.date, mock=args.mock, lang=args.lang)

    if args.mock:
        digest = attach_practice_audio_stub(digest)
    else:
        digest = generate_practice_audio(digest, out_dir, lang=args.lang)

    validate_digest(digest)

    latest_path = out_dir / "latest.json"
    archive_path = archive_dir / f"{args.date}.json"
    debug_raw_path = out_dir / "debug_raw.json"

    write_json(latest_path, digest)
    write_json(archive_path, digest)
    write_json(debug_raw_path, build_debug_raw(candidates, args.date))

    print(f"[info] Saved {latest_path}")
    print(f"[info] Saved {archive_path}")
    print(f"[info] Saved {debug_raw_path}")


if __name__ == "__main__":
    main()
