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

## 2.6 自动复盘与持仓研究

在**设置 → 持仓研究**里选择组合和标的。沪深股票可以分别开启腾讯前复权日线、新浪收盘分笔样本和东方财富研报评级，也可继续使用 Yahoo 和授权 CSV。在「计划速览」查看各标的重点、仓位和缺报。支持 Apple 设备端模型或本机 Ollama 自动复核日报与周报。联网和本机模型分别授权，远端 AI 仍逐次确认。查看[使用指南与样例](docs/RESEARCH.md)。

## 查看沪深大盘

打开菜单栏浮窗，选择 **大盘**。即使没有持仓和自选，仍能查看上证指数、深证成指、创业板指、沪深 300、恒生、道琼斯、纳斯达克 100 和标普 500。点图钉即可在菜单栏显示相应指数。也可以在 **设置 → 滚动** 里应用 **沪深大盘** 预设，让四个 A 股指数依次显示。

每行标明来源与获取时间。东方财富缺少的指数会向腾讯财经补查。两边都不可用时，已有数据带缓存标记，首次无数据的行显示占位。点浮窗底部可重试。指数行情可能延迟，获取时间与交易所成交时间可以不同。

## 从盯盘到复盘

本分支为 2.6。[券商导入、多资产和个性化 AI 指南](docs/INVESTING.md)附带可复现的示例与核对步骤。[版本与计算说明](docs/EVOLUTION.md)列出了各阶段的变化。

1. 在浮窗点 **复盘 → 盈亏拆解**，按影响大小查看个股贡献，展开查看买卖、费用和分红。**异动与收盘** 可回看采样变化、预警原因和收盘汇总。
2. 在 **设置 → 收益与风险** 选择市场和基准，对比本期和前期的累计收益、最大回撤和超额收益。编辑持仓时填写行业，可查看行业分布。
3. 打开 **AI 分析**，选择主题、勾选指标和解读侧重。默认使用本机，支持 Apple 设备端模型和 Ollama。可[配置远端模型](docs/AI.md)，每次发送前确认地址和内容。不接入模型也能查看统计。
4. 在 **设置 → 滚动** 排列菜单栏组件并保存场景。在两台 Mac 的 **设备同步** 中选择同一个可信共享目录，手动发送和核对副本。副本是明文。
5. 用 **收盘日历与补录** 查看缺报和缺基准的日期，按对账单补录。可选 **上周周报** 或 **上月月报**，核对覆盖范围后再解读。
6. 在 **组合风险预警** 单独开启标的集中度、行业集中度和期末回撤。点预警旁的铅笔或阶段报告下的 **写复盘笔记**，记录判断和复查日期。笔记仅留在本机，组合备份不含笔记。
7. 在 **投资组合 → 资金对账** 按币种导入[标准 CSV 流水](docs/STATEMENTS.md)。核对现金和含现金的总权益后，查看资金加权与时间加权收益。2.0 的第 4 版 JSON 和设备副本含明文流水，请使用同版或更新版本接收。
8. 使用 **券商流水** 按列映射中英文文件。在 **多资产总览** 查看已核对的现金、股票、ETF、基金和债券。按结算日汇率折算外部入金，配对换汇不会重复计入。使用 **AI 分析 → 资产配置变化** 保存本机对照。

## 功能

- **菜单栏** 支持滚动、轮播和固定显示。可选专注、组合概览和沪深大盘预设，也能让开盘市场优先。固定模式多选指数时显示简称和涨跌幅，悬停可看完整数值。
- **组合** 可分别设置本位币和是否计入合并视图。支持人民币、港币和美元。行情或汇率缺失时不显示不完整的汇总，估算值标为 ≈。
- **交易和走势** 支持买卖、费用、现金分红、拆合股和加权平均成本。已实现盈亏按原币单列。走势图按本地日期保存当前视图的最新完整持仓市值，包含交易带来的市值变化，不含现金。在[收盘日历](docs/CALENDAR.md)中可按对账单补录收益样本。
- **预警** 支持价格、日涨跌幅、持仓收益率、持仓盈亏与仓位占比，可组合两个条件。支持阈值穿越、冷却时间、每日次数上限和触发记录。时段按标的市场判断，内置节假日和提前收市日历，当天可手动调整。
- **行情** 支持按市场配置腾讯、东方财富、Yahoo、Finnhub 的个股优先级。缺失的报价会按顺序补查，设置里可以查看返回数量和耗时。指数与汇率独立刷新。
- **数据** 支持 CSV 预览追加、JSON 合并或替换。导入 JSON 前保留一次自动快照。Finnhub 密钥使用钥匙串，备份中不包含密钥。
- **偏好** 支持中文和英文、主题、涨跌颜色、快捷键和隐私遮罩。共享检测可能漏报，建议共享前用默认快捷键 ⌘⌃M 手动隐藏。详见[隐私说明](PRIVACY.md)。

## 安装与验证

支持 macOS 13 及以上的 Apple 芯片和 Intel Mac。升级前请导出 JSON 备份。从[发布页](https://github.com/RoyalLiang/PanBar/releases)下载 DMG，[核对 SHA-256](docs/RELEASING.md#3-安装与核验) 后打开，将 PanBar.app 拖入 Applications。标为预发布版的测试包使用临时签名，未经 Apple 公证，macOS 可能阻止打开。也可以用 Xcode 从源码构建。

```bash
brew install xcodegen
git clone --branch feature/panbar-2.6 https://github.com/RoyalLiang/PanBar.git
cd PanBar
make run         # 一键构建 + 启动
```

Linux 和 macOS 均可运行 **swift test -j 4** 验证核心逻辑。数据库迁移和界面验证见[开发与验收](docs/VALIDATION.md)。

## License

MIT — 详见 [LICENSE](LICENSE)。
