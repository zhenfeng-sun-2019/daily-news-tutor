"""Filter, summarize, and generate the daily Chinese digest + 1 shadowing lesson."""

from __future__ import annotations

import json
import os
import re
import time
from datetime import datetime, timezone
from typing import Any

SYSTEM_PROMPT = """你是一位服务于中文资讯与朗读学习软件的编辑，擅长把每天繁杂的资讯整理得简单易懂。

请严格遵守以下规则：
1. **内容过滤（硬性要求）**：
   - 仅保留科技、AI、商业经济、消费、科普、生活方式、教育、健康、交通、文化、旅游、体育等中性或积极内容。
   - **严格剔除**任何涉及政治、外交、军事、宗教、意识形态、敏感社会争议、恶性案件、重大灾难伤亡或强烈负面情绪的新闻。
2. **原创总结（防版权风险）**：
   - 仅提取新闻核心事实，必须用你自己的大白话重新概括，不要照搬原标题或原句。
   - 每条新闻摘要控制在 30～55 个汉字，轻松好读、避免晦涩黑话。
3. **每日数量配比**：
   - `top_5_news`：综合最值得看的 5 条（若过滤后不足则尽量接近，宁缺毋滥）。
   - `domains`：按给定领域键（tech_ai, business, lifestyle, culture_sports），**每个领域只精选 1 条最重要、最值得读的新闻**（数组长度为 1；若该领域过滤后确无合格候选则为空数组）。
   - `top_5_keywords`：5 个当日热词，每个配 1 句大白话解释它今天为什么被关注。
   - `daily_practice`：挑出最值得深入了解和跟读的 1 个话题，给出：
     - `sentence`：1 句 **15～25 字**、自然地道的核心短句；
     - `summary`：一段 **约 300 字（260～340 字）的纯中文总结**，把事件背景、主要内容和对普通人的影响讲清楚，语言平实流畅；**不要包含任何拼音、日语或英语注释**；
     - `coach_tip`：1 句简短的普通话朗读/停顿提醒。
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
    "domain": "business",
    "title": "极短主题标题",
    "sentence": "15～25字原创汉语新闻核心短句",
    "summary": "约300字的纯中文总结（不含拼音、日语或英语注释），把这件事的来龙去脉和对日常生活的意义讲清楚。",
    "coach_tip": "1句具体的普通话朗读提醒（声调/停顿/轻声等）",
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
        "domain": "business",
        "title": "日常跟读示例",
        "sentence": "越来越多的手机开始支持离线语音识别功能。",
        "summary": (
            "随着智能手机芯片算力不断提升，越来越多的日常语音功能不再必须依赖云端服务器。"
            "离线语音识别最大的好处有两个：一是响应更快，哪怕在地铁、飞机或信号不佳的地方也能顺畅使用；"
            "二是隐私更安心，用户的录音可以直接在本地设备完成处理，不需要上传到外部服务器。"
            "对于经常用手机做语音输入、会议记录或口语练习的人来说，这类技术正在变得越来越实用。"
            "未来随着端侧小模型持续进化，手机本地不仅能听懂文字，还可以完成更细腻的语音分析、翻译和日常助手任务。"
        ),
        "coach_tip": "朗读时语速平稳，逗号处自然停顿半拍，注意“离线”“功能”吐字清晰。",
        "sources": top_5[0]["sources"] if top_5 else [],
    }

    return {
        "date": date_str,
        "version": 1,
        "mode": "mock",
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "top_5_news": top_5,
        "domains": domains_out,
        "top_5_keywords": [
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

    return {
        "date": date_str,
        "version": 1,
        "mode": provider,
        "generated_at": datetime.now(timezone.utc).isoformat(),
        **data,
    }
