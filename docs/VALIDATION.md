# PanBar 开发与验收

## 离线核心测试

在仓库根目录使用 Swift 5.9 或更新版本执行以下命令。常规套件直接编译应用中的领域模型、行情服务和数据源实现，测试使用本地构造的响应，无需 API 密钥。

```bash
swift test -j 4
python3 scripts/check-localizations.py
```

数据库测试需要 GRDB 6.x 和兼容的 SQLite。设置环境变量指向已有的 GRDB.swift 源码目录后可以用同一份清单运行带数据库的完整套件。测试只操作临时目录。Linux 需要 SQLite 开发头文件和 GRDB 所需的 SQLite snapshot API。如果系统库缺少相关符号，请使用启用了 SQLITE_ENABLE_SNAPSHOT 的 SQLite 构建，或在 macOS 使用 Xcode 测试。

```bash
PANBAR_GRDB_PATH=/path/to/GRDB.swift swift test -j 4 --scratch-path .build/db
```

## macOS 应用和界面

用 Xcode 和 XcodeGen 在 macOS 13 或以上环境执行。Xcode 测试包含 GRDB 的迁移、恢复和交易用例，以及 AppKit 的指数渲染用例。

```bash
xcodegen generate
xcodebuild -project PanBar.xcodeproj -scheme PanBar -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO test
make run
```

开发版数据位于 PanBar-Dev 目录。请用测试组合和测试密钥执行以下检查。

| 场景 | 操作 | 应观察到的结果 |
|---|---|---|
| 大盘首次打开 | 空持仓、空自选，点「大盘」 | 八行始终存在。上证指数和股票 000001 对应不同市场，沪深 300 代码保留前导零 |
| 指数补查 | 仅阻断东方财富行情，点底部刷新 | 腾讯可用时，缺失行显示腾讯来源。两者均失败时保留带时间的缓存或显示占位 |
| 休市和离线 | 休市手动刷新、断网重启、恢复网络 | 手动刷新和重连都请求指数。离线时旧数值带标记，旧价不触发新预警 |
| 菜单栏 | 选择四个 A 股指数，把个股上限改为一，依次切换滚动、轮播和固定模式 | 所选指数不占个股名额。固定模式悬停可看完整指数，空间不足时用轮播 |
| 多组合 | 在组合 A 和 B 创建相同股票，切换本位币，排除 B 后打开合并视图 | 合并视图仅计入 A。单独切换到 B 可看到 B。离线切换仍能读取已缓存的价格 |
| 交易 | 以单价 100 买 10 股，费用 5。再以 120 卖出 4 股，费用 2 | 剩余 6 股，单位成本 100.5，已实现盈亏 76。全部卖出后交易记录保留 |
| 估值 | 仅持有外币股票，清空测试汇率缓存并断网 | 缺少汇率时不显示合计。缓存、延迟或过期数据不写入当日走势 |
| 预警 | 新建仅预警标的，勾选穿越提醒，依次观察阈值下方、上方和持续在上方的报价 | 只在首次向上穿越时触发。持仓类条件使用当前视图，仓位占比需要完整市值 |
| 隐私 | 切换共享检测、手动隐藏、切换显示模式、发测试通知、重启 | 隐私开启期间不显示行情详情和新通知内容。手动隐藏状态在重启后有效 |
| 导入 | 先导出 JSON，再合并同一文件两次。另用一份无效 CSV 和一份损坏的 JSON 测试 | 相同 ID 不重复写入，错误输入不产生部分修改，JSON 排除 Finnhub 密钥。有效导入前的快照保存在数据库同目录 |
| 国际化 | 切换中文和英文并按提示重启 | 组合、交易、预警记录、指数状态和错误提示不暴露本地化键名 |

## 开发约定

- 个股实现 QuoteProvider。在 ProviderID 登记支持市场和默认启用状态，在 DependencyContainer 注册实例。编排器按市场并发，按每个提供方的批量限制切片，缺项才交给下一个来源。历史偏好保留用户的禁用选择。
- 指数使用独立的 IndexDescriptor 和 IndexProviding。新增指数时同步检查东方财富 secid、腾讯代码、浏览器跳转和紧凑简称。不要用个股市场推断函数处理指数。
- FXProvider 返回原始汇率，CurrencyConverter 统一换算。PortfolioService 生成唯一估值快照，历史和仓位预警拒绝缺项或估算数据。
- 数据库新增字段需要递增迁移并验证旧库。旧版持仓自动归入默认组合。CSV 的 portfolio_id 必须是本机已有的组合，留空表示默认组合。跨设备转移组合及历史记录请使用 JSON。
- 合并按记录 ID 保留本机版本，不会推断不同 ID 是否代表同一笔经济交易。日市值以本地日期、当前组合视图和本位币区分。今日盈亏按当前股数乘相对昨收的价格变化计算，交易记录另计已实现盈亏。
