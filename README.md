<div align="center">

<img src="docs/assets/app-icon.png" alt="Saum App Icon" width="96"/>

# Saum

### The Edge, refined.

**面向 macOS 的原生极简灵动半岛、顶栏收纳与系统脉搏监控工具。**  
*From German **Saum** (hem, seam, border) — native Swift 6 Notch Island, menu bar shelf, and on-demand tiered system telemetry for macOS.*

![Platform](https://img.shields.io/badge/platform-macOS_14%2B_%7C_26_Liquid_Glass-1f2937?style=flat-square)
![Swift](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square)
![Version](https://img.shields.io/badge/version-Camellia_1.1_(1.1.0)-0f766e?style=flat-square)
![Tests](https://img.shields.io/badge/tests-Swift_Test_%26_UI_Bench-15803d?style=flat-square)

[灵动半岛动效](#灵动半岛与交互动效) · [核心能力](#核心能力) · [系统架构](#系统架构) · [快速开始](#快速开始) · [性能基准](#性能基准) · [权限与设计边界](#权限与设计边界)

<br/>

<img src="docs/assets/notch-workspace.gif" alt="Saum Notch Island hover peek, 7-day calendar, focus timer, and synced menu bar icons" width="640"/>

</div>

---

**Saum**（德语意为“边缘、缝线”）专注于打磨 macOS 屏幕顶部边缘的每一毫米体验——定位在系统自带「活动监视器」与重型全功能监控套件之间。它以纯 AppKit `CGContext` / `CoreText` 状态项常驻菜单栏，结合事件回调与按需采样（灵动半岛收起空闲低至 **`0.23%` CPU**），在配备刘海屏的 MacBook 上无缝呈现贴合硬件刘海的极简灵动半岛，展开即可完成硬件状态巡检、父子进程树溯源、AppleSMC 电池限充与风扇曲线控制、能效场景切换、顶栏图标收纳、异常自启项与端口排障，并内置本地剪贴板历史、原生截图录屏 OCR 取色与多屏清洁模式。

针对 macOS 26（Tahoe）SDK 原生适配 **Liquid Glass** 材质，高频悬停高亮、导航胶囊滑块、音频频谱波形与功率流向动画全部下沉至 CoreAnimation `CALayer` GPU 合成层，避免 120Hz ProMotion 屏幕下出现 SwiftUI 视图树突发负载。

## 灵动半岛与交互动效

灵动半岛严格遵循同心圆角几何、可随时打断的物理弹簧与「减少动态效果」适配。硬件与系统提示优先使用原生事件（CoreAudio、IOKit HID、DiskArbitration、`NWPathMonitor`、EventKit、`DistributedNotification`、CoreMediaIO），静态收起时停止动效，部分可选功能仍需定时采样，且每项提示均可在模块化的设置面板中独立开关或展开预览。

<div align="center">

| 3D AirPods / Beats 开盖旋转展台 | 灵动半岛实时下载进度与完成卡 |
|:---:|:---:|
| <img src="docs/assets/notch-airpods-3d.gif" alt="3D SceneKit AirPods Pro case-open rotating showcase handing off to connected card and AirPods Max 3D stage" width="440"/> | <img src="docs/assets/notch-downloads.gif" alt="Notch Island Downloads progress wings morphing into live speed card and Finder-ready completion check" width="440"/> |
| BLE 近场开盖即呈现 3D SceneKit 旋转展台与三路电量，戴耳后无感接管已连接状态卡 | 通过目录事件追踪 `~/Downloads` 下载，收起态双翼进度无缝展开实时速率与完成绿勾定位 |

| 音频外设、AirPods 连续回盒与降噪模式 | U 盘同卡挂载、推出与外接显示器 |
|:---:|:---:|
| <img src="docs/assets/notch-airpods.gif" alt="AirPods sequential wear, case return, listening mode switch, and wired headphones" width="440"/> | <img src="docs/assets/notch-usb-display.gif" alt="USB drive mount morph, safe eject, and external display connection" width="440"/> |
| AirPods 依次戴上/回盒、降噪·通透·自适应模式原地切换与有线耳机接入 | U 盘接入→挂载就绪绿勾与容量条、安全推出与外接屏玻璃扫光 |

| 正在播放音乐卡片（下巴单行歌词 & 逐字流光） | 隐私占用脉冲与刘海文件暂存托盘 |
|:---:|:---:|
| <img src="docs/assets/notch-now-playing.gif" alt="Now Playing music card with concentric resting artwork, organic GPU spectrum, collapsed single-line chin lyrics with synced hover breath, and expanded Apple Music Sing word-timed lyrics" width="440"/> | <img src="docs/assets/notch-privacy-drop.gif" alt="Camera sonar, microphone vocal bars, and Notch Drop Shelf with file tiles" width="440"/> |
| 收起态同心左耳封面、多谐波有机 GPU 频谱与可选下巴单行逐字歌词（`⌥⌘L`，悬停联动呼吸与轻触觉反馈），展开实时逐字流光、专辑主题色与苹果风播控 | 摄像头绿灯声呐、麦克风 4 柱声波与磁吸刘海文件暂存托盘（支持 AirDrop 与一键拖出） |

| 液态音量、静音与旋转亮度 HUD | 专注模式、Caps Lock 与网络 / 热点 |
|:---:|:---:|
| <img src="docs/assets/notch-volume-hud.gif" alt="Liquid volume HUD with progressive speaker waves, mute slash, and rotating Control Center brightness sun" width="440"/> | <img src="docs/assets/notch-focus-network.gif" alt="Work Focus HUD, Caps Lock indicator, interlocking Personal Hotspot rings, and Wi-Fi offline slash" width="440"/> |
| 3 级声波扬声器与斜线静音、满格弹性拉伸与控制中心同款旋转太阳亮度条 | 专注模式与大小写双翼展开、`NWPathMonitor` 互锁绿环热点与断网提示 |

| 蓝牙键鼠连接与低电量环 | 电源接入、限充保护与低电量节点 |
|:---:|:---:|
| <img src="docs/assets/notch-bluetooth-hid.gif" alt="Bluetooth Magic Keyboard twin wireless ripple and Magic Mouse low battery alert" width="440"/> | <img src="docs/assets/notch-power-battery.gif" alt="AC power connected, 80% charge limit shield with metallic sheen, and 20% low battery milestone" width="440"/> |
| IOHIDManager 监听蓝牙键鼠/触控板/手柄双弧无线涟漪与低电量预警 | 接通电源闪电 HUD、80% 限充金属光泽盾与 20% 低电量提醒 |

| 天气提醒与突变预警 | 通知堆叠、会议倒计时与计时结束 |
|:---:|:---:|
| <img src="docs/assets/notch-weather.gif" alt="Sunny morning greeting and cold rainy evening umbrella reminder" width="440"/> | <img src="docs/assets/notch-notifications-schedule.gif" alt="Vertical notification stack, 3-minute meeting countdown, and focus timer completion" width="440"/> |
| 默认早/中/晚三段问候，可选每小时整点提醒与未来 1–2 小时转雨/雷暴/骤降突变加推，息屏锁屏静默 | 多条通知纵向堆叠、临近会议 3 分钟滚动倒计时与专注计时结束操作卡 |

</div>

- **同心圆角几何与悬停联动呼吸**：收起态左右翼（封面、有机频谱、下载进度、日程/计时环与专注图标）与全部展开/提示卡片遵循 Apple 同心圆角留白；常驻收起态在菜单栏拥挤时仅将双耳图标干净收起，绝不向下挤压刘海；短驻事件提示浮于顶栏之上对称展开，指针悬停刘海触发轻微触觉反馈并带动双翼与下巴歌词弹性呼吸。
- **收起态下巴单行歌词与平滑切歌**：支持通过设置或 `⌥⌘L` 全局快捷键开关刘海下沿单行逐字歌词，切歌时保持下巴不收回、专辑封面就绪后再平滑过渡主题配色（黑白/浅色封面自动回落铂金中性色）；QQ 音乐最小化后保持进度与繁/简体字形一致。
- **连续状态贯穿同一外设身份**：U 盘插入先展示硬件型号，挂载完成后在同一卡片淡入绿勾、Finder 卷名与容量进度条；AirPods 快速依次放回左右耳走有序队列状态机，连续衔接不闪断。
- **展开态与顶栏图标视觉统一**：展开灵动半岛后的顶部电池胶囊与底部 CPU / 内存微缩图标直接复用 `MenuBarRenderer`，与用户在「外观」中自定义的顶栏仪表盘样式、实时填充进度及限充暂停/快充语义徽标保持完全一致。
- **极简内置专注计时器与磁吸暂存托盘**：展开底部一键开启 `5 / 15 / 25 分钟` 倒计时，收起时自动共享左翼琥珀色环形进度；拖曳文件至物理刘海切口即磁吸展开文件暂存托盘，支持 QuickLook 缩略图预览、AirDrop 与单/多文件扇形拖出。

## 核心能力

- **低扰动菜单栏与自定义矢量图标 (`Menu Bar`)**
  - 支持自由组合 `CPU`、`内存`、`GPU`、`电池`、`整机功耗 W`、`SoC 峰值温度`、`风扇转速`、`上下行双行堆叠实时网速 (↓ / ↑)` 或纯状态圆点，为每项指标提供多套原生矢量仪表盘（芯片/内存条/标注进度条/表盘/扇叶/分段电芯等），并支持中英双语实时切换。
  - 基于 Mach `host_statistics64`、`sysctl`、IOKit `IOBlockStorageDriver` 与 sysctl NET_RT_IFLIST2（统计活跃 en* 网卡 64 位计数，不含 utun* 等虚拟接口）零子进程采样；关窗期间显示值未变化时自动抑制主线程广播。
- **仿 Bartender 扩展顶栏与顶栏让位 (`Menu Bar Shelf`)**
  - 提供「关闭 / 顶栏让位 / 扩展顶栏」三种模式与「追加 / 极简留白」布局风格，配合隐形推杆（Hide Barrier）收纳溢出菜单栏图标；支持 Force Touch、中键、右键或全局快捷键唤出独立二级扩展栏并按设定时长自动收回，支持原生面板直开与 AX 菜单镜像。
- **极简灵动半岛 (`Notch Island`)**
  - 仅在活跃硬件刘海屏上启用（外接单屏或合盖自动销毁释放面板），指针离开刘海轮廓时强制 `ignoresMouseEvents = true` 零拦截顶部菜单操作。
  - 内置 7 日日程横向滑切与临近 3 分钟倒计时条、Apple Music / Spotify / QQ 音乐 / 网易云音乐卡片（收起态同心封面、多谐波有机频谱与 `⌥⌘L` 下巴单行逐字歌词，展开态逐字流光歌词与专辑动态配色）、原生刘海切口磁吸文件暂存托盘（Drop Shelf）、`~/Downloads` 实时下载进度翼与完成定位卡、AirPods / Beats 3D 开盖悬浮旋转展台与降噪模式切换、专注模式与 Caps Lock 双翼 HUD、电量节点（20% / 10% / 达限充 / 充满）、USB 与外接屏、有线耳机、蓝牙键鼠/触控板/手柄、液态音量/静音与旋转太阳亮度 HUD、摄像头/麦克风隐私指示、个人热点与断网提示、可调频率与突变加推的天气提醒及多源通知堆叠。
- **原生剪贴板历史 (`Clipboard History`)**
  - 剪贴板监控结合应用切换事件与定时检查（面板打开时 750 ms，关闭时 1.8 s），使用本地 SQLite 去重持久化，按文本光标/鼠标就近弹出 Liquid Glass 搜索面板，支持文本、图片与文件条目、大文本延迟分段加载、常用文本转换、隐私应用自动忽略与一键自动粘贴。
- **原生截图、录屏、Vision OCR 与取色器 (`Screenshot & Recording`)**
  - 基于 ScreenCaptureKit 与 AppKit 提供区域/窗口/全屏/滚动长截屏、原生矢量标注工具栏、屏幕录制与 GIF 导出、Apple Vision 本地离线文字识别（OCR）及像素级放大镜取色器。
- **键盘与触控板清洁模式 (`Cleaning Mode`)**
  - 支持从灵动半岛底部、主面板、菜单或全局快捷键一键开启多屏防误触锁屏护盾，拦截键盘与指针误触并静默灵动半岛浮层，通过长按/组合键安全退出。
- **全局快捷键、能效场景与版本更新 (`Hotkeys`, `Power Profiles` & `Updates`)**
  - 基于 Carbon `RegisterEventHotKey` 提供零辅助功能权限的全局热键（呼出主面板、开关扩展顶栏、剪贴板、截图、专注计时器及 `⌥⌘L` 收起态歌词）。
  - 内置「日常均衡 / 安静会议 / 性能散热 / 外出满电」一键情景；设置页按版本代号展示内置单色植物 SVG 徽章（`Primrose` / `Camellia`），支持按稳定版/测试版频道检查 GitHub Releases。
- **最近 15 分钟的异常**
  - 在「概览」展开回溯。CPU ≥ 85%、温度 ≥ 90°C 或系统内存压力达到警告时记录异常。只复用已有采样，最多保留 450 个点，退出即清空。未采到的温度和功耗不补值。
  - CPU 峰值附近列出最多三个高占用进程，仍匹配的进程可以点击定位。悬停 CPU 或内存曲线可查看对应采样的高占用应用。进程采样超过 16 秒即省略，排名仅供定位。
  - 同一渠道重复告警间隔 10 分钟，严重度升级时可以立即提醒。内存压力正常时，单凭较大的交换空间用量不会报警。快速增长警告要求一分钟内至少三个递增读数，跨度至少 12 秒，累计增长至少 512 MiB。
- **自动静默与隐私**
  - 在「设置 → 灵动半岛」按需开启。全屏和专注静默会减少普通提示，保留严重通知、低电量、隐私和计时器提醒。仅使用无刘海屏幕时，可让菜单栏在未接电源且电量 ≤ 20% 时补显电量。
  - 通话或录屏隐私选项依赖隐私指示器。检测到相机、麦克风或录屏活动后，在半岛隐藏通知内容、歌词和下载。检测可能延迟，也可能由其他应用使用传感器触发。该设置不遮挡其他窗口和系统通知。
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
    subgraph UI["Saum App (User Space · LSUIElement)"]
        MB["NSStatusItem + Shelf<br/>CGContext + CoreText + Overflow Bar"]
        NI["NotchIslandController<br/>Concentric NSPanel · Event Monitors"]
        POP["NSPopover + Liquid Glass<br/>2-Tab LRU AppKitTabDeck"]
        STATE["AppState (@Observable)"]
    end

    subgraph CORE["SaumCore (Zero-Fork Samplers & Pure State Machines)"]
        VS["VitalsSampler & ProcessMonitor<br/>Mach VM · sysctl · proc_pid_rusage"]
        SMC["SMCClient & BatteryMonitor<br/>Single-Conn KeyInfo Cache"]
        EVT["Notch Trackers & Planners<br/>USB · Audio · Weather · Battery · BT · Net"]
        AUD["Launchd & NetworkLog Auditor"]
    end

    subgraph PRIV["Privileged On-Demand Helper (Optional)"]
        SOCK["/Library/PrivilegedHelperTools/com.leeinx.saum.smc.sock<br/>launchd Socket Activation"]
        HLP["saum-smc daemon<br/>0% CPU / 0 KB RAM when idle"]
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

### 安装与首次使用

可从 [GitHub Releases](https://github.com/XiNian-dada/Saum/releases) 下载对应架构的镜像。已发布的 v1.1.0 与当前源码的安装界面有差异。

打开磁盘映像，将 Saum 拖到「应用程序」，弹出磁盘后从「应用程序」启动。首次引导可切换语言和菜单栏指标，点按实时菜单栏图像即可打开主面板。带刘海的屏幕可以在屏幕顶部预览示例事件，无需授权。快捷键与设置页同步，默认关闭。可跳过引导，之后在设置里调整。

当前源码的 DMG 打包需要 Xcode 命令行工具和 Python 3。脚本直接在 HFS+ 临时卷中写入 Finder 布局，无界面构建也会保留双语拖放指引。

### 源码编译

```bash
# 1. 克隆仓库
git clone https://github.com/XiNian-dada/Saum.git
cd Saum

# 2. 校验中英双语资源并运行全部单元测试与硬件冒烟测试
plutil -lint Sources/SaumCore/Resources/en.lproj/Localizable.strings \
             Sources/SaumCore/Resources/zh-Hans.lproj/Localizable.strings
swift test

# 3. 构建 Release 应用包并签名输出至 dist/Saum.app（或 ./scripts/build-dmg.sh [--arch arm64|x86_64] 生成 DMG 与 SHA256SUMS）
./scripts/build-app.sh
codesign --verify --deep --strict dist/Saum.app
open dist/Saum.app
```

也可直接调用内置 CLI 免 Root 读取当前设备的 AppleSMC 风扇与温度状态：

```bash
swift run -c release saum-smc status
```

### 启用 AppleSMC 写入（可选）

硬件监控全程免管理员权限。如需启用电池限充、强制放电或风扇转速控制，可按次授权或登记签名发布者指纹后安装按需唤醒的免密助手：

```bash
# 输入经独立核验的发布者签名证书 SHA-256 指纹（64 位小写十六进制）
IFS= read -r SAUM_PUBLISHER_SHA256
sudo /bin/sh -eu -c '
    dir=/Library/PrivilegedHelperTools
    [ -d "$dir" ] || /bin/mkdir -m 0755 "$dir"
    [ ! -L "$dir" ] && [ "$(/usr/bin/stat -f "%u" "$dir")" = 0 ]
    unsafe=$(/usr/bin/find "$dir" -maxdepth 0 \( -perm +022 -o -acl \) -print)
    [ -z "$unsafe" ]
    printf "%s\n" "$1" | /usr/bin/grep -Eq "^[0-9a-f]{64}$"
    pin=$(/usr/bin/mktemp "$dir/.saum-publisher.XXXXXXXX")
    trap '\''/bin/rm -f "$pin"'\'' EXIT
    printf "%s\n" "$1" > "$pin"
    /bin/chmod -N "$pin"
    /bin/chmod 0644 "$pin"
    /bin/mv -fh "$pin" "$dir/com.leeinx.saum.smc-publisher"
' saum-enroll "$SAUM_PUBLISHER_SHA256"
```

登记后可在「风扇」或「电池」页安装或升级助手。应用更新后，兼容的旧助手可以继续使用。如需换成随应用提供的版本，在「风扇」页的「免密助手已就绪」旁打开「助手选项」，选择「重新安装助手…」。也可在「电池」页展开「调整充电上限」找到同一菜单。重装需要管理员授权，会保留风扇和充电设置。

助手按需运行，空闲约 10 秒后正常退出。自启详情里的「累计启动」包含成功的请求。如果助手出现通信中断提示，可在「电池」或「风扇」页刷新以检查连接。运行 `python3 scripts/test-smc-helper-trust.py` 可在临时目录验证签名与 IPC 身份校验。

## 性能基准

使用独立的 `dist/SaumBench.app` 运行 `UIBenchmarkRunner`。它采用独立 Bundle ID，隔离日常偏好并跳过系统 SMC 助手探测。基准结合真实系统负载和受控事件，助手告警与恢复使用模拟的启动记录。请勿对日常包运行 `--ui-bench`，以免触发 macOS 顶栏隐藏保护。

```bash
# 构建独立基准测试包
./scripts/build-app.sh --benchmark

# 1. 运行全覆盖 UI 交互、顶栏收纳与灵动半岛动效压测
bench_log="$(mktemp -t saum-ui-bench)"
open -n -g -W --stdout "$bench_log" dist/SaumBench.app --args --ui-bench
grep -qx 'UI_BENCH_RESULT exitStatus=0' "$bench_log"

# 2. 验证关闭弹窗满 12 秒后的内容卸载、进程树清空和内存回收
reclaim_log="$(mktemp -t saum-reclaim)"
open -n -g -W --stdout "$reclaim_log" dist/SaumBench.app --args --ui-bench=natural_reclaim
grep -qx 'UI_BENCH_RESULT exitStatus=0' "$reclaim_log"
grep -q '^NATURAL_RECLAIM_JSON .*"reclaimVerified":true' "$reclaim_log"

# 3. 长时空闲采样，保存输出便于跨版本比较
dist/SaumBench.app/Contents/MacOS/Saum --ui-bench=idle_profile > candidate.log
python3 scripts/compare-idle.py candidate.log reference-1.log reference-2.log reference-3.log
```

当前版本会复用 `NSPopover`。自然回收测试在关窗后第 13 秒和第 16 秒检查内容是否已卸载、进程树是否已清空，并要求至少一次采样的内存占用比关窗前低 3 MB。即使 `popoverReleasedAt13s` 为 `false`，内容和内存仍可能已按预期回收。

实机验收时还要查看 `UI_BENCH_JSON` 中的 `trusted_apple_devices` 结果。`trusted_device_cards` 使用受控样本。未检测到兼容的 USB 设备或未读到配对设备数据时，实机场景会标为 `skipped`，整套测试仍可能成功退出。

在同一台 Mac、同一系统与显示配置、相近负载下，先用参考版本执行同一条采样命令保存一份或多份日志。基础模式和增强模式各测 60 秒，增强模式打开半岛及网速、GPU、温度和功耗指标。基准环境隔离了实际监听和联网，结果仅适合对比同类测试。

每段主进程和子进程 CPU 上限分别为 3%，采样内存峰值上限 180 MB。对照脚本另取各指标历史中位数，允许 CPU 和每秒中断唤醒数增加 35%，内存增加 20%。低基数时分别保留 0.5 个百分点、每秒 1 次、12 MB 的噪声余量，取两种余量中较大者。超出任一指标返回 1，日志不完整或环境字段不匹配返回 2。

以下为 **Apple Silicon MacBook Pro（120Hz ProMotion）· macOS 26 · 实时 ~965 个活跃进程** 下的 `v1.1.0`（`Camellia 1.1`）Release 实测数据：

| 测试场景 | 实测 CPU | 物理内存 (`phys_footprint`) | 说明 |
|:---|---:|---:|:---|
| **灵动半岛收起态静置 (`11b`)** | **`0.23%`** | — | 零高频轮询，`ignoresMouseEvents = true` 全透传 |
| **概览页开窗静置 (`1`)** | **`1.39%`** | **`57.0 MB`** | 含实时硬件采样、网速与火花线更新 |
| **概览页 100Hz+ 鼠标扫行 (`2a`)** | **`4.67%`** | **`53.8–58.9 MB`** | `NSTrackingArea` + `CALayer` GPU 悬停，107 Hz / 68 次切换 |
| **顶部 Liquid Glass 导航栏扫动 (`2c`)** | **`3.14%`** | **`59.1–59.3 MB`** | 原生 `.glassEffect(.interactive())` + `CASpringAnimation`（109 Hz） |
| **「概览 ↔ 进程」高频往返切页 12× (`3b`)** | **`25.01%`** | **`69.0–74.1 MB`** | 2-Tab LRU `NSHostingView` 缓存上限验证通过 |
| **关窗满 12 秒自然内存回收 (`8`)** | **`1.48%`** | **`70.6 → 58.4 MB`** | 自动清空 757 进程树根节点、卸载弹窗内容（复用 NSPopover 外壳）并执行内存压力释放 |
| **灵动半岛几何对称与全场景门禁 (`10d` / `all`)** | — | — | `pixelSymmetry=true`，全部 27 项实机场景（含 3D 音频、下载、顶栏与对齐观察）零失败通过 |

## 权限与设计边界

### 按需权限矩阵

| 能力 | 默认状态 | 所需权限 | 隐私与资源约束 |
|:---|:---|:---|:---|
| 系统监控、USB/显示器、蓝牙键鼠、电量节点、音量与亮度 HUD、隐私提示、文件暂存托盘、网络/热点、计时器、全局快捷键 | 免权限直接可用 | 无 | 本地事件与按需采样，启用隐私指示器后在亮屏时按需检测录屏（空闲无候选约 5 秒，有活动或候选约 2.5 秒，唤醒时触发快速检查） |
| 已信任的 iPhone 和 iPad | 默认关闭，在「设置 → 监控 → 概览卡片」开启 | 设备已通过 USB 连接并信任这台 Mac | 仅在查看概览时刷新型号、系统版本、电池和储存空间信息。关闭功能会清空设备缓存 |
| Apple Music / Spotify 播放卡片 | 默认开启 | 获取封面、进度与播放控制可触发自动化授权 | 监听播放器通知 |
| QQ 音乐 / 网易云音乐播放卡片 | 随音乐卡片启用 | 辅助功能 | 从运行中的客户端窗口读取歌曲和歌手，通过该客户端菜单控制播放；请保留可读取的播放器窗口 |
| 在线专辑封面 | 默认关闭 | 无需额外系统权限 | QQ 音乐和网易云音乐换歌时，按歌名和歌手从当前平台匹配专辑封面 |
| 音乐卡片与收起态歌词 | 默认关闭 | 无需额外系统权限 | 支持展开态多行与收起态下巴单行逐字歌词（`⌥⌘L` 开关）。QQ 音乐优先复用客户端当前行并记忆繁/简体字形（最小化不回退简体），逐字歌词先读本地 QRC 缓存再查曲库；其他来源涵盖平台曲库、LRCLIB 与 [AMLL 逐词歌词库](https://github.com/amll-dev/amll-ttml-db)，结果仅在内存中缓存 |
| 天气提醒与突变预警 | 可选关闭 | 手动选城无需定位；自动模式按需单次城市级定位 | 自动定位坐标先量化到 `~0.05°` 城市级网格，再用于反向地理编码与 Open-Meteo HTTPS 请求；支持早/中/晚三段或每小时频率及未来 1–2 小时突变加推（3 小时防刷屏冷却），`23:00–06:00` 及息屏/锁屏/离桌超 2 分钟保持静默 |
| 灵动半岛 7 日日程与倒计时 | 可选开启 | 日历（EventKit） | 仅在系统事件变更或临界唤醒点读取 |
| 仿 Bartender 扩展顶栏 | 可选关闭 | 屏幕录制 + 辅助功能 | 仅在用户主动唤出扩展栏时按需截取被收纳顶栏图标 |
| 原生剪贴板历史 | 可选开启 | 复制记录免权限；自动粘贴与光标定位需辅助功能 | 纯本地 SQLite 存储，自动跳过密码管理器与隐蔽剪贴板标记 |
| 原生截图、录屏、OCR 与取色 | 按需触发 | 屏幕录制（窗口与区域采集）；滚动截屏需辅助功能 | Vision OCR 完全离线本地识别，无云端上传 |
| 键盘与触控板清洁模式 | 按需触发 | 辅助功能（事件拦截锁） | 仅在清洁护盾开启期间临时拦截误触，退出立即释放 |
| 灵动半岛下载监控 (`~/Downloads`) | 可选开启 | 文件夹访问（`~/Downloads`） | 目录事件触发扫描，需要跟踪进度时约每 800 ms 采样，仅限下载目录 |
| 灵动半岛 AirPods 3D 开盖展台 | 可选开启 | 蓝牙（仅启用时监听近场广播） | 纯本地 BLE 广播解析，3D 资源完全内嵌离线渲染 |
| 灵动半岛系统通知接管 | 可选关闭 | 辅助功能（横幅模式）或完全磁盘访问（数据库模式） | 纯本地解析，支持预览隐藏与隐私防窥模式 |
| AppleSMC 电池限充与风扇写入 | 默认关闭 | 按次授权或可选 `saum-smc` 助手 | `launchd` Socket 按需拉起，空闲 0% CPU / 0 KB RAM |

### 已知边界与设计取舍

1. **第三方充电工具冲突保护**：检测到 `AlDente` 运行时电池页会主动提示，避免双端同时争抢 `CH0B` / `CHTE` / `CH0I` 键。
2. **灵动半岛硬件屏幕约束**：灵动半岛仅在存在物理刘海的内置显示屏上激活；合盖或仅外接普通显示器时自动休眠并彻底销毁面板，避免悬浮黑块干扰画面。
3. **音乐卡片**：Apple Music、Spotify 使用播放器通知与 AppleEvents。QQ 音乐与网易云音乐使用 macOS 辅助功能读取客户端公开的播放栏或曲目标题，支持的标签随客户端版本变化。QQ 音乐或网易云音乐播放栏提供当前时间和总时长时，卡片跟随播放进度逐行切换歌词。匹配到逐词时间时，高亮随每个字词的起点和时长推进。QQ 歌词详情页隐藏播放栏时，卡片会跟随客户端高亮行换行。能将相邻两行匹配到同一录音的时间表时，会显示带 ≈ 的估算进度。只有纯文本时可手动滚动查看。关闭播放器窗口或缺少辅助功能权限时，可能无法读取曲目。
4. **非 Root 跨用户进程统计**：受 macOS 沙箱与内核权限限制，当前用户进程采用精确 `ri_phys_footprint` 与 Mach 周期增量，系统 `root` / `_windowserver` 进程自动回退至增量 `/bin/ps`。
5. **图形框架常驻内存下限**：首次打开弹窗加载 macOS 26 SwiftUI、Liquid Glass 与 `AGXMetal` 管线后，系统图形栈自身会保留一定进程级着色器与字体缓存。

## 目录结构

```text
Saum/
├── Package.swift                 # SwiftPM 包定义（macOS 14+ / Swift 6 严格并发）
├── Assets/                       # Saum 矢量源（AppIcon.svg）与原生多分辨率 AppIcon.icns
├── docs/assets/                  # README 应用图标与实机录制的 25fps 动效展示 GIF（13 组）
├── scripts/
│   ├── build-app.sh              # Release / --benchmark 应用包编译、资源嵌入与签名校验
│   ├── build-dmg.sh              # 压缩 DMG 安装镜像封装、hdiutil 校验与 SHA256SUMS 生成
│   ├── check-code-hygiene.sh     # Swift 6 -warnings-as-errors、模块边界、行数与本地化门禁
│   ├── code-hygiene-baseline.json # 代码卫生棘轮基线配置
│   ├── compare-idle.py           # 空闲能耗日志与历史参考基线对比脚本
│   ├── dmg-layout.py             # HFS+ DMG Finder 布局写入脚本
│   ├── review-motion.py          # UI 动效帧序列校验与辅助审查脚本
│   └── test-smc-helper-trust.py  # SMC 免密助手签名与 IPC 身份信任回归脚本
├── Sources/
│   ├── Saum/                     # 菜单栏主应用、顶栏收纳、灵动半岛与 UIBenchmarkRunner（SwiftPM）
│   ├── SaumCore/                 # 零子进程采样器、SMC/电池/风扇控制器、状态机与双语资源（SwiftPM）
│   ├── SaumSMART/                # C / IOKit SMART 磁盘健康底层模块（SwiftPM）
│   ├── SaumSMC/                  # 纯底层 AppleSMC / IPC 协议与签名身份校验（SwiftPM）
│   ├── SaumMediaRemoteHelper/    # Objective-C / Perl 辅助组件（由 build-app.sh 独立编译并签名打包）
│   └── saum-smc/                 # 按需唤醒的特权 SMC 守护进程与 CLI 状态工具（SwiftPM）
└── Tests/
    └── SaumCoreTests/            # 单元测试、双语与字面量 Key 门禁及硬件冒烟测试（详见 swift test 与顶部测试徽标）
```

## 仓库与许可说明

- 公开镜像与版本发布：[GitHub · XiNian-dada/Saum](https://github.com/XiNian-dada/Saum)（由私有 Forgejo 主仓单向同步并经 Forgejo Actions 交叉编译发布）
- License: All Rights Reserved（未经作者明确书面许可，保留所有权利）。
