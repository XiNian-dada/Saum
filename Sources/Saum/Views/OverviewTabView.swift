import SwiftUI
import SaumCore

struct OverviewTabView: View {
    @Bindable var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var initialAuditPresented = false

    private var hasInitialAudit: Bool {
        state.lastStartupAuditAt != nil && state.lastPortsAuditAt != nil && state.lastLogsAuditAt != nil
    }

    var body: some View {
        VStack(spacing: SaumSpace.section) {
            if !state.anomalies.isEmpty {
                OverviewAnomaliesSection(state: state)
                    .transition(reduceMotion ? .opacity : .appleReveal)
            } else {
                OverviewStatusStrip(state: state, hasInitialAudit: hasInitialAudit)
                    .transition(reduceMotion ? .opacity : .appleReveal)
            }
            OverviewPrimaryVitalsSection(state: state)

            if state.prefs.showOverviewNetFans {
                OverviewNetAndFansSection(state: state)
            }

            if state.prefs.showOverviewTopGroups {
                OverviewTopGroupsSection(state: state)
            }

            if state.anomalies.isEmpty && !state.suppressedAnomalies.isEmpty {
                OverviewSuppressedFooter(state: state)
            }
        }
        // Render the first audit snapshot before animating subsequent alert changes.
        .animation(initialAuditPresented && !reduceMotion ? SaumMotion.smooth : nil, value: state.anomalies.isEmpty)
        .onChange(of: hasInitialAudit, initial: true) { _, ready in
            initialAuditPresented = ready
        }
    }
}

private struct OverviewRecentActivity: View {
    let state: AppState

    // Reuse visible vitals updates only when the normal process loop has no consumer.
    private var sampleTick: Date? {
        guard state.activityExpanded, state.isPopoverOpen, !state.isDisplaySleeping, state.selectedTab == .overview,
              !state.showSettings, !state.hasActiveFullProcessConsumer else { return nil }
        return state.lastUpdated ?? .distantPast
    }

    var body: some View {
        RecentActivityView(state: state)
            .task(id: sampleTick) {
                guard !Task.isCancelled, sampleTick != nil else { return }
                if let last = state.lastFullProcessSampleAt, (0..<5).contains(Date().timeIntervalSince(last)), !state.topProcesses.isEmpty {
                    return
                }
                await state.requestFullProcessRefresh(force: false)
            }
    }
}

private struct OverviewPrimaryVitalsSection: View {
    let state: AppState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: SaumSpace.section) {
            if state.prefs.showOverviewCPU || state.prefs.showOverviewMemory {
                HStack(spacing: 10) {
                    if state.prefs.showOverviewCPU {
                        Button {
                            state.temporarilyRevealedTabs.insert(.processes)
                            state.processSortMode = .cpu
                            state.selectedTab = .processes
                        } label: {
                            cpuCard
                        }
                        .modifier(OverviewButtonFocus(radius: SaumRadius.card))
                    }
                    if state.prefs.showOverviewMemory {
                        Button {
                            state.openMemoryReclaim()
                        } label: {
                            memoryCard
                        }
                        .modifier(OverviewButtonFocus(radius: SaumRadius.card))
                    }
                }
                .buttonStyle(OverviewMetricButtonStyle())
            }
            OverviewRecentActivity(state: state)
            let battery = state.prefs.showOverviewBattery ? state.battery : nil
            if state.prefs.showOverviewDisk || battery != nil || !state.trustedAppleDevices.devices.isEmpty {
                SurfaceCard(padding: 4) {
                    VStack(spacing: 0) {
                        if state.prefs.showOverviewDisk {
                            let volumes = state.disks.volumes
                            diskCard(volumes.first(where: \.isSystem))
                            ForEach(volumes.filter { !$0.isSystem }) { volume in
                                Divider().padding(.leading, 58).padding(.trailing, 12)
                                diskCard(volume)
                            }
                        }
                        if let battery {
                            if state.prefs.showOverviewDisk {
                                Divider().padding(.leading, 58).padding(.trailing, 12)
                            }
                            batteryCard(battery)
                        }
                        ForEach(state.trustedAppleDevices.devices) { device in
                            if state.prefs.showOverviewDisk || battery != nil || state.trustedAppleDevices.devices.first?.id != device.id {
                                Divider().padding(.leading, 58).padding(.trailing, 12)
                            }
                            TrustedAppleDeviceCard(state: state, monitor: state.trustedAppleDevices, device: device)
                        }
                    }
                    .buttonStyle(OverviewMetricButtonStyle())
                }
            }
        }
    }

    private func metricTile<Content: View>(alert: HealthLevel?, @ViewBuilder content: () -> Content) -> some View {
        SurfaceCard(padding: 0) {
            VStack(alignment: .leading, spacing: 3, content: content)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(SaumSpace.section)
                .background {
                    if let alert {
                        let wash = SaumPalette.color(for: alert)
                        RoundedRectangle(cornerRadius: SaumRadius.card, style: .continuous)
                            .fill(RadialGradient(
                                colors: [wash.opacity(scheme == .dark ? 0.10 : 0.06), wash.opacity(0)],
                                center: .topTrailing, startRadius: 0, endRadius: 132
                            ))
                            .allowsHitTesting(false)
                    }
                }
                .interactiveRow(cornerRadius: SaumRadius.card)
        }
    }

    private func metricHeader(_ title: String, symbol: String, status: String?, alert: HealthLevel?, indicator: Color? = nil) -> some View {
        let accent = alert.map { SaumPalette.color(for: $0) }
        let strongText = contrast == .increased || (scheme == .light && alert != nil)
        return HStack(spacing: SaumSpace.xs) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.medium))
                .accessibilityHidden(true)
            Text(title).font(.body.weight(.semibold))
            Spacer(minLength: 0)
            if let status {
                if let indicator {
                    Circle().fill(OverviewGlyphInk(tint: indicator)).frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                } else if let alert, let accent {
                    Image(systemName: alert == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(OverviewGlyphInk(tint: accent))
                        .accessibilityLabel(alert.localizedLabel(language: state.language))
                }
                Text(status)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(strongText ? Color.primary : accent ?? Color.overviewSecondary(contrast))
                    .monospacedDigit()
                    .fixedSize()
            }
        }
        .frame(height: 18)
    }

    private func reading(_ value: String?, rollValue: Double, unit: String?, total: String? = nil) -> some View {
        _ = rollValue
        return HStack(alignment: .firstTextBaseline, spacing: SaumSpace.xxs) {
            Text(value ?? "—")
                .font(.largeTitle.weight(.semibold))
                .fontDesign(.rounded)
                .foregroundStyle(Color.primary)
                .layoutPriority(1)
            if let unit, let total {
                ViewThatFits(in: .horizontal) {
                    Text("\(unit) / \(total)").fixedSize()
                    if total.hasSuffix(" \(unit)") {
                        Text("/ \(total)").font(.caption.weight(.medium)).fixedSize()
                    }
                    Text(unit)
                }
                .accessibilityLabel(Text(verbatim: "\(unit) / \(total)"))
            } else if let unit {
                Text(unit)
            }
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(Color.overviewSecondary(contrast))
        .monospacedDigit()
        .frame(minHeight: 32, alignment: .leading)
    }

    private var cpuCard: some View {
        let vitals = state.vitals
        let temperature = (vitals?.socPeakTempC).flatMap { $0.isFinite ? $0 : nil }
        let tier = temperature.map { ThermalSeverityTier.evaluate(celsius: $0) } ?? .normal
        let alert: HealthLevel? = switch tier {
        case .normal: nil
        case .warning: .warning
        case .critical: .critical
        }
        let percent = vitals.flatMap { $0.cpuTotalPercent.isFinite ? $0.cpuTotalPercent : nil }
        let cpu = percent.map { String(format: "%.1f", $0) }
        let status = temperature.map { state.f("overview.soc_temp_fmt", PopoverTemperatureFormatter.format($0)) }
        let title = state.t("overview.cpu")
        return metricTile(alert: alert) {
            metricHeader(title, symbol: "cpu", status: status, alert: alert)
            reading(cpu, rollValue: cpu.flatMap(Double.init) ?? 0, unit: cpu == nil ? nil : "%")
            trend(
                title, percent: percent ?? 0, accessibilityValue: cpu.map { "\($0)%" } ?? "—",
                tint: (percent ?? 0) > 85 ? SaumPalette.warning : .accentColor, history: state.cpuHistory,
                leader: { state.recentActivity.point(at: $0)?.leaders.first?.name }
            )
            vitalFooterCaption(vitals.map { state.f("overview.load_fmt", $0.load1, $0.load5, $0.load15) })
        }
    }

    private var memoryCard: some View {
        let vitals = state.vitals
        let pressure = vitals?.memoryPressure ?? .unknown
        let alert: HealthLevel? = switch pressure {
        case .normal, .unknown: nil
        case .warning: .warning
        case .critical: .critical
        }
        let tint = alert.map { SaumPalette.color(for: $0) } ?? (pressure == .normal ? SaumPalette.normal : Color.readableSecondary)
        let used = vitals.map { SaumFormat.bytes($0.memoryUsedBytes).split(separator: " ") }
        let title = state.t("overview.memory")
        return metricTile(alert: alert) {
            metricHeader(title, symbol: "memorychip", status: vitals?.memoryPressure.localizedLabel(language: state.language), alert: alert, indicator: tint)
            reading(
                used?.first.map(String.init), rollValue: SaumFormat.bytesDisplayValue(vitals?.memoryUsedBytes ?? 0),
                unit: used?.last.map(String.init), total: vitals.map { SaumFormat.bytes($0.memoryTotalBytes) }
            )
            trend(
                title, percent: vitals?.memoryUsedPercent ?? 0,
                accessibilityValue: vitals.map { String(format: "%.0f%%", $0.memoryUsedPercent) } ?? "—",
                tint: tint, history: state.memoryHistory, leader: { state.recentActivity.point(at: $0)?.memoryLeader?.name }
            )
            vitalFooterCaption(vitals.map { state.f("overview.comp_swap_fmt", SaumFormat.bytes($0.memoryCompressedBytes), SaumFormat.bytes($0.swapUsedBytes)) })
        }
    }

    private func trend(
        _ title: String, percent: Double, accessibilityValue: String, tint: Color,
        history: @autoclosure () -> [TrendSample], leader: @escaping (Date) -> String?
    ) -> some View {
        let showHistory = state.prefs.showOverviewSparklines
        let samples = showHistory ? history() : []
        return Group {
            if samples.count >= 2 {
                SparklineView(samples: samples, color: tint, chartHeight: 34, leader: leader, accessibilityTitle: title)
            } else {
                AnimatedGaugeBar(progress: percent / 100, tint: tint)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(title)
                    .accessibilityValue(accessibilityValue)
            }
        }
        .frame(height: showHistory ? 34 : 14)
    }

    private func diskCard(_ volume: DiskVolume?) -> some View {
        let vitals = state.vitals
        let percent = volume?.usedPercent ?? vitals?.diskUsedPercent ?? 0
        let total = volume?.totalBytes ?? vitals?.diskTotalBytes
        let free = volume?.freeBytes ?? vitals?.diskFreeBytes
        let external = volume?.isSystem == false
        let title = external ? (volume?.name ?? "") : state.t("disk.system")
        let rate = volume?.rate(in: vitals)
        return Button {
            state.disks.selection = volume
        } label: {
            OverviewCapacityRow(
                symbol: external ? "externaldrive.fill" : "internaldrive.fill",
                percent: percent,
                tint: percent > 90 ? SaumPalette.warning : .accentColor,
                title: title,
                detail: total.map { state.f("overview.used_of_fmt", percent, DiskVolume.capacity($0)) },
                value: free.map { state.f("overview.free_fmt", DiskVolume.capacity($0)) },
                caption: rate.map { state.f("overview.disk_io_fmt", SaumFormat.rate($0.readPerSec), SaumFormat.rate($0.writePerSec)) }
                    ?? volume?.fileSystem
            )
        }
        .modifier(OverviewButtonFocus(radius: SaumRadius.subcard))
        .disabled(volume == nil)
        .help(state.f("disk.open_fmt", volume?.name ?? title))
        .accessibilityHint(state.t("disk.title"))
    }

    private func vitalFooterCaption(_ text: String?) -> some View {
        ViewThatFits(in: .horizontal) {
            Text(text ?? "—").font(.subheadline).fixedSize()
            Text(text ?? "—").font(.caption).fixedSize()
            Text(text ?? "—").font(.caption).fontWidth(.condensed).allowsTightening(true)
        }
        .foregroundStyle(Color.overviewSecondary(contrast))
        .monospacedDigit()
        .lineLimit(1)
        .frame(height: 15, alignment: .leading)
    }

    private func batteryCard(_ bat: BatteryTelemetry) -> some View {
        let status = BatteryPowerStatus(bat, state: state)
        let tint = status == .inhibited ? Color.readableSecondary : status.tint(percent: bat.chargePercent)
        let description: String
        if state.prefs.chargeLimitEnabled {
            description = state.f("overview.battery_limit_fmt", state.prefs.chargeLimitPercent)
        } else if let temp = bat.batteryTempC {
            description = state.f("overview.battery_temp_cycles_fmt", PopoverTemperatureFormatter.format(temp), bat.cycleCount)
        } else {
            description = state.f("overview.battery_cycles_fmt", bat.cycleCount)
        }
        return Button {
            state.temporarilyRevealedTabs.insert(.battery)
            state.selectedTab = .battery
        } label: {
            OverviewCapacityRow(
                symbol: bat.isCharging ? "battery.100percent.bolt" : MenuBarReading.batterySymbol(percent: bat.chargePercent),
                percent: Double(bat.chargePercent),
                tint: tint,
                title: state.t("overview.battery"),
                detail: state.t(status.labelKey(compact: true)),
                value: "\(bat.chargePercent)%",
                caption: [bat.systemPowerW.map { state.f("overview.power_fmt", $0) }, description].compactMap { $0 }.joined(separator: " · "),
                detailColor: tint
            )
        }
        .modifier(OverviewButtonFocus(radius: SaumRadius.subcard))
    }
}

/// Apply to the native button, so the label never becomes a second keyboard stop.
struct OverviewButtonFocus: ViewModifier {
    var radius: CGFloat = SaumRadius.row
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .focusEffectDisabled()
            .overlay {
                if focused && enabled {
                    let focus = Color(nsColor: .keyboardFocusIndicatorColor.withAlphaComponent(1))
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(contrast == .increased ? Color.primary : focus, lineWidth: 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.identity)
                }
            }
    }
}

struct OverviewMetricButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(reduceMotion ? nil : SaumMotion.gentle, value: configuration.isPressed)
    }
}

struct OverviewCapacityRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let symbol: String
    let percent: Double
    let tint: Color
    let title: String
    let detail: String?
    let value: String?
    let caption: String?
    var detailColor: Color = .readableSecondary

    private func sweep(closed: Bool) -> [Color] {
        let strong = contrast == .increased
        if #available(macOS 15.0, *) {
            let base = tint.mix(with: .primary, by: strong ? 0.42 : (scheme == .light ? 0.16 : 0))
            let tail = base.mix(with: .black, by: strong ? 0.08 : 0.20)
            let head = base.mix(with: .white, by: scheme == .dark ? 0.24 : 0.06)
            return [closed ? head : tail, tail, base, head]
        }
        return [tint, strong || reduceTransparency ? tint : tint.opacity(0.80), tint, tint]
    }

    private var ring: some View {
        let step = percent.isFinite ? min(max(percent.rounded(), 0), 100) : 0
        let fraction = CGFloat(step) / 100
        let width: CGFloat = 3.5
        // A round cap covers this fraction of the 15 pt radius. Preserve the gap through 99%.
        let cap = asin(width / 30) / (2 * CGFloat.pi)
        // A smaller segment cannot fit two round caps without overstating the reading.
        let inset = fraction > 2 * cap ? cap : 0
        let gradient = AngularGradient(
            gradient: Gradient(colors: sweep(closed: step == 100)), center: .center,
            startAngle: .zero, endAngle: .degrees(max(1, step) * 3.6)
        )
        let track = Color.primary.opacity(contrast == .increased ? 0.24 : 0.11)
        return ZStack {
            if reduceTransparency {
                Circle().strokeBorder(Color(nsColor: .controlBackgroundColor), lineWidth: 4)
            }
            Circle().strokeBorder(
                LinearGradient(colors: [track, track.opacity(0.6)], startPoint: .top, endPoint: .bottom),
                lineWidth: 4
            )
            Circle().strokeBorder(Color.primary.opacity(0.06), lineWidth: SaumStroke.hairline)
            if step == 100 {
                Circle().inset(by: 2)
                    .stroke(gradient, lineWidth: width)
                    .rotationEffect(.degrees(-90))
                    .transition(.identity)
            } else if step > 0 {
                Circle().inset(by: 2)
                    .trim(from: inset, to: fraction - inset)
                    .stroke(gradient, style: StrokeStyle(lineWidth: width, lineCap: inset > 0 ? .round : .butt))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : SaumMotion.metric, value: step)
                    .transition(.identity)
            }
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(OverviewGlyphInk(tint: tint))
        }
        .frame(width: 34, height: 34)
        .accessibilityHidden(true)
    }

    private var secondaryReadings: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(detail ?? "—")
                .foregroundStyle(contrast == .increased || scheme == .light ? Color.primary : detailColor)
                .layoutPriority(1)
            Spacer(minLength: SaumSpace.sm)
            Text(caption ?? "—")
                .foregroundStyle(Color.overviewSecondary(contrast))
        }
    }

    var body: some View {
        HStack(spacing: SaumSpace.section) {
            ring
            VStack(spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(title).font(.body.weight(.medium)).truncationMode(.middle)
                    Spacer(minLength: SaumSpace.sm)
                    Text(value ?? "—").font(.body.weight(.semibold)).fontDesign(.rounded).fixedSize()
                }
                ViewThatFits(in: .horizontal) {
                    secondaryReadings.font(.subheadline)
                    secondaryReadings.font(.caption)
                }
                .frame(minHeight: 14)
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .monospacedDigit()
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .interactiveRow(cornerRadius: SaumRadius.subcard)
    }
}

private struct OverviewNetAndFansSection: View {
    let state: AppState
    @Environment(\.colorSchemeContrast) private var contrast

    private var secondary: Color { .overviewSecondary(contrast) }

    var body: some View {
        SurfaceCard(padding: SaumSpace.list) {
            HStack(alignment: .top, spacing: SaumSpace.md) {
                VStack(alignment: .leading, spacing: SaumSpace.xs) {
                    Text(state.t("settings.menubar.network"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(secondary)
                    rate(state.vitals?.netRxBytesPerSec, symbol: "arrow.down", tint: .accentColor)
                    rate(state.vitals?.netTxBytesPerSec, symbol: "arrow.up", tint: secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(SaumSpace.sm)

                Divider().padding(.vertical, SaumSpace.sm)

                Button {
                    if !state.prefs.showFansTab {
                        state.temporarilyRevealedTabs.insert(.fans)
                    }
                    state.selectedTab = .fans
                } label: {
                    VStack(alignment: .leading, spacing: SaumSpace.xs) {
                        HStack(spacing: SaumSpace.xs) {
                            Image(systemName: "fan").accessibilityHidden(true)
                            Text(state.t("tab.fans"))
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(secondary)
                        Text(fanSummaryText)
                            .font(.callout.weight(.medium))
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                        if !state.fans.isEmpty {
                            Text(fanMode)
                                .font(.caption)
                                .foregroundStyle(secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(SaumSpace.sm)
                    .interactiveRow(cornerRadius: SaumRadius.row)
                }
                .buttonStyle(.plain)
                .modifier(OverviewButtonFocus())
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func rate(_ bytes: Double?, symbol: String, tint: Color) -> some View {
        HStack(spacing: SaumSpace.xs) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(contrast == .increased ? Color.primary : tint)
                .frame(width: SaumSpace.section)
            Text(bytes.map { SaumFormat.rate($0) } ?? "—")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private var fanMode: String {
        let mode = state.isFanCurveDrivingFans ? "fans.mode_status.saum_curve"
            : (state.hasManualFans ? "fans.mode_status.manual" : "fans.mode_status.auto")
        return state.t(mode)
    }

    private var fanSummaryText: String {
        guard !state.fans.isEmpty else { return state.t("overview.fans_not_present") }
        if state.fans.count == 2 {
            return state.f("overview.fans_lr_fmt", state.fans[0].actualRPM, state.fans[1].actualRPM)
        }
        return state.fans.map { String(format: "#%d %.0f", $0.index, $0.actualRPM) }.joined(separator: " · ")
            + " "
            + state.t("overview.fans_rpm_suffix")
    }
}

private struct OverviewTopGroupsSection: View {
    @Bindable var state: AppState
    @State private var heldSlots: [OverviewProcessSlot]?
    @Environment(\.colorSchemeContrast) private var contrast

    private var secondary: Color { .overviewSecondary(contrast) }

    var body: some View {
        let roots = state.processTreeRoots
        let slots = heldSlots ?? OverviewProcessSlot.top(in: roots)

        SurfaceCard(padding: SaumSpace.list) {
            VStack(alignment: .leading, spacing: SaumSpace.sm) {
                HStack(spacing: SaumSpace.sm) {
                    ViewThatFits(in: .horizontal) {
                        Text(state.t("overview.top_groups")).fixedSize()
                        Text(state.t("settings.overview.top_groups"))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(secondary)
                    .accessibilityLabel(state.t("overview.top_groups"))
                    Spacer(minLength: 0)
                    Picker("", selection: $state.processSortMode) {
                        Text(state.t("processes.sort.cpu")).tag(AppState.ProcessSortMode.cpu)
                        Text(state.t("processes.sort.ram")).tag(AppState.ProcessSortMode.ram)
                    }
                    .labelsHidden()
                    .accessibilityLabel(state.t("overview.top_groups"))
                    .pickerStyle(.segmented)
                    .frame(width: 104)

                    if state.prefs.showProcessesTab {
                        Button {
                            state.focusedProcessPID = nil
                            state.processSearchQuery = ""
                            state.selectedTab = .processes
                        } label: {
                            HStack(spacing: 3) {
                                Text(state.t("overview.view_all"))
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .accessibilityHidden(true)
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(secondary)
                            .padding(.horizontal, SaumSpace.sm)
                            .padding(.vertical, SaumSpace.xs)
                            .interactiveRow(cornerRadius: SaumRadius.control)
                        }
                        .buttonStyle(.plain)
                        .modifier(OverviewButtonFocus(radius: SaumRadius.control))
                        .fixedSize()
                    }
                }
                .padding(.leading, SaumSpace.sm)
                .padding(.top, SaumSpace.xxs)

                if slots.isEmpty {
                    Text(state.t("overview.collecting_processes"))
                        .font(.callout)
                        .foregroundStyle(secondary)
                        .padding(SaumSpace.sm)
                } else {
                    // The process tree is already sorted. Keep the scale live while hover holds row identities.
                    let peak = roots.first.map { rankingValue($0) } ?? 0
                    VStack(spacing: SaumSpace.xxs) {
                        ForEach(slots) { slot in
                            groupRow(slot, node: slot.liveNode(in: roots), peak: peak)
                            if slot.id != slots.last?.id {
                                Divider().padding(.leading, 34).padding(.trailing, SaumSpace.sm)
                            }
                        }
                    }
                    .onHover { inside in
                        heldSlots = inside ? slots : nil
                    }
                }
            }
        }
        .onChange(of: state.processSortMode) { heldSlots = nil }
        .onChange(of: state.isPopoverOpen) { heldSlots = nil }
        .onChange(of: state.selectedTab) { heldSlots = nil }
        .onDisappear { heldSlots = nil }
    }

    private func rankingValue(_ node: ProcessNode) -> Double {
        switch state.processSortMode {
        case .cpu: (node.totalCPUPercent * 10).rounded(.toNearestOrEven) / 10
        case .ram: SaumFormat.bytesDisplayValue(node.totalRSSBytes)
        }
    }

    private func metrics(_ node: ProcessNode, peak: Double) -> some View {
        let cpuFirst = state.processSortMode == .cpu
        let cpu = String(format: "%.1f%%", node.totalCPUPercent)
        let memory = SaumFormat.bytes(node.totalRSSBytes)
        let busy = node.totalCPUPercent >= 85
        let progress = peak > 0 ? (rankingValue(node) / peak * 64).rounded() / 64 : 0
        return VStack(alignment: .trailing, spacing: SaumSpace.xxs) {
            Text(cpuFirst ? cpu : memory)
                .font(.callout.weight(.semibold))
                .fontDesign(.rounded)
                .foregroundStyle(cpuFirst && busy && contrast != .increased ? SaumPalette.warning : Color.primary)
            AnimatedGaugeBar(progress: progress, tint: cpuFirst && busy ? SaumPalette.warning : .accentColor, height: 2)
                .accessibilityHidden(true)
            Text(cpuFirst ? memory : cpu)
                .font(.subheadline)
                .foregroundStyle(!cpuFirst && busy && contrast != .increased ? SaumPalette.warning : secondary)
        }
        .lineLimit(1)
        .monospacedDigit()
        .frame(width: 64, alignment: .trailing)
    }

    private func groupRow(_ slot: OverviewProcessSlot, node: ProcessNode?, peak: Double) -> some View {
        let entry = node?.entry ?? slot.entry
        let title = entry.appGroupName ?? entry.name
        let child = node?.children.first?.entry
        let subtitle = entry.contextDetail ?? child?.contextDetail ?? child?.name ?? state.f("processes.pid_label_fmt", SaumFormat.pid(entry.pid))

        return Button {
            guard let live = slot.liveNode(in: state.processTreeRoots) else { return }
            state.inspectProcessTree(pid: live.id)
        } label: {
            HStack(spacing: SaumSpace.md) {
                ProcessIconView(executablePath: entry.executablePath, size: 20)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                    HStack(spacing: 5) {
                        Text(title)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let node, node.totalProcessCount > 1 {
                            StatusBadge(
                                text: state.f("overview.process_count_fmt", node.totalProcessCount),
                                color: .secondary
                            )
                        }
                    }
                    Text(node == nil ? state.t("overview.process_unavailable") : subtitle)
                        .font(.subheadline)
                        .foregroundStyle(secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let node {
                    metrics(node, peak: peak)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(secondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 36)
            .padding(SaumSpace.sm)
            .interactiveRow(cornerRadius: SaumRadius.row)
        }
        .buttonStyle(.plain)
        .modifier(OverviewButtonFocus())
        .disabled(node == nil)
    }
}
