# APPLE-DESIGN-AND-PERFORMANCE.md — Saum 项目级 Apple 设计、性能与无打扰测试工程圣经

本文档整合了 Apple 官方 **Human Interface Guidelines (macOS 26 Tahoe · Liquid Glass)**、**WWDC 2018 *Designing Fluid Interfaces***、**WWDC SwiftUI/AppKit 性能与 Instruments**、**Apple *Energy Efficiency Guide for Mac Apps***、**`ScreenCaptureKit` 后台抓帧机制** 以及社区公认的设计工程准则（Emil Kowalski / Rauno Freiberg），并结合 Saum 的原生架构（*The Edge, refined.*）落地为**可执行的审查标准与量化门禁**。补充 [AGENTS.md](AGENTS.md)。

---

## 一、核心设计哲学：克制、物理真实、零打扰

1. **信息层级清晰、信噪比极高**：屏幕顶部边缘每毫米都很昂贵。收起态零打扰，展开态高密度但不拥挤；用空间留白、排版层级与材质分离代替多余边框、装饰色和角标。
2. **原生控件与材质优先**：优先使用 macOS 原生 SwiftUI / AppKit 组件、SF Symbols、San Francisco 字体与系统语义颜色——不仅自动继承 Liquid Glass 渲染管线，还天然获得 VoiceOver、Dynamic Type、键盘导航与无障碍外观适配。
3. **「竞速归于空闲（Race to Idle）」**：有事时用合适的 QoS 快速做完，无事时立刻回到接近 0% CPU、0 唤醒、0 帧重绘的深度休眠状态。
4. **控制与内容严格分层**：Liquid Glass 只属于悬浮在内容之上的导航与控制层；数据列表、表单主体与图像内容使用克制的实体/次级背景，严禁「玻璃叠玻璃」导致发灰浑浊和对比度崩溃。
5. **全局设计一致性（Single Source of Truth，主代理严格把关）**：
   - 全项目（主弹窗、设置、引导、灵动半岛、扩展顶栏、剪贴板、截图/录屏/OCR HUD、清洁模式）必须共用同一套 Token（`DesignTokens.swift`）、同一套共享容器/材质/悬停/按钮原语（`DesignSystem.swift`）、同一套温度/百分比/时长格式化器与同一套无障碍降级分支；
   - **禁止子代理或不同模块各自新造平行样式**（例如这里用一套自定义圆角/浮条/错误色，那里又手搓另一套；或只有某一个弹窗适配 `Reduce Transparency` / 三态横幅）；
   - 并行开发合入前，主代理必须亲自做跨模块一致性审查（圆角、字号阶梯、间距、材质、图标体量、动效曲线、Esc/右键取消契约、反馈语义、双语文案术语），不达标直接退回对齐或统一收口。

---

## 二、macOS 26 Tahoe · Liquid Glass 与视觉规范

### 2.1 Liquid Glass 材质与对比度边界
- **只用于控制层与浮层**：工具栏、标签栏、侧边栏、浮窗控制条、悬浮 HUD、菜单与胶囊按钮使用 `.glassEffect(_:in:)`；相邻可融合/形变的自定义玻璃控件须包入 `GlassEffectContainer(spacing:)`，让系统正确计算光透镜与边缘融合。
- **严禁叠加玻璃**：不要在已有 `.glassEffect` 面板内再给每张数据卡片套玻璃材质，也不要在原生工具栏下硬塞自定义纯色背景破坏系统 scroll-edge 折射。
- **明确几何轮廓**：每个 `.glassEffect` 必须绑定明确形状（`.rect(cornerRadius:)`、`.capsule`、`.circle`），防止边缘折射失真或溢界。
- **用色克制**：Liquid Glass 本身中性透明，会吸收背景环境色；彩色 tint 仅保留给激活态、关键告警与高优先级主操作，禁止给每个按钮涂五颜六色。
- **无障碍外观全链路降级**（必须 100% 同步）：
  - `@Environment(\.accessibilityReduceTransparency)` 开启时，所有自定义玻璃表面、滚动柔化边缘（`usesSoftPopoverEdges`）、提示气泡、悬浮条必须立即切换为**不透明系统背景色**（如 `NSColor.windowBackgroundColor` / 实体填充）+ 清晰分隔描边。
  - `@Environment(\.colorSchemeContrast) == .increased` 开启时，增强文字前景色（`.secondary` → `.primary`）与描边对比度，确保任何桌面壁纸上都不出现 Light Mode「白茫茫一片（whiteout）」或 Dark Mode 融进纯黑。
- **主题/深浅色切换禁动画**：切换浅色/深色外观或系统配色时**不得**触发批量过渡动画，避免全场元素同时渐变闪烁。

### 2.2 同心圆角与光学几何（Concentricity）
- **通用嵌套公式**：`innerRadius = max(0, outerRadius - padding)`，或直接使用 SwiftUI macOS 26 原生 `ConcentricRectangle` / `.rect(corners: .concentric(...))`，避免到处硬编码互不相干的圆角数字。
- **灵动半岛专属几何**：
  - 顶部两侧凹圆角 `earRadius` 会占用真实横向空间——侧壁位于 `x = earRadius` 与 `width - earRadius`；
  - 左右翼对称内缩并结合底部连续圆角 `bottomRadius`，保证图标/文字视觉重心落在物理刘海或卡片中轴，**禁止紧贴弧线或侧壁**。
- **光学对齐与图形基线**：同类外设/语义图标保持统一视觉体量与基线；矢量图标或自定义 `Animatable` 图形的固定 `.frame` 必须置于 `.scaleEffect` **之前**，高光/扫光/进度条严格裁剪在目标形状轮廓内，防止入场首帧「先大后缩」或溢界。
- **分隔线与装饰清理**：使用原生 `Divider()` 与系统填充色，拒绝手搓 `0.7pt` 分隔线、霓虹渐变、无意义发光（glow）与重模糊（blur）。

### 2.3 排版（Typography）与数值稳定性
- **光学字号与语义阶梯**：依赖系统文字样式（`.title` / `.headline` / `.subheadline` / `.body` / `.callout` / `.caption` / `.footnote`）与 `DesignTokens`（如 `NotchType`）；禁止散落任意 `.font(.system(size: ...))`，禁止 `< 10pt` 不可读微字。
- **动态数字强制等宽**：所有百分比、CPU/GPU、内存、温度、功耗 W、风扇转速 RPM、上下行网速、时长、倒计时、计数均须标注 `.monospacedDigit()`，防止刷新时左右跳动。
- **动态文本色与抗截断**：用 `.primary` / `.secondary` / `.tertiary` 替代写死纯白/纯黑覆盖（纯黑刘海背景除外，仍需保证三级对比度）；避免硬写固定窄宽 + 单行矮高度（英文翻译普遍比中文长 20–50%），优先最小高度 + 允许换行或窄宽度堆叠回退。
- **完整双语与地区格式**：零硬编码用户可见文案，中英 `Localizable.strings` / `InfoPlist.strings` 100% 键与占位符序列对齐；温度/百分比/速率/时长走 `Measurement` / `FormatStyle`，主反馈避免暴露 `SIGTERM` 等底层术语。

### 2.4 图标与语义分色
- **原生 SF Symbols 优先**，AppIcon 使用分层矢量（Icon Composer）以适配 macOS 26 浅色/深色/透明/着色外观。
- **告警分级克制**：
  - **严重红**：仅限真正不可忽视的错误、崩溃或危急电量/硬件风险；
  - **警告橙**：温度偏高预警、策略限制（如低电量阻止防休眠）、可恢复警告；
  - **正常绿 / 成功勾**：**仅用于系统已真实确认完成的动作**（如挂载完成、退出成功）；
  - **中性灰 / 信息态**：请求已发出、等待确认的中间态（严禁提前冒绿勾）。

---

## 三、流体动效与微交互工程规范（Apple Fluid Interfaces + Emil Kowalski / Rauno Freiberg）

| 交互场景 | 推荐曲线 / 参数 | 关键纪律 |
| --- | --- | --- |
| 高频按钮点击（`:active`） | `scale(0.96–0.97)`，`150–160ms` `ease-out` | 禁用夸张缩放（如 `0.8`）；提供即时触觉般的轻按回馈 |
| 下拉 / 弹层 / 卡片入场 | `scale(0.93–0.95)` + opacity，`150–250ms` `ease-out` 或临界阻尼弹簧 | **严禁从 `scale(0)` 炸开**；必须从触发源/刘海锚点自然展开，禁止盲目从中心缩放 |
| 灵动半岛 / 标签滑块 / 切态 | 临界阻尼弹簧（damping `~1.0`）或轻弹（damping `~0.8`），`180–300ms` | 「弹簧不一定要弹！」（WWDC 2018）；随时可打断、继承当前速度衔接，无锁死窗口 |
| 高频键盘/右键/命令面板操作 | **0ms（无动画）** | 每天执行几十上百次的快捷动作，加动画只会拖慢感知速度 |
| 工具提示（Tooltip） | 首个延迟出现；相邻切换 **0ms 无动画瞬切** | 避免扫过一排控件时每个提示都在慢吞吞淡入淡出 |
| 常规 UI 过渡上限 | **`<= 300ms`**（最佳 `150–200ms`） | 超过 `300ms` 易显拖沓；避免 `ease-in-out` 用于微交互（起步慢显迟钝） |

- **连续行为优先于固定定时**：拖拽进度条、拖放文件、手势开合必须 1:1 跟随输入并在松手时继承速度与动量（velocity handoff）。
- **防第 0 帧闪黑 / 闪占位符**：切态或收起时，待清空的 payload 必须在**同一个 `withAnimation` 事务**内过渡清理；同一对象更新时保持外框、图标中心与文字基线稳定；不同提示交接时直接衔接，不中途收回重播入场。
- **高优先级打断与撤回清理**：新事件/用户取消/设备拔出/功能关闭时，立刻作废并清理对应待播队列与延迟任务，**同步重置悬停暂停等状态标志**。
- **「减少动态效果」（Reduce Motion）硬约束**：`@Environment(\.accessibilityReduceMotion)` 为 `true` 时，去除弹簧位移、缩放拉伸、旋转与声呐脉冲，改用瞬时切换或极短不透明度淡变，**但保留完全同等的信息、文案与静态图形**。
- **只动 GPU 合成层 + 离屏即停**：动画优先作用于 `transform`、`opacity`、`CALayer` 合成属性；任何装饰/循环动画在窗口不可见、收起或息屏时**必须立即停止**。

---

## 四、Apple 级性能、帧率与能耗红线

### 4.1 渲染帧预算与防卡顿（Hangs）
- **60Hz 帧预算**：`16.67 ms`；**120Hz ProMotion 帧预算**：**`8.33 ms`**。
- **SwiftUI `body` 预算**：以 Xcode SwiftUI Instrument 为准，单个 `body` 计算保持 **`< 500 µs`（0.5 ms）**；严禁在 `var body` 内做 JSON 解码、日期/数字格式化器创建、数组排序、正则匹配、磁盘查询或复杂几何运算。
- **Hang 判定红线**：主线程阻塞 **`> 250 ms`** 即视为用户可感知的 Hang（沙滩球）；严禁在 `@MainActor` 执行文件 I/O、SQLite 全表查询、`NSWorkspace` 图标解码、跨进程同步 AX（须带严格超时）、PNG/GIF/Vision 编码或网络请求。
- **`@Observable` 精细依赖隔离**：避免把高频变化属性（如时间戳、网速、悬停索引）与低频大列表塞进同一读取作用域引发整表重绘；大列表坚持稳定 `id`（禁冗余 `Array(enumerated())`）、惰性行容器与 `.equatable()`。
- **AppKit / SwiftUI 互操作**：避免在 `updateNSView(_:context:)` 中销毁重建重型 AppKit/SceneKit 视图（防 `Long Representable Updates`），仅增量更新变更属性。
- **菜单栏零 SwiftUI Hosting 循环**：常驻状态项坚持纯 AppKit + `CGContext` / `CoreText` 预光栅化缓存，缓存须设硬容量上限与淘汰策略（按渲染签名缓存：含**文本 + 语义色等级 + 图标档位 + 缩放比 + 外观**）。

### 4.2 能源效率、唤醒、App Nap 与 GCD QoS
- **事件驱动替代轮询**：优先使用 `NotificationCenter`、`DistributedNotificationCenter`、CoreAudio/IOKit/DiskArbitration 回调、`NWPathMonitor`、EventKit、`DispatchSource`（文件描述符/`kqueue`）而非定时轮询。
- **定时器合并（Timer Coalescing）**：任何非实时音视频定时器必须设置合理 **`tolerance` / `leeway`**，让系统合并唤醒以最大化 CPU 深睡（C-state）时间；关窗/收起/不可见/息屏/锁屏/屏保时彻底停止，禁止空转 `TimelineView` 或高频 `Task.sleep`。
- **尊重 App Nap**：窗口不可见、关闭或被遮挡时让系统自然节流；非必要严禁持有 `NSProcessInfo` 防休眠断言，若确需关键后台操作必须在结束瞬间释放。
- **严格匹配 GCD QoS**：
  - `.userInteractive`：仅限即时 UI 更新与手势动画；
  - `.userInitiated`：用户主动触发且立刻等待的操作（打开文件、OCR、截图导出）；
  - `.utility`：进度型长任务（缓存扫描、大日志审计、GIF 导出）；
  - `.background`：不可见的维护工作（旧摘要回填、过期临时文件清理）。
- **零高频 `fork`/`exec`**：优先使用 Mach VM / `sysctl` / `proc_pid_rusage` / `NET_RT_IFLIST2` / IOKit；确需外部命令时走 `CommandRunner`（最小环境、严格超时、有界输出、进程组清理与僵尸回收）。
- **统一代次与取消传播**：所有异步采样、位置/地理编码、网络请求、AX 读取、搜索与布局重试均须带 `generation`/token，提交前复核 `Task.isCancelled` 与最新版本，防止旧结果覆盖新状态或误耗重试次数。

### 4.3 内存边界与回收闭环
- **硬字节上限**：图像、缩略图、3D `SCNScene` 模板、歌词、滚动截屏条带+合成画布、GIF 帧、剪贴板常驻摘要全部按**字节总预算**设限（不可仅限条数或高度）。
- **关窗 12 秒自然回收**：卸载弹窗 SwiftUI 内容宿主、清空进程树根节点、释放可再生缓存（`releaseClosedUICaches` + `malloc_zone_pressure_relief`）。回收判定仅在 `footprint > 0` 且有限时有效。
- **无刘海屏/合盖彻底销毁**：关闭灵动半岛 `NSPanel` 与 SceneKit 视图、释放纹理与模板缓存。

### 4.4 量化预算表

| 场景 | 目标预算 | 验证手段 |
| --- | --- | --- |
| 灵动半岛收起空闲 CPU | `< 1.0%`（力争 `<= 0.3%`） | `11b` / `idle_profile` |
| 主弹窗开窗静置 CPU | `<= 2.0%` | `1_open_overview_idle` |
| 后台 60s 空闲（基础/增强） | 主/子 CPU `<= 3%`，峰值内存 `<= 180 MB` | `idle_profile` + `compare-idle.py` |
| 100Hz+ 悬停 / 顶栏玻璃扫动 | 无主线程掉帧（目标 `< 8.33 ms`） | `2a/2b/2c` + Instruments |
| 1,000 进程树搜索/平铺 | 模型推导 p95 `< 20 ms`，区分呈现延迟 | `5d` + Instruments |
| 关窗 12s 自然回收 | `contentReleased == true`、`roots == 0`、`>= 3 MB` 有效下降 | `natural_reclaim` |

---

## 五、Instruments 与命令行诊断工具矩阵

| 诊断目标 | 首选工具 | 关键关注点 |
| --- | --- | --- |
| SwiftUI 视图失效与慢 body | Xcode Instruments · **SwiftUI** | `Long View Body Updates (> 500 µs)`、`Long Representable Updates`、`Update Groups` 依赖链 |
| 主线程 CPU 热点 | **Time Profiler** | 排序、formatter、AX 同步调用、图片解码、字符串拼接 |
| 掉帧与卡顿根因 | **Animation Hitches / Hang Tracer / System Trace** | `> 8.33 ms` 帧缺失、`> 250 ms` Hang、线程锁竞争与优先级反转 |
| 唤醒次数与功耗 | **Power Profiler / Energy Impact**、`powermetrics` | Idle wakeups/s、GPU 占比、磁盘/网络突增 |
| 内存峰值与泄漏 | **Allocations / Leaks / Memory Graph** | `phys_footprint`、`SCNScene`/纹理/`NSImage`/Closure 循环引用、`CFObject` 未释放 |

---

## 六、无打扰 UI 测试与逐帧动效审查架构

### 6.1 现有痛点（影响用户正常使用电脑）
当前基准 runner 中若调用真实 `CGWarpMouseCursorPosition`、全局 `CGEvent.post`、`NSApp.activate`、`makeKeyAndOrderFront`、高窗口层级置顶或全屏截取，会导致光标被抢、键盘输入被打断、桌面窗口被遮挡闪烁。

### 6.2 双层架构：默认无打扰模式 + 按需显式交互模式

#### 层一：默认无打扰模式（`--ui-bench` / `--ui-bench-mode=background`）
目标：**不移动真实鼠标、不抢前台焦点、不遮挡用户当前窗口、不截取全桌面，同时保留 100% 真实动画/Liquid Glass/像素对称性取帧验证。**
1. **窗口隔离与持续合成（避开 Space 冻结）**：
   - 保持 `NSApp.setActivationPolicy(.accessory)`，**严禁** `NSApp.activate`、`makeKeyAndOrderFront`、`orderFrontRegardless`、切 Space。
   - **关键 macOS 特性**：若把窗口挪到非活跃 Space 或最小化，WindowServer 会节流甚至冻结渲染（导致 `ScreenCaptureKit` 抓到空白/定格帧）。因此优先采用：
     - 有副屏或可用虚拟显示层（注：DriverKit 虚拟显示方案为官方公开路径，私有 `CGVirtualDisplay` 需评估系统兼容性与维护风险，不得默认强依赖未公开 API）时，置于该独立逻辑屏；
     - 无虚拟屏时，将测试用 `.nonactivatingPanel` + `ignoresMouseEvents = true` 置于**高于桌面背景但低于用户常规窗口的测试层级**，保证 WindowServer 按全帧率真实合成 Liquid Glass 与 CoreAnimation，同时不遮挡、不拦截用户的鼠标和键盘。
2. **精确单窗口抓帧与逐帧动效校验（`ScreenCaptureKit`）**：
   - **严禁全桌面截屏**（`CGDisplayCreateImage` / 整屏区域过滤器）。
   - 使用 **`SCContentFilter(desktopIndependentWindow: targetSCWindow)`** + `SCStream` / `SCScreenshotManager`（`showsCursor = false`、`captureResolution = .best`、`kCVPixelFormatType_32BGRA`），按精确 `windowID` 独立录帧——即使窗口被用户日常窗口完全盖住，依然能抓到目标窗口的真实合成帧且绝不含用户其他窗口隐私。
   - *前置约束*：测试运行器须打包为完整 `.app` bundle（`dist/SaumBench.app`），否则可能触发 TCC `-3801` 或缺失元数据。
   - 逐帧校验指标：首帧无闪黑/占位符、入场缩放 `>= 0.94`、连续圆角与像素对称性、裁剪无溢界、过渡时长 `150–300ms`、帧间隔 p95/dropped frames、`Reduce Motion` / `Reduce Transparency` / `Increase Contrast` 对比帧。
3. **进程内零抢焦点输入投递**：
   - **严禁**调用 `CGWarpMouseCursorPosition` 或全局 `CGEvent.post(tap: .cghidEventTap)`。
   - 悬停（100Hz+）、点击、拖动、快捷键与 `Escape` 统一走**进程内投递**：直接构造 `NSEvent.mouseEvent(...)` / `keyEvent(...)` 发送给目标 `NSWindow.sendEvent(_:)` 或专用跟踪钩子（触发 `NSTrackingArea` 与 `CALayer` 命中），不触碰用户一像素真实光标与全局焦点。
4. **严格环境隔离**：仅允许 `com.leeinx.saum.benchmark`；不写用户真实 `UserDefaults`、剪贴板、`~/Downloads` 或真实 SMC 助手；结束或异常退出即销毁全部测试窗口与抓帧流。

#### 层二：显式交互验收模式（`--ui-bench-mode=interactive`）
仅在发版前开发者确认允许短时占用桌面时运行，覆盖必须依赖真实 WindowServer 前台/跨 App 的少数用例：真实全局光标进出物理刘海与拥挤推杆、跨 App `⌘V` 自动粘贴、真实系统权限弹窗、VoiceOver 实时朗读、真实多屏热插拔与外设硬件事件。

---

## 七、可访问性与安全/隐私收口清单

- [ ] **Keyboard**：全主路径方向键 + Space/Return + 逐级 `Escape`（清预览/筛选/子模式 → 关窗），焦点环清晰不裁切。
- [ ] **VoiceOver**：所有控件有**稳定** `accessibilityLabel`，动态值与单位放 `accessibilityValue`；装饰图标隐藏；图表提供 `.accessibilityAdjustableAction`。
- [ ] **Dynamic Type / 双语**：无固定窄矮裁切，英文长文案完整可读；中英 `Localizable.strings` / `InfoPlist.strings` 100% 对齐，占位符一致。
- [ ] **破坏性确认与统一退出**：硬件控制生效时修改参数、强退进程、禁自启、重装 helper、放弃录屏须确认可恢复；退出通过 `.terminateLater` 统一协调，不依赖关闭的主弹窗。
- [ ] **隐私最小化**：敏感文本过滤、日志脱敏（禁完整 URL/query/环境变量/令牌进公开日志）、最小权限与准确用途说明、基准/基础模式禁联网禁定位。

---

## 九、唯一量化尺度与门禁参数表（Single Source of Truth · 禁止偏离）

本节参数直接对齐仓库真实源码 [DesignTokens.swift](Sources/Saum/DesignTokens.swift)、[DesignSystem.swift](Sources/Saum/DesignSystem.swift)、[BenchmarkGate.swift](Sources/SaumCore/BenchmarkGate.swift)、[compare-idle.py](scripts/compare-idle.py) 与 [code-hygiene-baseline.json](scripts/code-hygiene-baseline.json)。所有模块及子代理**必须直接引用对应 Token / 常量，禁止另写平行魔术数字**。

### 9.1 圆角尺度（`SaumRadius`，一律 `style: .continuous`）

| Token | 精确值 | 适用范围 |
| --- | ---: | --- |
| `SaumRadius.panel` | `20 pt` | 浮动工具面板（剪贴板、扩展栏） |
| `SaumRadius.card` | `16 pt` | 主弹窗卡片、分组容器 |
| `SaumRadius.subcard` | `12 pt` | 嵌套二级卡片、检查抽屉 |
| `SaumRadius.tile` | `10 pt` | 卡片内小磁贴、内嵌面板 |
| `SaumRadius.row` / `control` | `8 pt` | 列表行高亮、输入框、紧凑控件 |
| `SaumRadius.menuItem` | `7 pt` | 弹层/下拉菜单项 |
| `SaumRadius.insetRow` | `6 pt` | 磁贴内同心行（`10 - 4 = 6`） |
| `SaumRadius.chip` | `5 pt` | 小徽标、状态芯片 |

### 9.2 间距、描边与灵动半岛几何（`SaumSpace` / `SaumStroke` / `NotchLayout` / `SaumSeam`）

| 类别 | Token 与精确值 |
| --- | --- |
| 通用间距 `SaumSpace` | `xxs = 2` · `xs = 4` · `sm = 6` · `md = 8` · `section = 12` · `content = 14` · `list = card - row = 8 pt` |
| 描边宽度 `SaumStroke` | `hairline = 0.5` · `increased = 1` · `regular = 1` · `glyph = 1.5` · `focus = 2` · `ring = 2.5 pt` |
| 半岛内缩 `NotchLayout` | `wingOuterInset = 14` · `cardInset = 14` · `compactCardInset = 12` · `cutoutGap = 8 pt`（须先扣除顶部 `earRadius`） |
| 半岛进度条 `SaumSeam` | `compactHeight = 3.5` · `standardHeight = 4.0` · `hudHeight = 5.5` · `engagedHeight = 6.0 pt`；轨道不透明度 `0.17 / 0.24`、高光头 `0.42`（最宽 `14 pt`） |
| 半岛亮阶 `NotchInk` | `primary = 0.95` · `secondary = 0.80` · `tertiary = 0.56` · `quaternary = 0.26`（纯黑底白字） |
| 半岛暗面 `NotchSurface` | `cardFill = 0.068` · `wellFill = 0.05` · `tileFill = 0.075` · `controlFill = 0.085`；顶光边 `0.14 / 0.15`、底光边 `0.03 / 0.035` |

### 9.3 字号阶梯（禁止半磅字号、禁止 `< 10 pt` 微字、禁止任意 `.system(size:)`）

- **主弹窗 / 设置 / 引导**（SwiftUI 语义样式）：`.largeTitle = 26` · `.title = 22` · `.title2 = 17` · `.title3 = 15` · `.headline = 13 bold` · `.body = 13` · `.callout = 12` · `.subheadline = 11` · `.footnote = 10`。
- **灵动半岛**（`NotchType`，仅限整数档 `10, 11, 12, 13, 15, 17, 20, 22`；中文标题光学字重用 `.medium` 匹配 SF Pro `.semibold`）：
  - `title = 17 semibold` · `title2 = 15 semibold` · `headline = 13 semibold` · `body = 13 regular`
  - `calloutSemibold = 12 semibold` · `calloutMedium = 12 medium` · `callout = 12 regular`
  - `captionSemibold = 11 semibold` · `caption = 11 medium` · `captionRegular = 11 regular` · `micro = 10 semibold`
  - 唯一 `< 10 pt` 例外：`glyphNumeral = 9 semibold rounded .monospacedDigit()`（**严格仅限微型圆环电池图标内数字**）
  - 图标阶梯：`iconCompact = 11` · `iconRegular = 13` · `iconMedium = 15` · `iconLarge = 17` · `iconHero = 20`

### 9.4 语义色阶梯（`SaumPalette`）

- `critical = Color.red`（仅严重错误/危急风险） · `warning = Color.orange`（预警/策略限制） · `normal = Color.green`（正常/真实确认完成） · `neutral = Color.secondary` · `info = Color.blue`
- 隐私指示器（与 macOS 系统一致）：`cameraInUse = .green` · `microphoneInUse = .orange` · `screenRecordingInUse = .red`
- 键盘焦点色：`keyboardFocus` = `keyboardFocusIndicatorColor` 与 `labelColor` 按 `0.35` 动态混合，确保胶囊高亮重叠时仍清晰。

### 9.5 统一动效参数（`SaumMotion` · `SaumMotion.Notch` · `SaumChoreography`）

| Token | 精确参数 | 用途 |
| --- | --- | --- |
| `SaumMotion.snappy` | `spring(0.26s, bounce: 0.14)` | 展开项、胶囊、预设 |
| `SaumMotion.smooth` | `spring(0.28s, bounce: 0.14)` | 布局扩展、卡片切换 |
| `SaumMotion.panel` | `spring(0.28s, bounce: 0.08)` | 主界面 ↔ 设置 ↔ 报告 |
| `SaumMotion.metric` | `spring(0.30s, bounce: 0.0)` | CPU/RAM/电池连续仪表（临界阻尼） |
| `SaumMotion.numericRoll` | `snappy(0.28s, extraBounce: 0.04)` | 数字滚动 |
| `SaumMotion.gentle` | `spring(0.24s, bounce: 0.06)` | 柔和微过渡 |
| `SaumMotion.disclosure / swiftEase` | `easeOut(0.20s)` | 折叠、标准淡变 |
| `SaumMotion.quickFade` | `easeOut(0.16s)` | 快速淡入淡出 |
| `SaumMotion.calmEase` | `easeInOut(0.24s)` | 温和对称切换 |
| `SaumMotion.hoverDuration` | 进入 `0.15s` / 离开 `0.18s`（`easeOut`） | AppKit `CALayer` 悬停 |
| `SaumMotion.reducedFade` | `easeOut(0.15s)` | **所有 Reduce Motion 统一替代动画** |
| `Notch.hoverPeek / expand / collapse` | `0.26/0.12` · `0.30/0.14` · `0.24/0.0` | 半岛窥视/展开/收起（收起零反弹） |
| `Notch.hud / morph / content` | `0.28/0.12` · `0.28/0.12` · `0.26/0.10` | HUD、切态、内容显现 |
| `Notch.micro / press / exit / emphasis` | `0.19/0.12` · `0.18/0.14` · `easeOut(0.105)` · `0.24/0.16` | 微交互/按压/离场/强调 |
| `Notch.cornerLag` | `spring(0.28s, bounce: 0.06).delay(0.018)` | 底角滞后展开（总时长 `<= 0.30s`） |
| `Notch.lyricRail` | `spring(0.30s, bounce: 0.0)` | 歌词轨道垂直滑切 |
| `Notch.pendingOrbit` / `interludeDotPulse` | `linear(0.85s)` / `easeInOut(0.72s)` | **仅限**挂载中/播放间奏活跃态，停即消 |
| `SaumChoreography` 错峰 | `wing = +35ms` · `trailingWing = +50ms` · `content = +50/55ms` · `footer = +65ms` | 轮廓 `t=0` 先动，内容随后展开 |

### 9.6 基准测试硬预算（`BenchmarkGate.swift` & `compare-idle.py`）

| 档位 (`tier`) | `maxWallSeconds` | `maxCPUPercent` | `maxChildCPUPercent` | `maxFootprintMB` |
| --- | ---: | ---: | ---: | ---: |
| `profile` (`idle_profile_*`) | `66 s` | `3%` | `3%` | `180 MB` |
| `collapsed` (`collapsed_idle`) | `20 s` | `6%` | `10%` | `240 MB` |
| `idle` (`idle` / `overview_steady`) | `20 s` | `12%` | `25%` | `200 MB` |
| `reclaim` (`natural_reclaim`) | `30 s` | `100%` | `25%` | `512 MB`（且 `>= 3 MB` 下降） |
| `interactive` (`hover`/`shelf`/`menubar`) | `40 s` | `250%` | `80%` | `640 MB` |
| `stress`（其余压测） | `60 s` | `350%` | `80%` | `768 MB` |

- `SAUM_BENCH_BUDGET_MULTIPLIER` 硬上限为 `4.0`（有限正数），CI/Release 强制清除禁用/倍率环境变量。
- `compare-idle.py` 跨版本容差（取百分比与噪声余量较大者）：`cpuPercent` & `childCPUPercent` **`+35%` 或 `+0.5 pp`**、`footprintMB` **`+20%` 或 `+12.0 MB`**、`wakeupsPerSecond` **`+35%` 或 `+1.0/s`**。

### 9.7 代码卫生与设计棘轮上限（`code-hygiene-baseline.json`，只许收紧不许放宽）

- **单文件硬上限**：**`<= 750 行`**（`file_line_ratchet = {}`）；**单行硬上限**：**`<= 200 列`**（`long_lines = {}`）；分号合并行 `= 0`。
- **设计违规清零项（全项目允许上限均为 `0`）**：`font_size_literal` · `font_size_fractional` · `font_size_below_10` · `font_weight_forbidden` · `rounded_rect_not_continuous` · `padding_fractional` · `inline_easing` · `blur_effect` · `glow_shadow` · `minimum_scale_factor`。
- **当前仅存历史棘轮（禁止新增，后续只减不增）**：
  - `unchecked_sendable`：`AirPodsProximityMonitor.swift: 1`、`CommandRunner.swift: 1`、`ProcessExitWatcher.swift: 1`、`BoundedFetchAndWeatherTests.swift: 1`（总计 4）；
  - `nonisolated_unsafe`：`PowerFlowView.swift: 1`（总计 1）；
  - `inline_spring`：`NotchIslandController+Peripherals.swift: 1`、`NotchAirPodsShowcaseView.swift: 3`（总计 4）。

---

## 十、PR / 发版前必过终审表

- [ ] **性能**：空闲 CPU 达标、`body < 500µs`、无 `> 250ms` 主线程 Hang、零空转定时器、休眠/暗唤醒复核 `CGDisplayIsAsleep`、12s 自然回收 `reclaimVerified == true`（样本 `> 0` 且有限）。
- [ ] **UI 与动效**：Liquid Glass 仅在控制层、无玻璃叠玻璃、同心圆角、减弱透明度/高对比全链路一致、缩放 `>= 0.94`、`150–300ms` `ease-out`/临界阻尼弹簧、可打断不闪黑、Reduce Motion 语义完整、`.monospacedDigit()` 全覆盖。
- [ ] **无打扰测试**：默认 `--ui-bench` 零移动真实鼠标、零抢焦点、零遮挡、零全桌面截图，按 `windowID` 真实取帧校验动画。
- [ ] **代码卫生门禁**：`./scripts/check-code-hygiene.sh`（Swift 6 `-warnings-as-errors`、Python AST、750 行/200 列棘轮、模块边界）、`swift test`、`./scripts/build-app.sh` + `codesign --verify --deep --strict`。
