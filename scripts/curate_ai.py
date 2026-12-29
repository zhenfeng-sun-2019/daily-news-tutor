"""Filter, summarize, and generate the daily Chinese digest + 1 shadowing lesson."""

from __future__ import annotations

import json
import os
import re
from datetime import datetime, timezone
from typing import Any

from pypinyin import Style, pinyin

SYSTEM_PROMPT = """你是一位服务于语言学习软件的中文编辑兼普通话老师，擅长把每天繁杂的资讯整理得简单易懂。

请严格遵守以下规则：
1. **内容过滤（硬性要求）**：
   - 仅保留科技、AI、商业经济、消费、科普、生活方式、教育、健康、交通、文化、旅游、体育等中性或积极内容。
   - **严格剔除**任何涉及政治、外交、军事、宗教、意识形态、敏感社会争议、恶性案件、重大灾难伤亡或强烈负面情绪的新闻。
2. **原创总结（防版权风险）**：
   - 仅提取新闻核心事实，必须用你自己的大白话重新概括，不要照搬原标题或原句。
   - 每条摘要控制在 30～55 个汉字，轻松好读、避免晦涩黑话。
3. **每日数量配比**：
   - `top_5_news`：综合最值得看的 5 条（若过滤后不足则尽量接近，宁缺毋滥）。
   - `domains`：按给定领域键（tech_ai, business, lifestyle, culture_sports），每个领域精选最多 3 条。
   - `top_5_keywords`：5 个当日热词，每个配 1 句大白话解释它今天为什么被关注。
   - `daily_practice`：挑出最适合做普通话跟读的 1 件事，写 1 句 **15～25 字**、自然地道、适合播音员朗读的原创短句；并给出 1～2 个高频关键词的简明释义（中/日/英）和 1 句发音小贴士。
4. **输出格式**：
   - 只返回合法 JSON，不要包含 Markdown 代码块或任何多余解释。
   - 所有 `url` 与 `source` 必须原样取自输入的候选列表，绝不可编造链接。"""


def build_user_prompt(candidates_by_domain: dict[str, Any], date_str: str) -> str:
    payload = json.dumps(candidates_by_domain, ensure_ascii=False)
    return f"""日期：{date_str}

请基于以下白名单 RSS 候选新闻（标题+短摘要），输出严格符合以下结构的 JSON：

{{
  "top_5_news": [
    {{
      "domain": "tech_ai",
      "headline": "12字以内的简洁标题",
      "digest": "30～55字原创大白话总结",
      "sources": [{{"name": "媒体名", "url": "原始链接"}}]
    }}
  ],
  "domains": {{
    "tech_ai": [
      {{
        "headline": "简洁标题",
        "digest": "简短总结",
        "sources": [{{"name": "媒体名", "url": "原始链接"}}]
      }}
    ],
    "business": [],
    "lifestyle": [],
    "culture_sports": []
  }},
  "top_5_keywords": [
    {{
      "keyword": "热词",
      "why": "1句大白话解释今天为什么火"
    }}
  ],
  "daily_practice": {{
    "id": "{date_str}-zh-01",
    "lang": "zh",
    "domain": "tech_ai",
    "title": "极短跟读标题",
    "sentence": "15～25字原创汉语新闻短句，适合口语跟读",
    "translation_ja": "自然的日语译文",
    "translation_en": "Natural English translation",
    "key_vocab": [
      {{
        "word": "关键词",
        "meaning_ja": "日文释义",
        "meaning_en": "English meaning"
      }}
    ],
    "coach_tip": "1句具体的普通话发音提醒（声调/停顿/轻声等）",
    "sources": [{{"name": "媒体名", "url": "原始链接"}}]
  }}
}}

候选新闻如下：
{payload}
"""


def strip_json_fences(raw: str) -> str:
    text = raw.strip()
    if text.startswith("```"):
        text = re.sub(r"^```(?:json)?\s*", "", text)
        text = re.sub(r"\s*```$", "", text)
    return text.strip()


def attach_pinyin(practice: dict[str, Any]) -> None:
    """Attach tone-marked pinyin using pypinyin (baseline before tone-sandhi refinement)."""
    sentence = practice.get("sentence", "")
    if sentence:
        syllables = pinyin(sentence, style=Style.TONE, heteronym=False)
        practice["reading"] = " ".join(item[0] for item in syllables)
    for vocab in practice.get("key_vocab", []):
        word = vocab.get("word", "")
        if word:
            syllables = pinyin(word, style=Style.TONE, heteronym=False)
            vocab["reading"] = " ".join(item[0] for item in syllables)


def call_gemini(user_prompt: str) -> str:
    from google import genai
    from google.genai import types

    api_key = os.getenv("GEMINI_API_KEY")
    if not api_key:
        raise RuntimeError("Missing GEMINI_API_KEY environment variable.")
    model = os.getenv("GEMINI_MODEL", "gemini-3.5-flash-lite")

    client = genai.Client(api_key=api_key)
    response = client.models.generate_content(
        model=model,
        contents=user_prompt,
        config=types.GenerateContentConfig(
            system_instruction=SYSTEM_PROMPT,
            response_mime_type="application/json",
            temperature=0.3,
        ),
    )
    return response.text or ""


def call_openai(user_prompt: str) -> str:
    from openai import OpenAI

    api_key = os.getenv("OPENAI_API_KEY")
    if not api_key:
        raise RuntimeError("Missing OPENAI_API_KEY environment variable.")
    model = os.getenv("OPENAI_MODEL", "gpt-4o-mini")
    base_url = os.getenv("OPENAI_BASE_URL") or None

    client = OpenAI(api_key=api_key, base_url=base_url)
    response = client.chat.completions.create(
        model=model,
        messages=[
            {"role": "system", "content": SYSTEM_PROMPT},
            {"role": "user", "content": user_prompt},
        ],
        response_format={"type": "json_object"},
        temperature=0.3,
    )
    return response.choices[0].message.content or ""


def build_mock_digest(candidates_by_domain: dict[str, Any], date_str: str) -> dict[str, Any]:
    """Build a deterministic sample digest without calling an LLM API."""
    domains_out: dict[str, list[dict[str, Any]]] = {}
    top_5: list[dict[str, Any]] = []

    for domain_key, bucket in candidates_by_domain.items():
        picks = []
        for entry in bucket.get("candidates", [])[:3]:
            item = {
                "headline": entry["title"][:24],
                "digest": entry["summary"][:55] or "（mock 模式：尚未调用 LLM 生成摘要）",
                "sources": [{"name": entry["source"], "url": entry["url"]}],
            }
            picks.append(item)
            if len(top_5) < 5:
                top_5.append({"domain": domain_key, **item})
        domains_out[domain_key] = picks

    practice: dict[str, Any] = {
        "id": f"{date_str}-zh-01",
        "lang": "zh",
        "domain": "tech_ai",
        "title": "日常跟读示例",
        "sentence": "越来越多的手机开始支持离线语音识别功能。",
        "translation_ja": "オフライン音声認識に対応するスマートフォンが増えています。",
        "translation_en": "More and more smartphones now support offline speech recognition.",
        "key_vocab": [
            {"word": "离线", "meaning_ja": "オフライン", "meaning_en": "offline"},
            {"word": "功能", "meaning_ja": "機能", "meaning_en": "feature / function"},
        ],
        "coach_tip": "注意“离”是二声上扬，“线”是四声干脆下降，句尾“功能”读清楚。",
        "sources": top_5[0]["sources"] if top_5 else [],
    }
    attach_pinyin(practice)

    return {
        "date": date_str,
        "version": 1,
        "mode": "mock",
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "top_5_news": top_5,
        "domains": domains_out,
        "top_5_keywords": [
            {"keyword": "人工智能", "why": "（mock）科技领域高频热词。"},
            {"keyword": "离线识别", "why": "（mock）隐私保护趋势带动本地语音需求。"},
        ],
        "daily_practice": practice,
    }


def curate_daily_digest(
    candidates_by_domain: dict[str, Any],
    date_str: str,
    mock: bool = False,
) -> dict[str, Any]:
    if mock:
        return build_mock_digest(candidates_by_domain, date_str)

    provider = os.getenv("LLM_PROVIDER", "gemini").strip().lower()
    user_prompt = build_user_prompt(candidates_by_domain, date_str)

    if provider == "gemini":
        raw = call_gemini(user_prompt)
    elif provider == "openai":
        raw = call_openai(user_prompt)
    else:
        raise ValueError(f"Unsupported LLM_PROVIDER: {provider} (use 'gemini' or 'openai')")

    data = json.loads(strip_json_fences(raw))
    if isinstance(data.get("daily_practice"), dict):
        attach_pinyin(data["daily_practice"])

    return {
        "date": date_str,
        "version": 1,
        "mode": provider,
        "generated_at": datetime.now(timezone.utc).isoformat(),
        **data,
    }
