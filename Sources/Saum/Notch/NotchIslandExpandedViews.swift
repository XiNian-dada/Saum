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
                            .notchControlChrome(in: Capsule())
                        }
                        .buttonStyle(NotchTactileButtonStyle())
                        .help(appState.t("notch.action.open_saum"))
                    }

                    NotchCircleIconButton(
                        systemName: "gearshape",
                        helpText: appState.t("header.settings.help"),
                        action: onOpenSettings
                    )

                    NotchCircleIconButton(
                        systemName: "chevron.up",
                        fontSize: 10,
                        helpText: appState.t("notch.action.collapse"),
                        action: onCollapse
                    )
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
                    footerAudioControls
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
        let showMirror = mirrorController != nil
        let showScreenshot = appState.prefs.notchDropShelfEnabled
        let showIdleDropShelf = appState.prefs.notchDropShelfEnabled && model.dropShelfItems.isEmpty
        let showIdleKeepAwake = model.keepAwakeState == nil
        let showIdleTimer = model.activeTimer == nil

        if showMirror || showScreenshot || showIdleDropShelf || showIdleKeepAwake || showIdleTimer {
            HStack(spacing: 1) {
                if showMirror {
                    footerRailIconButton("person.crop.rectangle", help: appState.t("notch.mirror.open_help"), action: onOpenMirror)
                }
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

    func footerRailIconButton(_ symbolName: String, help: String, action: @escaping () -> Void) -> some View {
        NotchRailIconButton(symbolName: symbolName, help: help, action: action)
    }

    var footerAudioControls: some View {
        let activeOutputSymbol = model.audioRoutingSnapshot.outputDevices
            .first(where: \.isDefault)?.symbolName ?? "airplayaudio"
        let bench = previewMusic || isBenchMode
        return HStack(spacing: 4) {
            NotchAudioOutputMenuButton(
                activeSymbolName: activeOutputSymbol,
                helpText: appState.t("notch.audio.switch_output"),
                language: appState.language,
                isBenchMode: bench,
                devicesProvider: audioOutputDevicesProvider,
                onSelectDevice: onSelectAudioOutputDevice,
                onMenuPresentationChanged: onAudioOutputMenuPresentationChanged
            )
            NotchMicMuteButton(
                micState: model.audioRoutingSnapshot.micState,
                isMicActiveInUse: model.privacySensorSnapshot.microphoneActive,
                language: appState.language,
                isBenchMode: bench,
                onToggleMute: onToggleMicMute
            )
        }
        .fixedSize()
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
                    performNotchHaptic(.alignment, enabled: !previewMusic && !appState.suppressPreferencesPersistence)
                    onExtendTimer(5 * 60)
                } label: {
                    Text(verbatim: "+5")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.84))
                        .padding(.horizontal, 5)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14))
                        .background(Color.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(NotchTactileButtonStyle())
                .help(appState.t("notch.timer.add_5m"))
                .accessibilityLabel(appState.t("notch.timer.add_5m"))

                Button {
                    performNotchHaptic(.alignment, enabled: !previewMusic && !appState.suppressPreferencesPersistence)
                    onToggleTimerPause()
                } label: {
                    Image(systemName: timer.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .scaleEffect(0.84)
                        .foregroundStyle(NotchInk.secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 20, height: 20)
                        .background(HoverHighlightBackdrop(cornerRadius: 10, hoverColor: .white, hoverAlpha: 0.14))
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(NotchTactileButtonStyle())
                .help(appState.t(timer.isPaused ? "notch.timer.resume" : "notch.timer.pause"))

                Button {
                    performNotchHaptic(.alignment, enabled: !previewMusic && !appState.suppressPreferencesPersistence)
                    onCancelTimer()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .scaleEffect(0.82)
                        .foregroundStyle(NotchInk.secondary)
                        .frame(width: 20, height: 20)
                        .background(HoverHighlightBackdrop(cornerRadius: 10, hoverColor: .white, hoverAlpha: 0.14))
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
                    Button {
                        performNotchHaptic(.alignment, enabled: !previewMusic && !appState.suppressPreferencesPersistence)
                        onStopKeepAwake()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .scaleEffect(0.82)
                            .foregroundStyle(NotchInk.secondary)
                            .frame(width: 20, height: 20)
                            .background(HoverHighlightBackdrop(cornerRadius: 10, hoverColor: .white, hoverAlpha: 0.14))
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
    func keepAwakeContextMenu(for awake: KeepAwakeState) -> some View {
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

    func keepAwakePresetButton(_ title: String, action: @escaping () -> Void) -> some View {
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

}
