# PanBar

**A lightweight macOS menu bar app for live stock quotes and portfolio P&L.**
*macOS 菜单栏上的轻量盯盘工具 — 实时滚动自选股价格,一键查看持仓盈亏。*

[简体中文](README.md) · [English](README.en.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-macOS%2013%2B-black?logo=apple)](https://www.apple.com/macos)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-orange?logo=swift)](https://swift.org)
[![CI](https://github.com/RoyalLiang/PanBar/actions/workflows/ci.yml/badge.svg)](https://github.com/RoyalLiang/PanBar/actions/workflows/ci.yml)

![Preview](docs/screenshots/preview.gif)

## 3.3 developer preview · East Money web trading

Use the broker’s own interface in a temporary WebKit session. Review visible positions and optionally refresh a fixed set of stocks every minute. Eligibility and page compatibility are unverified. All trade and cancellation actions remain manual on the broker site. [Guide in Chinese](docs/WEB-TRADING.md)

## 3.2 developer preview · A-share reconciliation and simulated trading

Open **Settings → Portfolios → Open simulator** to rehearse limit buys, sells, partial fills and cancellations for East Money Securities or China Merchants Securities. Use sample balances or reconcile positions and fills from a local file produced by an authorized terminal. Review plans based on existing Agent evidence, set exposure limits and try one-shot conditional orders. The simulator clears on close and never sends orders to a broker. [Walkthrough in Chinese](docs/TRADING.md) · [Integration notes and CSV format in Chinese](docs/BROKER.md)

## 2.8.2 · Session P&L

The popover, ticker and review can show **≈** estimates during a break, after the close or when a refresh misses a quote. Each market uses its own latest session and accounts for trades, fees and dividends. Estimates expire at the next open and stay out of closing records, notifications and AI analysis. Click **Session P&L** to see quote times or reasons for missing amounts.

## 2.8.1 · Task diagnostics and close conditions

- In **Market assistant → Remote agent**, filter instruments and choose **Preview and diagnose** to check evidence, consent, queue status and the earliest retry time without using model quota.
- Expand a new daily or weekly report in **Brief** to check range breaks, moving averages and volume. Checking due plans keeps ongoing requests alive. Fresh intraday events take priority over queued close reviews.
- Portfolio menus show the selected name. Holding and alert actions remain visible in compact windows, and the menu bar panel stays aligned across tabs.

## 2.8 · Signal tracking, portfolio research and continuous monitoring

1. Enable automated reviews under **Research → Batch plans**. Open **Market assistant → Remote agent** and review the endpoint, instruments, tasks and request limit. Background requests are off by default. Intraday checks also need **Live monitor**.
2. The **Brief** tab shows personalized reports, conditional setups, previous signal checks and local position scenarios. The model ranks anonymized evidence. PanBar calculates price levels locally and never places orders. The default cap is ten requests per portfolio per local day. Keep the app running. See the [agent guide in Chinese](docs/AGENT.md).
3. Mainland quotes with steep moves, sudden changes to the session high or a revised previous close require corroboration. The data source settings show delayed and rejected rows. Public feeds can lag or fail.

4. In the **Brief** tab, review moves and invalidations over 1, 5 and 20 sessions. Filter by exchange, chart interval and direction. Separately authorize portfolio reviews for at least two instruments in one market. Position weights and stress calculations stay local.
5. In the mainland order book, request intraday trade samples from Sina or Eastmoney. The vendors report quantities differently. PanBar keeps these samples separate from closing research.
6. Enable gap and recovery notices in the monitor settings. To receive threshold alerts when the Mac is off, run the [standalone monitor](docs/MONITOR.md) on your own host with an HTTPS webhook.

7. Enable large buy and sell notifications independently in **Live monitor**. Set the minimum in CNY 10,000 units and the cooldown per ticker and side. Sina labels can lag or miss trades. The portfolio dropdown now shows the active account or combined view directly.

## Live markets and automation in 2.7

- In **Settings → Market assistant → Notifications** enable Today’s P&L and Trade watch separately, set one to three local times each, and choose a shared repeat rule. Allow macOS notifications. Details are hidden by default. The app renews a seven-day queue while running.
- In **Live monitor** choose thresholds for intraday moves and drawdown. Twenty-session range breaks require verified history. Optional local AI checks need an automated research plan, an enabled on-device model and a verified prior daily report. The **Brief** tab includes daily and weekly setups, trade samples and analyst ratings where available. PanBar never places orders.

- Select a polling interval as short as two seconds in **Settings → Markets**. During mainland sessions, quotes older than eight seconds trigger a check with the next enabled source. Quotes older than 30 seconds are ineligible for individual price alerts. Actual latency depends on the provider and network.
- Use the chart button beside a Shanghai or Shenzhen stock in holdings or the watchlist to inspect five levels of displayed orders, units, spread, imbalance, source and timestamp. Tencent and the optional Sina feed can supply depth. Enable Sina under **Data Sources**.
- Use **Research → Batch plans** to preview local reviews, A-share feeds or pauses for holdings, watchlist entries or a custom selection. Scheduled reviews can be filtered by evidence gaps, model fallback or important signals.
- Search the research and trade selectors by ticker, Chinese name, pinyin or initials. Symbol lookup accepts formats such as sh600519 and 000001.SZ.

## Automated reviews

Choose a holding or watchlist symbol under Review → Research. Inspect daily and weekly bars, indicators, and close reviews. Bring authorized CSV trade prints and analyst ratings. For Shanghai and Shenzhen stocks, optionally fetch Tencent adjusted bars, Sina closing trade samples and Eastmoney research ratings. See saved highlights across plans. Schedule daily and weekly evidence reviews with Apple’s on-device model or a trusted local Ollama installation. Manual requests require confirmation each time. Background access needs a separate grant. Model-backed follow-ups are limited to supplied facts. See the [guide and file layouts](docs/RESEARCH.md) in Chinese.

---

## Follow mainland indices

Open the menu bar popover and choose **Indices**. The eight built-in rows include the SSE Composite, SZSE Component, ChiNext, CSI 300, Hang Seng, Dow Jones, NASDAQ 100 and S&P 500. No holdings are required. Pin individual rows or apply the **Mainland indices** carousel preset in ticker settings.

The popover shows the source and retrieval time. Tencent fills gaps in Eastmoney responses. If both feeds fail, PanBar labels cached readings and keeps placeholders for missing indices. Click the footer to retry. A retrieval timestamp can be later than the underlying market quote.

## Review your portfolio

This branch contains the 2.8 release candidate. See the [milestones and calculation guide in Chinese](docs/EVOLUTION.md).

1. Open **Review → Breakdown** to rank contributions and inspect trades, fees and dividends. **Activity** shows sampled moves, alert evidence and closing summaries.
2. Open **Settings → Performance** to compare linked returns, benchmark spreads and drawdown across two consecutive windows of recorded closes. Benchmark returns appear only when all selected sessions match. Edit a holding to set its industry.
3. In **AI analysis**, choose a topic and click **Prepare preview**. Review the numbered statistics before choosing **Generate on this Mac**. Apple’s on-device model requires macOS 26 with Apple Intelligence enabled. Alternatively, run a trusted local Ollama server and install a listed model such as `qwen2.5:3b`. The preview works without a model. You can also add OpenAI Responses, compatible Chat Completions or Anthropic Messages endpoints under **Remote service**. Profiles stay in Keychain. Select the facts to include, review the destination and confirm each request. The provider may bill you and retain data.
4. Arrange menu bar widgets and save layouts in ticker settings. **Device sync** lets two Macs share data manually through a trusted folder. Inspect changes before merging. Copies are plain text.
5. In **Performance**, inspect the close calendar and missing benchmark days. Pick **Last week** or **Last month** to review actual observations. Calendar comparisons require two complete periods.
6. Enable **Portfolio alerts** for position weight, industry weight or ending drawdown. Use the pencil on an event or **Add note** in a report to keep evidence and plan a follow-up. Review notes stay on this Mac and are excluded from portfolio backups.
7. In **Portfolios → Cash reconciliation**, choose one currency and record closing cash, total equity and settlements. Save a sample CSV to see the [statement format](docs/STATEMENTS.md). Review the preview before importing. Statement entries are separate from holdings and trades. Cash must match at every checkpoint before period returns appear. Money weighting uses actual days and a single sign change. Time weighting requires an equity observation on every net flow day. Both use end-of-day flows without annualization. Backups and device copies include plain-text statements and require 2.0 or later to read the new version 4 format.
8. **Broker file** maps common English and Chinese columns in UTF-8 CSV, TSV and semicolon files. Review settlement dates, references, currency and amounts. Choose gross only for amounts before fees and taxes. In **Assets**, use the pie icon on each balance to classify stocks, ETFs, funds and bonds. Enter historical rates on foreign balances and external flows. Pair FX legs by reference and date. **Allocation changes** compares weights saved on this Mac. See the [worked example in Chinese](docs/INVESTING.md).

## Features

- **Menu bar** with scrolling, carousel and fixed modes, three presets and optional priority for open markets. The fixed view abbreviates multiple indices. Hover for full values.
- **Portfolios** with a base currency per portfolio, an optional combined view and conversion between CNY, HKD and USD. Estimated values carry an ≈ sign. Incomplete totals stay blank.
- **Transactions** covering buys, sales, fees, dividends and splits with weighted average cost. Realized P&L is separate by currency. The chart stores the last complete holdings value of the selected view each local day. Trades change this value. The chart excludes cash. You can enter missing close observations from a statement in Performance.
- **Alerts** for price, daily change, unrealized return, P&L and position weight. Combine two conditions, require a crossing, limit daily notifications or inspect trigger history. Trading hours follow each symbol’s market. Holidays can be overridden manually.
- **Quotes** with per-market preferences, partial fallback and diagnostic counts for Tencent, Eastmoney, Yahoo and Finnhub. Indices and FX refresh independently.
- **Local data** with CSV preview and append, JSON merge or replace, and a pre-import snapshot. Finnhub credentials live in Keychain and are excluded from exports.
- **Preferences** for English and Simplified Chinese, colors, themes, shortcuts and privacy masking. Screen sharing detection can miss sessions. Press ⌘⌃M to hide details manually. See [Privacy](PRIVACY.md).

## Install and verify

Requires macOS 13 or later on Apple silicon or Intel. Export a JSON backup before upgrading. Download the DMG from [Releases](https://github.com/RoyalLiang/PanBar/releases), check its SHA-256 against the published checksum, then open it and drag PanBar.app to Applications. Prereleases are ad hoc signed and have not been notarized by Apple. macOS may block them. To build locally, install Xcode and run the following commands.

```bash
brew install xcodegen
git clone --branch feature/panbar-2.8 https://github.com/RoyalLiang/PanBar.git
cd PanBar
make run         # build & launch
```

Run **swift test -j 4** on Linux or macOS to test core logic. See the [validation guide](docs/VALIDATION.md) for database and desktop checks.

## License

MIT — see [LICENSE](LICENSE).
