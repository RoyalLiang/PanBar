# PanBar 隐私说明

## 本机数据

持仓、组合、交易、预警、预警记录、每日市值、偏好以及个股和汇率缓存存放在本地 SQLite。正式版默认路径为 ~/Library/Application Support/PanBar/panbar.sqlite，开发版使用独立的 PanBar-Dev 目录。指数缓存和部分界面设置也会使用应用的 UserDefaults。应用不包含广告、遥测或自动云同步。

Finnhub 密钥保存在 macOS 钥匙串。升级时，旧数据库中的密钥在钥匙串写入并回读成功后移除。如果钥匙串已有密钥，优先保留它。访问失败时界面会提示错误，旧值可能仍在数据库中。旧版备份可能包含密钥，请妥善保管。

JSON 备份是明文，包含组合、交易、收盘数据及修订记录、组合风险规则与事件、资金流水编号、余额和总权益、持仓、自选、预警及设置，排除 Finnhub 密钥。导入时不会读取旧备份中的密钥。导入前会覆盖数据库同目录下的 before-import.json。CSV 同样为明文。请自行保护和删除导出的文件以及系统备份。

收盘缺报原因和复盘笔记保存在本机。笔记包括写下判断时的指标、来源、复查时间和结果，不会放进组合 JSON、设备副本或 AI 请求。替换组合数据会保留笔记。请在「复盘笔记」勾选所有组合，按需单独删除。系统级备份仍可能包含数据库。

2.0 的券商文件在本机解析。文件未选列和原始文件不会写入备份。明文 JSON 和设备副本包含导入后的资金记录、持仓类别、日末分类市值、历史汇率、换汇编号。2.0 的分析偏好和占比对照按组合保存在本机 UserDefaults，包含组合标识、分析参数、日期、各类权重与最大标的占比。在「AI 分析」按组合清除。模型可见勾选的类别、来源、占比和百分点变化，不能访问原始文件。

## 东方财富网页交易

点登录或交易入口后，WebKit 直接连接券商网站。独立临时会话不复用系统浏览器的 Cookie。PanBar 不读取或保存登录凭据、验证码或会话令牌，不向模型提供网页内容。买卖与撤单由本人在券商站点完成。

点击读取后，仅对指定持仓页的可见表格提取股票代码、名称、总持仓、可卖数量和单位成本，并在有明确脱敏资金账号时暂存该标记以检测账户变化。确认后持仓进入本地组合，用于估值、备份与已启用的分析。可卖股数和脱敏标记不写入组合。选择自动同步后将定期访问持仓页，停止同步不会删除已确认的变更。请在券商网页退出再结束会话。

## 普通账户持仓核对

在用户请求时，应用可以按名称匹配已运行的东财客户端，展示路径并经用户确认切换窗口。匹配不验证发行方，也不读取券商凭据、会话、窗口内容或剪贴板。用户选择的 CSV 或制表符文件仅在本机解析。明确确认后，总股数与单位成本会更新本地组合，新增股票还会保存代码和名称。持仓按现有组合的备份、行情和已开启的分析设置处理。可卖数量只用于本次预览。不会自动下单或删除文件。

## A 股模拟委托

模拟账户快照、委托和成交只供本机窗口使用，不写入组合数据库、备份、设备副本或远端 AI 请求。关闭窗口或重新选择账户会清空演练。应用不会登录券商或向券商下单。可选的 Python 适配器在你已有的授权终端调用只读接口，核对会话或账户，输出不含账号的快照文本。选择本地 JSON 后先预览，授权后每 10 秒重新读取同一文件，关闭窗口、切换组合、开启隐私模式或撤销授权时停止。可选的适配器仅在调用 publish 时写入专用文件。CSV 和 JSON 包含明文资金、持仓或成交信息，关闭窗口不会删除这些文件。模拟计划读取本机已有的日线和研究证据，不会额外调用模型。自动模式只作用于本次模拟会话。

## 盯盘通知与本机复核

提醒时间、盯盘开关、阈值和近期的组合、标的、触发类型与交易日去重记录存入本机 UserDefaults，组合导出不包含这些设置。本机盘中复核结果仅保存在内存。此项复核使用所选本机模型，输入是触发类型、比例及上次收盘的统计，不含账户、代码、绝对价格和原始成交。没有单独授权远端 Agent 时，自动化不会调用远端 AI。

系统通知中心保留已登记和送达的提醒。默认隐藏详情。启用详情可能在横幅、锁屏和通知历史中显示组合名称、盈亏、代码及交易关注。隐私模式下，应用尝试将待发通知更新为通用内容。已送达或即将送达的内容可能保留，请按需在系统设置中关闭预览、清理通知记录。

## 分笔与常在线主机

手动查看盘中分笔时，点击来源会向指定的新浪财经或东方财富发送代码等查询参数。盘中展示用的成交样本仅保留在窗口内存中。独立的收盘分笔研究仍按保存的研究计划运行。

在自动盯盘开启大单买入或卖出通知后，会轮询新浪分笔，发送沪深标的代码和交易日期。代码、组合、方向与最近触发时间在本机偏好中去重，近期大单金额和成交提醒明细仅保留在内存。通知标题会显示方向，默认隐藏代码和金额。打开通知详情后，系统通知中心可能保存代码、时间和成交金额。停用自动盯盘可停止该项本机轮询。

导出的盯盘配置为明文，含监控代码、来源、涨跌和回撤阈值、轮询间隔、已开启的大单方向与金额门槛，不含成本、股数或凭据。导出不会自动上传。自行部署后，主机会向所选公开行情源请求代码，也会向自行设置的 HTTPS 接收端发送事件编号、时间、标的与异动比例，或行情中断和恢复计数。主机启用大单时向新浪请求分笔，同时向接收端发送大单方向、代码和时间，省略成交金额。待发数据和去重信息保存在配置旁的明文状态文件。主机独立运行，Mac 端停止盯盘、开启隐私模式或删除组合不会自动停止主机。请在主机停用程序、撤销接收地址并清理文件。详见[部署与停用](docs/MONITOR.md)。

## 2.8 远端 Agent

默认关闭。在「盯盘助手 → 远端 Agent」核对授权后，运行中的应用可按所选组合、标的和任务自动请求所选 HTTPS 模型。无需逐次确认，每次尝试均可能计费。服务商会收到认证信息、模型 ID、指令、任务周期、分析偏好和回撤阈值，以及涨跌幅、区间偏离、成交量比率、样本数量、评级分布等统计。统计和请求时间可能透露投资偏好。请求正文不含标的代码或名称、组合和账户、具体交易日期、绝对价格、金额、原始成交、研报文本或备注。价格边界、持仓和情景影响留在本机。服务商可看到 IP 和其他网络元数据，按其条款记录和计费。

单独授权组合收盘研判时，模型还会收到样本数、形态和分歧数量、强弱、等权涨跌和回撤汇总。组合研判请求不含标的代码、持仓权重和后续信号表现。

本机 UserDefaults 存储组合和标的、授权配置的标识与版本、偏好、请求日期、去重标识、错误状态，以及每组合最近 40 份单股研报及 12 份组合研报。研报可能含代码、收盘日期、区间价格与统计。以上内容不随组合备份和设备副本迁移。停用并清除研报会删除授权和该组合的个性化研报，保留请求时间、短期去重标识和冷却记录以防重复计费。更改或删除已授权的模型会撤销相应授权并清除相应研报。取消无法撤回已发出的请求。本机系统备份仍可能包含偏好设置。

## 2.7 行情与批量设置

沪深股票可单独启用新浪行情，默认关闭。报价异常、滞后或缺失时，仅向该市场已启用的后续来源补查代码。五档挂单只用于本次运行的展示，不写入磁盘行情缓存，不提交给模型。研究和交易选择框的名称及拼音筛选在本机进行。手动 AI 分析上次选用的本机模型名称保存在本机偏好设置。批量复盘先预览再保存，网络来源与自动模型按清单生效。暂停计划保留历史数据。

Sina stock quotes are opt-in. Anomalous, delayed or missing quotes may be sent to other enabled providers for that market. Order books stay in memory and are excluded from model requests. Name and pinyin filtering in the research and trade selectors runs locally. The last manual on-device model choice is saved in local preferences. Batch plan changes take effect after preview and save. Pausing preserves previous observations.

## 持仓研究

研究计划、选定证券、关联组合、门槛、日线、逐笔样本、研报评级、来源、标题和链接编号、下载状态及时间、收盘卡、本机模型标识和排序及核对编号保存在本机 SQLite，不写入组合备份或设备副本。手动文件替换同类数据并关闭该类下载。新浪滚动保留最近 21 个交易日内的收盘样本及最近一次获取的样本。卖出不会自动清除研究。在持仓研究的自动化中可删除，完全替换组合数据也会清除研究。复查笔记独立保留。

手动获取或单独启用定时下载时，日线来源 Yahoo 或腾讯财经收到标的代码，新浪财经的分笔样本和东方财富的研报请求还会附带查询日期。各来源分别授权，不自动切换。点击研报链接会在默认浏览器中打开东方财富。HTTPS 文件仅在手动点击时向填写的地址发起请求，地址不保存。请只使用可信且有权访问的来源。历史源与实时行情源设置独立。本机自动排序只用主动选择的 Apple 设备端模型或本机 Ollama。手动模型复核可见选定的收益、量价、评级数量、交易方向覆盖比例及情景比例，不发送研报来源和标题、价格、绝对金额、原始成交或日期。受限解释只保存自动排序的编号，不保存模型对话。

## AI 分析与设备同步

- 点击「准备分析数据」只读取本机记录。默认使用 Apple 设备端模型或本机 127.0.0.1 端口 11434 的 Ollama。模型不可用时不会自动切换到远端。第三方本机服务的日志和网络行为由该服务控制。
- 选择远端服务后，接口地址、模型 ID、协议和密钥保存在本机 macOS 钥匙串的独立条目中，排除在数据库、备份和设备副本之外。保存配置不会发送请求。「测试连接」会发送认证信息、模型 ID 和固定测试语句，不包含组合统计，也可能产生费用。
- 手动分析每次确认发送后，所选 HTTPS 服务会收到 API 密钥、模型 ID、指令和勾选的统计，还会看到 IP 地址和常规请求信息。应用拒绝重定向。统计可能含市场、币种、收益与费用占比、权重、回撤、涨跌幅、资金和时间加权收益率、核对区间及区间外流水条数、样本数量、预警与采样中断次数。提示词省略股票代码和名称、组合名、备注、交易明细、具体日期、绝对金额和密钥。比例仍可能反映投资偏好。Responses 请求会设置 store=false，不引用上一轮的回复 ID，服务商仍可能留存日志。
- PanBar 不保存对话。切换组合、离开分析页、关闭设置或开启隐私模式会清空预览和解读。取消不能撤回已经发出的内容。远端服务的留存、训练用途和计费受服务商条款约束。要移除远端配置，请在「AI 分析 → 远端服务」逐个删除模型，并在服务商处按需撤销密钥和删除数据。
- 「发送本机副本」会将明文文件写入所选目录下的 PanBar-Sync 文件夹。副本包含持仓、组合、交易、调整记录、行业、自选、预警与触发记录、日市值、带修订记录的收益历史、组合风险规则和事件、资金流水编号、金额与总权益。行情缓存、异动采样、模型输出、设备设置和密钥不随副本发送。目录的同步服务可能将文件上传至其他设备或云端。断开连接后文件仍保留，请按需在共享目录和提供方的版本历史中删除副本。

## 网络和系统服务

- 获取个股行情时，启用的腾讯财经、东方财富、新浪财经、Yahoo Finance 或 Finnhub 会收到请求的代码，包括仅用于预警的代码。搜索框把查询词发送到腾讯 smartbox。Finnhub 通过 HTTPS 请求头接收你提供的密钥。
- 即使没有持仓，应用也可向东方财富和腾讯请求预设指数，并向东方财富请求外汇报价。个股优先级只控制个股请求。网络服务可以看到 IP 地址、请求时间和常规 HTTP 元数据。请求不包含持股数量、成本、交易记录或预警阈值。
- 正式版启动时和手动检查更新时会查询 GitHub Releases。打开外部行情、发布或问题反馈链接会交给默认浏览器。
- 共享检测在本机检查屏幕上的窗口元数据，不存储窗口标题或截图。它可能漏报或误报。隐私模式会遮蔽菜单栏、浮窗、敏感设置页和新通知的详情。已送达通知、外部窗口和导出文件仍可能显示内容。共享前请先手动隐藏并确认画面。
- 如需清除数据，请先删除所有远端模型，在设置中清空并保存 Finnhub 密钥，退出应用后移除相应的应用支持目录、应用偏好和自行保存的文件。macOS 通知由系统管理。

## Privacy in English

The optional remote agent is off by default. A separate grant lets the running app call one HTTPS model automatically for chosen instruments, tasks and portfolio. Each attempt may incur fees. The provider receives credentials, model ID, instructions, task period, style, drawdown threshold, ratios, trade sample counts and rating summaries. Timing, statistics and IP metadata may reveal preferences. Prompts omit tickers, names, accounts, exact dates, prices, amounts, raw trades, notes and analyst text. Position impact stays local.

Local UserDefaults stores portfolio and instrument IDs, grant and profile references, usage, retries, status and up to 40 structured reports per portfolio. These may include local prices, codes, dates and evidence. Portfolio exports and device copies exclude them. Disabling the agent clears its grant and reports and retains attempt times, short-term identifiers and cooldowns. Editing or deleting the model also revokes related grants and clears associated reports. System backups may retain local preferences. Cancellation cannot recall submitted requests.

Research plans, symbols, portfolio references, thresholds, history, imported trades, analyst sources and ratings, close cards and ranked indices stay in local SQLite. They are excluded from portfolio exports and device copies. Selling does not remove them. Clear a plan under Research → Schedule or replace portfolio data to remove research. Private notes are kept separately. With separate manual or scheduled permission, historical bars send tickers to Yahoo or Tencent, trades to Sina and research to Eastmoney. The latter two requests specify dates. Report titles, IDs, update times and model selections stay on this Mac. Opening a report visits Eastmoney in the default browser. Sina samples roll over 21 sessions. A custom HTTPS CSV address is accessed manually and is not saved. On-device scheduled ranking uses only the selected Apple on-device model or local Ollama. Confirmed manual research requests can include selected ratios, analyst counts, direction coverage and scenario statistics. No trade rows, raw prices, amounts, source names or dates are included.

PanBar stores portfolios, trades, valuations, alerts, history, preferences and caches locally in SQLite and UserDefaults. Debug and release builds have separate storage. PanBar has no advertising, telemetry or automatic cloud sync.

Finnhub keys use macOS Keychain. During migration, PanBar preserves an existing Keychain value or verifies a new write before removing the old database entry. If access fails, the legacy key can remain in SQLite. Older exports may contain credentials. Current plain-text JSON backups omit the key and ignore imported keys. CSV files and the latest automatic before-import.json snapshot beside the database are also plain text.

Close diagnostics and review notes stay on this Mac. Notes include evidence, follow-up dates and outcomes. Portfolio backups, device copies and AI requests exclude them. Replacing portfolios preserves notes. Choose all portfolios under Review notes to delete individual entries. System backups can still contain the local database. Portfolio JSON backups and device copies include close corrections, portfolio alert rules and their event histories, and plain-text statement references, cash amounts and equity.

Broker files are parsed locally. Backups and manual device copies contain imported records, FX references, historical rates and classifications. Raw files and unmapped columns are excluded. Portfolio presets and weight comparisons use local UserDefaults, including portfolio IDs, options, dates, class weights and largest position weight. Clear them per portfolio in AI analysis. Selected categories, sources, percentages and percentage point changes can be included in prompts.

AI previews are prepared locally. The default options are Apple’s on-device model and Ollama on 127.0.0.1 port 11434. There is no automatic fallback to a remote provider. Use a trusted local server, which controls its own logs and network behavior.

Remote endpoints, protocols, model IDs and keys are stored separately in this Mac’s Keychain and excluded from the database, backups and device copies. Saving a profile does not make an API request. A connection test sends authentication, a model ID and a fixed test prompt without portfolio facts. It may incur charges.

After each manual confirmation, the selected HTTPS endpoint receives the API key, model ID, instructions and checked statistics. It also sees normal request metadata and your IP address. Redirects are blocked. Market and currency identifiers, percentages, drawdowns, weighted returns, statement counts, sampling and alert counts can reveal investment preferences. Responses requests set store=false and omit previous response IDs. The provider can still retain logs. Prompts exclude tickers, names, notes, trade details, exact dates, monetary amounts and keys.

PanBar keeps no conversation history. Switching portfolios, leaving analysis, closing settings or enabling privacy mode clears the preview and interpretation. Cancelling cannot recall submitted data. Provider terms govern retention, training and billing. To remove credentials, delete each profile in AI analysis → Remote service. Revoke keys and request deletion with the provider as needed.

Sending a device copy writes a plain-text file under PanBar-Sync in your chosen folder. It includes holdings, industries, portfolios, trades, adjustments, watchlists, alerts and triggers, daily values and returns. It excludes device settings, credentials, price caches, sampled moves and AI outputs. Your storage provider can upload and retain these files. Disconnecting leaves files in place. Delete them and any retained versions separately.

Enabled stock feeds receive requested tickers, including symbols tracked only by alerts. Tencent receives search queries. Finnhub receives the key in an HTTPS header. Index requests use Eastmoney and Tencent independently of stock settings. Eastmoney provides FX quotes. GitHub receives release checks on release builds at startup and on manual checks. Services can see your IP address and normal request metadata. Market data requests omit position sizes, costs, transactions and alert thresholds. External links open in your browser.

Screen sharing detection checks local window metadata and can miss sessions. PanBar does not retain window titles or screenshots. Privacy mode masks the ticker, popover, sensitive settings pages and new notification details. Existing notifications, other windows and exported files may still be visible. Check your screen before sharing.

To remove local data, delete all remote profiles, save a blank Finnhub key, quit the app and remove the corresponding application support directory, preferences and exported files. macOS controls delivered notifications.

[问题反馈 / Contact](https://github.com/RoyalLiang/PanBar/issues)
