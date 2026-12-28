# PanBar

**macOS 菜单栏上的轻量盯盘工具** — 实时滚动自选股价格,一键查看持仓盈亏。
*A lightweight macOS menu bar app for live stock quotes and portfolio P&L.*

[简体中文](README.md) · [English](README.en.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-macOS%2013%2B-black?logo=apple)](https://www.apple.com/macos)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-orange?logo=swift)](https://swift.org)
[![CI](https://github.com/RoyalLiang/PanBar/actions/workflows/ci.yml/badge.svg)](https://github.com/RoyalLiang/PanBar/actions/workflows/ci.yml)

![Preview](docs/screenshots/preview.gif)

---

## 查看沪深大盘

打开菜单栏浮窗，选择 **大盘**。即使没有持仓和自选，仍能查看上证指数、深证成指、创业板指、沪深 300、恒生、道琼斯、纳斯达克 100 和标普 500。点图钉即可在菜单栏显示相应指数。也可以在 **设置 → 滚动** 里应用 **沪深大盘** 预设，让四个 A 股指数依次显示。

每行标明来源与获取时间。东方财富缺少的指数会向腾讯财经补查。两边都不可用时，已有数据带缓存标记，首次无数据的行显示占位。点浮窗底部可重试。指数行情可能延迟，获取时间与交易所成交时间可以不同。

## 功能

- **菜单栏** 支持滚动、轮播和固定显示。可选专注、组合概览和沪深大盘预设，也能让开盘市场优先。固定模式多选指数时显示简称和涨跌幅，悬停可看完整数值。
- **组合** 可分别设置本位币和是否计入合并视图。支持人民币、港币和美元。行情或汇率缺失时不显示不完整的汇总，估算值标为 ≈。
- **交易和走势** 支持买卖、费用、现金分红、拆合股和加权平均成本。已实现盈亏按原币单列。走势图按本地日期保存当前视图的最新完整持仓市值，包含交易带来的市值变化，不含现金。没有历史数据回补。
- **预警** 支持价格、日涨跌幅、持仓收益率、持仓盈亏与仓位占比，可组合两个条件。支持阈值穿越、冷却时间、每日次数上限和触发记录。时段按标的市场判断，节假日可手动调整。
- **行情** 支持按市场配置腾讯、东方财富、Yahoo、Finnhub 的个股优先级。缺失的报价会按顺序补查，设置里可以查看返回数量和耗时。指数与汇率独立刷新。
- **数据** 支持 CSV 预览追加、JSON 合并或替换。导入 JSON 前保留一次自动快照。Finnhub 密钥使用钥匙串，备份中不包含密钥。
- **偏好** 支持中文和英文、主题、涨跌颜色、快捷键和隐私遮罩。共享检测可能漏报，建议共享前用默认快捷键 ⌘⌃M 手动隐藏。详见[隐私说明](PRIVACY.md)。

## 安装与验证

需要 macOS 13 或更高版本。[发布页](https://github.com/RoyalLiang/PanBar/releases)有安装包时，可下载对应的 DMG 并将应用拖入 Applications。也可安装 Xcode 后从源码构建。

```bash
brew install xcodegen create-dmg
git clone https://github.com/RoyalLiang/PanBar.git
cd PanBar
make run         # 一键构建 + 启动
```

Linux 和 macOS 均可运行 **swift test -j 4** 验证核心逻辑。数据库迁移和界面验证见[开发与验收](docs/VALIDATION.md)。

## 💝 捐赠支持

PanBar 完全免费开源,**无广告无付费功能**。如果觉得有用,请作者喝杯咖啡 ☕ 支持持续开发。

[![PayPal](https://img.shields.io/badge/PayPal-Donate-0070BA?logo=paypal&logoColor=white&style=for-the-badge)](https://paypal.me/sunxiaoyes)

完整捐赠方式(支付宝 / 微信 / USDT / 币安):**[💝 捐赠页](https://github.com/TNT-Likely/BeeCount/blob/main/docs/donate/README_ZH.md)**

> 这个链接复用同作者另一开源项目 [BeeCount](https://github.com/TNT-Likely/BeeCount) 的捐赠页,所有渠道实时维护。

## License

MIT — 详见 [LICENSE](LICENSE)。
