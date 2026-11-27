# SysPulse 性能、设计与安全审查

2026-11-27 · 基线 `f6fb4434de94a6e9153d3d3912001f755c25d376` · Release 0.5.6（19）· 本地 macOS 实机

**交付状态**　12 项已在源码修复。逐项验收、基准复跑命令和菜单栏修复见附录 E。改名 AirPods 的识别、电量与半岛动效见附录 F。本机仍安装旧版特权助手。

## 1. 审查结论（Executive Summary）

优先处理 SMC 助手的提权输入验证。当前安装流程会把用户可写位置的二进制和服务定义交给管理员授权的安装步骤，构建时的签名检查没有延伸到最终安装输入。这个边界可以从源码和文件权限核实；实际提权未验证。

最明确的性能开销来自概览页实时数字滚动。在相同机器和测量入口上，保留过渡的两轮 60 秒平均 CPU 为 **15.53% / 13.23%**；仅移除共享数字过渡和关联动画后为 **2.56% / 2.61%**。两组结束时的物理内存分别为 **208.0 / 183.6 MiB** 和 **49.4 / 52.2 MiB**。第 5 节给出启动、静置和关窗三种口径。

用户会看到的误判也已复核：IPv4、IPv6 指定接口监听会标成“仅本机”；本机 4 个实际运行的系统守护进程在模型中均为未加载、未运行；两把转速范围不同的风扇即使选择曲线 100%，也会收到同一个目标 RPM。

### 维度评分（Score Dashboard）

评分是本次证据的工程判断，满分 10；复现条件和影响范围见各条目。

| 维度 | 分数 / 等级 | 依据 |
|---|---:|---|
| 性能 | 6.5 / B | 概览数字过渡有两轮对照，日历批量解析有独立计时；窗口与进程树回收检查通过。 |
| 设计 | 6.5 / B | 守护进程身份域、风扇百分比换算和硬件部分成功会影响用户决策；英文设置存在一处实测裁切。 |
| 安全 | 5.5 / B | 提权输入缺少身份验证，免密通道按 UID 授权，通知生命周期和端口可信分类存在可定位缺口。 |

### 数量（Finding Statistics）

| 严重性 | 数量 |
|---|---:|
| Critical | 0 |
| High | 1 |
| Medium | 10 |
| Low | 1 |
| Info | 0 |
| **Total** | **12** |

“已确认”指条目中的具体行为、授权条件或控制流。与之关联的风险后果分别标明实机、离线、故障替身或静态复核。长期泄漏、真实提权、硬件损害均无本次实测证据。

## 2. 项目与覆盖（Project Map）

从干净的本地 `main` 导出固定提交，在临时目录完成编译、运行和对照，日常运行的 `dist/SysPulse.app` 保留。基线含 75 个受跟踪文件、53 个产品 Swift 文件和 12 个 XCTest 文件。以下为重点调用链。

| 入口 | 主要路径 | 外部边界 |
|---|---|---|
| 菜单栏与弹窗 | `SysPulseApp → AppState → VitalsSampler / ProcessMonitor → OverviewTabView / ProcessDisplayDeriver` | Mach、Darwin、IOKit、AppKit/SwiftUI 窗口 |
| 启动项与端口 | `LaunchdAuditor / NetworkLogAuditor → AnomalyEngine → StartupTabView / PortsLogsTabView` | 当前会话及系统 launchd 域、本机进程与监听信息 |
| 风扇与电池 | `AppState → SystemActions → SMCHelperClient → syspulse-smc → SMCClient` | 管理员授权、Unix socket、root 守护进程、硬件 |
| 灵动半岛 | `SettingsView → NotchIslandController → CalendarEventMonitor / NotchNotificationMonitor` | EventKit、辅助功能、受保护的本地通知数据库 |
| 发布与验证 | `Package.swift`、`scripts/build-app.sh`、`.forgejo/workflows/ci.yml`、`UIBenchmarkRunner` | SwiftPM、系统框架、签名、实机桌面会话 |

### 覆盖矩阵（Coverage Matrix）

| 维度 | 覆盖信心 | 已检查 | 边界 |
|---|---|---|---|
| 性能 | 高（此机与选定负载） | Release 六页、菜单栏、设置、收纳栏、半岛、进程树、缓存扫描、自然回收、两组长时静置对照、`sample` 和 `vmmap` | 单台 Apple Silicon；无数小时驻留、耗电量或历史版本同条件 A/B。实验采用基准模式和当前机器配置。 |
| 设计 | 中 | 模型到 UI 的语义、警告与报告、启动项域、曲线、部分写入、权限启停；检查 34 张截图中的中英、明暗、指定高对比度、滚动底部、半岛状态 | 视觉基准混合实况和注入示例；未逐项操作 VoiceOver、所有显示器或实物 USB。 |
| 安全 | 中 | 提权与输入出处、IPC 对端识别、指令边界、通知订阅、端口分类；核对命令超时、诊断脱敏、系统权限入口和包依赖 | 权限边界采用源码与只读属性；无真实提权、修改权限、硬件写入、外部网络可达性测试。未审查 Git 历史中的秘密或第三方平台本身。 |

主机为 MacBookPro18,1、Apple M1 Pro、10 核、32 GiB、macOS 26.5.2（25F84）、Apple Swift 6.3.3。附录 A–D 从同一提交重建；字节、CPU 和进程数随机器及后台负载变化。

## 3. 优先风险（Top Risks）

| 优先级 | 条目 | 决策依据 |
|---|---|---|
| 1 | S1 提权安装输入 | 潜在影响跨越普通账户和 root，应先收紧管理员授权最终接受的内容。 |
| 2 | S4 通知监听、D3 风扇部分写入 | 用户已关闭功能或收到失败提示，但底层操作仍可能存在。两个生命周期问题均用替身复现。 |
| 3 | P1 概览数字过渡 | 对照结果量化了实际代价，可做局部修改并据实选择保留哪些动效。 |
| 4 | S3/S5 监听端口、D1 守护进程 | 用户依赖这些状态作排障和信任决策；有离线或实机只读核对方法。 |

## 4. 逐项证据（Detailed Findings）

路径均相对审查提交。仅写文件名的后续引用沿用同一组件目录；`Views` 位于 `Sources/SysPulse`。工时为单人修复和局部回归的估计。

### Finding: S1 · 提权安装时缺少对输入来源的独立验证

- Severity: High
- Confidence: High
- Category: Security
- Status: Confirmed
- Affected area: SMC 助手的安装、升级及未安装时的交互式调用。
- Evidence: `Sources/SysPulseCore/SystemActions.swift:201–215,237–261,407–435`；`scripts/build-app.sh:90–91`。本地部署包中助手及其父目录均由登录用户拥有，所有者可写。构建时签名验证成功。 [SystemActions](Sources/SysPulseCore/SystemActions.swift#L237)
- Problem: 安装逻辑接受可执行的同目录助手，同时从用户临时目录取得服务定义。授权端按路径装入文件，代码中找不到对实际将安装的文件及服务定义的独立真实性检查。
- Why it matters: 这些输入跨入 root 执行边界，系统授权面板给出的授权不会替应用验证输入的发布身份。
- Realistic failure scenario: 前提是本地账户环境的输入完整性已受影响，用户随后批准一次合法安装、升级或交互式操作。静态路径确认了信任缺口，未经授权执行、持久化和真实提权均未实测。
- Minimal fix: 优先迁移到系统管理的已签名服务注册机制，固定发布身份，把服务定义纳入签名包；在迁移前使用受保护的暂存副本，在受信端验证最终文件身份及配置后再激活。
- Better long-term fix: 安装、升级和临时调用共用同一条身份验证路径；为本地自签安装显式定义可信身份与升级策略。
- Regression test suggestion: 在不具备提权能力的安装器替身上验证有效、签名不匹配、配置偏差和验证后来源变化四种输入；后三项须在激活前失败。
- Estimated effort: 2–4 人日。

### Finding: S2 · 免密硬件控制授权覆盖整个登录账户

- Severity: Medium
- Confidence: High
- Category: Security
- Status: Confirmed
- Affected area: 已安装的按需启动 SMC 守护进程。
- Evidence: `Sources/syspulse-smc/main.swift:136–163,165–185`、`Sources/SysPulseSMC/SMCHelperProtocol.swift:129–154`。接收端调用 `getpeereid`，允许安装者 UID 或 root，随后分派有限的硬件命令。 [守护进程授权判断](Sources/syspulse-smc/main.swift#L136)
- Problem: 助手区分账户，未进一步验证调用应用。同一 UID 下的其他获准访问该本地服务的进程也处于授权边界内。
- Why it matters: 安装后，风扇、电池操作的授权面比应用内的确认界面更广。协议白名单和硬件限幅仍然生效。
- Realistic failure scenario: 预先安装助手，且同一账户中有不受信任的本地进程；其身份能满足当前账户检查。这里只核对授权条件，没有发送硬件写请求。
- Minimal fix: 将写操作绑定到受信客户端身份，例如在可获得审计令牌的 XPC 边界校验签名要求，同时保留 UID、命令白名单和限幅。
- Better long-term fix: 把只读状态与硬件写能力分别授权，保留可撤销的安装流程。
- Regression test suggestion: 对授权函数注入同一 UID 的两个不同应用身份，再加入其他 UID、身份不可用与可信客户端，用空操作硬件后端验证。
- Estimated effort: 1–3 人日，与 S1 共用身份设计。

### Finding: S3 · 绑定具体网卡地址的 TCP 服务显示为“仅本机”

- Severity: Medium
- Confidence: High
- Category: Security
- Status: Confirmed
- Affected area: 端口列表、暴露告警与诊断报告。
- Evidence: `Sources/SysPulseCore/NetworkLogAuditor.swift:321–342`、`Sources/SysPulseCore/AnomalyEngine.swift:234–244`、`Sources/SysPulse/Views/PortsLogsTabView.swift:157–174`。附录 B 实际调用 Release 解析器，文档用 IPv4、IPv6 单播地址均返回 `false`，通配地址返回 `true`。 [端口分类](Sources/SysPulseCore/NetworkLogAuditor.swift#L321) · [列表标签](Sources/SysPulse/Views/PortsLogsTabView.swift#L162)
- Problem: 解析器只将通配绑定归入对外监听；其余全部落到“仅本机”，同一布尔值还筛掉告警和诊断中的对外监听。
- Why it matters: 服务即使绑定到局域网或 VPN 接口，也会和回环监听得到相同的安全提示。
- Realistic failure scenario: 用户将开发服务绑定特定网卡地址后查看端口页。实际可达性取决于路由和防火墙，SysPulse 已在判断绑定范围时丢失了区别。
- Minimal fix: 区分回环、通配、指定非回环接口和无法识别的地址。对指定接口描述其绑定范围，并在告警与诊断中一致使用。
- Better long-term fix: 将绑定范围建模为枚举，单独表示可达性未知。
- Regression test suggestion: 用附录 B 的五个端点验证解析、列表标签及告警，以 IPv6 scope、IPv4 映射地址和无法解析输入补足边界。
- Estimated effort: 0.5–1 人日。

### Finding: S4 · 关闭灵动半岛后，打开设置可重新启动通知监听

- Severity: Medium
- Confidence: High
- Category: Security / Privacy
- Status: Confirmed
- Affected area: 通知数据库和辅助功能监听的启停。
- Evidence: `Sources/SysPulse/Views/SettingsView.swift:81–85` → `SysPulseApp.swift:164–170` → `NotchIslandController.swift:539–546`。停用路径在同文件 `1014–1028`。`NotchNotificationMonitor.swift:55–74,88–106` 的 `stop()` 释放订阅并保留模式；刷新先检查旧模式并可重启后端。附录 C 使用原方法体和替身得到 `false → true`。 [关闭与刷新](Sources/SysPulse/NotchNotificationMonitor.swift#L66) · [总开关检查](Sources/SysPulse/NotchIslandController.swift#L539)
- Problem: 总开关的判断晚于监听重启动作。即使从未选择数据库模式，启动时的状态刷新也会查找数据库文件并尝试只读打开，以探测权限。
- Why it matters: 已授权的通知数据源可在功能关闭后继续被读取或解析。接收界面会在表面停用时丢弃事件，仍会发生上游工作。
- Realistic failure scenario: 曾启用数据库通知且已有权限，关闭半岛后再次打开设置。此时旧模式保留，订阅对象已清空，刷新条件成立。权限探测本身只打开并关闭文件。
- Minimal fix: 让活动表面和当前模式共同决定后端生命周期；拆开纯权限查询与启动订阅，关闭状态的刷新不得启动监听。
- Better long-term fix: 按选中的数据源探测能力，将开启、停止、重新授权放进同一个可测试状态机。
- Regression test suggestion: 空数据库及 AX 替身覆盖关闭、设置重开、拔掉刘海显示器和恢复授权；关闭状态的订阅启动计数应恒为零。
- Estimated effort: 0.5–1 人日。

### Finding: S5 · 端口页用进程名称授予“系统服务”待遇

- Severity: Medium
- Confidence: High
- Category: Security
- Status: Confirmed
- Affected area: 预期系统监听的识别、默认隐藏和告警。
- Evidence: `Sources/SysPulseCore/NetworkLogAuditor.swift:5–13,294–324`，`Sources/SysPulse/AppState.swift:191,386–388`，`Sources/SysPulseCore/AnomalyEngine.swift:234`。识别依据包含进程显示名和 `lsof` 短名称；数据流没有可执行文件的系统来源或签名证明。 [系统服务判定](Sources/SysPulseCore/NetworkLogAuditor.swift#L321)
- Problem: 面向展示的字符串兼作受信身份。原始短名的匹配还可以独立于已解析的进程名称决定结果。
- Why it matters: 身份未经确认的监听项可能被默认折叠，并被排除在对外监听告警之外。
- Realistic failure scenario: 本机存在名称相同但来源不同的程序，且服务在非回环地址上监听。这里确认了误分类条件，未在系统中启动任何仿冒服务。
- Minimal fix: 只对已验证系统来源的进程应用系统豁免；无法取到身份时显示为普通或未知服务。
- Better long-term fix: 把显示名称、可执行文件身份和用户主动信任选项分开建模。
- Regression test suggestion: 在离线分类器中使用相同显示名但不同来源、短名有歧义及身份解析失败的元数据；仅已验证来源可以获得系统豁免。
- Estimated effort: 0.5–1.5 人日。

### Finding: P1 · 概览页静置时，实时数字动效显著增加 CPU 与物理内存

- Severity: Medium
- Confidence: High
- Category: Performance
- Status: Confirmed
- Affected area: 打开概览、采样继续运行、鼠标无输入。
- Evidence: `Sources/SysPulse/DesignSystem.swift:43–51` 的共享数字过渡被概览的九处读数调用，例如 `Views/OverviewTabView.swift:541,604,767,834–838`。原版、延长观测版和关闭数字过渡的对照数据见第 5 节。 [数字过渡](Sources/SysPulse/DesignSystem.swift#L43) · [概览读数](Sources/SysPulse/Views/OverviewTabView.swift#L541)
- Problem: 原版三次短测为 18.82%–20.76% 自身 CPU。延长的两个对照基线在另加的一分钟内仍消耗明显 CPU，物理内存升至约 200 MiB。
- Why it matters: 对常开监控窗，持续占用影响电池和其他前台任务。第二轮 `vmmap` 显示增长主要落在小对象堆区域；两轮间存在回落，现有证据不足以判定泄漏。
- Realistic failure scenario: 约千进程的 M1 Pro 机器上保持概览开启。持续变化的读数反复触发过渡；4 秒启动样本还混有初次审计，60 秒测量单列。
- Minimal fix: 优先给高频遥测读数使用静态等宽数字；低频状态变化再逐项恢复过渡，用相同窗口复测 CPU、峰值和关闭后的回收。
- Better long-term fix: 在固定配置上保留热身后 60 秒静置门禁，记录读数变化次数，使动画回归与系统背景负载可分辨。
- Regression test suggestion: 按附录 D 对同一基线串行运行两种构建，保持同一工作负载；另测关闭弹窗与系统减少动态效果。
- Estimated effort: 0.5–1 人日实施，另留多机基准时间。

### Finding: P2 · 日历刷新在主线程反复解析整周会议链接

- Severity: Medium
- Confidence: High
- Category: Performance
- Status: Confirmed
- Affected area: 已授权并开启的日历提示，尤其是多个工作日历。
- Evidence: `Sources/SysPulse/NotchContextMonitors.swift:218,255–261,331–343,354–367,370–402`；`Sources/SysPulseCore/NotchIslandModels.swift:498–513,532`。Release 测试用固定地点、备注和会议地址，25 / 100 / 250 条记录的解析中位数为 4.62 / 18.56 / 46.20 ms。 [日程刷新](Sources/SysPulse/NotchContextMonitors.swift#L370) · [链接检测器](Sources/SysPulseCore/NotchIslandModels.swift#L508)
- Problem: 每分钟以及 EventKit 变更时同步查询七天日程，每个非空候选字段重新建立链接检测器。主线程要同时承担查询、解析和界面事件。
- Why it matters: 100 条输入仅解析阶段已超过 60 Hz 下一帧的 16.7 ms 预算；EventKit 查询和页面布局尚未计入。
- Realistic failure scenario: 日历已授权且七天窗口内有大量含地点和备注的日程，同步变更或分钟刷新恰好遇到指针或展开操作。
- Minimal fix: 复用链接检测器，按事件内容变更缓存解析结果；分钟倒计时从现有日程更新，避免每分钟重新查询未变化的数据。
- Better long-term fix: 用独立串行执行上下文拥有 EventKit 存储并交付纯值快照，合并密集的存储更新通知。
- Regression test suggestion: 按附录 B 重复 25、100、250 条固定输入；以假的日历存储计数，验证分钟更新复用快照，再用脱敏日程测端到端耗时。
- Estimated effort: 1–2 人日。

### Finding: D1 · 启动项使用当前会话的服务表判断系统守护进程

- Severity: Medium
- Confidence: High
- Category: Design
- Status: Confirmed
- Affected area: 启动项列表和系统域状态。原则 3.1、7.3。
- Evidence: `Sources/SysPulseCore/LaunchdAuditor.swift:50–84,167–173,206–215`，`Sources/SysPulse/Views/StartupTabView.swift:282–292`。本机 4 个系统域服务的公开状态都是 `running`；同一批审计模型全部返回 `isLoaded=false, isRunning=false, isDisabled=false`。 [域状态查找](Sources/SysPulseCore/LaunchdAuditor.swift#L167) · [界面状态](Sources/SysPulse/Views/StartupTabView.swift#L282)
- Problem: GUI 域的 `launchctl list` 被当作所有条目的运行状态来源。系统域的 `print-disabled` 只描述禁用策略，无法补回运行状态。
- Why it matters: 正常工作的第三方守护进程被显示为闲置；遇到两域同名标签时还有串用状态的可能。
- Realistic failure scenario: 打开启动页检查系统级后台服务。附录 B 只显示配对的布尔值和系统状态，不需提供本机软件名称。
- Minimal fix: 按 domain 和 label 建索引，系统服务使用 system 域快照。无法获得快照时显示未知并保留采样来源。
- Better long-term fix: 以 `(domain, label)` 贯穿采样、分类、缓存和测试，并对实际使用的查询设置时间和输出上限。
- Regression test suggestion: 覆盖仅系统域运行、两域同名且状态相反、系统域读取失败和禁用但已加载四组输入。
- Estimated effort: 1–2 人日。

### Finding: D2 · 自动风扇曲线把第一把风扇的 RPM 套用到所有风扇

- Severity: Medium
- Confidence: High
- Category: Design
- Status: Confirmed
- Affected area: 自动曲线的百分比与多风扇调速；原则 3.1、7.2。
- Evidence: `Sources/SysPulse/AppState.swift:1594–1599,1628–1634`、`Sources/SysPulseSMC/SMCClient.swift:310–319,345–359`、`Sources/SysPulseSMC/FanModels.swift:49`。只读 `status --json` 得到两把风扇范围 1499–4296、1499–4744 RPM。 [曲线目标计算](Sources/SysPulse/AppState.swift#L1628)
- Problem: 曲线选择第一把风扇为参考，只换算一个转速给全组，另一把仅做上下限裁剪。
- Why it matters: 设置 100% 时，第二把目标会是 4296 RPM，比自身最高值少 448 RPM，对应其可调区间的 86.2%。
- Realistic failure scenario: 异构双风扇进入曲线高温档。数值是对真实硬件区间按生产公式计算的目标；未设定转速，也未测温升。
- Minimal fix: 让每把风扇按自身区间换算，共用已有批量目标 API，保留当前迟滞和写入合并逻辑。
- Better long-term fix: 将百分比到各风扇 RPM 的映射提取为纯函数，手动同步 RPM 的规则保持单独表达。
- Regression test suggestion: 用本机两组范围，断言 100% 分别得到 4296 与 4744，然后覆盖单风扇和相同范围。
- Estimated effort: 0.5 人日。

### Finding: D3 · 多风扇写入中途失败会留下部分手动状态

- Severity: Medium
- Confidence: High
- Category: Design
- Status: Confirmed
- Affected area: 手动、批量与曲线共享的 SMC 写入路径；原则 4.4、6.3。
- Evidence: `Sources/SysPulseSMC/SMCClient.swift:324–360`，`Sources/SysPulse/AppState.swift:799–817,827–841`。附录 C 调用了原始写入方法体，第二把的目标写入报错后，两把已记录为手动，只有第一把记录有新目标。 [批量写入](Sources/SysPulseSMC/SMCClient.swift#L340)
- Problem: 各风扇分别按“改模式、写目标”执行；后续失败直接抛出，前面成功的更改没有补偿。手动 UI 的失败分支只设错误消息。
- Why it matters: 用户看到请求失败，设备可能已部分改变，不能据此判断当前由谁控制散热。写入失败在真实硬件上的概率尚未测量。
- Realistic failure scenario: 第二个目标写入被驱动拒绝，或多风扇中后一个数据类型不支持。测试后端只记录调用，完全不接触 SMC。
- Minimal fix: 先验证全部目标和编码；保存原状态并跟踪已改风扇。失败后按可验证的恢复策略逐项处理、立即回读，明确报告未能恢复的风扇。
- Better long-term fix: 让硬件后端可注入，对部分成功返回结构化结果；将恢复失败作为独立 UI 状态。
- Regression test suggestion: 对每一个写入位置注入错误，覆盖原本自动、原本手动、补偿失败，核对最终模式与 UI。
- Estimated effort: 1–2 人日，硬件验收单列。

### Finding: D4 · 助手升级的容错分支会掩盖前序安装失败

- Severity: Medium
- Confidence: High
- Category: Design
- Status: Confirmed
- Affected area: 管理员授权安装器的多步骤错误处理；原则 4.4、6.1。
- Evidence: `Sources/SysPulseCore/SystemActions.swift:253–274`。安装器用 `&&` 拼接步骤，一个元素中含有未分组的 `|| true`。无害等价式 `/bin/sh -c 'false && true && true || true && true'` 返回 0；只对第三步分组后返回 1。 [安装步骤](Sources/SysPulseCore/SystemActions.swift#L253)
- Problem: 本想容忍卸载旧服务失败，实际也允许此前安装失败后继续 bootstrap。最终检查接受任意成功的 ping 响应。
- Why it matters: 在旧文件仍然可启动的环境中，升级可能显示成功，实际运行旧版或部分更新版本。
- Realistic failure scenario: 磁盘或文件操作使复制失败，同时机器上保留着可用的旧文件。复核只使用纯布尔命令，未运行安装器。
- Minimal fix: 只包住允许失败的旧服务卸载步骤，复制失败立即中断；将 ping 的版本与期望值比较。
- Better long-term fix: 对安装、激活及版本核验分别返回结果，保留可诊断和可恢复的升级状态。
- Regression test suggestion: 用替身让每一步分别失败；复制失败时 bootstrap 调用次数应为零，旧版本的成功 ping 不得算升级成功。
- Estimated effort: 0.5–1 人日。

### Finding: D5 · 英文设置页裁掉了 USB 预览按钮的关键文字

- Severity: Low
- Confidence: High
- Category: Design / UI
- Status: Confirmed
- Affected area: 设置 → 灵动半岛 → 动画预览；原则 3.1。
- Evidence: `Sources/SysPulse/Views/SettingsView.swift:321,328–350` 和英文资源 `Localizable.strings:601`。检查 1012×1272 的 `va_07_settings_notch_en.png`，按钮显示 “Unplug without…”，完整标签为 “Unplug without ejecting”。 [预览按钮布局](Sources/SysPulse/Views/SettingsView.swift#L328)
- Problem: 80 点固定标签列和最小 92 点的网格共同限制按钮文字；截断的位置恰好隐藏了区分普通拔出和未推出拔出的词。
- Why it matters: 旁边同时出现 Disconnect 和 Eject，用户必须猜最后一个场景，或点击后观察。
- Realistic failure scenario: 有刘海的 Mac，切换英文，进入设置的 Notch 分页，在默认弹窗宽度下查看 USB Devices。
- Minimal fix: 改用简洁的本地化标签，例如 “Unsafe removal”；为完整说明提供帮助文本并保持辅助功能标签可读。
- Better long-term fix: 在默认宽度和较长本地化文本下做截图验收，必要时允许预览按钮自然换行。
- Regression test suggestion: 重跑附录 A 的视觉场景，检视对应按钮三个相近动作均可辨认，再用键盘焦点检查完整标签。
- Estimated effort: 约 1 小时。

## 5. 性能实测（Performance）

**原版验收。** `swift test` 执行 123 项 XCTest，0 失败。Release 构建和 `codesign --verify --deep --strict` 成功。单测与打包日志均无编译警告。打包应用的全套 22 个阶段、独立自然回收和视觉场景退出码均为 0。CPU 以单核 100% 计；selfCPU 是该进程用户态和内核态时间之和，子进程另计。下表内存为进程物理占用 `phys_footprint`。

| 原版场景 | 结果 |
|---|---|
| 打开概览，无输入 | 全套运行首段 4.04 秒，23.98% selfCPU；三次独立首段为 20.42%、20.76%、18.82%。全套刚就绪时 986 个进程、815 个根，启动项/端口首轮采样尚未结束。 |
| 概览扫动 | 普通扫动 18.43% selfCPU，360 次事件、实际 85.5 Hz；CALayer 交叉扫动 24.15%、79.0 Hz；顶部导航 20.46%、78.7 Hz。这是事件投递频率。 |
| 六页与进程检索 | 六页切换缓存最多 2 页，`lruVerified=true`。实际树展开/收起验证 20/20；10 个带防抖查询的模型 P95 为 99.6 ms，提交布局后 P95 为 108.2 ms，超时 0。后一个数包括 AppKit 布局和 `CATransaction.flush()`，没有测屏幕出光。 |
| 开合、半岛及缓存 | 弹窗 10 次开合完成，折叠半岛的 2 秒静置为 0.76% selfCPU，USB/通知交接、收纳栏释放及缓存扫描取消后重启均通过。全套各阶段采样峰值为 253.9 MiB。 |
| 自然回收 | 关窗前 71.9 MiB、817 个根；11 秒 64.0 MiB，根和窗口仍在；13 和 16 秒各 60.2 MiB，根为 0，窗口已释放，`reclaimVerified=true`。实际释放时刻落在采样之间。 |

**概览 60 秒对照。** 在隔离副本内，A 仅为 `open_idle` 增加六个 10 秒无输入阶段。B 继承相同的测量代码，仅移除共享修饰器的数字内容过渡及其关联动画，保留等宽数字、采样与布局。A、B 各启动两次，串行运行；A2 额外用了系统采样工具。CPU 为这六段总 CPU 时间除以总墙钟时间。峰值按原工具每 150 ms 采样，可能漏掉短峰。

| 构建 / 轮次 | 60 秒平均 selfCPU | 本轮起点 → 终点（MiB） | 60 秒采样峰值（MiB） |
|---|---:|---:|---:|
| A1 原动效 | 15.53% | 75.7 → 208.0 | 230.0 |
| A2 原动效，附采样 | 13.23% | 77.9 → 183.6 | 240.5 |
| B1 关闭数字过渡 | 2.56% | 55.4 → 49.4 | 57.7 |
| B2 关闭数字过渡 | 2.61% | 55.8 → 52.2 | 57.6 |

A2 的两份 `vmmap -summary` 快照分别为 82.1 和 216.4 MiB；`MALLOC_SMALL` 脏页从 58.8 增至 184.2 MiB，IOSurface 驻留均为 5616 KiB。4 秒栈采样可见 CoreAnimation 提交、SwiftUI / RenderBox 绘字与插值。对照仅定位到共享数字动效，不足以把分配归给某个具体指标。README 第 117–135 行的数值标注为 v0.5.4，本文的测量对应 0.5.6。自然回收和长时间打开后强制回收也是不同工作负载。

**宽进程树。** 纯派生器每种形状预热一次、计时 20 次。不搜索时，25、250、1000 个直接子节点分别生成 26、251、1001 行，中位数 0.10、0.79、2.57 ms；搜索 `Worker` 时，1000 个子节点只产生 180 行，中位数 3.74 ms。默认的 `maxTreeVisibleRows` 只限制搜索展开；手动展开在主线程同步执行。这组数据支持修正函数中“<0.1ms”的假设，尚不能认定手动展开必然掉帧。实机全套运行的单根最大直接子节点数为 27。定位在 `AppState.swift:509–516,1907–1938`、`ProcessMonitor.swift:313–315,458–460,505–508`。

## 6. 界面与交互（Design）

对实机输出检查了 34 张 PNG，其中 22 张弹窗原图来自 WindowServer；另外包括半岛视图截图和灰度派生图。英文 Notch 设置页的 USB 按钮可复现 D5。中英设置、明暗概览、进程与启动项底部、通知堆栈均有对应输出，命令见附录 A。完整截图可能含本机进程或界面信息，报告用文件名与重跑方法定位证据。

截图还有一个影响验收的限制：英文概览图中的两条中文告警来自 `UIBenchmarkRunner.swift:1698–1744` 硬编码的视觉样本。该场景也直接覆写告警数组，而顶部计数另取 `PopoverRootView.swift:94–97` 的派生字段。它适合核对边距和截断；单凭这张图无法判断正式数据的英文翻译或告警计数有误。生产路径在切换语言时会重新计算两类告警（`AppState.swift:38–47`）。

## 7. 安全边界（Security）

- 主程序和 SMC 底层分为不同目标，包清单无第三方 SwiftPM 依赖。控制台显示打包时使用本地签名身份，深度签名一致性校验成功。运行时安装输入和守护进程客户端的身份依然要分别验证，见 S1、S2。
- 命令执行器和 socket 设有超时、输出或输入上限。命令解析采用限定指令集合；已有测试覆盖慢对端、队列等待、旧版协议回退及脱敏诊断。终止进程前会重查 UID 和进程启动时间，测试覆盖确认期间目标退出。
- 日历链接检测限制 HTTP(S)、已允许的主机及其真实子域。通知数据库以只读方式打开，有页大小和单记录拷贝上限。S4 关系到何时订阅和读取；没有观察到应用向外部发送通知内容。

## 8. 工程原则（Principles Compliance）

| 原则 | 具体判断 |
|---|---|
| 4.6 最小权限、5.3 避免隐藏副作用 | S1/S2 的可信身份粒度与 S4 的设置页刷新应优先处理。 |
| 3.1 最小意外、7.3 显式依赖 | D1 的域必须成为身份的一部分，D2 的曲线百分比必须绑定各自风扇的量程。 |
| 4.4 及早发现失败、6.3 覆盖失败分支 | D3、D4 都需要把部分成功反映在操作结果中。 |
| 10.1 避免阻塞、8.1 验证行为 | P2 在 UI 执行上下文中做同步工作；现有生命周期、LRU 与协议测试提供了可沿用的验证入口。 |

## 9. 修复顺序（Recommended Fix Order）

1. **先定特权边界。** 明确支持的签名与本地安装策略，一起设计 S1、S2；D4 可先独立修复，用失败返回值和版本核验守住升级路径。
2. **修复关闭和失败之后的真实状态。** S4 验证订阅计数，D3 验证部分失败和恢复失败，随后 D2 验证各风扇独立换算。
3. **按测量收益修正性能。** P1 以 60 秒静置数据作 A/B，P2 以输入规模和主线程时间作验收。
4. **恢复监控结果的可信度。** S3、S5、D1 分别覆盖地址范围、进程来源和 launchd 域，再处理 D5 的文字裁切。

## 10. 小范围修正（Quick Wins）

D4 可用无硬件替身验证错误传播；D2 已有每风扇批量 API；D5 可先采用短文案并重新截图。三项都可以各自独立提交和验收。

## 附录 A · 重跑原版验收

本附录及附录 D 保留旧提交的测量方法。原版基准与日用包共用应用标识，已实测可能改变 Control Center 对菜单项的归属。重跑旧版请使用单独的 macOS 测试账户。当前版本请使用附录 E 的独立基准包。

在有图形登录会话的 macOS 上，从 SysPulse 仓库根目录开始。性能复测尽量固定屏幕、可见卡片、应用语言和后台负载。UI 基准会打开测试窗口；入口设置 `suppressPreferencesPersistence=true`、`hardwareControlEnabled=false`。设备和通知混合场景使用基准注入的数据。

```sh
base=f6fb4434de94a6e9153d3d3912001f755c25d376
audit_dir=$(mktemp -d -t syspulse-review)
mkdir -p "$audit_dir/src" "$audit_dir/visual"
git archive "$base" | tar -x -C "$audit_dir/src"
cd "$audit_dir/src"
swift test
./scripts/build-app.sh
codesign --verify --deep --strict dist/SysPulse.app
appbin=dist/SysPulse.app/Contents/MacOS/SysPulse
"$appbin" --ui-bench > "$audit_dir/all.log" 2>&1
"$appbin" --ui-bench=natural_reclaim > "$audit_dir/reclaim.log" 2>&1
"$appbin" --ui-bench=visual_audit "--ui-bench-capture=$audit_dir/visual" > "$audit_dir/screens.log" 2>&1
for i in 1 2 3; do
    "$appbin" --ui-bench=open_idle > "$audit_dir/idle-$i.log" 2>&1
done
rg '^(DATA_READY|PHASE_END|NATURAL_RECLAIM preClose|UI_BENCH_RESULT)' "$audit_dir"/*.log
```

每个原版场景的日志末尾应有 `UI_BENCH_RESULT exitStatus=0`，自然回收还应有 `verified=PASS`。D5 查看 `visual/va_07_settings_notch_en.png`。D2 使用同目录的 `dist/SysPulse.app/Contents/MacOS/syspulse-smc status --json` 只读列出各风扇范围，将第一把的最高 RPM 代入第二把的 `(目标−最低)/(最高−最低)`。S1 可用 `stat -f '%Sp %Su %Sg %N' dist/SysPulse.app/Contents/MacOS{,/syspulse-smc}` 核对本地打包来源的权限；S1、S2 的行为按条目中的源码行复查。

## 附录 B · 离线输入及启动项实机交叉核对

在附录 A 的 `"$audit_dir/src"` 中，把下段保存为上一级的 `Probe.swift`。它直接链接本提交生成的 Release 对象，无需安装额外 Swift 包。端口地址为文档示例地址，探针仅解析文本。可选的 `--startup` 读取本机 launchd 状态，不打印标签、环境变量或命令行。

```swift
import Foundation
import SysPulseCore
import SysPulseSMC

@main struct Probe {
    static func main() async {
        if CommandLine.arguments.contains("--startup") {
            let snapshot = await LaunchdAuditor.auditSnapshot()
            for item in snapshot.entries where item.scope == .globalDaemon {
                let result = await CommandRunner.run(executable: "/bin/launchctl", arguments: ["print", "system/\(item.label)"], timeout: 3)
                if result.exitCode == 0 && LaunchdAuditor.parseLaunchctlPrintSummary(result.stdout).state == "running" {
                    print("system.running => report.loaded=\(item.isLoaded) running=\(item.isRunning) disabled=\(item.isDisabled) problem=\(item.issue.hasProblem)")
                }
            }
            return
        }
        for endpoint in ["127.0.0.1:8080", "[::1]:8080", "*:8080", "192.0.2.10:8080", "[2001:db8::10]:8080"] {
            let proto = endpoint.contains("[") ? "IPv6" : "IPv4"
            let line = "Demo 4321 demo 8u \(proto) 0x1 0t0 TCP \(endpoint) (LISTEN)"
            if let port = NetworkLogAuditor.parseLsofListening(line).first { print(endpoint, port.isExposedToNetwork) }
        }
        for children in [25, 250, 1000] {
            let rows = (0...children).map { n in
                ProcessEntry(pid: Int32(n+10), ppid: n==0 ? 1 : 10, uid: 501, cpuPercent: 1, rssBytes: 4096, elapsedText: "1:00", name: "Worker", executablePath: "/bin/worker", isOwnedByCurrentUser: true, sustainedHighCPUSeconds: 0)
            }
            let tree = ProcessTreeBuilder.buildTree(from: rows, sortByCPU: true)
            for query in ["","Worker"] {
                var times = [Double]()
                var count = 0
                for run in 0...20 {
                    let start = ProcessInfo.processInfo.systemUptime
                    count = ProcessDisplayDeriver.derive(isTreeMode: true, sortByCPU: true, query: query, roots: tree.roots, flatEntries: rows, ancestorChainByPID: tree.ancestorChainByPID, expandedPIDs: [10], inspectedPID: nil, runawayThresholdSeconds: 180, language: .en).rows.count
                    if run > 0 { times.append((ProcessInfo.processInfo.systemUptime-start)*1000) }
                }
                times.sort()
                print("tree children=\(children) query='\(query)' rows=\(count) median/p95 ms", String(format:"%.2f/%.2f", times[10], times[18]))
            }
        }
        let fields = ["Room 101", "Planning notes for this week", "https://meet.google.com/abc-defg-hij"]
        for n in [25, 100, 250] {
            var times = [Double]()
            var hits = 0
            for run in 0...9 {
                let start = ProcessInfo.processInfo.systemUptime
                hits = 0
                for _ in 0..<n {
                    if NotchSchedulePlanner.extractMeetingURL(eventURL: nil, location: fields[0], notes: fields[1] + " " + fields[2]) != nil { hits += 1 }
                }
                if run > 0 { times.append((ProcessInfo.processInfo.systemUptime-start)*1000) }
            }
            times.sort()
            print("calendar events=\(n) hits=\(hits) median ms", String(format:"%.2f",times[4]))
        }
    }
}
```

```sh
bin=$(swift build -c release --show-bin-path)
swiftc -O -parse-as-library -I "$bin/Modules" ../Probe.swift \
    "$bin"/SysPulseCore.build/*.o "$bin"/SysPulseSMC.build/*.o -o "$bin/AuditProbe"
"$bin/AuditProbe"
"$bin/AuditProbe" --startup
```

输出应能区分回环和通配两组对照，再观察两个指定接口地址。日历清单的地点使用普通房间名，备注带一个可识别会议链接；解析成功条数应与输入数相同。启动项分支需要至少一个运行中的第三方系统守护进程；没有这样的服务时输出为空。各计时批次都丢弃首轮。

## 附录 C · 不接触硬件或通知内容的故障替身

将下段保存为 `"$audit_dir/fault.py"`，在 `"$audit_dir/src"` 中运行。它从固定提交提取风扇写入、通知停止和权限刷新三个方法体。假驱动只保存字典；虚拟通知数据库只使用一个整数标记订阅状态。UI 如何调用这些方法由 D3、S4 的源码行定位。

```python
from pathlib import Path
folder = Path.cwd()
def extract(file, signature):
    s = (folder/file).read_text()
    start = s.index(signature)
    body = s.index('{',start)
    level=0
    for end in range(body,len(s)):
        if s[end]=='{': level+=1
        if s[end]=='}': level-=1
        if not level: return s[start:end+1]
    raise ValueError(signature)
smc='Sources/SysPulseSMC/SMCClient.swift'
notif='Sources/SysPulse/NotchNotificationMonitor.swift'
fans=extract(smc,'    private func writeFanTargets(')
refresh=extract(notif,'    func refreshPermissionsAndRestartIfNeeded()')
stop=extract(notif,'    func stop()')
swift=r'''import Foundation
import SysPulseSMC
import IOKit
enum Failure: Error { case simulated }
struct FanInfo { let minRPM: Double; let maxRPM: Double; let rpmDataType: String }
enum SMCError: Error { case unsupportedType(String) }
final class FakeFanIO {
    static func clampRPM(_ rpm: Double, min low: Double, max high: Double) -> Double { SMCClient.clampRPM(rpm, min:low, max:high) }
    static let encodeFloat = SMCClient.encodeFloat
    static let encodeFPE2 = SMCClient.encodeFPE2
    var mode: [String: UInt8] = [:]
    var target = [String: [UInt8]]()
    func keyExists(_ key: String, on conn: io_connect_t) -> Bool { false }
    func writeKey(_ key: String, bytes: [UInt8], on conn: io_connect_t) throws {
        if key == "F1Tg" { throw Failure.simulated }
        if key.hasSuffix("Md") { mode[key]=bytes[0] } else { target[key]=bytes }
    }
    func run() {
        let fans = Array(repeating: FanInfo(minRPM:1500,maxRPM:5000,rpmDataType:"fpe2"),count:2)
        do { try writeFanTargets([(0,3000),(1,3000)],fans:fans,on:0) }
        catch { print("fault returned; modes=",mode.sorted(by:{$0.key<$1.key}),"targets=",target.keys.sorted()) }
    }
__FAN__
}
final class FakeMonitor {
    enum Mode {case off, sysPulseOnly, accessibilityBanner, notificationDatabase}
    let mode=Mode.notificationDatabase
    var hasAccessibilityAccess=false, hasNotificationDBAccess=true
    var axObserver:Int?, dbDirSource:Int?=1, localizedAppURLIndex:Int?
    var iconCache=[String:Int](), iconCacheOrder=[String]()
    var starts=0
    func refreshPermissions() {}
    func startAXBackend() {axObserver=1}
    func stopAXBackend() {axObserver=nil}
    func startDBBackend() {dbDirSource=1; starts+=1}
    func stopDBBackend() {dbDirSource=nil}
__STOP__
__REFRESH__
}
FakeFanIO().run()
let n=FakeMonitor()
n.stop()
print("after stop",n.dbDirSource != nil)
n.refreshPermissionsAndRestartIfNeeded()
print("after settings refresh",n.dbDirSource != nil,"start count",n.starts)
'''
(folder.parent/'FaultAudit.swift').write_text(swift.replace('__FAN__',fans).replace('__STOP__',stop).replace('__REFRESH__',refresh))
```

```sh
python3 ../fault.py
bin=$(swift build -c release --show-bin-path)
swiftc -O -I "$bin/Modules" ../FaultAudit.swift "$bin"/SysPulseSMC.build/*.o -o ../fault-check
../fault-check
```

本次返回 `F0Md=1, F1Md=1`、已写目标仅有 `F0Tg`；虚拟数据库在停止后为 `false`，在设置刷新后为 `true`，启动计数为 1。真实驱动失败率、权限提示和真实通知内容读取均未在该夹具中测量。

## 附录 D · 复现概览 60 秒对照

以下实验只修改附录 A 导出的副本。先运行 A 两次，再从同一副本制作 B。两组分别保留原始日志，记录每个阶段的 `selfCPU`、`fp`、`peak`；可从 `UI_BENCH_JSON` 按墙钟时间加权。

```sh
cd "$audit_dir/src"
python3 - <<'PY'
from pathlib import Path
p = Path("Sources/SysPulse/UIBenchmarkRunner.swift")
s = p.read_text()
marker = "        // 2a. Realistic cursor sweep"
assert s.count(marker) == 1
extra = r'''        if filter == "open_idle" {
            for i in 1...6 {
                await measure("audit_warm_\(i)") {
                    try? await Task.sleep(for: .seconds(10))
                    return "no_input"
                }
            }
        }
'''
p.write_text(s.replace(marker, extra + marker))
PY
./scripts/build-app.sh
for i in 1 2; do
    "$appbin" --ui-bench=open_idle > "$audit_dir/A-$i.log" 2>&1
done

python3 - <<'PY'
from pathlib import Path
p = Path("Sources/SysPulse/DesignSystem.swift")
s = p.read_text()
old = ("            .contentTransition(.numericText(value: value))\n"
       "            .animation(reduceMotion ? nil : SysPulseMotion.numericRoll, value: value)\n")
assert s.count(old) == 1
p.write_text(s.replace(old, ""))
PY
./scripts/build-app.sh
for i in 1 2; do
    "$appbin" --ui-bench=open_idle > "$audit_dir/B-$i.log" 2>&1
done
rg '^PHASE_END audit_warm_|^UI_BENCH_RESULT' "$audit_dir"/[AB]-*.log
```

六段的平均 CPU 百分比为 `Σ(selfUserMs + selfSysMs) / (10 × ΣwallSeconds)`。A2 的补充工具仅对独立测试进程使用：启动后约 7 秒采集第一次 `vmmap -summary`，随后以 `sample PID 4 10` 采样，再在同一窗口约第 50 秒取第二次内存快照。长时基准的回收是强制路径；专门检验自然回收请使用附录 A。

## 附录 E · 修复与验收（2026-11-27）

第 1 至 10 节记录基线 `f6fb4434` 的行为。本节验收的代码为 `915ae4a`。下表记录修复后按相同输入或实际调用入口得到的结果。同一台 M1 Pro、macOS 26.5.2、Swift 6.3.3 上执行，CPU 的 100% 对应一颗核心。

| 编号 | 修复与验收证据 |
|---|---|
| S1 | 安装和单次授权共用受保护暂存与签名校验。管理员从独立来源登记发布者证书 SHA-256，应用的签名元数据封印助手的确切字节。临时签名夹具通过，错误发布者、错误应用代码哈希、同证书签署的另一个助手和被修改的 Info.plist 均被拒绝。 |
| S2 | v4 助手同时校验 UID 和内核提供的对端审计令牌，把授权绑定到安装时验证过的应用构建。原生 socket 夹具接受匹配的已签名进程，拒绝不同 UID、不同代码哈希、无令牌和开启调试例外的构建。本机仍安装旧服务，旧授权边界持续有效，直至管理员升级或卸载。 |
| S3 | 重跑附录 B 的五个绑定输入，两个回环地址标为本机，通配地址和两个指定接口地址均标为非回环。补充测试覆盖 IPv4 映射地址、IPv6 作用域和未知输入。列表、告警和诊断报告共用同一分类。 |
| S4 | 通知监听受半岛开关、当前屏幕和所选来源约束。临时 WAL 数据库驱动实际文件监听，停用后监听数为 0，恢复后只接收新事件。自动测试覆盖关闭、无活动表面和仅本应用通知时的权限探测计数。 |
| S5 | 当前进程的受信系统可执行文件路径须与 Apple 签名的可执行文件路径匹配。真实监听进程中 `rapportd`、`ControlCenter` 均通过；同名、未证实签名和路径不符的离线输入均作为普通监听处理。 |
| P1 | 概览高频读数使用等宽数字，取消九处逐次滚动。按六段各 10 秒加权，两轮隔离构建为 2.11% / 3.93% selfCPU，结束物理内存 48.5 / 52.2 MiB。原报告为 15.53% / 13.23%、208.0 / 183.6 MiB。 |
| P2 | EventKit 查询移至独立串行队列，分钟和精确唤醒复用七日快照。合成存储中初次查询 1 次，分钟和精确定时共 0 次，系统唤醒 1 次，连续 5 次存储变更合并为 1 次。按附录 B 的相同输入，25 / 100 / 250 条链接解析中位数为 0.78 / 3.23 / 8.04 ms，命中数分别为 25 / 100 / 250。实机个人日历的端到端延迟未测。 |
| D1 | GUI 域与系统域各自查询服务和禁用策略。同机逐服务核对，本轮 4 个处于 running 的第三方系统服务全部显示已加载、运行中。回归包括混合空格与制表符、两域同名、运行但已禁用、查询失败时显示未知。 |
| D2 | 自动曲线按每把风扇的硬件区间独立换算，再发送一次批量请求。本机只读范围为 1499–4296 / 1499–4744 RPM，夹具验证 100% 对应 4296 / 4744 RPM。 |
| D3 | 写前保存原始模式和目标值，失败后逆序补偿并回读。恢复无法确认时指出受影响键。假设备逐写入位置注错，覆盖原本自动、原本手动和补偿失败，未向实际风扇或电池写入。 |
| D4 | 升级先验证再激活，成功还须当前应用通过 v4 健康检查。每个替换失败分支均核对错误阶段并断言未调用 bootstrap。旧版成功回复不能使新安装报告成功。 |
| D5 | 英文预览短标签改为 “Unsafe removal”，完整含义保留在帮助和辅助功能标签中。已在 1012 × 1272 实机窗口截图核对 Eject、Disconnect 和 Unsafe removal 三项均完整显示。 |

### 实机验收

- 完整单元测试通过 140 项，失败 0 项。9 组普通用户签名及 IPC 检查通过。正式包和独立基准包均通过 Release 构建与严格签名校验。
- 全场景完成 23 个测量阶段。起始进程数 979，六页轮换时最多缓存两页，进程树展开与折叠 20/20，搜索无超时，帧更新延迟 p95 为 114.5 ms。
- 最终包概览静置 60 秒，按墙钟时间加权的进程 CPU 为 **1.92%**，末次物理内存 **44.3 MiB**。自然关窗前为 60.2 MiB、815 个进程树根节点，第 13 秒采样时弹窗已释放、根节点为 0、内存 51.1 MiB，第 16 秒为 49.9 MiB，`reclaimVerified=true`。

### 耳机连接和预览重叠

在「设置 → 灵动半岛 → 耳机连接」启用实际连接提示，默认关闭。在同一页预览「有线耳机」和「AirPods」。系统通过 Core Audio 报告新的可用输出后显示提示。有线耳机显示插头靠拢，AirPods 显示无线波纹。服务启动时已连接的设备和在已连接设备间切换默认输出均不补播。实机 HAL 监听的启动与停止、合成插拔事件、正常和「减少动态效果」两种画面都已检验。

截图左侧是常驻倒计时，右侧是 AirPods 设置预览。先使常驻倒计时可见，再开始、重播、取消或等待预览结束，修复后只有当前一层可见，结束后倒计时恢复。单进程音频场景的 14 项条件全部通过。另开正式版与独立基准包，以约 20 毫秒间隔采样 WindowServer 的在屏半岛窗口，覆盖预览前、播放中和测试包退出后。结果为 `dailyBefore=true previewOnly=true dailyRestored=true maxOnscreen=1 overlappingSamples=0`。

本次没有实体耳机插拔和 AirPods 重新连接样本。完全改名且驱动未给出可识别型号的 AirPods 可能无法识别。USB 耳机的双提示合并依赖音频端点与 USB 通知的名称和到达时间。

### 菜单栏图标恢复

本次早期测试从 Codex 直接启动了与日用包标识相同的基准程序。18:51:49，Control Center 把 SysPulse 的菜单项归入 `com.openai.codex`，随后把正式状态项列为屏蔽。单独切换「SysPulse」关闭再开启后，正式图标仍未显示。「ChatGPT」是本机系统设置中该归属项的名称。经授权于 20:45:25 开启该项，日志随即显示 `Unblocking host … SysPulse.Primary-39568`。菜单栏实拍可见 CPU 16%、RAM 70% 与电池 64%。从正式菜单项实际打开了 456 × 572 点的主面板，再次按下正常收起。恢复后从仓库的独立测试包重跑耳机预览，14 项条件全部通过，退出后实拍仍可见正式读数。两项开关最终均开启。

独立测试包使用 `com.bernard.SysPulse.Benchmark`，日用包在 AppKit 注册菜单项之前拒绝基准参数，实测退出码 64。当前运行的是重新签名的 `dist/SysPulse.app`。Finder 再次打开应用也能调出主面板。

### 从当前代码复跑

以下命令在仓库根目录、有图形登录会话的 macOS 中运行。签名夹具使用本机可用的代码签名身份并以普通用户运行。半岛场景需要内置硬件刘海屏。每个场景单独经 Launch Services 启动，读取基准自己写出的结束状态。截图和日志保存在命令输出的临时目录中。

```sh
(
    set -eu
    swift test
    python3 scripts/test-smc-helper-trust.py
    ./scripts/build-app.sh
    ./scripts/build-app.sh --benchmark
    codesign --verify --deep --strict dist/SysPulse.app
    codesign --verify --deep --strict dist/SysPulseBench.app
    captures=$(mktemp -d -t syspulse-acceptance)
    echo "$captures"
    for scenario in all natural_reclaim overview_steady visual_audit audio_connection; do
        mkdir "$captures/$scenario"
        open -n -g -W --stdout "$captures/$scenario.log" dist/SysPulseBench.app \
            --args "--ui-bench=$scenario" "--ui-bench-capture=$captures/$scenario"
        grep -qx 'UI_BENCH_RESULT exitStatus=0' "$captures/$scenario.log"
    done
    grep '^NATURAL_RECLAIM preClose' "$captures/natural_reclaim.log"
    grep '^PHASE_END 10c_audio_connection' "$captures/audio_connection.log"
)
```

附录 B 的绑定输入、启动项与日历计时可在当前代码重新构建后交叉核对。通知与日历订阅计数来自使用临时数据源驱动生产监听器的验收。仓库测试保留权限选择、快照复用和缓存失效断言。本机沿用旧版 root 助手。新版真实安装、跨重启升级、实体风扇调速和电池写入仍待管理员部署验证。发布者登记与升级步骤见 [README 的 AppleSMC 写入说明](README.md#启用-applesmc-写入)。

## 附录 F · 改名 AirPods 与半岛两翼

下表记录 `d99a9ef` 的复测结果。最新分耳布局见本节末尾。该版本包含居中修复 `addee1d`、改名识别 `b862397` 和设备元数据 `8bfa10a`。原报告附录 E 的耳机波纹及硬件验证范围记录的是上一版。

| 场景 | 输入与实测结果 |
|---|---|
| 倒计时居中 | 屏幕报告物理刘海边界为 771 和 956 点，中心为 863.5 点。对正式应用截图在同一高度逐像素取样，修复前倒计时左翼 40 点、右翼 0 点，修复后两翼各 40 点。另测空闲、倒计时、专注、Caps Lock 和双提示的收起与悬停，共 10 个状态，均对称。 |
| 改名后的实体耳机 | 用户将 AirPods Pro 2 的显示名改为「华为 FreeClip」。实机连接时，Core Audio 发布了可用耳机输出，型号字符串中没有 AirPods。该输出的地址与系统配对记录匹配，Apple 厂商和产品编号为 `004C / 2024`。连接时已在正式半岛看见并截取 AirPods 提示。 |
| 充电盒、设备名和电量 | 充电盒开盖后两只耳机上移，半岛在连接后约 130 毫秒开始向下展开设备名。在空间充足的受控场景中，名称行高 20 点，充电盒和电量环在物理刘海的两侧各占 58 点。对 2× 图像中四个入场时刻测量，电量环上下边界均为第 7 至 56 个像素。 |
| 电量来源与降级 | 只采用系统对本次连接报告的百分比。两耳分别上报时显示较低值，只有充电盒读数时使用盒子图标，完全无读数时用连接勾。对已确认、尚无耳机电量的新连接，约 600 毫秒后最多再查一次。名称或电量晚到只更新当前连接，回归验证了动画起点与原定收起时间保持一致。 |
| 紧凑和无障碍 | 菜单栏任一侧空间不足时，图标、可截断的设备名和状态移到刘海下方同一行。长名、电量缺失、仅盒电量和「减少动态效果」均已在真实窗口用受控数据截图。减少动态效果时直接显示最终图形。 |

从附录 E 的独立基准包流程运行 `--ui-bench=audio_connection` 和 `--ui-bench=notch_symmetry`，各自传入 `--ui-bench-capture=<目录>`。前者输出 `AUDIO_RESIDENT` 和 `AUDIO_WINGS`，后者输出 10 行 `NOTCH_WINGS`。本次完整测试通过 148 项，全场景 24 阶段通过，关闭弹窗 13 秒后进程树根节点由 812 降至 0，窗口已释放，物理内存从 61.2 MiB 降至 51.8 MiB。

### 左右耳独立电量（`412fd25`）

上次实体 AirPods Pro 2（蓝牙名「华为 FreeClip」）连接时，macOS 返回左耳 100%、右耳 100%、充电盒 41%。本轮验收期间系统列出设备已断开。将上述读数作为受控事件输入已打包的应用，在屏幕上实拍到左下「左 100%」、正中「华为 FreeClip」、右下「右 100%」和右上充电盒图标及 41%。该画面记录的是重放，实体重连触发这一版布局仍待观察。

- 宽布局保留 20 点的下行。2× 窗口截图测得相对硬件刘海的两翼各为 116 像素。先发左耳 82%、盒 94%，再给同一连接补发右耳 59%，设备名保持居中，右下角原位填入；动画起点和收起时间均保持。只发右耳时左下留空。菜单栏空间不足时，两耳电量在刘海下方另起一行，长名截断，完整名字仍出现在辅助功能标签中。
- 新连接最多延迟约 600 毫秒补查一次，已经读到两耳时结束查询。单元测试覆盖同一地址的分批上报和同份报告内的分项冲突、仅主电量、断开重连，以及 0% 和越界值。真机输出可用 `system_profiler SPBluetoothDataType -json` 的 `device_connected` 中 `device_batteryLevelLeft`、`device_batteryLevelRight` 和 `device_batteryLevelCase` 三项核对。
- 按附录 E 启动独立基准包并指定 `--ui-bench=audio_connection`。在另一轮进程参数末尾加 `-SysPulse.language en` 可复测英文。中英文各有 11 行 `AUDIO_READOUT … verified=true`。受控截图 `audio_resident_05_left_ear_only.png`、`audio_resident_06_updated.png`、`audio_resident_08_crowded_long_name.png` 和 `audio_resident_15_freeclip_readings_replay.png` 分别对应先到单耳、另一耳补齐、窄布局、实体读数重放。设置里的「灵动半岛 → 动画预览 → 耳机 → AirPods」也能演示布局，示例值为左耳 82%、右耳 85%、盒 41%。
- 本轮 `swift test` 通过 149 项。打包 UI 基准全部 24 阶段通过，开始时有 985 个进程，6 个标签切换最多保留 2 页，搜索无超时，半岛收起的 2 秒样本进程 CPU 为 0.38%。自然回收验证通过，关闭 13 秒后进程树根节点从 808 降至 0，弹窗已释放，内存从 61.4 MiB 降至 51.7 MiB。日用包通过严格签名校验并重新启动，实拍可见菜单栏 CPU、RAM 和电池读数。

### 左右耳分别取出和放回（`ce5fe91`、`e97f337`）

设备显示名保留用户设置，传感器与充电状态按设备地址匹配。macOS 26.5.2 的音频驱动对这副耳机提供全局只读属性 `iesb`（主耳、副耳各一个 UInt32）和 `pris`（主耳在哪边）。在入耳检测启用时，`1` 表示入耳，`2` 表示盒外未佩戴，`3` 表示在盒，其他值保留为未知；主耳侧别 `1` 为左，`2` 为右。两种盒外状态共享同一图形位置。首次电量上报、读数缺失和手动断开均不会单独触发回盒。

实体核对使用用户改名的 AirPods Pro 2「华为 FreeClip」。在两次音频端点出现时读到 `pris=1, iesb=[1,3]`（左耳在外、右耳在盒），随后读到 `[1,2]`、`[1,1]`（两耳在外），以及 `[2,1]`（左耳离开耳朵，右耳仍佩戴）。系统蓝牙记录还显示过 `InCase / InEar` 和随后主耳切换为右侧。这轮 HAL 端点在最终双耳入盒的样本到达前已消失。应用在断开后保留这次连接最多 12 秒，期间只接受与该设备地址、配对 UUID 和耳侧均匹配的新充电变化。达到 100%、单纯丢失连接或只有旧充电数据时保留未知。系统未提供这些可选字段时仍可显示连接和电量。

**复测步骤**

1. 打开设置的「灵动半岛 → 动画预览 → 耳机 → AirPods」。观察左耳先出、右耳再出、左耳先回、右耳回盒后合盖。开启「减少动态效果」时，同一组事件直接显示目标姿态。
2. 在图形登录会话按附录 E 启动 `dist/SysPulseBench.app`，传入 `--ui-bench=audio_connection` 和 `--ui-bench-capture=<目录>`。检查 13 行 `AUDIO_PLACEMENT` 的 `verified=true`、`AUDIO_CASE_RETURN` 的十项结果及末行 `UI_BENCH_RESULT exitStatus=0`。截图 05、21、25、26 分别对应仅左耳在外、仅右耳在外、提示消失后左耳放回、右耳放回紧接断开。受控测试也覆盖两耳有电量但位置未知、同一提示中途补齐、先收到关闭再收到下一耳动作。
3. 用已连接的实体耳机，逐个取出、分别放回，两步之间间隔约 3 秒。核对是否只有操作的耳机移动；一次主动从菜单断开的操作应直接收起提示。自动销毁窗口或电量补报不应重播上一动作。

本轮 `swift test` 通过 151 项，全场景打包 UI 基准通过 24 个阶段。关闭弹窗 13 秒后，进程树根节点由 814 降为 0，内存由 62.0 MiB 降为 52.6 MiB，窗口已释放。日用包已通过严格签名校验并重启，复核菜单栏仍可见 CPU、RAM 和电池读数。
