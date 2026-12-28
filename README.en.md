# PanBar

**A lightweight macOS menu bar app for live stock quotes and portfolio P&L.**
*macOS 菜单栏上的轻量盯盘工具 — 实时滚动自选股价格,一键查看持仓盈亏。*

[简体中文](README.md) · [English](README.en.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-macOS%2013%2B-black?logo=apple)](https://www.apple.com/macos)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-orange?logo=swift)](https://swift.org)
[![CI](https://github.com/RoyalLiang/PanBar/actions/workflows/ci.yml/badge.svg)](https://github.com/RoyalLiang/PanBar/actions/workflows/ci.yml)

![Preview](docs/screenshots/preview.gif)

---

## Follow mainland indices

Open the menu bar popover and choose **Indices**. The eight built-in rows include the SSE Composite, SZSE Component, ChiNext, CSI 300, Hang Seng, Dow Jones, NASDAQ 100 and S&P 500. No holdings are required. Pin individual rows or apply the **Mainland indices** carousel preset in ticker settings.

The popover shows the source and retrieval time. Tencent fills gaps in Eastmoney responses. If both feeds fail, PanBar labels cached readings and keeps placeholders for missing indices. Click the footer to retry. A retrieval timestamp can be later than the underlying market quote.

## Features

- **Menu bar** with scrolling, carousel and fixed modes, three presets and optional priority for open markets. The fixed view abbreviates multiple indices. Hover for full values.
- **Portfolios** with a base currency per portfolio, an optional combined view and conversion between CNY, HKD and USD. Estimated values carry an ≈ sign. Incomplete totals stay blank.
- **Transactions** covering buys, sales, fees, dividends and splits with weighted average cost. Realized P&L is separate by currency. The chart stores the last complete holdings value of the selected view each local day. Trades change this value. Cash and historical backfill are excluded.
- **Alerts** for price, daily change, unrealized return, P&L and position weight. Combine two conditions, require a crossing, limit daily notifications or inspect trigger history. Trading hours follow each symbol’s market. Holidays can be overridden manually.
- **Quotes** with per-market preferences, partial fallback and diagnostic counts for Tencent, Eastmoney, Yahoo and Finnhub. Indices and FX refresh independently.
- **Local data** with CSV preview and append, JSON merge or replace, and a pre-import snapshot. Finnhub credentials live in Keychain and are excluded from exports.
- **Preferences** for English and Simplified Chinese, colors, themes, shortcuts and privacy masking. Screen sharing detection can miss sessions. Press ⌘⌃M to hide details manually. See [Privacy](PRIVACY.md).

## Install and verify

Requires macOS 13 or later. If a DMG is available from [Releases](https://github.com/RoyalLiang/PanBar/releases), open it and drag the app to Applications. To build locally, install Xcode and run the following commands.

```bash
brew install xcodegen create-dmg
git clone https://github.com/RoyalLiang/PanBar.git
cd PanBar
make run         # build & launch
```

Run **swift test -j 4** on Linux or macOS to test core logic. See the [validation guide](docs/VALIDATION.md) for database and desktop checks.

## 💝 Donate

PanBar is fully free & open source — **no ads, no paid features**. If you find it useful, buy me a coffee ☕ to support ongoing development.

[![PayPal](https://img.shields.io/badge/PayPal-Donate-0070BA?logo=paypal&logoColor=white&style=for-the-badge)](https://paypal.me/sunxiaoyes)

Full options (Alipay / WeChat / USDT / Binance): **[💝 Donate page](https://github.com/TNT-Likely/BeeCount/blob/main/docs/donate/README_EN.md)**

> The link reuses the donate page of [BeeCount](https://github.com/TNT-Likely/BeeCount) by the same author — all channels kept up to date.

## License

MIT — see [LICENSE](LICENSE).
