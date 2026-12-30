"""Filter, summarize, and generate 1 shadowing-ready news card per domain."""

from __future__ import annotations

import json
import os
import re
import time
from datetime import datetime, timezone
from typing import Any

DOMAIN_KEYS = ("tech_ai", "business", "lifestyle", "culture_sports")

SYSTEM_PROMPT = """你是一位服务于中文资讯与朗读学习软件的编辑，擅长把每天繁杂的资讯整理得简单易懂。

请严格遵守以下规则：
1. **内容过滤（硬性要求）**：
   - 仅保留科技、AI、商业经济、消费、科普、生活方式、教育、健康、交通、文化、旅游、体育等中性或积极内容。
   - **严格剔除**任何涉及政治、外交、军事、宗教、意识形态、敏感社会争议、恶性案件、重大灾难伤亡或强烈负面情绪的新闻。
2. **原创总结（防版权风险）**：
   - 仅提取新闻核心事实，必须用你自己的大白话重新概括，不要照搬原标题或原句。
   - 不要包含任何拼音、日语或英语注释。
   - 年份、日期、百分比和统计数字统一使用阿拉伯数字（如 `2026年`、`12月29日`、`15%`、`7亿吨`、`100万辆`），不要写成汉字数字（如“二零二六年”）。
3. **每日数量配比（每个领域 1 条，全部支持跟读）**：
   - `domains`：按给定领域键（tech_ai, business, lifestyle, culture_sports），**每个领域只精选 1 条最重要、最值得读的新闻**（数组长度为 1；若该领域过滤后确无合格候选则为空数组）。
   - 每条入选新闻都包含完整跟读字段：
     - `headline`：12 字以内的简洁主题标题；
     - `sentence`：1 句 **15～25 字**、自然地道的核心短句；
     - `summary`：一段 **约 180～220 字的纯中文总结**，把事件背景、主要内容和对普通人的影响讲清楚，语言平实流畅；**不要包含任何拼音、日语或英语注释**；
     - `coach_tip`：1 句具体的普通话朗读/停顿提醒（声调/停顿/轻声等）；
     - `sources`：原样取自输入候选列表的 `name` 与 `url`，绝不可编造链接。
4. **输出格式**：
   - 只返回合法 JSON，不要包含 Markdown 代码块或任何多余解释。"""


def build_user_prompt(candidates_by_domain: dict[str, Any], date_str: str) -> str:
    payload = json.dumps(candidates_by_domain, ensure_ascii=False)
    return f"""日期：{date_str}

请基于以下白名单 RSS 候选新闻（标题+短摘要），输出严格符合以下结构的 JSON：

{{
  "domains": {{
    "tech_ai": [
      {{
        "id": "{date_str}-tech_ai-01",
        "headline": "12字以内的简洁主题标题",
        "sentence": "15～25字原创汉语新闻核心短句",
        "summary": "约200字的纯中文总结（不含拼音、日语或英语注释），把这件事的来龙去脉和对日常生活的意义讲清楚。",
        "coach_tip": "1句具体的普通话朗读提醒（声调/停顿/轻声等）",
        "sources": [{{"name": "媒体名", "url": "原始链接"}}]
      }}
    ],
    "business": [],
    "lifestyle": [],
    "culture_sports": []
  }}
}}

注意：请为 tech_ai、business、lifestyle、culture_sports 四个领域各挑选 1 条最重要、适合朗读的新闻，结构均与上面 tech_ai 相同。

候选新闻如下：
{payload}
"""


def strip_json_fences(raw: str) -> str:
    text = raw.strip()
    if text.startswith("```"):
        text = re.sub(r"^```(?:json)?\s*", "", text)
        text = re.sub(r"\s*```$", "", text)
    return text.strip()


def call_gemini(user_prompt: str) -> str:
    from google import genai
    from google.genai import types

    api_key = os.getenv("GEMINI_API_KEY")
    if not api_key:
        raise RuntimeError("Missing GEMINI_API_KEY environment variable.")
    primary_model = os.getenv("GEMINI_MODEL", "gemini-3.5-flash-lite")
    fallback_models = [primary_model]
    for candidate in ("gemini-3.1-flash-lite", "gemini-3.8-flash"):
        if candidate not in fallback_models:
            fallback_models.append(candidate)

    client = genai.Client(api_key=api_key)
    backoff_seconds = [4, 12]
    last_exc: Exception | None = None

    for model in fallback_models:
        for attempt in range(len(backoff_seconds) + 1):
            try:
                if model != primary_model or attempt > 0:
                    print(f"[info] Calling Gemini model={model} (attempt {attempt + 1})")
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
            except Exception as exc:
                last_exc = exc
                msg = str(exc)
                is_transient = any(code in msg for code in ("503", "429", "UNAVAILABLE", "RESOURCE_EXHAUSTED"))
                if is_transient and attempt < len(backoff_seconds):
                    wait = backoff_seconds[attempt]
                    print(f"[warn] Gemini {model} transient error ({msg[:120]}); retrying in {wait}s...")
                    time.sleep(wait)
                    continue
                if is_transient:
                    print(f"[warn] Gemini {model} still unavailable; trying next fallback model...")
                    break
                raise

    if last_exc is not None:
        raise last_exc
    return ""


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
    """Build a deterministic sample digest (1 practice item per domain) without LLM."""
    domains_out: dict[str, list[dict[str, Any]]] = {}

    for domain_key in DOMAIN_KEYS:
        bucket = candidates_by_domain.get(domain_key) or {}
        entries = bucket.get("candidates", [])
        if not entries:
            domains_out[domain_key] = []
            continue
        entry = entries[0]
        domains_out[domain_key] = [
            {
                "id": f"{date_str}-{domain_key}-01",
                "headline": entry["title"][:12],
                "sentence": entry["title"][:25],
                "summary": (
                    entry["summary"]
                    or "（mock 模式：尚未调用 LLM 生成约 200 字纯中文总结。）"
                ),
                "coach_tip": "朗读时语速平稳，逗号处自然停顿半拍，注意关键字吐字清晰。",
                "sources": [{"name": entry["source"], "url": entry["url"]}],
            }
        ]

    return {
        "date": date_str,
        "version": 2,
        "mode": "mock",
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "domains": domains_out,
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

    return {
        "date": date_str,
        "version": 2,
        "mode": provider,
        "generated_at": datetime.now(timezone.utc).isoformat(),
        **data,
    }
