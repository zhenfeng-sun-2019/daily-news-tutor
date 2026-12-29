# daily-news-tutor

AI 驱动的**每日新闻精简总结 + 汉语/日语跟读练习**（隐私优先：云端 AI 备课，端侧本地评估发音与声调）。

## V1 定位与每日配比

- **今日最热新闻**：Top 5（30 秒速览当天核心资讯）
- **核心领域精选**：4 个领域（科技AI / 财经商业 / 社会生活 / 文化体育），每域 Top 3
- **今日最热关键词**：Top 5（附 1 句大白话解释）
- **每日跟读练习**：精选 1 题原创汉语短句（带真实口语变调拼音、关键词释义与发音提醒；**后续仅对跟读题生成 TTS 音频与 F0 音高曲线**）

## 内容合规与过滤原则

- 只抓取白名单中文垂直 RSS 源的**标题与简短摘要**，不爬全文。
- 两层过滤：源头只选科技/财经/社会生活/文化体育频道；大模型 Prompt 严格排除政治、外交、军事、宗教、意识形态、敏感争议、重大灾难及强负面内容。
- 所有新闻摘要与跟读句均由 AI 基于核心事实原创总结，并保留原始报道链接。

## 目录结构

```text
daily-news-tutor/
├── .github/workflows/daily.yml   # GitHub Actions 每天定时跑批并提交 data/
├── config/
│   └── sources.yaml              # 按领域分组的白名单 RSS 源
├── scripts/
│   ├── fetch_rss.py              # 拉取 RSS、清洗 HTML、去重
│   ├── curate_ai.py              # LLM 过滤、总结、选题、输出结构化 JSON
│   ├── audio_f0.py               # （下一步）仅对跟读题生成双语速 TTS + F0 曲线
│   └── main.py                   # 主入口：串联流水线并写入 data/
├── data/
│   ├── latest.json               # 最新一天（前端直接读取）
│   └── archive/                  # 历史归档 YYYY-MM-DD.json
├── .env.example
└── requirements.txt
```

## 快速开始

### 1. 本地运行测试

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

cp .env.example .env
# 填入你的 GEMINI_API_KEY（或切换 LLM_PROVIDER=openai 并填 OPENAI_API_KEY）

python scripts/main.py
```

暂时没有 API Key 时，也可以先验证 RSS 抓取和落盘流程：

```bash
python scripts/main.py --mock
```

### 2. 开启 GitHub Actions 每日自动跑批

1. 将本仓库推送到 GitHub。
2. 在仓库 **Settings → Secrets and variables → Actions** 添加 Secret：
   - `GEMINI_API_KEY`（默认使用 Gemini API）
3. 进入 **Actions → Daily News Digest**，点击 **Run workflow** 手动测试一次。
4. 测试成功后，每天 UTC `22:00`（北京时间 `06:00` / 东京时间 `07:00`）会自动生成并提交 `data/latest.json`。

## 3 个月路线图

- **第 1 个月**：跑通中文版 `5 + 3×4 + 5 + 1题` 每日流水线，后续接入跟读题 TTS + 基准 F0 曲线。
- **第 2 个月**：100% 本地音频评估原型（F0 基频提取 + 人声归一化 + DTW 声调曲线对比 + 端侧对齐）。
- **第 3 个月**：免登录极简移动端 UI、三色逐字高亮、音高曲线叠画与结构化 AI 教练点评。
