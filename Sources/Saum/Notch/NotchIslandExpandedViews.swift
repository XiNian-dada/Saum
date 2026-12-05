import AppKit
import SwiftUI
import SaumCore

extension NotchIslandSurfaceView {
    // MARK: - Expanded Minimalist Peninsula (Hardware-Notch Flanking Header + Airy Content)

    var expandedContent: some View {
        let topBarHeight: CGFloat = model.hasHardwareNotch ? max(model.notchHeight, 32) : 30

        return VStack(alignment: .leading, spacing: 9) {
            // Tier 1: Flanking the hardware notch directly in the top-left & top-right ears (zero wasted top void)
            HStack(spacing: 0) {
                // Top-Left Ear: Persistent Privacy Indicator + Active Focus pill or concise date
                HStack(spacing: 5) {
                    let privacySnap = model.privacySensorSnapshot
                    if privacySnap.screenRecordingActive {
                        HStack(spacing: 4.5) {
                            Circle()
                                .fill(SaumPalette.screenRecordingInUse)
                                .frame(width: 6, height: 6)
                                .shadow(color: SaumPalette.screenRecordingInUse.opacity(0.75), radius: 3)
                            Text(appState.t("notch.privacy.state.recording"))
                                .font(NotchType.micro)
                                .foregroundStyle(SaumPalette.screenRecordingInUse)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3)
                        .background(SaumPalette.screenRecordingInUse.opacity(0.18))
                        .clipShape(Capsule())
                        .help(appState.t("notch.privacy.screen_active"))

                        if model.focusState.isActive {
                            let tint = NotchIslandController.color(for: model.focusState.tint)
                            Image(systemName: model.focusState.symbolName)
                                .symbolRenderingMode(.monochrome)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(tint)
                                .frame(width: 20, height: 20)
                                .background(tint.opacity(0.18))
                                .clipShape(Circle())
                                .help(model.focusState.displayName)
                        }
                    } else {
                        if privacySnap.cameraActive || privacySnap.microphoneActive {
                            let dotColor = privacySnap.cameraActive
                                ? SaumPalette.cameraInUse
                                : SaumPalette.microphoneInUse
                            let helpText = appState.t(privacySnap.cameraActive ? "notch.privacy.dot.camera" : "notch.privacy.dot.mic")
                            Circle()
                                .fill(dotColor)
                                .frame(width: 6.5, height: 6.5)
                                .shadow(color: dotColor.opacity(0.70), radius: 3)
                                .help(helpText)
                        }
                        if model.focusState.isActive {
                            let tint = NotchIslandController.color(for: model.focusState.tint)
                            HStack(spacing: 4.5) {
                                Image(systemName: model.focusState.symbolName)
                                    .symbolRenderingMode(.monochrome)
                                    .font(.system(size: 10, weight: .semibold))
                                Text(model.focusState.displayName)
                                    .font(NotchType.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .foregroundStyle(tint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(tint.opacity(0.18))
                            .clipShape(Capsule())
                        } else {
                            Text(formattedShortDate)
                                .font(NotchType.caption)
                                .monospacedDigit()
                                .foregroundStyle(NotchInk.secondary)
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if model.hasHardwareNotch {
                    Spacer()
                        .frame(width: model.notchWidth + 20)
                } else {
                    Spacer(minLength: 8)
                }

                // Top-Right Ear: Battery pill + Settings + Collapse
                HStack(spacing: 5) {
                    if appState.prefs.notchShowSystemPulse, let bat = appState.battery {
                        let batteryState = MenuBarReading.batteryState(
                            for: bat,
                            isDischargeActive: appState.isDischargeActive,
                            chargeLimitEnabled: appState.prefs.chargeLimitEnabled
                        )
                        let batteryItem = MenuBarReading.battery(bat.chargePercent, batteryState)
                            .item(icon: appState.prefs.menuBarIcons[.battery])
                        let batteryGlyph = MenuBarRenderer.darkNotchGlyph(batteryItem, scale: displayScale)
                        Button(action: onOpenMainPopover) {
                            HStack(spacing: 3.5) {
                                Image(nsImage: batteryGlyph)
                                    .interpolation(.high)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(height: 14)
                                    .opacity(batteryItem.symbolTone == .monochrome ? 0.88 : 1.0)
                                Text("\(bat.chargePercent)%")
                                    .font(NotchType.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(NotchInk.secondary)
                                    .appleNumericRoll(value: Double(bat.chargePercent))
                            }
                            .fixedSize()
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3)
                            .background(
                                ZStack {
                                    Capsule().fill(NotchSurface.controlFill)
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                                }
                            )
                            .overlay(NotchTopLitBorder(shape: Capsule(), topOpacity: NotchSurface.controlTopRimOpacity, bottomOpacity: NotchSurface.controlBottomRimOpacity))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(NotchTactileButtonStyle())
                        .help(appState.t("notch.action.open_saum"))
                    }

                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(NotchInk.secondary)
                            .frame(width: 22, height: 22)
                            .background(
                                ZStack {
                                    Circle().fill(NotchSurface.controlFill)
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                                }
                            )
                            .overlay(NotchTopLitBorder(shape: Circle(), topOpacity: NotchSurface.controlTopRimOpacity, bottomOpacity: NotchSurface.controlBottomRimOpacity))
                            .clipShape(Circle())
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .help(appState.t("header.settings.help"))
                    .accessibilityLabel(appState.t("header.settings.help"))

                    Button(action: onCollapse) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(NotchInk.secondary)
                            .frame(width: 22, height: 22)
                            .background(
                                ZStack {
                                    Circle().fill(NotchSurface.controlFill)
                                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                                }
                            )
                            .overlay(NotchTopLitBorder(shape: Circle(), topOpacity: NotchSurface.controlTopRimOpacity, bottomOpacity: NotchSurface.controlBottomRimOpacity))
                            .clipShape(Circle())
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .help(appState.t("notch.action.collapse"))
                    .accessibilityLabel(appState.t("notch.action.collapse"))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: topBarHeight)
            .padding(.top, model.hasHardwareNotch ? 0 : 6)

            // Tier 2: Airy Schedule Card (Hero current/next event + circular end countdown ring + quiet secondary line)
            if appState.prefs.notchShowCalendar {
                calendarCard
                    .modifier(NotchTierReveal(delay: SaumChoreography.contentDelay, offsetY: 5))
            }

            // Tier 3: Clean Footer Strip (inline Alerts or Open Saum on left · Accented status pills + Unified Utility Rail on right)
            HStack(spacing: 6) {
                if let topAlert = appState.anomalies.first {
                    Button(action: onOpenMainPopover) {
                        HStack(spacing: 4.5) {
                            Image(systemName: topAlert.severity == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(topAlert.severity == .critical ? SaumPalette.critical : SaumPalette.warning)
                                .symbolEffect(.bounce, value: reduceMotion ? "" : "\(topAlert.id)")
                            Text(alertSummaryText)
                                .font(NotchType.caption)
                                .monospacedDigit()
                                .foregroundStyle(NotchInk.primary)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            ZStack {
                                Capsule().fill((topAlert.severity == .critical ? SaumPalette.critical : SaumPalette.warning).opacity(0.14))
                                HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                            }
                        )
                        .clipShape(Capsule())
                        .fixedSize()
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                } else {
                    Button(action: onOpenMainPopover) {
                        HStack(spacing: 5) {
                            Image(systemName: "waveform.path.ecg")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(NotchInk.secondary.opacity(0.85))
                            Text(appState.t("notch.action.open_saum"))
                                .font(NotchType.caption)
                                .foregroundStyle(NotchInk.secondary)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3.5)
                        .background(
                            HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.10)
                        )
                        .clipShape(Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                }

                Spacer(minLength: 4)

                let hidingSecondaryFooterControls = model.showTimerPresetBar || model.showKeepAwakePresetBar
                if !hidingSecondaryFooterControls, let track = model.nowPlayingTrack {
                    let musicTint = Color(nsColor: model.nowPlayingAccentColor)
                    Button(action: onOpenNowPlaying) {
                        HStack(spacing: 4) {
                            Image(systemName: track.source.symbolName)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(musicTint)
                            NotchMiniSpectrumView(
                                tint: model.nowPlayingAccentColor,
                                isPlaying: track.isPlaying,
                                reduceMotion: reduceMotion,
                                barWidth: 1.8,
                                spacing: 1.5,
                                maxHeight: 10
                            )
                            .frame(width: 13, height: 11)
                        }
                        .padding(.horizontal, 7.5)
                        .frame(height: 22)
                        .background(
                            ZStack {
                                Capsule().fill(musicTint.opacity(0.18))
                                HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                            }
                        )
                        .clipShape(Capsule())
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .help(appState.t("notch.music.open_card"))
                    .accessibilityLabel(appState.t("notch.music.open_card"))
                }

                if !hidingSecondaryFooterControls && appState.prefs.notchDropShelfEnabled && !model.dropShelfItems.isEmpty {
                    Button(action: onOpenDropShelf) {
                        HStack(spacing: 3.5) {
                            Image(systemName: "tray.full.fill")
                                .font(.system(size: 10, weight: .medium))
                            Text(verbatim: "\(model.dropShelfItems.count)")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(
                            ZStack {
                                Capsule().fill(Color.accentColor.opacity(0.18))
                                HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                            }
                        )
                        .clipShape(Capsule())
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .help(appState.t("notch.drop.open_help"))
                    .accessibilityLabel(appState.t("notch.drop.open_help"))
                }

                if !hidingSecondaryFooterControls {
                    footerUtilityRail
                }

                if !model.showTimerPresetBar {
                    footerKeepAwakeControl
                }

                if !model.showKeepAwakePresetBar {
                    footerTimerControl
                }

                if !hidingSecondaryFooterControls && appState.prefs.menuBarShelfMode != .off {
                    Button(action: onTriggerMenuBarShelf) {
                        HStack(spacing: 4) {
                            Image(systemName: appState.prefs.menuBarShelfMode == .bartenderBar ? "menubar.dock.rectangle" : "arrow.left.to.line")
                                .font(.system(size: 10, weight: .medium))
                            Text(shelfActionTitle)
                                .font(NotchType.caption)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .foregroundStyle(NotchInk.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            ZStack {
                                Capsule().fill(NotchSurface.controlFill)
                                HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                            }
                        )
                        .overlay(NotchTopLitBorder(shape: Capsule(), topOpacity: NotchSurface.controlTopRimOpacity, bottomOpacity: NotchSurface.controlBottomRimOpacity))
                        .clipShape(Capsule())
                        .fixedSize()
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                }
            }
            .modifier(NotchTierReveal(delay: SaumChoreography.footerDelay, offsetY: 4))
        }
        .padding(.horizontal, earRadius + 12)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    var footerUtilityRail: some View {
        let showScreenshot = appState.prefs.notchDropShelfEnabled
        let showIdleDropShelf = appState.prefs.notchDropShelfEnabled && model.dropShelfItems.isEmpty
        let showIdleKeepAwake = model.keepAwakeState == nil
        let showIdleTimer = model.activeTimer == nil

        if showScreenshot || showIdleDropShelf || showIdleKeepAwake || showIdleTimer {
            HStack(spacing: 1) {
                if showScreenshot {
                    footerRailIconButton("camera.viewfinder", help: appState.t("menu.capture_screenshot"), action: onCaptureScreenshot)
                }
                if showIdleDropShelf {
                    footerRailIconButton("tray.and.arrow.down", help: appState.t("notch.drop.open_help"), action: onOpenDropShelf)
                }
                if showIdleKeepAwake {
                    footerRailIconButton("cup.and.saucer", help: appState.t("keep_awake.start_help"), action: onToggleKeepAwakePresets)
                }
                if showIdleTimer {
                    footerRailIconButton("timer", help: appState.t("notch.timer.start_help"), action: onToggleTimerPresets)
                }
            }
            .padding(.horizontal, 3)
            .frame(height: 22)
            .background(NotchSurface.controlFill, in: Capsule())
            .overlay(NotchTopLitBorder(shape: Capsule(), topOpacity: NotchSurface.controlTopRimOpacity, bottomOpacity: NotchSurface.controlBottomRimOpacity))
            .clipShape(Capsule())
            .fixedSize()
        }
    }

    private func footerRailIconButton(_ symbolName: String, help: String, action: @escaping () -> Void) -> some View {
        NotchRailIconButton(symbolName: symbolName, help: help, action: action)
    }

    @ViewBuilder
    var footerTimerControl: some View {
        let amber = Color(red: 1.0, green: 0.64, blue: 0.16)
        if let timer = model.activeTimer {
            let tint = timer.isBreak ? SaumPalette.normal : amber
            HStack(spacing: 5) {
                Image(systemName: timer.isBreak ? "cup.and.saucer.fill" : "timer")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                Text(verbatim: timer.formattedClock(at: model.clockTick))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(timer.isPaused ? 0.56 : 0.92))
                    .appleNumericRoll(value: Double(Int(ceil(timer.remainingSeconds(at: model.clockTick)))))
                    .lineLimit(1)
                    .fixedSize()
                Button {
                    onExtendTimer(5 * 60)
                } label: {
                    Text(verbatim: "+5")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.84))
                        .padding(.horizontal, 5)
                        .frame(height: 16)
                        .background(Color.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(NotchTactileButtonStyle())
                .help(appState.t("notch.timer.add_5m"))
                .accessibilityLabel(appState.t("notch.timer.add_5m"))

                Button(action: onToggleTimerPause) {
                    Image(systemName: timer.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .scaleEffect(0.84)
                        .foregroundStyle(NotchInk.secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 16, height: 16)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(NotchTactileButtonStyle())
                .help(appState.t(timer.isPaused ? "notch.timer.resume" : "notch.timer.pause"))

                Button(action: onCancelTimer) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .scaleEffect(0.82)
                        .foregroundStyle(NotchInk.secondary)
                        .frame(width: 16, height: 16)
                        .background(Color.white.opacity(0.10), in: Circle())
                }
                .buttonStyle(NotchTactileButtonStyle())
                .help(appState.t("notch.timer.cancel"))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.16), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.32), lineWidth: 0.5))
            .fixedSize()
            .contextMenu {
                Button(appState.f("notch.timer.adjust_plus_fmt", 1)) {
                    onExtendTimer(60)
                }
                Button(appState.f("notch.timer.adjust_plus_fmt", 5)) {
                    onExtendTimer(5 * 60)
                }
                Button(appState.f("notch.timer.adjust_plus_fmt", 10)) {
                    onExtendTimer(10 * 60)
                }
                Divider()
                Button(appState.f("notch.timer.adjust_minus_fmt", 1)) {
                    onExtendTimer(-60)
                }
                .disabled(timer.remainingSeconds(at: model.clockTick) <= 60)
            }
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
        } else if model.showTimerPresetBar {
            let presets = UserPreferences.sanitizedFocusTimerPresets(appState.prefs.focusTimerPresetsMinutes)
            HStack(spacing: 4) {
                ForEach(0..<presets.count, id: \.self) { index in
                    let mins = presets[index]
                    Button(appState.f("notch.timer.preset_fmt", mins)) {
                        onStartTimer(TimeInterval(mins * 60), false)
                    }
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.90))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        ZStack {
                            Capsule().fill(amber.opacity(0.18))
                            HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.16)
                        }
                    )
                    .clipShape(Capsule())
                    .buttonStyle(NotchTactileButtonStyle())
                }
                Button(action: onToggleTimerPresets) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .scaleEffect(0.84)
                        .foregroundStyle(NotchInk.secondary)
                        .frame(width: 20, height: 20)
                        .background(NotchSurface.controlFill, in: Circle())
                        .overlay(NotchTopLitBorder(shape: Circle(), topOpacity: NotchSurface.controlTopRimOpacity, bottomOpacity: NotchSurface.controlBottomRimOpacity))
                }
                .buttonStyle(NotchTactileButtonStyle())
            }
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
        }
    }

    @ViewBuilder
    var footerKeepAwakeControl: some View {
        let warmGold = Color(red: 0.96, green: 0.78, blue: 0.44)
        if let awake = model.keepAwakeState {
            let statusTip = "\(appState.t("keep_awake.title")) · \(awake.formattedStatusSummary(at: model.clockTick, language: appState.language))"
            if model.activeTimer != nil {
                Button(action: onStopKeepAwake) {
                    Image(systemName: "cup.and.saucer.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(warmGold)
                        .frame(width: 24, height: 22)
                        .background(warmGold.opacity(0.18), in: Capsule())
                        .overlay(Capsule().strokeBorder(warmGold.opacity(0.36), lineWidth: 0.5))
                }
                .buttonStyle(NotchTactileButtonStyle())
                .help("\(statusTip) (\(appState.t("keep_awake.stop")))")
                .accessibilityLabel("\(statusTip) \(appState.t("keep_awake.stop"))")
                .contextMenu {
                    keepAwakeContextMenu(for: awake)
                }
            } else {
                HStack(spacing: 5) {
                    Image(systemName: "cup.and.saucer.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(warmGold)
                    Text(verbatim: awake.formattedCompactLabel(at: model.clockTick, language: appState.language))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.90))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 64)
                    Button(action: onStopKeepAwake) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .scaleEffect(0.82)
                            .foregroundStyle(NotchInk.secondary)
                            .frame(width: 16, height: 16)
                            .background(Color.white.opacity(0.10), in: Circle())
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .help(appState.t("keep_awake.stop"))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(warmGold.opacity(0.16), in: Capsule())
                .overlay(Capsule().strokeBorder(warmGold.opacity(0.34), lineWidth: 0.5))
                .fixedSize()
                .help(statusTip)
                .contextMenu {
                    keepAwakeContextMenu(for: awake)
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
            }
        } else if model.showKeepAwakePresetBar {
            HStack(spacing: 4) {
                keepAwakePresetButton(appState.t("keep_awake.preset.short_30m")) {
                    onStartKeepAwakeTimed(30 * 60)
                }
                keepAwakePresetButton(appState.t("keep_awake.preset.short_1h")) {
                    onStartKeepAwakeTimed(60 * 60)
                }
                keepAwakePresetButton(appState.t("keep_awake.preset.short_indef")) {
                    onStartKeepAwakeIndefinite()
                }
                Button(action: onToggleKeepAwakePresets) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .scaleEffect(0.84)
                        .foregroundStyle(NotchInk.secondary)
                        .frame(width: 20, height: 20)
                        .background(NotchSurface.controlFill, in: Circle())
                        .overlay(NotchTopLitBorder(shape: Circle(), topOpacity: NotchSurface.controlTopRimOpacity, bottomOpacity: NotchSurface.controlBottomRimOpacity))
                }
                .buttonStyle(NotchTactileButtonStyle())
            }
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
        }
    }

    @ViewBuilder
    private func keepAwakeContextMenu(for awake: KeepAwakeState) -> some View {
        switch awake.mode {
        case .timed, .indefinite:
            Button {
                appState.setKeepAwakePreventDisplaySleep(!appState.prefs.keepAwakePreventDisplaySleep)
            } label: {
                Label(
                    appState.t("keep_awake.prevent_display_sleep"),
                    systemImage: appState.prefs.keepAwakePreventDisplaySleep ? "checkmark.circle.fill" : "sun.max"
                )
            }
            Divider()
        case .untilProcessExits:
            EmptyView()
        }
        Button(appState.t("keep_awake.preset.30m")) { onStartKeepAwakeTimed(30 * 60) }
        Button(appState.t("keep_awake.preset.1h")) { onStartKeepAwakeTimed(60 * 60) }
        Button(appState.t("keep_awake.preset.2h")) { onStartKeepAwakeTimed(2 * 60 * 60) }
        Button(appState.t("keep_awake.preset.indefinite")) { onStartKeepAwakeIndefinite() }
        Divider()
        Button(appState.t("keep_awake.stop"), action: onStopKeepAwake)
    }

    private func keepAwakePresetButton(_ title: String, action: @escaping () -> Void) -> some View {
        let warmGold = Color(red: 0.96, green: 0.78, blue: 0.44)
        return Button(title, action: action)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.90))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                ZStack {
                    Capsule().fill(warmGold.opacity(0.18))
                    HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.16)
                }
            )
            .clipShape(Capsule())
            .buttonStyle(NotchTactileButtonStyle())
    }

    @ViewBuilder
    var calendarCard: some View {
        let now = model.clockTick
        let agenda = model.currentDayAgenda
        let dayRange = NotchSchedulePlanner.defaultDayOffsetRange

        VStack(alignment: .leading, spacing: 8) {
            if model.calendarAccess != .authorized {
                HStack(spacing: 8) {
                    Image(systemName: "calendar")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.62))
                    Text(appState.t(model.calendarAccess == .denied ? "notch.calendar.denied_hint" : "notch.calendar.connect_hint"))
                        .font(NotchType.callout)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(appState.t(model.calendarAccess == .denied ? "notch.calendar.open_settings" : "notch.calendar.connect")) {
                        onRequestCalendarAccess()
                    }
                    .font(NotchType.caption.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Color.white.opacity(0.92))
                    .clipShape(Capsule())
                    .buttonStyle(NotchTactileButtonStyle())
                }
            } else {
                // Sleek 7-day Switcher Header (Arrows + Relative Day Label | 7 Interactive Day Pips with Event Dots)
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Button {
                            onSelectDayOffset(model.selectedDayOffset - 1)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(model.selectedDayOffset > dayRange.lowerBound ? NotchInk.secondary : NotchInk.quaternary)
                                .frame(width: 20, height: 20)
                                .background(
                                    ZStack {
                                        Circle().fill(Color.white.opacity(model.selectedDayOffset > dayRange.lowerBound ? 0.08 : 0.03))
                                        if model.selectedDayOffset > dayRange.lowerBound {
                                            HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                                        }
                                    }
                                )
                                .clipShape(Circle())
                        }
                        .buttonStyle(NotchTactileButtonStyle())
                        .disabled(model.selectedDayOffset <= dayRange.lowerBound)
                        .help(appState.t("notch.calendar.prev_day"))
                        .accessibilityLabel(appState.t("notch.calendar.prev_day"))

                        Text(dayHeaderTitle(for: agenda))
                            .font(NotchType.calloutTitle(for: appState.language))
                            .monospacedDigit()
                            .foregroundStyle(NotchInk.primary)
                            .lineLimit(1)
                            .fixedSize()
                            .id(agenda.dayOffset)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .opacity.combined(with: .offset(x: model.daySlideDirection >= 0 ? 8 : -8)),
                                        removal: .opacity.combined(with: .offset(x: model.daySlideDirection >= 0 ? -8 : 8))
                                            .animation(SaumMotion.Notch.exit)
                                    )
                            )

                        Button {
                            onSelectDayOffset(model.selectedDayOffset + 1)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(model.selectedDayOffset < dayRange.upperBound ? NotchInk.secondary : NotchInk.quaternary)
                                .frame(width: 20, height: 20)
                                .background(
                                    ZStack {
                                        Circle().fill(Color.white.opacity(model.selectedDayOffset < dayRange.upperBound ? 0.08 : 0.03))
                                        if model.selectedDayOffset < dayRange.upperBound {
                                            HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12)
                                        }
                                    }
                                )
                                .clipShape(Circle())
                        }
                        .buttonStyle(NotchTactileButtonStyle())
                        .disabled(model.selectedDayOffset >= dayRange.upperBound)
                        .help(appState.t("notch.calendar.next_day"))
                        .accessibilityLabel(appState.t("notch.calendar.next_day"))
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 3) {
                        ForEach(resolvedSevenDayAgendas) { item in
                            let isSelected = (item.dayOffset == model.selectedDayOffset)
                            let isToday = (item.dayOffset == 0)
                            let dayNum = Calendar.current.component(.day, from: item.date)
                            Button {
                                onSelectDayOffset(item.dayOffset)
                            } label: {
                                VStack(spacing: 2) {
                                    Text(verbatim: "\(dayNum)")
                                        .font(.system(size: 10, weight: isSelected ? .bold : (isToday ? .semibold : .medium), design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(
                                            isSelected
                                                ? Color.black
                                                : (isToday ? SaumPalette.critical : Color.white.opacity(item.isEmpty ? 0.40 : 0.78))
                                        )
                                    Circle()
                                        .fill(
                                            item.isEmpty
                                                ? Color.clear
                                                : (isSelected ? Color.black.opacity(0.65) : (isToday ? SaumPalette.critical : Color.white.opacity(0.55)))
                                        )
                                        .frame(width: 3, height: 3)
                                }
                                .frame(width: 24, height: 22)
                                .background {
                                    ZStack {
                                        if isToday && !isSelected {
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(Color.white.opacity(0.10))
                                        }
                                        if !isSelected {
                                            HoverHighlightBackdrop(cornerRadius: 7, hoverColor: .white, hoverAlpha: 0.12)
                                        }
                                        if isSelected {
                                            if reduceMotion {
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .fill(Color.white.opacity(0.92))
                                            } else {
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .fill(Color.white.opacity(0.92))
                                                    .matchedGeometryEffect(id: "notchDayPill", in: dayPillNamespace)
                                            }
                                        }
                                    }
                                }
                            }
                            .buttonStyle(NotchTactileButtonStyle())
                            .accessibilityLabel(dayHeaderTitle(for: item))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }
                .frame(height: 24)

                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 0.5)

                // Vertically scrollable full-day event list with airy directional blur-glide transition
                let dir: CGFloat = model.daySlideDirection >= 0 ? 1 : -1
                let dayTransition: AnyTransition = reduceMotion
                    ? .opacity
                    : .notchDayGlide(direction: dir)

                Group {
                    if agenda.isEmpty {
                        Button {
                            SystemActions.openCalendarApp()
                            onCollapse()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "calendar")
                                    .font(.system(size: 12))
                                    .foregroundStyle(NotchInk.tertiary)
                                Text(appState.t(agenda.dayOffset == 0 ? "notch.calendar.empty" : "notch.calendar.day_empty"))
                                    .font(NotchType.caption)
                                    .foregroundStyle(NotchInk.secondary.opacity(0.78))
                                Spacer()
                            }
                            .padding(.horizontal, 6)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(HoverHighlightBackdrop(cornerRadius: 8, hoverColor: .white, hoverAlpha: 0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(NotchTactileButtonStyle(pressScale: 0.98))
                    } else {
                        ScrollView(.vertical, showsIndicators: true) {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(agenda.primaryEvents) { event in
                                    let isHero = (agenda.dayOffset == 0 && event.id == agenda.primaryEvents.first?.id)
                                    let isPastDay = (agenda.dayOffset < 0)
                                    agendaEventRow(event, now: now, isHero: isHero, isDimmed: isPastDay)
                                    if event.id != agenda.primaryEvents.last?.id {
                                        Rectangle()
                                            .fill(Color.white.opacity(0.06))
                                            .frame(height: 0.5)
                                            .padding(.leading, 12)
                                    }
                                }

                                if !agenda.completedEvents.isEmpty {
                                    HStack(spacing: 6) {
                                        Text(appState.t("notch.calendar.completed_divider"))
                                            .font(NotchType.micro)
                                            .foregroundStyle(NotchInk.tertiary)
                                        Rectangle()
                                            .fill(Color.white.opacity(0.08))
                                            .frame(height: 0.5)
                                    }
                                    .padding(.top, agenda.primaryEvents.isEmpty ? 0 : 4)

                                    ForEach(agenda.completedEvents) { event in
                                        agendaEventRow(event, now: now, isHero: false, isDimmed: true)
                                        if event.id != agenda.completedEvents.last?.id {
                                            Rectangle()
                                                .fill(Color.white.opacity(0.05))
                                                .frame(height: 0.5)
                                                .padding(.leading, 12)
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 1)
                            .padding(.trailing, 3)
                        }
                        .frame(height: model.expandedEventListHeight)
                    }
                }
                .id(agenda.dayOffset)
                .transition(dayTransition)
                .clipped()
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NotchSurface.cardFill)
        .overlay(
            NotchTopLitBorder(shape: RoundedRectangle(cornerRadius: 12, style: .continuous))
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    func agendaEventRow(_ event: CalendarEventSummary, now: Date, isHero: Bool, isDimmed: Bool) -> some View {
        let color = Color(red: event.colorRed, green: event.colorGreen, blue: event.colorBlue)
        let inProgress = !isDimmed && event.isInProgress(at: now)
        let minsUntil = event.minutesUntilStart(at: now)
        let isSoonToday = !isDimmed && !event.isAllDay && !inProgress && minsUntil > 0 && minsUntil <= 90
        let showJoin = !isDimmed && event.meetingURL != nil && event.endDate > now
        let hasTrailingCountdown = !showJoin && (inProgress || isSoonToday)

        HStack(spacing: 9) {
            Button {
                SystemActions.openCalendarApp()
                onCollapse()
            } label: {
                HStack(spacing: 9) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color.opacity(isDimmed ? 0.50 : 1.0))
                        .frame(width: isHero ? 3.5 : 3.0, height: isHero ? 32 : 26)

                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(event.title)
                            .font(isHero ? NotchType.headline(for: appState.language) : NotchType.callout.weight(.medium))
                            .foregroundStyle(isDimmed ? NotchInk.tertiary : NotchInk.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(primaryEventSubtitle(event, now: now, omitCountdown: hasTrailingCountdown || isDimmed))
                            .font(NotchType.caption)
                            .foregroundStyle(isDimmed ? Color.white.opacity(0.34) : NotchInk.tertiary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(HoverHighlightBackdrop(cornerRadius: 8, hoverColor: .white, hoverAlpha: 0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .padding(.horizontal, -4)
            .buttonStyle(NotchTactileButtonStyle(pressScale: 0.98))

            if showJoin, let url = event.meetingURL {
                Button(appState.t("notch.calendar.join")) {
                    SystemActions.openURLString(url)
                    onCollapse()
                }
                .font(NotchType.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(
                    ZStack {
                        Capsule().fill(Color.accentColor.opacity(0.92))
                        HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.16)
                    }
                )
                .clipShape(Capsule())
                .buttonStyle(NotchTactileButtonStyle())
            } else if inProgress {
                ZStack {
                    ScheduleCountdownRing(
                        remainingFraction: event.remainingFraction(at: now),
                        color: color,
                        size: isHero ? 36 : 32,
                        lineWidth: isHero ? 2.5 : 2.2
                    )
                    Text(verbatim: event.compactRemainingLabel(at: now, language: appState.language))
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.94))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(width: isHero ? 28 : 24)
                }
            } else if isSoonToday {
                let mins = max(1, minsUntil)
                Text(verbatim: SaumFormat.compactCountdown(minutes: mins, language: appState.language))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(color)
                    .monospacedDigit()
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(color.opacity(0.18))
                    .clipShape(Capsule())
            }
        }
        .padding(.vertical, isHero ? 2 : 1)
    }

    var resolvedSevenDayAgendas: [NotchDayAgenda] {
        if !model.dayAgendas.isEmpty {
            return model.dayAgendas
        }
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: model.clockTick)
        return NotchSchedulePlanner.defaultDayOffsetRange.map { offset in
            let date = cal.date(byAdding: .day, value: offset, to: todayStart) ?? todayStart
            return NotchDayAgenda(dayOffset: offset, date: date, primaryEvents: [], completedEvents: [])
        }
    }

    // MARK: - Formatting Helpers

    static let cachedTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static let cachedZhShortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh-Hans")
        f.setLocalizedDateFormatFromTemplate("MMMd EEE")
        return f
    }()

    static let cachedEnShortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en")
        f.setLocalizedDateFormatFromTemplate("MMMd EEE")
        return f
    }()

    static let cachedZhWeekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh-Hans")
        f.setLocalizedDateFormatFromTemplate("EEE")
        return f
    }()

    static let cachedEnWeekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en")
        f.setLocalizedDateFormatFromTemplate("EEE")
        return f
    }()

    func dayHeaderTitle(for agenda: NotchDayAgenda) -> String {
        let isZh = AppLanguage.resolveCode(for: appState.language) == "zh-Hans"
        let weekday = (isZh ? Self.cachedZhWeekdayFormatter : Self.cachedEnWeekdayFormatter).string(from: agenda.date)
        switch agenda.dayOffset {
        case -1:
            return "\(appState.t("notch.calendar.day.yesterday")) · \(weekday)"
        case 0:
            return "\(appState.t("notch.calendar.day.today")) · \(weekday)"
        case 1:
            return "\(appState.t("notch.calendar.day.tomorrow")) · \(weekday)"
        default:
            let fmt = isZh ? Self.cachedZhShortDateFormatter : Self.cachedEnShortDateFormatter
            return fmt.string(from: agenda.date)
        }
    }

    var formattedShortDate: String {
        let code = AppLanguage.resolveCode(for: appState.language)
        let formatter = (code == "zh-Hans") ? Self.cachedZhShortDateFormatter : Self.cachedEnShortDateFormatter
        return formatter.string(from: model.clockTick)
    }

    var alertSummaryText: String {
        if appState.criticalAnomalyCount > 0 && appState.warningAnomalyCount > 0 {
            return "\(appState.f("health.critical_short_fmt", appState.criticalAnomalyCount)) · \(appState.f("health.warning_short_fmt", appState.warningAnomalyCount))"
        }
        if appState.criticalAnomalyCount > 0 {
            return appState.f("health.critical_count", appState.criticalAnomalyCount)
        }
        return appState.f("health.warning_count", appState.warningAnomalyCount)
    }

    var shelfActionTitle: String {
        if appState.prefs.menuBarShelfMode == .bartenderBar {
            return appState.t("notch.action.overflow_bar")
        }
        return appState.t(appState.isYieldingMenuBarSpace ? "settings.shelf.restore_now" : "notch.action.yield_bar")
    }

    func primaryEventSubtitle(_ event: CalendarEventSummary, now: Date, omitCountdown: Bool = false) -> String {
        let locSuffix = event.displayLocation.map { " · \($0)" } ?? ""
        if event.isAllDay {
            return appState.t("notch.calendar.all_day") + locSuffix
        }
        let range = "\(Self.cachedTimeFormatter.string(from: event.startDate))–\(Self.cachedTimeFormatter.string(from: event.endDate))"
        if omitCountdown {
            return range + locSuffix
        }
        if event.isInProgress(at: now) {
            let remText = SaumFormat.remainingMinutes(event.remainingSeconds(at: now), language: appState.language)
            return "\(range)\(locSuffix) · \(appState.f("notch.calendar.ends_in_fmt", remText))"
        }
        let mins = event.minutesUntilStart(at: now)
        if mins > 0 && mins <= 90 {
            return "\(range)\(locSuffix) · \(appState.f("notch.calendar.in_minutes_fmt", max(1, mins)))"
        }
        return range + locSuffix
    }
}
