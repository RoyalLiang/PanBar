# PanBar 隐私说明

## 本机数据

持仓、组合、交易、预警、预警记录、每日市值、偏好以及个股和汇率缓存存放在本地 SQLite。正式版默认路径为 ~/Library/Application Support/PanBar/panbar.sqlite，开发版使用独立的 PanBar-Dev 目录。指数缓存和部分界面设置也会使用应用的 UserDefaults。应用不包含广告、遥测或自动云同步。

Finnhub 密钥保存在 macOS 钥匙串。升级时，旧数据库中的密钥在钥匙串写入并回读成功后移除。如果钥匙串已有密钥，优先保留它。访问失败时界面会提示错误，旧值可能仍在数据库中。旧版备份可能包含密钥，请妥善保管。

JSON 备份是明文，包含组合、交易、历史数据、持仓、自选、预警及设置，排除 Finnhub 密钥。导入时不会读取旧备份中的密钥。导入前会覆盖数据库同目录下的 before-import.json。CSV 同样为明文。请自行保护和删除导出的文件以及系统备份。

## 网络和系统服务

- 获取个股行情时，启用的腾讯财经、东方财富、Yahoo Finance 或 Finnhub 会收到请求的代码，包括仅用于预警的代码。搜索框把查询词发送到腾讯 smartbox。Finnhub 通过 HTTPS 请求头接收你提供的密钥。
- 即使没有持仓，应用也可向东方财富和腾讯请求预设指数，并向东方财富请求外汇报价。个股优先级只控制个股请求。网络服务可以看到 IP 地址、请求时间和常规 HTTP 元数据。请求不包含持股数量、成本、交易记录或预警阈值。
- 正式版启动时和手动检查更新时会查询 GitHub Releases。打开外部行情、发布、问题反馈或捐赠链接会交给默认浏览器。
- 共享检测在本机检查屏幕上的窗口元数据，不存储窗口标题或截图。它可能漏报或误报。隐私模式会遮蔽菜单栏、浮窗、敏感设置页和新通知的详情。已送达通知、外部窗口和导出文件仍可能显示内容。共享前请先手动隐藏并确认画面。
- 如需清除数据，请在设置中清空并保存 Finnhub 密钥，退出应用后移除相应的应用支持目录、应用偏好和自行保存的文件。macOS 通知由系统管理。

## Privacy in English

PanBar stores portfolios, trades, valuations, alerts, history, preferences and caches locally in SQLite and UserDefaults. Debug and release builds have separate storage. PanBar has no advertising, telemetry or automatic cloud sync.

Finnhub keys use macOS Keychain. During migration, PanBar preserves an existing Keychain value or verifies a new write before removing the old database entry. If access fails, the legacy key can remain in SQLite. Older exports may contain credentials. Current plain-text JSON backups omit the key and ignore imported keys. CSV files and the latest automatic before-import.json snapshot beside the database are also plain text.

Enabled stock feeds receive requested tickers, including symbols tracked only by alerts. Tencent receives search queries. Finnhub receives the key in an HTTPS header. Index requests use Eastmoney and Tencent independently of stock settings. Eastmoney provides FX quotes. GitHub receives release checks on release builds at startup and on manual checks. Services can see your IP address and normal request metadata. PanBar does not send position sizes, costs, transactions or alert thresholds. External links open in your browser.

Screen sharing detection checks local window metadata and can miss sessions. PanBar does not retain window titles or screenshots. Privacy mode masks the ticker, popover, sensitive settings pages and new notification details. Existing notifications, other windows and exported files may still be visible. Check your screen before sharing.

To remove local data, save a blank Finnhub key, quit the app and remove the corresponding application support directory, preferences and exported files. macOS controls delivered notifications.

[问题反馈 / Contact](https://github.com/RoyalLiang/PanBar/issues)
