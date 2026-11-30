# Saum 全量代码审计

- 日期：2026 年 11 月 30 日（UTC+08:00）
- 范围：全量（`full`），中文 Markdown；主审及三路独立只读专项复核。
- 基线：`main` / `03d7029448139cca4f5a9620531b3f35f276b269`（`v0.7.1`）及审计开始时的本地工作树。`本地差异` 表示问题只存在于未提交改动，而不是已发布版本。下文行号为基线行号。
- 隔离：审计不修改应用源码。已有未提交文件与原报告独立保留。本报告中的风险和分数描述修复前状态；复测与提交状态在末节另列。

## 1. 执行摘要（Executive Summary）

最先处理两条硬件控制边界：有模式键的风扇读失败时不能假定为自动；卸载特权助手前必须确认自动风扇与充电状态已经恢复。发布应基于同一标签、提交与 app 版本，只有确认证书、公证和两个架构的发布资产均满足要求后才对外可见。性能先保留现有 AppKit 渲染、事件驱动与按需采样设计；未知耳机型号和冷解码重点出现在本地待提交的半岛实现，需与 `main` 上的修复隔离。

### 评分（Score Dashboard）

10 分最高；总分为七项算术平均后取一位小数，不根据问题数量机械扣分。性能分不代表通过实时性能预算。

```text
安全     ███████░░░  7.0 A  有独立 SMC 与签名信任边界，但公开签名、公证门禁缺失。
稳定性   ██████░░░░  6.0 B  采样有降级，但硬件失败语义和卸载状态转换存在缺口。
性能     ███████░░░  7.0 A  AppKit 缓存和按需采样路径明确，冷图像、实机占用尚未量化。
测试     ██████░░░░  6.0 B  206 项基线单测通过；UI、硬件与原生双架构执行证据不全。
可维护性 ██████░░░░  6.0 B  纯策略有模块边界，AppState 仍同时维护采样、策略与操作。
设计     ███████░░░  6.5 B  底层目标职责明确，未知状态被折叠为正常值违反失效显式原则。
发布     ████░░░░░░  4.0 C  双架构可打包，但未绑定 tag 与版本，已公开资产可被覆盖。
综合     ██████░░░░  6.1 B
```

### 问题统计（Finding Statistics）

| Severity | Count | Confirmed | Suspected |
|---|---:|---:|---:|
| Critical | 0 | 0 | 0 |
| High | 4 | 4 | 0 |
| Medium | 5 | 4 | 1 |
| Low | 1 | 1 | 0 |
| Info | 0 | 0 | 0 |
| **Total** | **10** | **9** | **1** |

## 2. 项目地图（Project Map）

- **入口**：`SaumApp.swift` 初始化 `AppState`、AppKit 状态项、弹窗、收纳栏、半岛与按需 monitor。独立 Bench 身份禁止日用包以 `--ui-bench` 启动。
- **模块**：`Saum` 承载界面与状态；`SaumCore` 承载采样、解析、政策、偏好、本地化、系统操作；`SaumSMC` 承载 SMC 协议、IOKit 与签名校验；`saum-smc` 是受限指令集的特权助手。`Package.swift` 无外部 SwiftPM 包。
- **数据流**：Darwin / Mach / IOKit 等采样 → `HardwareProbePlanner` 选择探针 → `AppState` 发布差分或生成视图数据 → `MenuBarRenderer` / SwiftUI。外设状态走异步通知与有限回退；写硬件由 `SystemActions` → 可信助手 → SMC，非 UI 绘制链路。
- **持久化与隐私**：偏好以 `UserDefaults` JSON 保存；可选通知、日历、媒体与天气会触及本地个人数据或外部服务。默认关闭的增强功能与显式权限请求是关键边界。未检查用户真实通知、日历、位置、凭据内容。
- **发布链路**：Forgejo Actions 从 API 下载源码归档，执行 Swift 单测、生成两套薄架构 DMG，发布 CI 产物与 GitHub Release。GitHub Release 与 Forgejo 源码同步为不同操作。

### 覆盖矩阵（Coverage Matrix）

| 维度 | 覆盖置信度 | 已读证据 | 未验证或排除 |
|---|---|---|---|
| 架构 | 高 | Package targets、AppDelegate、AppState、SMC 调用方向 | 未做长期模块演化评估 |
| 安全 | 中 | 助手签名、协议、安装脚本、动作与发布入口；隔离签名测试 | 不向日用系统写 SMC、不检查私钥或 Secret 值 |
| 稳定性 | 高 | 采样错误、硬件策略、退出与卸载、状态项生命周期 | 未模拟系统崩溃、注销、睡眠恢复 |
| 性能 | 中 | 菜单栏缓存、按需采样、窗口回收、图像裁切 | 基线尚无完整 UI 基准或 Instruments 轨迹 |
| 测试 | 高 | `swift test`、测试分组、CI、Bench 入口 | 未统计行覆盖率 |
| 可维护性 | 中 | AppState、半岛控制器、状态镜像、脚本职责 | 无全量复杂度工具 |
| 设计 | 中 | fail-fast、权限最小化、SRP、状态真值来源 | 未做完整 HIG 视觉验收 |
| 发布 | 高 | CI、tag、两种架构、签名、资产更新 | 不触发公开发布；证书、公证凭据未核验 |
| 文档 | 中 | README、AGENTS 和脚本的安装、Bench、签名约定 | 未按所有受支持 OS 走安装教程 |
| 配置 | 中 | Preferences、Info.plist、entitlements、Actions 变量 | 未查看线上 Secret 内容 |
| 可观测性 | 中 | OSLog、采样消息、基准 JSON、CI 日志 | 未配置系统诊断采集 |
| 数据完整性 | 中 | 偏好写入、SMC 批写与回滚、发布资产 | 无长期故障注入或偏好迁移实机演练 |
| 隐私 | 中 | 可选监控、定位流程、能力开关 | 不读取用户历史；未采集真实网络流量 |
| 无障碍 | 中 | AppKit 辅助操作、窗口交互、本地化、减少动态效果 | 未走 VoiceOver、全键盘和多屏人工验收 |
| 供应链 | 中 | 清单、构建脚本、Action 固定 SHA、签名边界 | 没有 SBOM 或更新通路独立证明 |
| 资源成本 | 中 | 缓存、采样计划、网络节流、命令超时 | 无全天电耗或后台唤醒测量 |
| AI 安全 | 不适用 | 清单、入口和外部接口未发现模型执行、不可信提示词或工具调用面 | 非仓库内开发辅助工具不计入产品 |
| 回退 | 高 | SMC 默认值、耳机识别、断网/权限路径 | 硬件异常由代码推导而非现场故障注入 |
| 测试真实性 | 高 | 206 项 XCTest、真实签名沙盒夹具、双架构 Mach-O | 交叉构建不算原生运行；Bench 注入不算真实外设 |
| 类型安全 | 中 | Swift 6 编译、SMC C 桥接、命令输入模型 | 无并发/内存 sanitizer 全量运行 |
| 前端状态 | 中 | AppState、半岛 payload、菜单栏 observation、页面缓存 | 未手工覆盖所有点击与取消顺序 |
| 后端 API | 中 | 无常驻远程后端；检查本地 SMC IPC 及对外 HTTP 调用边界 | 未测试外部服务行为 |
| 依赖体积 | 高 | SwiftPM manifest、平台框架与打包方式 | 未做 dylib 级体积归因 |
| 代码一致性 | 中 | SMC 错误语义、中英文键、UI/脚本命名 | 未启用 SwiftLint，不能声称全仓风格通过 |
| 注释覆盖 | 中 | 协议、硬件、菜单栏、基准和发布约定 | 无注释覆盖率工具，不将注释数量视为质量 |

## 3. 主要风险（Top Risks）

| 优先 | 编号 | 等级 | 关口 |
|---|---|---|---|
| 1 | AUD-01、AUD-02 | High | 未知风扇模式和硬件覆盖不能被当作已恢复 |
| 2 | AUD-05、AUD-06、AUD-07 | High / Medium | 归档、标签、签名、完整资产及可见性的发布原子边界 |
| 3 | AUD-03、AUD-04 | Medium | 曲线的故障降级和菜单栏订阅续订 |
| 4 | AUD-08 | Medium | 原生架构与 UI 基准证据不能用编译代替 |
| 5 | AUD-09、AUD-10 | Low / Medium | 本地半岛功能的身份准确性和冷路径尾延迟 |

## 4. 详细问题（Detailed Findings）

### Finding: AUD-01 风扇模式读失败被视为自动
- Severity: High
- Confidence: High
- Category: 安全 / 回退 / 数据完整性
- Status: Confirmed（静态）
- Affected area: `Sources/SaumSMC/SMCClient.swift:592–609`；`Sources/Saum/AppState.swift:1262,1532–1541`。
- Evidence: `readFans` 对已知 `Md` 键执行 `try? … ?? 0`，`0` 表示自动。`applySampledFans` 使用这批模式更新 `hasManualFans`。
- Problem: 未知读数被赋予确定的安全语义；读取目标转速的显示降级与模式读数不应使用同一策略。
- Why it matters: `requestQuit` 依据 `hasManualFans` 决定是否弹出恢复保护。
- Realistic failure scenario: 用户已手动接管风扇，下一次读取模式失败并返回默认 `0`；后续退出不再提示恢复。
- Minimal fix: 区分明确不存在的模式键和已有键读失败；意外值或读取失败使采样不发布，保持最近已知保护。
- Better long-term fix: 为硬件模式单独建模“新鲜、未知、过期”，状态与保护分开发布。
- Regression test suggestion: 自动/手动/缺失/非法字节和抛错矩阵；验证失败快照不覆盖确认状态。
- Estimated effort: S（半天内，不含实物故障注入）。

### Finding: AUD-02 卸载助手前不确认硬件恢复
- Severity: High
- Confidence: High
- Category: 稳定性 / 硬件写入
- Status: Confirmed（静态）
- Affected area: `Sources/Saum/AppState.swift:1069–1089`；`Sources/SaumCore/SMCHelperInstallation.swift:204–208`。
- Evidence: 卸载先停止服务并删除执行文件，之后才关掉限充与风扇曲线开关。
- Problem: 助手生命周期未与正在执行的硬件写入、恢复结果形成同一事务。
- Why it matters: 用户可能以为卸载已恢复自动，但失去原有恢复通道。
- Realistic failure scenario: 正在手动控扇或禁充/放电时点击卸载，状态留在硬件，偏好却显示已关闭。
- Minimal fix: 屏蔽并发写入，使用新鲜状态决定恢复，恢复后独立回读，失败则不卸载；持久偏好只按确认状态改变。
- Better long-term fix: 提升助手生命周期为有审计日志的状态机；异常退出或断电恢复策略需在双架构实物验证后再启用。
- Regression test suggestion: 自动/手动/未知/无电池，以及恢复成功、写失败、回读不符各路径；不写日用机硬件。
- Estimated effort: M（1 天，实物验收另计）。

### Finding: AUD-03 自动曲线遇到缺失温度一直持有手动状态
- Severity: Medium
- Confidence: High
- Category: 稳定性 / 可观测性
- Status: Confirmed（静态）
- Affected area: `Sources/Saum/AppState.swift:316,1638–1682`。
- Evidence: 评估先要求非空温度；读温度失败会跳过评估，而接管提示依赖手动状态与上次设定值。
- Problem: 在没有新鲜温度时既没有明确降级提示，也没有主动退出自动曲线的控制。
- Why it matters: 用户误以为仍按温度自动调节，实际可能保持上一次转速。
- Realistic failure scenario: 曲线接管后温度传感器连续不可读；较低的设定值不会再随负载更新。
- Minimal fix: 仅对应用已经接管的风扇请求恢复自动；失败保持安全提示并限频重试；别夺取用户手动设定。
- Better long-term fix: 独立的新鲜度与控制归属状态，记录恢复失败原因，不另启轮询。
- Regression test suggestion: 未接管不写；接管后无温度只触发安全恢复；恢复失败不清除保护。
- Estimated effort: S–M（半天至一天）。

### Finding: AUD-04 状态项重建窗口可能丢失一次性订阅
- Severity: Medium
- Confidence: High
- Category: 稳定性 / 前端状态
- Status: Confirmed（静态，未在系统窗口复现）
- Affected area: `Sources/Saum/SaumApp.swift:603–628,1075–1094`。
- Evidence: `withObservationTracking` 触发一次后重装；`renderStatusBar` 在没有 `statusItem?.button` 时不读取任何 observable 值，重装的跟踪集为空。重建当前只直接刷新图片。
- Problem: 同一主线程上的布局任务与变化通知可交错，成功刷新一次图片不等于恢复订阅。
- Why it matters: 菜单栏可能显示过期读数或告警直至重启。
- Realistic failure scenario: 重建状态项等待布局期间发生采样，回调在旧项移除、新项未创建时重新跟踪。
- Minimal fix: 重建后恢复唯一观察链，拒绝已失效回调，保持 AppKit 缓存和事件驱动，无新增定时器。
- Better long-term fix: 将窗口与订阅生命周期测试独立于 `NSStatusItem` 的系统排列。
- Regression test suggestion: 移除期间改变读数，重建后连续改变两次，确认图片均更新且只续订一次。
- Estimated effort: S（含针对性 Bench 场景）。

### Finding: AUD-05 发布 tag、源码提交和 app 版本未强绑定
- Severity: High
- Confidence: High
- Category: 发布 / 供应链
- Status: Confirmed（静态）
- Affected area: `.forgejo/workflows/release.yml:23–63,95–102`。
- Evidence: 归档取事件 SHA；手动触发可以分别选 workflow ref 与输入 tag。Info.plist 与 tag 不同只告警。
- Problem: 同一个发布名下可能封装其他提交或版本。
- Why it matters: 校验和只能证明文件未变化，不能证明它是标称版本。
- Realistic failure scenario: 在 `main` 手动输入旧 tag，生成当前源码的包并覆盖旧版标记。
- Minimal fix: 先严格校验 tag 格式、Forgejo tag 指向 SHA 和 app 版本；解析、下载、产物和发布共用唯一 SHA。
- Better long-term fix: 单一版本源与签名的构建元数据。
- Regression test suggestion: 匹配、缺失、tag/版本不符、tag/SHA 不符、注入字符各路径；失败不能构建或发布。
- Estimated effort: S–M（半天至一天）。

### Finding: AUD-06 逐个覆盖公开 Release 附件
- Severity: High
- Confidence: High
- Category: 发布 / 数据完整性
- Status: Confirmed（静态）
- Affected area: `.forgejo/workflows/release.yml:206–262`。
- Evidence: 先创建或更新可见 Release，再针对同名附件逐次 DELETE、上传 DMG 与 SHA256SUMS。
- Problem: 跨请求操作没有公开可见性的提交点。
- Why it matters: 中途失败可能公开新旧组合、缺失文件或不匹配的摘要。
- Realistic failure scenario: Intel 包上传后 ARM 上传失败，用户同步到的摘要仍属于原发布。
- Minimal fix: 草稿构建并校验三个资产名、大小和摘要，最后一次 PATCH 发布；已公开版本不做原地替换。
- Better long-term fix: 发布流水线序列化，重试只操作定向草稿，记录对应源码 SHA。
- Regression test suggestion: 模拟第二个上传失败、坏摘要与并发/重复发布；公开记录不被删除或部分更新。
- Estimated effort: M（0.5–1 天）。

### Finding: AUD-07 公共下载未强制 Developer ID、公证和 Gatekeeper 验收
- Severity: Medium
- Confidence: High（静态缺门禁；真实拦截未实测）
- Category: 发布 / 安全
- Status: Confirmed（仓内门禁缺失，不代表线上证书配置结论）
- Affected area: `scripts/build-app.sh:147–170`；`.forgejo/workflows/release.yml:81–120`。
- Evidence: 日常打包自动选择本地签名或 ad-hoc；公开 workflow 没有专用发布签名和 notarize、staple、Gatekeeper 步骤。`codesign --verify` 只证明签名结构校验通过。
- Problem: 本机开发包可被误当作公共下载包。
- Why it matters: 无法交付可验证的发行者身份和 Apple 公证证明。
- Realistic failure scenario: 干净 Runner 使用 ad-hoc 构建后发布，用户下载后安装或启用签名绑定助手失败。
- Minimal fix: 公开发布显式要求有效 Developer ID 和公证配置，公证或 Gatekeeper 失败即停止；保留本地开发打包。
- Better long-term fix: 独立签名环境和干净系统的隔离安装验收，不把凭据扩散到普通 CI。
- Regression test suggestion: 未配置身份/公证、身份错误、拒绝公证、票据校验失败；有授权凭据后进行隔离安装。
- Estimated effort: M（代码 0.5–1 天；凭据与外部服务另计）。

### Finding: AUD-08 发布架构与 UI 执行证据不足
- Severity: Medium
- Confidence: High
- Category: 测试真实性 / 性能 / 发布
- Status: Confirmed（门禁缺口）
- Affected area: `.forgejo/workflows/release.yml:15–17,72–110`；`Sources/Saum/UIBenchmarkRunner.swift:113,1506–1518`。
- Evidence: Intel Runner 运行 `swift test`，ARM64 交叉出包后只有 `file`。自然回收有 `reclaimVerified` 条件，普通 UI/性能场景不是远端发布的原生硬件验收。
- Problem: 能生成 Mach-O 和在原生硬件启动、保持性能预算是不同保证。
- Why it matters: 硬件特定问题或 UI 尾延迟可能不影响构建通过。
- Realistic failure scenario: ARM64 构建成功但运行时框架路径或外设分支行为异常。
- Minimal fix: 记录并拦截实际架构不符的包；在有对应硬件上运行同一提交的非特权测试、UI Bench 与 `natural_reclaim`，分开报告。
- Better long-term fix: 双原生 Runner 与实机 UI 性能预算，基准产物保留 CPU、RSS/footprint、回收状态及环境。
- Regression test suggestion: 同一提交双架构运行、全部标签/开合/进程/半岛/收纳场景及 12 秒回收，比较同机基线。
- Estimated effort: M–L（取决于原生 Runner 和图形会话能力）。

### Finding: AUD-09 未知型号显示为 AirPods Pro 2
- Severity: Low
- Confidence: High
- Category: 回退 / UX 正确性
- Status: Confirmed（本地差异）
- Affected area: `Sources/Saum/NotchAudioConnectionGlyph.swift:132–134`。
- Evidence: 未收到型号且名称推断失败时，固定回退 `.airPodsPro2`。
- Problem: 连接已确认不等同于具体型号已确认。
- Why it matters: 通用设备提示可能显示错误实体与动效。
- Realistic failure scenario: 新款或重命名耳机已连接，产品 ID/型号名称尚未返回，卡片先画 Pro 2。
- Minimal fix: 保留 optional 型号并展示通用耳机图形，后续真实元数据可继续更新同一提示。
- Better long-term fix: 维护“型号来源/未知”验证契约，而不是通过默认型号对齐布局。
- Regression test suggestion: 未知型号、重命名、已知产品 ID、迟到详情；图形与状态布局无跳变。
- Estimated effort: S（主要是分支和测试）。

### Finding: AUD-10 半岛冷图像加载可能阻塞主线程
- Severity: Medium
- Confidence: Medium
- Category: 性能 / 资源成本
- Status: Suspected（本地差异；同步执行已确认，卡顿未量化）
- Affected area: `Sources/Saum/NotchAudioConnectionGlyph.swift:807–829`；`Sources/Saum/SystemDeviceAssetLoader.swift:66–127,158,363,419`。
- Evidence: `@MainActor` 图像缓存未命中时，视图 `body` 内同步解析清单、查路径、解码与遍历 160×160 像素；热路径可命中有容量上限的缓存。
- Problem: 冷路径工作与提示首帧共享主线程；缓存命中并不能证明冷启动开销足够低。
- Why it matters: 外设提示可能影响首帧及时性和同时发生的鼠标/弹窗交互。
- Realistic failure scenario: 关窗回收缓存后首次连接耳机，动画与图像处理同帧争用；程度需测量。
- Minimal fix: 分别采样冷启动、冷图片、热缓存和缺图负查找；只有有证据时改变解码调度，保持按需、缓存上限与图像首帧契约。
- Better long-term fix: 以真实事件预取并测量 p50/p95；图像不可用时稳定回退，停用/退出取消任务，不引入轮询。
- Regression test suggestion: 同机 Release 多次冷/热对照，分别记录首帧延迟、主线程耗时和回收后内存。
- Estimated effort: M（基准、实施及真窗口验收）。

## 5. 各维度结论

### Architecture（架构）
`SaumSMC` 没有 GUI 依赖，政策与解析已有 `SaumCore` 层；`AppState` 同时持有遥测、导航和写入操作状态。本轮仅收紧观测与硬件恢复的既有边界，不做整文件重写。

### Security（安全）
检查了助手身份、可执行文件匹配和命令边界；隔离签名夹具通过。签名端到端信任与运行时硬件安全分开：AUD-01、02、07。未发现证据足以确认远程执行或凭据泄漏。

### Stability（稳定性）
错误不应清除上一确认的恢复义务；卸载序列和温度失败见 AUD-01–03，观察链交错见 AUD-04。崩溃与系统强制关机恢复为待实物设计验证，不应宣称普通退出保护涵盖它们。

### Performance（性能）
保留 AppKit/CoreText 光栅缓存、硬件探针规划、两页 LRU、按需缓存回收。新增测量优先观察冷图像路径、状态项重建、闭窗 CPU/footprint 和 12 秒回收；不增加空闲 timer，不把一次测量当长期回归结论（AUD-08、10）。

### Testing（测试）
隔离基线 `swift test --jobs 6` 206 项、0 失败；`bash -n`、`shellcheck`、`plutil -lint`、`git diff --check` 通过。新增测试必须覆盖真实调用决策或协议边界，不能仅验证测试替身。

### Maintainability（可维护性）
大状态对象会放大修复耦合，尤其异步 `await` 间的状态变化。优先把副作用排序/判定做成窄、可测单元，避免建立第二份状态源。

### Design / Principles Compliance（设计原则）
| 原则 | 观察与建议 |
|---|---|
| Fail-fast | AUD-01、05、07：把未知/不匹配当失败，不以正常值或告警继续。 |
| 单一职责与单一真值 | AUD-02、04：各自绑定助手和状态项的生命周期，不增加另一把无关开关。 |
| 最小副作用 | SMC 与网络按能力启用；保留零权限默认。补丁不引入空转或未经同意的扩大权限。 |
| 最小复杂度 | AUD-09：不存在的型号不猜；AUD-10：先量化，避免无依据架构改造。 |

### Release（发布）
ARM64 / x86_64 两个 Release build、Mach-O 和 `codesign --verify --deep --strict` 均通过。该结果不等于有效 Developer ID、公证、Gatekeeper 或两种原生运行通过。AUD-05–08 必须分别收口。

### Documentation（文档）
README 和项目规范区分本地打包与 benchmark，公开发行需再区分 CI 构建、实机运行与公证成功。旧版/回滚应保留原版产物，而非同名覆盖。

### Configuration（配置）
`Package.swift`、Info.plist 和中英资源在构建阶段检查。签名选择对本地是灵活配置，对公开发行应严格阻断无效值。真实站点 Secret 内容不纳入审计。

### Observability（可观测性）
OSLog、基准指标、启动/采样错误已有入口；热故障需清楚区分“恢复成功”“保留手动”“未知”，CI 需要最小、可读且不含凭据的失败原因。

### Data Integrity（数据完整性）
首要一致性是风扇/充电回读与助手状态，以及二进制和 `SHA256SUMS` 的提交顺序。偏好迁移未运行带用户数据的演练。

### Privacy（隐私）
检查可选通知、媒体、定位、日历请求与持久化位置；不读取用户真实记录。权限最小化仍需实机检查单次定位、拒绝和撤回路径。未执行联网抓包，不能从默认配置推出所有增强模式的行为。

### Accessibility（无障碍）
有中英键一致性测试、AppKit 辅助操作及减少动效路径。未知耳机通用语义见 AUD-09；未通过 VoiceOver/键盘/多屏完整验收。

### Supply Chain（供应链）
未见第三方 SwiftPM 包；Action 按 SHA 固定。macOS SDK、Runner 与 Apple 签名信任仍是外部边界；最小权限和不可修改的公开归档见 AUD-05–08。未安装额外扫描器或生成 SBOM。

### Cost（资源成本）
主要成本是窗口、采样、外设图像与低频网络，而非服务端计算。不要为图像缓存增设驻留任务；比较空闲 CPU、真实内存 footprint、回收和事件唤醒，而不是只比安装包大小。

### AI Safety（AI 安全）
产品仓库未见模型、外部工具代理、检索问答或提示词执行接口。不适用；开发过程中的工具不计作产品面。

### Fallback（回退）
未知 SMC 模式应显式失败，未知耳机只用通用图形，外部资源缺失时不阻塞主体验。AUD-01、03、09、10 涉及误报和故障降级。

### Testing Authenticity（测试真实性）
`test-smc-helper-trust.py` 使用已有 `SysPulse Local Signing` 在隔离文件上通过；这是证书信任夹具，不是 Apple 公证或 LaunchDaemon 实际安装。注入 UI 事件不等于物理耳机、刘海、音量热键和风扇写入实测。

### Type Safety（类型安全）
Swift 6 基线构建通过；重点检查 AppleSMC/C API 输出和协议枚举。把未知字节映射为 `.auto` 会丢失语义，即使编译器无诊断（AUD-01）。

### Frontend State（前端状态）
菜单栏不嵌 SwiftUI Hosting；订阅必须伴随状态项恢复（AUD-04）。半岛状态需保留可中断、稳定身份和 fallback 的布局一致性，另有本地待提交改动（AUD-09、10）。

### Backend API（后端/API）
未发现产品自己的 HTTP 服务；本地 SMC IPC 是关键 API。协议指令受限，经签名校验；卸载排序不能只依赖正常响应。外部天气、媒体服务响应不在系统端验证范围。

### Dependency Weight（依赖体积）
零外部 SwiftPM 依赖；优先复用 Swift/Foundation/AppKit/IOKit 和现有命令封装，不为版本或缓存的局部改动引入大型库。

### Code Consistency（代码一致性）
中英文资源校验成功。硬件控制、安全提示和 release 的失败语义应统一；不要在诊断中将失败与已恢复同时呈现。

### Comment Coverage（注释覆盖）
签名顺序、菜单栏重排和回收策略有解释。新增注释只说明安全不变量与时序原因，不复述明显实现。没有测量注释覆盖百分比。

## 6. 建议修复顺序（Recommended Fix Order）

| 顺序 | 项目 | 交付及验收 |
|---|---|---|
| 1 | AUD-01 | 单独提交模式失败传播，增边界回归。 |
| 2 | AUD-02、03 | 分开处理卸载事务与曲线温度失效；不真实写日用设备。 |
| 3 | AUD-04 | 恢复单一观察链，基准验证重建与无额外空闲工作。 |
| 4 | AUD-05、06、07 | 分开提交 tag 绑定、草稿发布、公证门禁；不触发真实 Release。 |
| 5 | AUD-08 | 兼顾本机 ARM64 与可用 Intel CI，记录未满足的目标运行条件。 |
| 6 | AUD-09、10 | 独立处理本地差异；只保留明确授权的改动，先测量后决定调度。 |

## 7. 快速收益（Quick Wins）

1. 移除风扇读失败的 `?? 0`，一处语义修复保护所有消费方。
2. 在构建前核验严格 tag/SHA，版本不匹配直接退出。
3. 停止修改任何已公开 Release，让上传失败只停留在草稿。
4. 用通用耳机图形表示未知，不用默认 Pro 2 填空。

## 8. 基线验证与限制

| 检查 | 结果 |
|---|---|
| 隔离快照 `swift test --jobs 6` | 206 项，0 失败；macOS 26.5.2 / Apple Silicon / Swift 6.3.3。 |
| 基线 ARM64、x86_64 Release 包 | 两套构建成功，架构、Info.plist、严格签名校验通过；x86_64 属于交叉构建。 |
| SMC 助手签名信任测试 | 使用本机开发身份的隔离夹具通过；没有安装/卸载系统服务或写入 SMC。 |
| 完整图形基准、自然回收、公证 | 审计时尚无通过证据；日用 `Saum.app` 正在运行，不能用日用包做基准。 |
| 深度扫描 | 未安装 gitleaks、semgrep、osv-scanner、swiftlint；没有声明相应工具通过。 |

未覆盖物理风扇与电池写入、外设实物、真实公证/公开发布、所有 macOS 版本和目标环境。没有把旧报告的未复核结论直接计入当前问题统计。

## 9. 修复状态与复测（2026 年 11 月 30 日）

以下复测针对本报告基线之后的修复树。前文评分、Finding 数量及 AUD-01—10 证据仍描述修复前状态；本节不回写历史分数。

| finding | 当前修复 / 状态 | 证据与边界 |
|---|---|---|
| AUD-01 | 已修复；本地提交 `6c53626`；硬件 smoke skip 适配单独提交 `a5f7920` | 未知、空风扇模式不再降级为自动；`SMCFanModeTests` 覆盖空值及未知字节。 |
| AUD-02 | 已修复；本地提交 `3f709f3` | 移除助手前新鲜回读、逐项恢复并回读；恢复失败停止卸载。没有执行真实硬件写入或卸载。 |
| AUD-03 | 已修复；本地提交 `8b28756` | 温度失效不复用旧采样驱动曲线；加入自动模式恢复限频。策略及电池/曲线相关测试通过；未写入风扇控制器。 |
| AUD-04 | 已修复；本地提交 `06a1e9f` | 状态项重建后重挂单一观察；旧 generation 回调失效；未加入轮询或定时器。 |
| AUD-05 | 已修复；本地提交 `d92bf88` | Release tag、所选 ref、完整提交 SHA 及包版本绑定；5 组 shell 条件模拟通过。未触发 Release。 |
| AUD-06 | 已修复；本地提交 `d69e2ec` | 仅在草稿中上传、核验完整资产后公开；已公开 Release 不原地覆盖。未请求 GitHub 变更。 |
| AUD-07 | 实现完成，待真实凭据验收；提交 `f0ba69b` | 新增 Developer ID、notarytool、staple、Gatekeeper 门禁与临时 keychain 清理。YAML、shell、Python 静态检查及成功/失败清理模拟通过；本机没有 Developer ID 或 Apple 公证凭据，不能据此声称签名、公证、staple 或发行者 Gatekeeper 验收通过。 |
| AUD-08 | 本机 ARM64 UI 门禁通过；目标架构覆盖仍不完整 | 独立 `SaumBench.app` 全套 `--ui-bench` 退出码 0；`--ui-bench=natural_reclaim` 退出码 0，13 秒内 popover 与 715 个进程树根释放，`reclaimVerified=true`。ARM64 原生 release 构建与 x86_64 交叉 release 构建及严格签名结构检查通过；没有 x86_64 原生运行证据。 |
| AUD-09 | 在保留的用户半岛功能差异中就地修正，未单独提交 | 未识别型号不再回退到 Pro 2，使用通用 AirPods 图形和泛化电量符号；隔离 Bench 的未知型号实窗截图已目视检查。该功能原本就在未提交用户差异中，提交时不能安全地只提取本修复而不一并带入整组功能，因此保留未提交状态。 |
| AUD-10 | 仍为 Suspected；没有无测量异步化 | 当前/基线同一 `audio_connection` Bench 相位 CPU 分别为 19.68% / 19.71%，峰值 footprint 分别为 97.5 / 97.1 MB；收起空闲 2 秒 CPU 分别为 0.26% / 0.32%。整体场景没有显示明显回归，但这些汇总值不能分离首次文件读取、解码和像素分割的单次主线程时延；需要专门的冷/热计时后再决定调度改造。 |

### 本轮回归结果

- 本机完整 Swift 测试：211 项、0 失败、1 项明确跳过。唯一跳过为 `LiveSamplerSmokeTests.testSMCReadFansLive`：本机 AppleSMC 返回不支持的 `F0Md` 值；未知模式按 AUD-01 设计必须失败关闭，不能假报 `.auto`。纯解析回归测试仍实际执行。该跳过是本机硬件兼容边界，不是风扇读取成功证明。
- `scripts/build-app.sh --release --arch arm64` 与 `scripts/build-dmg.sh --release --skip-build --arch x86_64` 在没有 Developer ID 时按设计提前拒绝，均未进入公开发布构建；普通签名包的 `codesign --verify --deep --strict` 通过。
- Release workflow YAML 解析、全部工作流 `run` 块 `bash -n`、内嵌 Python 编译、两个 shell 脚本 `shellcheck` 及 `git diff --check` 通过。临时 keychain 清理模拟同时验证了正常恢复删除路径和恢复失败时保留 keychain/list snapshot、删除 `.p12`/`.p8` 并返回失败的路径。
- Bench 在隔离临时副本构建和运行；没有覆盖仓库里已有的 `dist/SaumBench.app`，没有替换 `/Applications/Saum.app`，也没有对用户真实 `UserDefaults` 做持久更改。
- 远端 Actions Secrets、Runner 生命周期/架构、真实 Apple 公证服务以及公开 Release 均未修改或实测。推送后的 Forgejo CI 状态须按对应 commit SHA 单独核对。
