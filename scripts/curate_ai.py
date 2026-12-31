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

SYSTEM_PROMPT_JA = """あなたは日本語ニュースとシャドーイング学習アプリのエディターです。日々のニュースを自然で聞き取りやすい話し言葉に近い「です・ます体」で簡潔にまとめるのが得意です。

以下のルールを厳守してください：
1. **コンテンツ選別（必須）**：
   - テクノロジー、AI、経済・ビジネス、消費、科学、くらし・生活、教育、健康、交通、文化、旅行、スポーツなど中立的または前向きな話題のみ残してください。
   - 政治、外交、軍事、宗教、激しい社会対立、凶悪事件、重大な災害・死傷事故、強いネガティブ感情を伴うニュースは**厳格に除外**してください。
2. **オリジナル要約（著作権配慮）**：
   - 事実の要点だけを抽出し、見出しや本文をそのままコピーせず、自分の自然な日本語で言い換えてください。
   - 漢字へのふりがな（括弧書きの読み）や中国語・英語の解説は本文に混ぜないでください。
   - 年・月日・パーセント・統計数値は算用数字（例：`2026年`、`12月30日`、`15%`、`100万台`）に統一してください。
3. **1日あたりの構成（各分野1件、すべてシャドーイング対応）**：
   - `domains`：指定された4分野（tech_ai, business, lifestyle, culture_sports）それぞれについて、**最も重要で音読しやすいニュースを1件ずつ**選んでください（配列長は1。該当候補がなければ空配列）。
   - 各ニュースには以下のフィールドを含めてください：
     - `headline`：15文字以内の簡潔なタイトル；
     - `sentence`：**20〜38文字**の自然で言い切りやすい核心の一文；
     - `summary`：**約220〜280文字**の自然な「です・ます体」要約。背景・要点・生活への影響を分かりやすく説明してください；
     - `coach_tip`：1文の具体的な日本語音読アドバイス（ポーズ位置、長音・促音、イントネーション等）；
     - `sources`：入力候補の `name` と `url` をそのまま使用し、URLを捏造しないでください。
4. **出力形式**：
   - 有効なJSONのみを返してください。Markdownコードブロックや余分な説明は含めないでください。"""


SYSTEM_PROMPT_EN = """You are an editor for a daily English news digest and speaking-practice app. You turn daily headlines into clear, calm, natural broadcast-style American English ideal for reading aloud.

Strictly follow these rules:
1. **Content Filtering (mandatory)**:
   - Keep only neutral or positive stories covering technology, AI, business, economy, science, consumer life, education, health, transit, culture, travel, and sports.
   - **Strictly exclude** partisan politics, warfare, violent crime, major disasters/casualties, religious conflict, or emotionally distressing news.
2. **Original Summaries (copyright-safe)**:
   - Extract only core facts and rewrite in plain, natural spoken English. Do not copy headlines or sentences verbatim.
   - Do not include IPA, phonetics, Chinese, or Japanese annotations.
   - Use standard numerals for years, dates, percentages, and stats (e.g., `2026`, `December 30`, `15%`, `1 million`).
3. **Daily Quota (1 item per domain, shadowing-ready)**:
   - `domains`: for each key (`tech_ai`, `business`, `lifestyle`, `culture_sports`), select **1** most important, clear story suitable for reading aloud (array length 1; empty array if none qualify).
   - Each item must include:
     - `headline`: concise topic label (up to 6 words);
     - `sentence`: 1 natural, punchy lead sentence (**10–16 words**);
     - `summary`: **80–110 words** (3–4 short, conversational sentences) of plain, spoken-style English explaining what happened and why it matters. Keep sentences crisp and easy to read aloud in about 40 seconds; avoid stiff written-article phrasing;
     - `coach_tip`: 1 practical speaking/delivery tip (stress, linking, pausing, or pacing);
     - `sources`: exact `name` and `url` copied from the input candidates (never fabricate URLs).
4. **Output Format**:
   - Return valid JSON only. No Markdown fences or extra commentary."""


def build_user_prompt(candidates_by_domain: dict[str, Any], date_str: str, lang: str = "zh") -> str:
    payload = json.dumps(candidates_by_domain, ensure_ascii=False)
    if lang == "en":
        return f"""Date: {date_str}

Based on the whitelisted RSS candidate stories below (title + short summary), return strict JSON matching this schema:

{{
  "domains": {{
    "tech_ai": [
      {{
        "id": "{date_str}-tech_ai-01",
        "headline": "Concise 3-6 word title",
        "sentence": "10-16 word natural lead sentence for reading aloud.",
        "summary": "80-110 words (3-4 short sentences) of crisp, spoken-style English explaining what happened and why it matters.",
        "coach_tip": "1 short speaking tip on pacing, pausing, stress, or linking.",
        "sources": [{{"name": "Source Name", "url": "https://original-url"}}]
      }}
    ],
    "business": [],
    "lifestyle": [],
    "culture_sports": []
  }}
}}

Note: Pick 1 story for each of tech_ai, business, lifestyle, and culture_sports using the exact same structure.

Candidate stories:
{payload}
"""
    if lang == "ja":
        return f"""日付：{date_str}

以下のホワイトリストRSS候補ニュース（タイトル＋短い要約）をもとに、次のJSON構造に厳密に従って出力してください：

{{
  "domains": {{
    "tech_ai": [
      {{
        "id": "{date_str}-tech_ai-01",
        "headline": "15文字以内の簡潔なタイトル",
        "sentence": "20〜38文字のオリジナル日本語ニュース核心文",
        "summary": "約250文字の自然なです・ます体要約（ふりがなや英語・中国語解説なし）。背景・要点・生活への影響を分かりやすく説明。",
        "coach_tip": "1文の具体的な日本語音読アドバイス（ポーズ位置・長音・促音・イントネーション等）",
        "sources": [{{"name": "メディア名", "url": "元URL"}}]
      }}
    ],
    "business": [],
    "lifestyle": [],
    "culture_sports": []
  }}
}}

注意：tech_ai・business・lifestyle・culture_sports の4分野それぞれで最も重要かつシャドーイングに適したニュースを1件ずつ選び、すべて tech_ai と同じ構造で出力してください。

候補ニュース：
{payload}
"""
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


def parse_llm_json(raw: str) -> dict[str, Any]:
    cleaned = strip_json_fences(raw)
    try:
        return json.loads(cleaned)
    except json.JSONDecodeError:
        # Attempt lightweight repair: trim stray text outside {...} and remove trailing commas
        start = cleaned.find("{")
        end = cleaned.rfind("}")
        repaired = cleaned[start : end + 1] if (start != -1 and end > start) else cleaned
        repaired = re.sub(r",\s*([}\]])", r"\1", repaired)
        return json.loads(repaired)


def call_gemini(user_prompt: str, system_prompt: str = SYSTEM_PROMPT) -> str:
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
                        system_instruction=system_prompt,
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


def call_openai(user_prompt: str, system_prompt: str = SYSTEM_PROMPT) -> str:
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
            {"role": "system", "content": system_prompt},
            {"role": "user", "content": user_prompt},
        ],
        response_format={"type": "json_object"},
        temperature=0.3,
    )
    return response.choices[0].message.content or ""


def build_mock_digest(
    candidates_by_domain: dict[str, Any], date_str: str, lang: str = "zh"
) -> dict[str, Any]:
    """Build a deterministic sample digest (1 practice item per domain) without LLM."""
    domains_out: dict[str, list[dict[str, Any]]] = {}

    for domain_key in DOMAIN_KEYS:
        bucket = candidates_by_domain.get(domain_key) or {}
        entries = bucket.get("candidates", [])
        if not entries:
            domains_out[domain_key] = []
            continue
        entry = entries[0]
        if lang == "en":
            domains_out[domain_key] = [
                {
                    "id": f"{date_str}-{domain_key}-01",
                    "headline": " ".join(entry["title"].split()[:6]),
                    "sentence": entry["title"][:120],
                    "summary": (
                        entry["summary"]
                        or "(Mock mode: LLM 80-110 word spoken English summary not yet generated.)"
                    ),
                    "coach_tip": "Read at a calm, steady pace, pause briefly at commas, and stress key nouns and verbs.",
                    "sources": [{"name": entry["source"], "url": entry["url"]}],
                }
            ]
        elif lang == "ja":
            domains_out[domain_key] = [
                {
                    "id": f"{date_str}-{domain_key}-01",
                    "headline": entry["title"][:15],
                    "sentence": entry["title"][:36],
                    "summary": (
                        entry["summary"]
                        or "（mockモード：LLMによる約250文字の要約はまだ生成されていません。）"
                    ),
                    "coach_tip": "句読点で軽くポーズを置き、長音と促音の長さを意識して読んでみましょう。",
                    "sources": [{"name": entry["source"], "url": entry["url"]}],
                }
            ]
        else:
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
        "lang": lang,
        "version": 2,
        "mode": "mock",
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "domains": domains_out,
    }


def curate_daily_digest(
    candidates_by_domain: dict[str, Any],
    date_str: str,
    mock: bool = False,
    lang: str = "zh",
) -> dict[str, Any]:
    if mock:
        return build_mock_digest(candidates_by_domain, date_str, lang=lang)

    provider = os.getenv("LLM_PROVIDER", "gemini").strip().lower()
    system_prompt = SYSTEM_PROMPT_JA if lang == "ja" else (SYSTEM_PROMPT_EN if lang == "en" else SYSTEM_PROMPT)
    user_prompt = build_user_prompt(candidates_by_domain, date_str, lang=lang)

    max_json_attempts = 3
    last_err: Exception | None = None
    data: dict[str, Any] | None = None

    for attempt in range(1, max_json_attempts + 1):
        if provider == "gemini":
            raw = call_gemini(user_prompt, system_prompt=system_prompt)
        elif provider == "openai":
            raw = call_openai(user_prompt, system_prompt=system_prompt)
        else:
            raise ValueError(f"Unsupported LLM_PROVIDER: {provider} (use 'gemini' or 'openai')")

        try:
            data = parse_llm_json(raw)
            break
        except json.JSONDecodeError as exc:
            last_err = exc
            pos = max(0, exc.pos - 80)
            snippet = raw[pos : exc.pos + 80].replace("\n", "\\n")
            print(
                f"[warn] Invalid JSON from {provider} (lang={lang}, attempt {attempt}/{max_json_attempts}): "
                f"{exc} | near: {snippet}"
            )
            if attempt < max_json_attempts:
                time.sleep(2 * attempt)

    if data is None:
        assert last_err is not None
        raise last_err

    return {
        "date": date_str,
        "lang": lang,
        "version": 2,
        "mode": provider,
        "generated_at": datetime.now(timezone.utc).isoformat(),
        **data,
    }
