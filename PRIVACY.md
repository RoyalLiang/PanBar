# PanBar 隐私说明

## 本机数据

持仓、组合、交易、预警、预警记录、每日市值、偏好以及个股和汇率缓存存放在本地 SQLite。正式版默认路径为 ~/Library/Application Support/PanBar/panbar.sqlite，开发版使用独立的 PanBar-Dev 目录。指数缓存和部分界面设置也会使用应用的 UserDefaults。应用不包含广告、遥测或自动云同步。

Finnhub 密钥保存在 macOS 钥匙串。升级时，旧数据库中的密钥在钥匙串写入并回读成功后移除。如果钥匙串已有密钥，优先保留它。访问失败时界面会提示错误，旧值可能仍在数据库中。旧版备份可能包含密钥，请妥善保管。

JSON 备份是明文，包含组合、交易、历史数据、持仓、自选、预警及设置，排除 Finnhub 密钥。导入时不会读取旧备份中的密钥。导入前会覆盖数据库同目录下的 before-import.json。CSV 同样为明文。请自行保护和删除导出的文件以及系统备份。

## AI 分析与设备同步

- 点击「准备分析数据」只读取本机记录。点击「在本机生成解读」才会把指令和带编号的指标交给 Apple 设备端模型或本机 127.0.0.1 端口 11434 的 Ollama。指标可能包括市场、收益占比、持仓权重、回撤、涨跌幅、预警与采样中断次数。模型输入省略股票代码和名称、组合名、备注、交易明细、绝对金额和密钥。百分比仍可能泄露投资偏好。
- PanBar 不保存模型对话，也不自动切换到云端。第三方本机服务的日志和网络行为由该服务控制。请确认服务可信，下载模型时遵循提供方条款。离开分析页、切换组合或开启隐私模式会清除本页结果。
- 「发送本机副本」会将明文文件写入所选目录下的 PanBar-Sync 文件夹。副本包含持仓、组合、交易、调整记录、行业、自选、预警与触发记录、日市值和收益历史。行情缓存、异动采样、模型输出、设备设置和密钥不随副本发送。目录的同步服务可能将文件上传至其他设备或云端。断开连接后文件仍保留，请按需在共享目录和提供方的版本历史中删除副本。

## 网络和系统服务

- 获取个股行情时，启用的腾讯财经、东方财富、Yahoo Finance 或 Finnhub 会收到请求的代码，包括仅用于预警的代码。搜索框把查询词发送到腾讯 smartbox。Finnhub 通过 HTTPS 请求头接收你提供的密钥。
- 即使没有持仓，应用也可向东方财富和腾讯请求预设指数，并向东方财富请求外汇报价。个股优先级只控制个股请求。网络服务可以看到 IP 地址、请求时间和常规 HTTP 元数据。请求不包含持股数量、成本、交易记录或预警阈值。
- 正式版启动时和手动检查更新时会查询 GitHub Releases。打开外部行情、发布或问题反馈链接会交给默认浏览器。
- 共享检测在本机检查屏幕上的窗口元数据，不存储窗口标题或截图。它可能漏报或误报。隐私模式会遮蔽菜单栏、浮窗、敏感设置页和新通知的详情。已送达通知、外部窗口和导出文件仍可能显示内容。共享前请先手动隐藏并确认画面。
- 如需清除数据，请在设置中清空并保存 Finnhub 密钥，退出应用后移除相应的应用支持目录、应用偏好和自行保存的文件。macOS 通知由系统管理。

## Privacy in English

PanBar stores portfolios, trades, valuations, alerts, history, preferences and caches locally in SQLite and UserDefaults. Debug and release builds have separate storage. PanBar has no advertising, telemetry or automatic cloud sync.

Finnhub keys use macOS Keychain. During migration, PanBar preserves an existing Keychain value or verifies a new write before removing the old database entry. If access fails, the legacy key can remain in SQLite. Older exports may contain credentials. Current plain-text JSON backups omit the key and ignore imported keys. CSV files and the latest automatic before-import.json snapshot beside the database are also plain text.

Preparing an AI preview reads local records. Only the generate button passes instructions and numbered statistics to Apple’s on-device model or an Ollama server on 127.0.0.1 port 11434. Percentages, market identifiers, drawdown, move sizes and counts can reveal financial information. The prompt omits symbols, names, free text, trades, absolute amounts and credentials. PanBar keeps no conversation log and never switches to a cloud model. Only use a trusted local server. It controls its own logs and network behavior.

Sending a device copy writes a plain-text file under PanBar-Sync in your chosen folder. It includes holdings, industries, portfolios, trades, adjustments, watchlists, alerts and triggers, daily values and returns. It excludes device settings, credentials, price caches, sampled moves and AI outputs. Your storage provider can upload and retain these files. Disconnecting leaves files in place. Delete them and any retained versions separately.

Enabled stock feeds receive requested tickers, including symbols tracked only by alerts. Tencent receives search queries. Finnhub receives the key in an HTTPS header. Index requests use Eastmoney and Tencent independently of stock settings. Eastmoney provides FX quotes. GitHub receives release checks on release builds at startup and on manual checks. Services can see your IP address and normal request metadata. Market data requests omit position sizes, costs, transactions and alert thresholds. External links open in your browser.

Screen sharing detection checks local window metadata and can miss sessions. PanBar does not retain window titles or screenshots. Privacy mode masks the ticker, popover, sensitive settings pages and new notification details. Existing notifications, other windows and exported files may still be visible. Check your screen before sharing.

To remove local data, save a blank Finnhub key, quit the app and remove the corresponding application support directory, preferences and exported files. macOS controls delivered notifications.

[问题反馈 / Contact](https://github.com/RoyalLiang/PanBar/issues)
