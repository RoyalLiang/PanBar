# 常在线盯盘

## 只在 Mac 上盯盘

在「设置 → 盯盘助手 → 自动盯盘」保存监控范围和阈值。打开「行情中断与恢复通知」后，在交易时段连续至少 3 次检查、持续至少 60 秒缺少新鲜行情时提醒一次。全部恢复时再提醒一次。午休、休市或监控范围变化会重置检查。停牌或来源延迟也可能触发。需要允许系统通知。

「交易期间防止 Mac 自动休眠」只在当前监控范围内有市场开盘、应用运行、在线且未隐藏时生效，可能增加耗电。合盖、主动休眠、退出、断电或断网都会影响监控。想在 Mac 关闭后继续接收异动，可以把独立程序部署到自己管理的常在线主机。

## 沪深大单买卖通知

在「自动盯盘 → 沪深大单通知」分别勾选买入和卖出，输入单笔门槛后保存。两项默认关闭。门槛按人民币万元填写，例如 100 表示 100 万元。冷却默认 5 分钟，可选 1、3、5、10、15 或 30 分钟。涨跌、回撤的每日去重与此项分开。打开 macOS 通知权限后可收到「大单买入」或「大单卖出」，最近记录见「今日简报」。默认隐去代码和金额。若希望查看金额，可在「定时通知」开启通知详情。

- 启用任一方向会另外向新浪分笔接口发送监控范围内的沪深股票代码和日期。仅当有该股票的有效实时行情时请求。分笔来源独立于报价排序。确认有权使用后再开启。
- 仅按新浪的买盘、卖盘标记（U、D）分类，跳过中性、未知方向和超过 30 秒的数据。单笔价格乘以股数达到门槛即可触发，不将多笔小单相加。同轮同方向只取达标的最新记录，同秒取金额最大的一条。去重按组合、代码和方向分别计算，跨重启保留。
- 该来源可能延迟、合并或遗漏成交，标记也可能与交易所主动方不同。盘中通知只作提醒，收盘研究仍把这些样本按方向未知处理。没有成交方向证据时不会根据五档挂单或价格涨跌推断。
- 每次轮换查询一只，两个标的查询起点至少间隔 5 秒，同一标的至少间隔 15 秒。遇到限流后等待 5 分钟。实际间隔还取决于行情刷新周期、网络和监控数量。多标的轮询无法保证每笔送达。

## 导出并检查

1. 保存设置，展开「常在线主机」，点「导出盯盘配置」。导出的是当前组合持仓和选定自选的代码、已启用且程序支持的行情源顺序、阈值与轮询秒数。请核实各源的使用许可。主机支持腾讯、东方财富，沪深股票还支持新浪。每个标的至少需要一个可用来源。
2. 在安装 Swift 5.9 或更高版本的 Linux 或 Mac 上构建。用专用非特权账号运行，将导出文件安全复制到该账号的私有目录，命名为 `plan.json`。
3. 先用 `--check` 离线校验。导出不会上传配置、建立托管服务或自动同步后续修改。

```sh
umask 077
git clone --branch 2.8.1-rc.1 --depth 1 https://github.com/RoyalLiang/PanBar.git
cd PanBar
swift build -c release --product panbar-monitor
mkdir -p "$HOME/.panbar"
chmod 700 "$HOME/.panbar"
cp .build/release/panbar-monitor "$HOME/.panbar/"
cd "$HOME/.panbar"
# 将导出的 plan.json 放在这里
chmod 600 plan.json
./panbar-monitor --check plan.json
```

示例只包含一只公开测试标的。默认 15 秒轮询，可选 5 至 300 秒，最多 200 个标的。涨跌和回撤阈值各为 1 至 20 的整数百分比。示例会检查涨跌 3% 和从当日高点回撤 2%。

```json
{"symbols":[{"code":"600519","market":"a"}],"sources":{"a":["tencent","sina"]},"move":3,"drawdown":2,"rises":true,"risks":true,"interval":15}
```

如启用了大单提醒，导出的 JSON 还包括可选字段 `"blockPolicy":{"buys":true,"sells":true,"minimum":100,"cooldown":5}`。主机会独立查询新浪分笔，向接收端发送 `largeBuy` 或 `largeSell` 事件，包含代码和成交时间，省略成交价、股数和金额。Mac 与主机分别去重。若两端同时运行，可能各收到一次。

## 接收通知

在主机的凭据管理器或权限为 600 的服务环境文件中设置 `PANBAR_WEBHOOK`，指向你控制的 HTTPS 地址。接收端须能处理 JSON 数组，拒绝未知调用，并按事件 `id` 去重。URL 可能包含访问令牌，勿粘贴进仓库或日志。程序拒绝明文 HTTP、URL 用户名密码和重定向。接收端返回 2xx 表示接收成功。

- `./panbar-monitor --once plan.json` 执行一轮真实检查，有新事件时会发出真实请求。没有开市标的时只报告数量，不能据此判断接收端可用性。
- `./panbar-monitor --run plan.json` 持续运行。按交易所本地时区和内置日历轮询沪深、港股、美股常规交易时段。休市时每 30 秒检查一次开市状态。保持系统时钟和时区库准确，留意[日历覆盖范围](CALENDAR.md)。
- 事件包含 UTC 时间、标的及涨幅、跌幅或回撤小数。行情缺口和恢复事件只带缺报数量。示例如下。

```json
[{"id":"example-1","time":"2026-06-05T02:05:00Z","type":"rise","symbol":{"code":"600519","market":"a"},"ratio":0.04}]
```

同一标的同类价格条件每个交易日一次。程序先将去重信息和待发送事件写入同目录的 `plan.json.state`，失败后退避重试，价格和中断提醒最多保留 5 分钟，大单提醒最多保留 30 秒，收市后丢弃相应价格提醒。主机崩溃可能导致重复投递。每份计划只运行一个实例。配置和状态含明文代码，需限制访问。停止并更换计划或接收端时，先检查未送达事件，使用独立文件名隔离不同计划。Mac 上的隐私开关、停用及清除操作不会影响主机。停用主机需停止服务、撤销接收地址并按需删除两个文件。

## 用 systemd 守护进程

将以下内容保存为专用账号的 `~/.config/systemd/user/panbar-monitor.service`。在 `~/.panbar/webhook.env` 中设置一行 `PANBAR_WEBHOOK=你的HTTPS地址`。用 `systemctl --user daemon-reload` 和 `systemctl --user enable --now panbar-monitor` 启动。通过 `systemctl --user status panbar-monitor` 核对状态。用户服务需要可持续运行的登录会话或由管理员启用 linger。修改配置后重启服务。停用用 `systemctl --user disable --now panbar-monitor`。

```ini
[Unit]
Description=PanBar market monitor

[Service]
WorkingDirectory=%h/.panbar
EnvironmentFile=%h/.panbar/webhook.env
ExecStart=%h/.panbar/panbar-monitor --run %h/.panbar/plan.json
Restart=on-failure
RestartSec=30
UMask=0077
NoNewPrivileges=yes

[Install]
WantedBy=default.target
```

独立程序不读取 Mac 钥匙串、股数、成本、收盘研究或模型授权，也不执行委托。它负责行情阈值、大单与中断通知。20 日区间、个股及组合 AI 复盘、盈亏与交易关注定时提醒仍由 Mac 应用处理。详情见[远端 Agent](AGENT.md)和[隐私说明](../PRIVACY.md)。
