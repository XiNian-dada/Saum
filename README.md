<div align="center">

# SysPulse

**面向 macOS 的低开销原生菜单栏硬件遥测、电池充电策略与轻量运维排障工具。**  
*Native Swift 6 menu bar system monitor, SMC battery/fan controller, and ops triage utility for macOS.*

![Platform](https://img.shields.io/badge/platform-macOS_14%2B_%7C_26_Liquid_Glass-1f2937?style=flat-square)
![Swift](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square)
![Version](https://img.shields.io/badge/version-0.5.5-0f766e?style=flat-square)
![Tests](https://img.shields.io/badge/tests-29_passing-15803d?style=flat-square)

[核心能力](#核心能力) · [系统架构](#系统架构) · [快速开始](#快速开始) · [性能基准](#性能基准) · [设计取舍与边界](#设计取舍与边界) · [目录结构](#目录结构)

</div>

---

**SysPulse** 定位在系统自带「活动监视器」与重型全功能监控套件之间：平时以 **`0.0%` CPU / `16 MB` 初始物理内存** 静默常驻菜单栏，点开即可完成硬件状态巡检、父子进程树溯源、AppleSMC 电池限充/放电控制、风扇曲线调节，以及异常自启项与暴露监听端口排障。

针对 macOS 26（Tahoe）SDK 原生适配 **Liquid Glass** 材质，并将高频悬停、滑块切换与功率流向动画全部下沉至 AppKit `CALayer` / CoreAnimation GPU 合成层，避免 SwiftUI 视图图谱在 120Hz ProMotion 屏幕下产生主线程突发负载。

## 核心能力

- **低扰动菜单栏与实时概览 (`Overview`)**
  - 按需组合菜单栏指标（`CPU`、`内存`、`电池`、`整机功耗 W`、`SoC 峰值温度`、`风扇转速` 或纯状态圆点），图标随负载与供电态动态演化（如五档电量 + 绿电快充 / 青色限充暂停角标 / 插电保持角标 / 橙色强制放电角标 / 内存压力告警角标），支持中英双语实时切换。
  - 基于 Mach `host_statistics64`、`sysctl`、IOKit `IOBlockStorageDriver` 与 `getifaddrs` 零子进程采样 CPU、内存压力/压缩内存/Swap、APFS 可用空间、磁盘读写速率与网卡吞吐；关窗期间若四舍五入显示值未变化，自动抑制主线程 UI 广播。
- **应用归组进程树与精确能耗评估 (`Processes`)**
  - 自动将离散进程聚合至所属 `.app` 包与父子进程树，提取渲染器/脚本上下文（如 `Renderer`、Node/Python 入口参数），提供完整祖先链路、Finder 定位与当前用户进程安全 `SIGTERM`。
  - 用户态进程统一采用内核 `proc_pid_rusage(RUSAGE_INFO_V6)` 的 **`ri_phys_footprint`**（与 macOS「活动监视器」内存列口径一致，剔除共享 `dyld` 系统库虚高）及 Mach timebase 真实时钟周期增量计算 `%CPU`。
- **免 Root 功耗流向与安全充电控制 (`Battery`)**
  - 直连 `AppleSmartBattery` 与 `AppleSMC` 读取适配器输入、电池充放电与整机负载实时瓦数（`PDTR` / `PPBR` / `PSTR`），由原创双轨电路 GPU 脉冲动效可视化能量流向。
  - 支持充电上限（`50%–95%` + 回差防抖）、一键充满 100%（Top Up）与强制放电模式（Discharge），内置高耗能应用多阈值筛选（默认排除系统守护进程，可按需开启）。
- **风扇状态监控与温控曲线 (`Fans`)**
  - 免特权读取双风扇实时转速与硬件上下限；支持手动定速、全风扇同步与带 `5°C` 降温迟滞的自动温控曲线，退出应用时若处于手动接管或强制放电状态自动触发安全恢复提醒。
- **轻量本地运维排障 (`Startup` & `Ports`)**
  - 审计第三方 `LaunchAgents` / `LaunchDaemons`（识别损坏 `plist`、缺失可执行文件、非零退出码与崩溃重启循环），支持用户域服务一键启用/禁用。
  - 审计活跃 TCP 监听端口（区分本地回环与局域网暴露端口，支持一键跳回对应进程树）、扫描 `~/Library/Logs` 超大日志与常见开发缓存目录。

## 系统架构

```mermaid
flowchart LR
    subgraph UI["SysPulse App (User Space · LSUIElement)"]
        MB["NSStatusItem<br/>8-bit CGContext + CoreText"]
        POP["NSPopover + Liquid Glass<br/>2-Tab LRU AppKitTabDeck"]
        CA["CoreAnimation GPU Layer<br/>Hover / Pill / PowerConduit"]
        STATE["AppState (@Observable)"]
    end

    subgraph CORE["SysPulseCore (Zero-Fork Samplers & Auditors)"]
        VS["VitalsSampler<br/>Mach VM · sysctl · IOKit"]
        PM["ProcessMonitor<br/>proc_pid_rusage + Delta ps"]
        SMC["SMCClient & BatteryMonitor<br/>Single-Conn KeyInfo Cache"]
        AUD["Launchd & NetworkLog Auditor"]
    end

    subgraph PRIV["Privileged On-Demand Helper (Optional)"]
        SOCK["/var/run/syspulse-smc.sock<br/>launchd Socket Activation"]
        HLP["syspulse-smc daemon<br/>0% CPU / 0 KB RAM when idle"]
    end

    MB --> STATE
    POP --> STATE
    POP --> CA
    STATE --> VS
    STATE --> PM
    STATE --> SMC
    STATE --> AUD
    STATE -- "Write Fan / Charge Keys Only" --> SOCK --> HLP
```

## 快速开始

### 环境要求 (Requirements)

- **操作系统**：macOS 14.0 Sonoma 及以上（在 macOS 26 Tahoe SDK 下编译可启用原生 Liquid Glass 外观）
- **工具链**：Xcode 16+ / Swift 6.0+（Apple Silicon 原生支持）
- **特权说明**：硬件与系统监控可免管理员权限运行。AppleSMC 写入需要已登记证书签名的 SysPulse 应用包，可按次授权或安装免密助手。

### 编译、测试与运行 (Installation & Usage)

```bash
# 1. 克隆仓库（Forgejo）
git clone ssh://git@akyuu.leeinx.com:15602/XiNian-dada/SysPulse.git
cd SysPulse

# 2. 校验多语言资源并运行全部 29 项单元测试与硬件冒烟测试
plutil -lint Sources/SysPulseCore/Resources/en.lproj/Localizable.strings \
             Sources/SysPulseCore/Resources/zh-Hans.lproj/Localizable.strings
swift test

# 3. 构建 Release 应用包并签名输出至 dist/SysPulse.app
./scripts/build-app.sh
open dist/SysPulse.app
```

也可直接调用内置的命令行工具免 Root 查看当前机器的 AppleSMC 风扇与温度快照：

```bash
swift run -c release syspulse-smc status
```

### 启用 AppleSMC 写入

请管理员从独立可信渠道取得发布者的签名证书（DER）和其 SHA‑256 指纹。核对 `/usr/bin/shasum -a 256 /path/to/publisher.cer` 的结果后，在管理员终端登记该指纹。自建版本使用 `SYSPULSE_CODESIGN_IDENTITY='签名身份' ./scripts/build-app.sh`，证书可自签，私钥应仅供可信构建环境使用。具备 AppleSMC 写权限的包使用构建脚本生成的单架构可执行文件，启用 Hardened Runtime，并保持签名 entitlement 为空。临时 ad hoc 签名的包仍可运行监控功能。

```bash
# 输入已核验的 SHA‑256 指纹，64 位小写十六进制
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

在「风扇」或「电池」中点击安装或升级。每次构建的代码身份发生变化时，都需要升级免密助手一次。旧版助手在明确执行升级或卸载前仍注册在系统中。更换签名证书时，先卸载助手，核验新证书的指纹并按上方步骤重新登记，再从新版本安装。撤销发布者信任时，卸载助手后由管理员删除上方的指纹文件。

使用 `python3 scripts/test-smc-helper-trust.py` 可验证签名和 IPC 身份。测试使用本地签名身份或 `SYSPULSE_CODESIGN_IDENTITY` 指定的身份，在临时目录运行。

## 性能基准 (Benchmark)

仓库内置了基于真实系统负载（非 Mock 数据）的自动化 Release 交互压测入口 `UIBenchmarkRunner`，可在任意机器上直接复现：

```bash
./scripts/build-app.sh --benchmark
# 独立的测试包身份使 Control Center 分开管理日常图标和基准状态项。
bench_log="$(mktemp -t syspulse-ui-bench)"
open -n -g -W --stdout "$bench_log" dist/SysPulseBench.app --args --ui-bench
cat "$bench_log"
grep -qx 'UI_BENCH_RESULT exitStatus=0' "$bench_log"
```

以下为 **Apple M1 Pro（120Hz ProMotion）· macOS 26.5.2 · 实时约 975 个活跃进程** 下的 Release 实测结果（`v0.5.4`）：

| 测试场景 | 实测 CPU | 物理内存 (`phys_footprint`) | 说明 |
|:---|---:|---:|:---|
| **启动后关窗常驻后台** | **`0.0%`** | **`16 MB`** | 4s 轻量采样 + 显示值未变时零主线程广播 |
| **开窗静置（概览页实时刷新）** | **`2.0%`** | **`~52 MB`** | 含 2.5s 硬件 SMC 采样与实时火花线更新 |
| **概览页 120Hz 全页鼠标扫行** | **`3.3%–4.1%`** | **`~49–53 MB`** | `NSTrackingArea` + `CALayer` 纯 GPU 悬停，零 `ViewGraph` 失效 |
| **顶部 Liquid Glass 导航栏 120Hz 滑动** | **`2.5%`** | **`~48 MB`** | 原生 `.glassEffect(.interactive())` + `CASpringAnimation` 滑块 |
| **电池页 60fps 功率流动画 + 120Hz 悬停** | **`2.7%–3.5%`** | **`~61 MB`** | `CAShapeLayer` `lineDashPhase` 交由 WindowServer 合成 |
| **「概览 ↔ 进程」连续高频往返切页 (12×)** | **`12.0%`**（`~24 ms`/次） | **`~60 MB`** | 2-Tab LRU AppKit `NSHostingView` 显隐切换 + GPU `CATransition` |
| **单次千级进程树增量刷新 (`refreshProcs`)** | **`4.6–7.5 ms`** | — | 无 `args=` 增量 `/bin/ps` + 陌生 PID 差量补查 |
| **浏览全部页面后关窗满 12 秒** | **`0.0%`** | **`~32–38 MB`** | 自动销毁 `_NSPopoverWindow` 释放 `IOSurface` 并执行 `malloc_zone_pressure_relief` |

## 设计取舍与边界 (Trade-offs & Limitations)

1. **第三方充电工具冲突保护**：所有 SMC 充电控制开关默认关闭；当检测到 `AlDente` 正在运行时，电池页会主动提示并避免双端同时争抢 `CH0B` / `CHTE` / `CH0I` 键值。
2. **特权最小化边界**：主应用全程以普通用户态运行；`syspulse-smc` 守护进程通过 `launchd` Unix Domain Socket（`/var/run/syspulse-smc.sock`）按需拉起，仅校验严格白名单协议后写入指定 SMC 键，平时不驻留后台进程。
3. **非 Root 跨用户进程可见性**：macOS 内核限制普通用户对 `root` / `_windowserver` 进程调用 `proc_pid_rusage`，因此当前用户进程使用精确 `ri_phys_footprint` 与 Mach 时钟增量，系统根进程自动回退至 `/bin/ps` 的 `%cpu` 与 `RSS`。
4. **图形框架物理内存底线**：首次打开弹窗初始化 macOS 26 的 SwiftUI、Liquid Glass 与 `AGXMetal` 渲染管线后，系统框架自身会保留约 `16–18 MB` 进程级着色器与符号缓存，关窗回收后的常驻下限约为 `32–38 MB`。

## 目录结构

```text
SysPulse/
├── Package.swift                 # SwiftPM 包定义（macOS 14+ / Swift 6 严格并发）
├── scripts/
│   └── build-app.sh              # Release 编译、资源打包与 ad-hoc 签名校验脚本
├── Sources/
│   ├── SysPulse/                 # 菜单栏主应用（AppDelegate、AppState、Liquid Glass 视图与 UI 压测器）
│   ├── SysPulseCore/             # 核心采样与审计库（SMC、电池、Vitals、进程树、launchd/端口审计、双语本地化）
│   └── syspulse-smc/             # 按需唤醒的特权 SMC 辅助工具与 CLI 状态查看器
└── Tests/
    └── SysPulseCoreTests/        # 29 项单元测试与本机硬件实时采样冒烟测试
```

## 仓库与许可说明 (License)

- 主仓库托管于私有 Forgejo：[https://akyuu.leeinx.com/XiNian-dada/SysPulse](https://akyuu.leeinx.com/XiNian-dada/SysPulse)
- License: Private / All Rights Reserved（未经作者明确书面许可，保留所有权利）。
