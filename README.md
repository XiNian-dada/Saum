<div align="center">

# SysPulse

**面向 macOS 的低开销原生系统脉搏监控、顶栏收纳与极简灵动半岛工具。**  
*Native Swift 6 menu bar telemetry, overflow shelf, SMC battery/fan control, and zero-polling Notch Island for macOS.*

![Platform](https://img.shields.io/badge/platform-macOS_14%2B_%7C_26_Liquid_Glass-1f2937?style=flat-square)
![Swift](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square)
![Version](https://img.shields.io/badge/version-0.5.6-0f766e?style=flat-square)
![Tests](https://img.shields.io/badge/tests-163_passing-15803d?style=flat-square)

[灵动半岛动效](#灵动半岛与交互动效) · [核心能力](#核心能力) · [系统架构](#系统架构) · [快速开始](#快速开始) · [性能基准](#性能基准) · [权限与设计边界](#权限与设计边界)

<br/>

<img src="docs/assets/notch-workspace.gif" alt="SysPulse Notch Island hover peek, 7-day calendar, focus timer, and synced menu bar icons" width="640"/>

</div>

---

**SysPulse** 定位在系统自带「活动监视器」与重型全功能监控套件之间：以纯 AppKit `CGContext` / `CoreText` 状态项与事件驱动零轮询架构常驻菜单栏（灵动半岛收起空闲仅 **`0.78%` CPU**），展开即可完成硬件状态巡检、父子进程树溯源、AppleSMC 电池限充与风扇曲线控制、顶栏图标收纳、异常自启项与端口排障，并在配备刘海屏的 MacBook 上无缝呈现贴合硬件刘海的极简灵动半岛。

针对 macOS 26（Tahoe）SDK 原生适配 **Liquid Glass** 材质，高频悬停高亮、导航胶囊滑块与功率流向动画全部下沉至 CoreAnimation `CALayer` GPU 合成层，避免 120Hz ProMotion 屏幕下出现 SwiftUI 视图树突发负载。

## 灵动半岛与交互动效

灵动半岛严格遵循同心圆角几何、可随时打断的物理弹簧与「减少动态效果」适配；所有硬件与系统提示均由原生事件驱动（CoreAudio、IOKit HID、DiskArbitration、`NWPathMonitor`、EventKit、`DistributedNotification`），静态收起时零高频轮询，且每项提示均可在设置中独立开关或离线预览。

<div align="center">

| 音频外设与 AirPods 连续回盒 | U 盘同卡挂载、推出与外接显示器 |
|:---:|:---:|
| <img src="docs/assets/notch-airpods.gif" alt="AirPods sequential wear and case return plus wired headphones" width="440"/> | <img src="docs/assets/notch-usb-display.gif" alt="USB drive mount morph, safe eject, and external display connection" width="440"/> |
| AirPods 依次戴上、连续放回左右耳有序动画与有线耳机接入 | U 盘接入→挂载就绪绿勾与容量条、安全推出与外接屏玻璃扫光 |

| 蓝牙键鼠连接与低电量环 | 电源接入、限充保护与低电量节点 |
|:---:|:---:|
| <img src="docs/assets/notch-bluetooth-hid.gif" alt="Bluetooth Magic Keyboard battery ring and Magic Mouse low battery alert" width="440"/> | <img src="docs/assets/notch-power-battery.gif" alt="AC power connected, 80% charge limit shield, and 20% low battery milestone" width="440"/> |
| IOHIDManager 监听蓝牙键鼠/触控板/手柄连接配对与低电量预警 | 接通电源闪电 HUD、80% 限充保护盾与 20% 低电量提醒 |

| CoreAudio 液态音量与静音 HUD | 专注模式、Caps Lock 与网络 / 热点 |
|:---:|:---:|
| <img src="docs/assets/notch-volume-hud.gif" alt="CoreAudio liquid volume bar with elastic boundary stretch and mute shake" width="440"/> | <img src="docs/assets/notch-focus-network.gif" alt="Work Focus HUD, Caps Lock indicator, Personal Hotspot, and offline shake" width="440"/> |
| 零辅助权限监听默认输出音量，满格弹性拉伸与一键静音轻抖 | 专注模式与大小写双翼 HUD、`NWPathMonitor` 个人热点与断网提示 |

| 早 / 晚每日天气问候 | 通知堆叠、会议倒计时与计时结束 |
|:---:|:---:|
| <img src="docs/assets/notch-weather.gif" alt="Sunny morning greeting and cold rainy evening umbrella reminder" width="440"/> | <img src="docs/assets/notch-notifications-schedule.gif" alt="Vertical notification stack, 3-minute meeting countdown, and focus timer completion" width="440"/> |
| 早/中/晚三时段天气与穿衣带伞建议，支持手动选城或单次城市定位 | 多条通知纵向堆叠、临近会议 3 分钟滚动倒计时与专注计时结束操作卡 |

</div>

- **连续状态贯穿同一外设身份**：U 盘插入先展示硬件型号，挂载完成后在同一卡片淡入绿勾、Finder 卷名与容量进度条；AirPods 快速依次放回左右耳走有序队列状态机，连续衔接不闪断。
- **展开态与顶栏图标视觉统一**：展开灵动半岛后的顶部电池胶囊与底部 CPU / 内存微缩图标直接复用 `MenuBarRenderer`，与用户在「外观」中自定义的顶栏仪表盘样式、实时填充进度及限充暂停/快充语义徽标保持完全一致。
- **极简内置专注计时器**：展开底部一键开启 `5 / 15 / 25 分钟` 倒计时，收起时自动共享左翼琥珀色环形进度，超过 60 秒时每分钟仅唤醒一次，结束时弹出「再来一次 / 好」提示卡。

## 核心能力

- **低扰动菜单栏与自定义矢量图标 (`Menu Bar`)**
  - 支持自由组合 `CPU`、`内存`、`GPU`、`电池`、`整机功耗 W`、`SoC 峰值温度`、`风扇转速` 或纯状态圆点，为每项指标提供多套原生矢量仪表盘（芯片/内存条/标注进度条/表盘/扇叶/分段电芯等），并支持中英双语实时切换。
  - 基于 Mach `host_statistics64`、`sysctl`、IOKit `IOBlockStorageDriver` 与 `getifaddrs` 零子进程采样；关窗期间显示值未变化时自动抑制主线程广播。
- **仿 Bartender 扩展顶栏与顶栏让位 (`Menu Bar Shelf`)**
  - 提供「关闭 / 顶栏让位 / 扩展顶栏」三种模式与「追加 / 极简留白」布局风格，配合隐形推杆（Hide Barrier）收纳溢出菜单栏图标；支持 Force Touch、中键或右键唤出独立二级扩展栏并按设定时长自动收回。
- **极简灵动半岛 (`Notch Island`)**
  - 仅在活跃硬件刘海屏上启用（外接单屏或合盖自动销毁释放面板），指针离开刘海轮廓时强制 `ignoresMouseEvents = true` 零拦截顶部菜单操作。
  - 内置 7 日日程横向滑切与临近 3 分钟倒计时条、专注模式与 Caps Lock 双翼 HUD、电量节点（20% / 10% / 达限充 / 充满）、USB 与外接屏、有线耳机与 AirPods、蓝牙键鼠/触控板/手柄、液态音量/静音 HUD、个人热点与断网提示、每日三时段天气问候及多源通知堆叠。
- **应用归组进程树与精确能耗评估 (`Processes`)**
  - 按所属 `.app` 包聚合父子进程树，提取渲染器/脚本上下文并提供祖先链路、Finder 定位、从告警/端口跳转时的定位高光脉动与安全 `SIGTERM`。
  - 当前用户进程统一使用内核 `proc_pid_rusage(RUSAGE_INFO_V6)` 的 `ri_phys_footprint`（与「活动监视器」内存列口径一致）与 Mach timebase 真实周期增量计算 `%CPU`。
- **免 Root 功耗流向与安全 SMC 控制 (`Battery` & `Fans`)**
  - 直连 `AppleSmartBattery` 与 `AppleSMC` 读取适配器、电池与整机实时瓦数（`PDTR` / `PPBR` / `PSTR`），通过 GPU 双轨脉冲动效展示能量流向。
  - 支持电池充电上限（`50%–95%` + 回差防抖）、一键充满 100%（Top Up）、强制放电（Discharge）及双风扇手动/同步/滞回温控曲线，退出前若存在手动接管自动触发恢复确认。
- **轻量本地运维排障 (`Startup` & `Ports`)**
  - 审计第三方 `LaunchAgents` / `LaunchDaemons`（识别损坏 `plist`、缺失二进制、异常退出码与崩溃重启循环），支持用户域项一键启停。
  - 审计活跃 TCP 监听端口（区分本地回环与局域网暴露、支持静默/暂缓/恢复与跳回进程树），内置 `~/Library/Logs` 超大日志与可中断开发缓存扫描。

## 系统架构

```mermaid
flowchart LR
    subgraph UI["SysPulse App (User Space · LSUIElement)"]
        MB["NSStatusItem + Shelf<br/>CGContext + CoreText + Overflow Bar"]
        NI["NotchIslandController<br/>Concentric NSPanel · Event Monitors"]
        POP["NSPopover + Liquid Glass<br/>2-Tab LRU AppKitTabDeck"]
        STATE["AppState (@Observable)"]
    end

    subgraph CORE["SysPulseCore (Zero-Fork Samplers & Pure State Machines)"]
        VS["VitalsSampler & ProcessMonitor<br/>Mach VM · sysctl · proc_pid_rusage"]
        SMC["SMCClient & BatteryMonitor<br/>Single-Conn KeyInfo Cache"]
        EVT["Notch Trackers & Planners<br/>USB · Audio · Weather · Battery · BT · Net"]
        AUD["Launchd & NetworkLog Auditor"]
    end

    subgraph PRIV["Privileged On-Demand Helper (Optional)"]
        SOCK["/var/run/syspulse-smc.sock<br/>launchd Socket Activation"]
        HLP["syspulse-smc daemon<br/>0% CPU / 0 KB RAM when idle"]
    end

    MB --> STATE
    NI --> STATE
    POP --> STATE
    STATE --> VS
    STATE --> SMC
    STATE --> EVT
    STATE --> AUD
    STATE -- "Write Fan / Charge Keys Only" --> SOCK --> HLP
```

## 快速开始

### 环境要求

- **操作系统**：macOS 14.0 Sonoma 及以上（使用 macOS 26 Tahoe SDK 编译自动启用原生 Liquid Glass 外观；灵动半岛需配备物理刘海的 MacBook 显示屏）
- **工具链**：Xcode 16+ / Swift 6.0+（Apple Silicon 原生支持）
- **权限说明**：系统监控、菜单栏渲染、音量/网络/蓝牙外设与 USB 动效均免管理员权限零授权可用；日历、定位、屏幕录制、辅助功能与免密 SMC 助手仅在用户主动开启对应可选能力时按需引导。

### 编译、测试与运行

```bash
# 1. 克隆仓库
git clone ssh://git@akyuu.leeinx.com:15602/XiNian-dada/SysPulse.git
cd SysPulse

# 2. 校验中英双语资源并运行全部 163 项单元测试与硬件冒烟测试
plutil -lint Sources/SysPulseCore/Resources/en.lproj/Localizable.strings \
             Sources/SysPulseCore/Resources/zh-Hans.lproj/Localizable.strings
swift test

# 3. 构建 Release 应用包并签名输出至 dist/SysPulse.app
./scripts/build-app.sh
codesign --verify --deep --strict dist/SysPulse.app
open dist/SysPulse.app
```

也可直接调用内置 CLI 免 Root 读取当前设备的 AppleSMC 风扇与温度状态：

```bash
swift run -c release syspulse-smc status
```

### 启用 AppleSMC 写入（可选）

硬件监控全程免管理员权限。如需启用电池限充、强制放电或风扇转速控制，可按次授权或登记签名发布者指纹后安装按需唤醒的免密助手：

```bash
# 输入经独立核验的发布者签名证书 SHA-256 指纹（64 位小写十六进制）
IFS= read -r SYSPULSE_PUBLISHER_SHA256
sudo /bin/sh -eu -c '
    dir=/Library/PrivilegedHelperTools
    [ -d "$dir" ] || /bin/mkdir -m 0755 "$dir"
    [ ! -L "$dir" ] && [ "$(/usr/bin/stat -f "%u" "$dir")" = 0 ]
    unsafe=$(/usr/bin/find "$dir" -maxdepth 0 \( -perm +022 -o -acl \) -print)
    [ -z "$unsafe" ]
    printf "%s\n" "$1" | /usr/bin/grep -Eq "^[0-9a-f]{64}$"
    pin=$(/usr/bin/mktemp "$dir/.syspulse-publisher.XXXXXXXX")
    trap '\''/bin/rm -f "$pin"'\'' EXIT
    printf "%s\n" "$1" > "$pin"
    /bin/chmod -N "$pin"
    /bin/chmod 0644 "$pin"
    /bin/mv -fh "$pin" "$dir/com.bernard.syspulse.smc-publisher"
' syspulse-enroll "$SYSPULSE_PUBLISHER_SHA256"
```

登记后可在「风扇」或「电池」页一键安装/升级免密助手；运行 `python3 scripts/test-smc-helper-trust.py` 可在临时目录验证签名与 IPC 身份校验。

## 性能基准

仓库内置基于真实系统负载（非 Mock 数据）的自动化 Release UI 压测器 `UIBenchmarkRunner`，使用独立 Bundle ID（`dist/SysPulseBench.app`）运行，不污染日常偏好或触发 macOS 顶栏隐藏保护：

```bash
# 构建独立基准测试包
./scripts/build-app.sh --benchmark

# 1. 运行全覆盖 UI 交互、顶栏收纳与灵动半岛动效压测
bench_log="$(mktemp -t syspulse-ui-bench)"
open -n -g -W --stdout "$bench_log" dist/SysPulseBench.app --args --ui-bench
grep -qx 'UI_BENCH_RESULT exitStatus=0' "$bench_log"

# 2. 验证关闭弹窗满 12 秒后的自动内存回收与窗口销毁
reclaim_log="$(mktemp -t syspulse-reclaim)"
open -n -g -W --stdout "$reclaim_log" dist/SysPulseBench.app --args --ui-bench=natural_reclaim
grep -qx 'UI_BENCH_RESULT exitStatus=0' "$reclaim_log"
```

以下为 **Apple Silicon MacBook Pro（120Hz ProMotion）· macOS 26 · 实时 ~980 个活跃进程** 下的 `v0.5.6` Release 实测数据：

| 测试场景 | 实测 CPU | 物理内存 (`phys_footprint`) | 说明 |
|:---|---:|---:|:---|
| **灵动半岛收起态静置 (`11b`)** | **`0.78%`** | — | 零高频轮询，`ignoresMouseEvents = true` 全透传 |
| **概览页开窗静置 (`1`)** | **`1.25%`** | **`53.0 MB`** | 含实时硬件采样与火花线更新 |
| **概览页 100Hz+ 鼠标扫行 (`2a`)** | **`4.36%`** | **`49.9–55.2 MB`** | `NSTrackingArea` + `CALayer` GPU 悬停，49 次悬停切换 |
| **顶部 Liquid Glass 导航栏扫动 (`2c`)** | **`3.17%`** | **`49.7–55.1 MB`** | 原生 `.glassEffect(.interactive())` + `CASpringAnimation` |
| **「概览 ↔ 进程」高频往返切页 12× (`3b`)** | **`17.30%`** | **`65.6 MB`** | 2-Tab LRU `NSHostingView` 缓存上限验证通过 |
| **关窗满 12 秒自然内存回收 (`8`)** | **`0.81%`** | **`62.6 → 53.3 MB`** | 自动清空 820 进程树根节点、销毁弹窗并执行内存压力释放 |
| **灵动半岛几何对称与全预览验证 (`10d` / `9`)** | — | — | `pixelSymmetry=true`，全部 30 项预览动效与扩展顶栏均通过 |

## 权限与设计边界

### 按需权限矩阵

| 能力 | 默认状态 | 所需权限 | 隐私与资源约束 |
|:---|:---|:---|:---|
| 系统监控、USB/显示器、蓝牙键鼠、电量节点、音量 HUD、网络/热点、计时器 | 免权限直接可用 | 无 | 纯本地事件回调，零轮询、零联网 |
| 每日天气问候 | 可选关闭 | 手动选城无需定位；自动模式按需单次城市级定位 | 仅使用 Open-Meteo HTTPS 公共接口，早/中/晚时段缓存不轮询 |
| 灵动半岛 7 日日程与倒计时 | 可选开启 | 日历（EventKit） | 仅在系统事件变更或临界唤醒点读取 |
| 仿 Bartender 扩展顶栏 | 可选关闭 | 屏幕录制 + 辅助功能 | 仅在用户主动唤出扩展栏时按需截取被收纳顶栏图标 |
| 灵动半岛系统通知接管 | 可选关闭 | 辅助功能（横幅模式）或完全磁盘访问（数据库模式） | 纯本地解析，支持预览隐藏与隐私防窥模式 |
| AppleSMC 电池限充与风扇写入 | 默认关闭 | 按次授权或可选 `syspulse-smc` 助手 | `launchd` Socket 按需拉起，空闲 0% CPU / 0 KB RAM |

### 已知边界与设计取舍

1. **第三方充电工具冲突保护**：检测到 `AlDente` 运行时电池页会主动提示，避免双端同时争抢 `CH0B` / `CHTE` / `CH0I` 键。
2. **灵动半岛硬件屏幕约束**：灵动半岛仅在存在物理刘海的内置显示屏上激活；合盖或仅外接普通显示器时自动休眠并彻底销毁面板，避免悬浮黑块干扰画面。
3. **非 Root 跨用户进程统计**：受 macOS 沙箱与内核权限限制，当前用户进程采用精确 `ri_phys_footprint` 与 Mach 周期增量，系统 `root` / `_windowserver` 进程自动回退至增量 `/bin/ps`。
4. **图形框架常驻内存下限**：首次打开弹窗加载 macOS 26 SwiftUI、Liquid Glass 与 `AGXMetal` 管线后，系统图形栈自身会保留一定进程级着色器与字体缓存。

## 目录结构

```text
SysPulse/
├── Package.swift                 # SwiftPM 包定义（macOS 14+ / Swift 6 严格并发）
├── docs/assets/                  # README 实机录制的 25fps 动效展示 GIF
├── scripts/
│   ├── build-app.sh              # Release / --benchmark 应用包编译、资源嵌入与签名校验
│   └── test-smc-helper-trust.py  # SMC 免密助手签名与 IPC 身份信任回归脚本
├── Sources/
│   ├── SysPulse/                 # 菜单栏主应用、顶栏收纳、灵动半岛与 UIBenchmarkRunner
│   ├── SysPulseCore/             # 零子进程采样器、SMC/电池/风扇控制器、状态机与双语资源
│   └── syspulse-smc/             # 按需唤醒的特权 SMC 守护进程与 CLI 状态工具
└── Tests/
    └── SysPulseCoreTests/        # 163 项单元测试、双语与字面量 Key 门禁及硬件冒烟测试
```

## 仓库与许可说明

- 主仓库托管于私有 Forgejo：[https://akyuu.leeinx.com/XiNian-dada/SysPulse](https://akyuu.leeinx.com/XiNian-dada/SysPulse)
- License: Private / All Rights Reserved（未经作者明确书面许可，保留所有权利）。
