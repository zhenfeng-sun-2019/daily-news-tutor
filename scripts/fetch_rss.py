"""Fetch, clean, filter by freshness, and deduplicate whitelisted Chinese RSS feeds."""

from __future__ import annotations

import html
import re
from datetime import datetime, timedelta, timezone
from email.utils import parsedate_to_datetime
from pathlib import Path
from typing import Any

import feedparser
import requests
import yaml

USER_AGENT = "daily-news-tutor/0.1"
TAG_RE = re.compile(r"<[^>]+>")
SPACE_RE = re.compile(r"\s+")


def clean_text(raw: str | None, max_chars: int = 280) -> str:
    """Strip HTML tags, unescape entities, and collapse whitespace."""
    if not raw:
        return ""
    text = TAG_RE.sub(" ", raw)
    text = html.unescape(text)
    text = SPACE_RE.sub(" ", text).strip()
    if len(text) > max_chars:
        return text[: max_chars - 1].rstrip() + "…"
    return text


def normalize_title(title: str) -> str:
    """Normalize title for simple cross-feed deduplication."""
    return re.sub(r"[\s\-_|—·:：,，.。!！?？]+", "", title).lower()


def is_recent(published_raw: str | None, max_age_hours: int, now_utc: datetime) -> bool:
    """Return True only when the entry has a valid timestamp within max_age_hours."""
    if not published_raw:
        return False
    try:
        dt = parsedate_to_datetime(published_raw)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        dt_utc = dt.astimezone(timezone.utc)
    except (TypeError, ValueError):
        return False
    return (now_utc - dt_utc) <= timedelta(hours=max_age_hours)


def load_sources_config(config_path: Path) -> dict[str, Any]:
    with config_path.open("r", encoding="utf-8") as f:
        return yaml.safe_load(f)


def fetch_single_feed(url: str, timeout: int = 15) -> feedparser.FeedParserDict:
    resp = requests.get(url, headers={"User-Agent": USER_AGENT}, timeout=timeout)
    resp.raise_for_status()
    return feedparser.parse(resp.content)


def fetch_all_candidates(config_path: Path) -> dict[str, Any]:
    """Return fresh, deduplicated candidate items grouped by domain key."""
    config = load_sources_config(config_path)
    meta = config.get("meta", {})
    max_per_feed = int(meta.get("max_items_per_feed", 12))
    max_summary_chars = int(meta.get("max_summary_chars", 280))
    max_age_hours = int(meta.get("max_age_hours", 72))
    now_utc = datetime.now(timezone.utc)

    seen_links: set[str] = set()
    seen_titles: set[str] = set()
    results: dict[str, Any] = {}
    stats: dict[str, int] = {}

    for domain_key, domain_cfg in config.get("domains", {}).items():
        items: list[dict[str, str]] = []
        for feed_cfg in domain_cfg.get("feeds", []):
            source_name = feed_cfg.get("name", "未知来源")
            url = (feed_cfg.get("url") or "").strip()
            if not url or url.startswith("REPLACE_WITH_"):
                print(f"[skip] Placeholder URL for {source_name}; update config/sources.yaml")
                continue

            try:
                parsed = fetch_single_feed(url)
            except Exception as exc:
                print(f"[warn] Failed to fetch {source_name} ({url}): {exc}")
                continue

            for entry in parsed.entries[:max_per_feed]:
                title = clean_text(entry.get("title"), max_chars=120)
                link = (entry.get("link") or "").strip()
                published_raw = entry.get("published") or entry.get("updated") or ""
                if not title or not link:
                    continue
                if not is_recent(published_raw, max_age_hours, now_utc):
                    continue

                title_key = normalize_title(title)
                if link in seen_links or title_key in seen_titles:
                    continue

                summary = clean_text(
                    entry.get("summary") or entry.get("description") or "",
                    max_chars=max_summary_chars,
                )
                entry_source = source_name
                if isinstance(entry.get("source"), dict) and entry["source"].get("title"):
                    entry_source = clean_text(entry["source"]["title"], max_chars=40)

                seen_links.add(link)
                seen_titles.add(title_key)
                items.append(
                    {
                        "title": title,
                        "summary": summary,
                        "source": entry_source,
                        "url": link,
                        "published": clean_text(published_raw, max_chars=60),
                    }
                )

        results[domain_key] = {
            "label": domain_cfg.get("label", domain_key),
            "candidates": items,
        }
        stats[domain_key] = len(items)

    print(f"[info] Fetched fresh candidates (<= {max_age_hours}h) per domain: {stats}")
    return results
