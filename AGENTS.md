# AGENTS.md — SysPulse 项目级工程与设计规范

本文件定义了 SysPulse（原生 macOS 系统脉搏监控、顶栏收纳与灵动半岛工具）的长期架构准则、Apple Design 视觉标准、性能/内存红线及本地交付流程。

---

## 1. 设计哲学：极致简洁、原生 Apple Design

- **克制、留白、高信噪比**：
  - 严格遵循 Apple Human Interface Guidelines（HIG）与 macOS 26 Liquid Glass 设计语言。
  - 拒绝过度装饰、花哨霓虹色、无意义角标堆砌与 Emoji 垃圾；所有图标优先使用原生 SF Symbols，数值统一使用 `.monospacedDigit()` 防止跳动。
  - 灵动半岛（Notch Island）与悬浮面板坚持**信息极简、纯黑无缝贴合硬件刘海、收起零打扰、展开高密度而不杂乱**。
- **高品位动效工程（借鉴 Apple HIG 与 Emil Kowalski Design Engineering 准则）**：
  - **克制且迅速**：常规 UI 过渡控制在 `150ms–300ms`，禁止慢吞吞或线性动画；高频操作保持零拖沓。
  - **锚点感知与物理连续性**：弹层与灵动半岛必须从触发源/物理刘海顶部锚点自然延展，禁止 `scale(0)` 突兀炸开（入场缩放起点不低于 `0.94`）；展开与收起动画必须随时可打断、自然衔接速度，不阻塞交互。
  - **只动合成层属性**：动效优先作用于位置、缩放、不透明度与连续圆角，静止收起态 0 帧唤醒。
- **清晰层级与真实反馈**：
  - 告警与状态必须分层分色（严重红 / 警告橙 / 正常绿 / 中性灰），绝不把普通警告混报为严重问题。
  - 每条告警或异常都应配套清晰的一句话说明与可执行处理路径（定位、修复、暂缓、信任/忽略与随时恢复）。
- **完整双语一致**：
  - 所有用户可见文本必须走 `L10n` 本地化键，严禁硬编码界面文案；`Sources/SysPulseCore/Resources/zh-Hans.lproj/Localizable.strings` 与 `en.lproj/Localizable.strings` 必须保持 100% Key 一一对齐（由 `LocalizationTests` 强制门禁校验）。

---

## 2. 性能与低占用红线（核心竞争力）

- **空闲极低 CPU、零无效重绘**：
  - 菜单栏状态项坚持纯 AppKit + `CGContext` / `CoreText` 预光栅化缓存（`MenuBarRenderer`），禁止在菜单栏内嵌套高开销 SwiftUI Hosting 循环。
  - 弹窗关闭时停止一切 UI 专属高频发布（如历史折线、时间戳），空闲超过阈值释放非必要窗口与缓存（`releaseClosedUICaches` + `malloc_zone_pressure_relief`）。
  - 灵动半岛收起空闲态不得运行高频定时器或空转动画；仅在事件触发（专注模式变化、日程临近、用户悬停/点击）时按需刷新。
- **GPU 优先动画、零 ViewGraph 抖动**：
  - Hover 高亮、标签滑动胶囊、弹窗入场等交互优先使用 CoreAnimation `CALayer` / `NSTrackingArea`（见 `DesignSystem.swift`），避免用 `@State` 悬停触发大范围 SwiftUI `body` 重建。
- **原生零 fork 采样优先**：
  - 遥测与系统状态优先使用 Darwin / Mach / IOKit / EventKit / DistributedNotification 等原生 API，避免高频 `fork`/`exec` 子进程；必须调用外部命令时走带严格超时与输出上限的 `CommandRunner`。
- **目标模块边界严格隔离**：
  - `SysPulseSMC` 保持纯底层 SMC/协议代码，严禁引入 `AppKit` / `SwiftUI` / `ServiceManagement` 等 GUI 依赖。
  - 可测试的纯算法、解析器、策略与状态机优先沉淀到 `SysPulseCore`，并配套 `SysPulseCoreTests` 单元测试。

---

## 3. 权限最小化与决定权归用户

- **所有可选增强功能均由用户自主开关**（如仿 Bartender 扩展顶栏、防 Atoll 隐藏推杆、灵动半岛、系统通知、SMC 免密助手、电池限充、风扇曲线等）。
- **权限按需申请、绝不静默强求**：
  - 涉及屏幕录制、辅助功能、日历（EventKit）或完全磁盘访问等系统权限时，默认保持零权限可用；仅在用户主动启用对应能力或点击授权按钮时触发权限引导。
  - 缺少权限时必须优雅降级并给出清晰的引导，绝不白屏、崩溃或死路。
- **破坏性操作必须二次确认**：终止进程、禁用自启项、修改 SMC 硬件状态等操作保持安全确认与可恢复设计。

---

## 4. 代码质量、全覆盖 UI 测试与本地打包替换流程

- **并发与编译纪律**：项目使用 Swift 6 工具链，严格保持 Sendable / Actor 隔离干净，零编译错误与明显告警。
- **每次更新必须完成全套测试与 UI 性能回归（强制门禁）**：
  1. **单元测试**：`swift test` 全部通过（含核心纯算法、边界回归与中英双语 Key 对齐测试）。
  2. **全覆盖实机 UI 性能与内存回收测试**：每次改动 UI、菜单栏、动效、状态流或新增界面模块后，必须运行真实打包后的 `SysPulse --ui-bench`（以及 `--ui-bench=natural_reclaim`），核验以下全部指标无回归：
     - 概览空闲与高频 Cursor Hover / CALayer / Liquid Glass 扫动 CPU 占比；
     - 全部 6 个标签页切换与 2-Tab LRU 内存上限；
     - 进程树 950+ 进程展开/搜索/平铺切换延迟；
     - 弹窗连续开合与自然 12 秒内存回收（`reclaimVerified == true`）；
     - 告警面板与设置页渲染、顶栏折叠让位/推杆/仿 Bartender 扩展栏、灵动半岛展开/收起/HUD 动效及关闭销毁释放（零泄漏、不污染用户真实 `UserDefaults`）；
     - 新增或修改任何视觉界面时，同步产出真实界面截图进行视觉验收，及时修复排版/裁切/对齐或性能隐患。
  3. **发布打包校验**：`./scripts/build-app.sh` 通过 Release 编译、资源嵌入与 `codesign --verify --deep --strict`。
- **本地运行实例替换约定**：
  - 本机日常直接运行 `dist/SysPulse.app`。每次完成代码更新并通过全部单元测试 + UI 测试后，应优雅退出当前正在运行的 `dist/SysPulse.app` 进程，运行 `./scripts/build-app.sh` 重新打包签名，并重新启动 `open dist/SysPulse.app` 验证新进程正常拉起。
- **Git 卫生**：按主题拆分小步提交，提交前核对 `git status` / `git diff --staged`，不提交 `dist/`、`.build/` 或临时调试文件（截图/日志等测试临时产物测完精确清理）；未经明确要求不擅自推送远端。
