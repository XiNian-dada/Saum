import AppKit
import SwiftUI
import SaumCore

extension NotchIslandSurfaceView {
    // MARK: - Expanded Minimalist Peninsula (Hardware-Notch Flanking Header + Airy Content)

    var expandedContent: some View {
        let topBarHeight: CGFloat = model.hasHardwareNotch ? max(model.notchHeight, 32) : 30
        let allowWallFade = !reduceMotion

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
                                .minimumScaleFactor(0.88)
                        }
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3)
                        .background(SaumPalette.screenRecordingInUse.opacity(0.18))
                        .clipShape(Capsule())
                        .help(appState.t("notch.privacy.screen_active"))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(appState.t("notch.privacy.screen_active"))
                    }

                    expandedCameraMicDots(privacySnap)

                    if privacySnap.screenRecordingActive {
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
                    } else if model.focusState.isActive {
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
            if model.showCalendarSection {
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
                                .symbolEffect(.bounce, value: reduceMotion ? 0 : topAlert.id.hashValue)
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
                    .transition(footerSubBarTransition)
                }

                if !model.showTimerPresetBar {
                    footerKeepAwakeControl
                }

                if !model.showKeepAwakePresetBar {
                    footerTimerControl
                }

                if !hidingSecondaryFooterControls {
                    footerAudioControls
                        .transition(footerSubBarTransition)
                    footerUtilityRail
                        .transition(footerSubBarTransition)
                }
            }
            .frame(minHeight: 28)
            .modifier(NotchTierReveal(delay: SaumChoreography.footerDelay, offsetY: 4))
        }
        .padding(.horizontal, earRadius + 12)
        .padding(.bottom, 12)
        .frame(width: model.currentWidth, height: model.currentHeight, alignment: .topLeading)
        .visualEffect { content, proxy in
            let bounds = proxy.bounds(of: .named("notch.surface")) ?? CGRect(origin: .zero, size: proxy.size)
            let inset = max(0, (proxy.size.width - bounds.width) * 0.5)
            let room = max(0, bounds.height - 64)
            let opacity = min(max(0, 1 - inset / 18), min(1, room / 24))
            return content.opacity(allowWallFade ? opacity : 1)
        }
        .clipped()
    }

    @ViewBuilder
    private func expandedCameraMicDots(_ privacySnap: PrivacySensorSnapshot) -> some View {
        if privacySnap.cameraActive || privacySnap.microphoneActive {
            let helpText: String = switch (privacySnap.cameraActive, privacySnap.microphoneActive) {
            case (true, true):
                "\(appState.t("notch.privacy.dot.camera")) · \(appState.t("notch.privacy.dot.mic"))"
            case (true, false):
                appState.t("notch.privacy.dot.camera")
            case (false, _):
                appState.t("notch.privacy.dot.mic")
            }
            HStack(spacing: 4) {
                if privacySnap.cameraActive {
                    Circle()
                        .fill(SaumPalette.cameraInUse)
                        .frame(width: 6.5, height: 6.5)
                        .shadow(color: SaumPalette.cameraInUse.opacity(0.70), radius: 3)
                }
                if privacySnap.microphoneActive {
                    Circle()
                        .fill(SaumPalette.microphoneInUse)
                        .frame(width: 6.5, height: 6.5)
                        .shadow(color: SaumPalette.microphoneInUse.opacity(0.70), radius: 3)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .help(helpText)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(helpText)
        }
    }

    private var footerSubBarTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity
                    .combined(with: .scale(scale: 0.96, anchor: .trailing))
                    .animation(SaumMotion.Notch.content.delay(0.06)),
                removal: .opacity
                    .animation(SaumMotion.Notch.exit)
            )
    }

    var footerUtilityRail: some View {
        let pinned = appState.prefs.notchPinnedTools.filter(toolIsAvailable)
        let others = NotchRailTool.allCases.filter { toolIsAvailable($0) && !pinned.contains($0) }
        return HStack(spacing: 1) {
            ForEach(pinned, id: \.self) { tool in
                pinnedButton(tool)
            }
            if !others.isEmpty || appState.prefs.menuBarShelfMode != .off {
                Menu {
                    ForEach(others, id: \.self) { tool in
                        Button(action: toolAction(tool)) {
                            Label(toolTitle(tool), systemImage: tool.symbol)
                        }
                    }
                    if appState.prefs.menuBarShelfMode != .off {
                        Button(action: onTriggerMenuBarShelf) {
                            Label(shelfActionTitle, systemImage: appState.prefs.menuBarShelfMode == .bartenderBar ? "menubar.dock.rectangle" : "arrow.left.to.line")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NotchInk.secondary)
                        .frame(width: 26, height: 22)
                        .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12))
                        .clipShape(Capsule())
                        .frame(minWidth: 28, minHeight: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
                .help(appState.t("footer.more"))
                .accessibilityLabel(appState.t("footer.more"))
            }
        }
        .padding(.horizontal, 2)
        .frame(minHeight: 28)
        .background {
            Capsule()
                .fill(NotchSurface.controlFill)
                .overlay(NotchTopLitBorder(shape: Capsule(), topOpacity: NotchSurface.controlTopRimOpacity, bottomOpacity: NotchSurface.controlBottomRimOpacity))
                .frame(height: 22)
        }
        .fixedSize()
    }

    private func toolIsAvailable(_ tool: NotchRailTool) -> Bool {
        switch tool {
        case .mirror: mirrorController != nil
        case .screenshot, .shelf: appState.prefs.notchDropShelfEnabled
        case .keepAwake: model.keepAwakeState == nil
        case .timer: model.activeTimer == nil
        case .cleaning: !isBenchMode && !appState.suppressPreferencesPersistence
        }
    }

    private func toolAction(_ tool: NotchRailTool) -> () -> Void {
        switch tool {
        case .mirror: onOpenMirror
        case .screenshot: onCaptureScreenshot
        case .shelf: onOpenDropShelf
        case .keepAwake: onToggleKeepAwakePresets
        case .timer: onToggleTimerPresets
        case .cleaning: onStartCleaningMode
        }
    }

    private func toolTitle(_ tool: NotchRailTool) -> String {
        let title = appState.t(tool.titleKey)
        switch tool {
        case .timer: return appState.t("notch.timer.start_help")
        case .keepAwake: return appState.t("keep_awake.start_help")
        case .shelf:
            return model.dropShelfItems.isEmpty ? title : "\(title) (\(model.dropShelfItems.count))"
        default: return title
        }
    }

    private func pinnedButton(_ tool: NotchRailTool) -> some View {
        let symbol = tool == .shelf && !model.dropShelfItems.isEmpty ? "tray.full.fill" : tool.symbol
        return NotchRailIconButton(symbolName: symbol, help: toolTitle(tool), action: toolAction(tool))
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
        let amber = SaumPalette.warning
        if let timer = model.activeTimer {
            let tint = timer.isBreak ? SaumPalette.normal : amber
            ViewThatFits(in: .horizontal) {
                fullTimerControls(timer, tint: tint)
                Menu {
                    Button(appState.t(timer.isPaused ? "notch.timer.resume" : "notch.timer.pause"), action: onToggleTimerPause)
                    timerAdjustments(timer)
                    Divider()
                    Button(appState.t("notch.timer.cancel"), action: onCancelTimer)
                } label: {
                    Text(verbatim: timer.formattedClock(at: model.clockTick))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .fixedSize()
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 6)
                .frame(height: 22)
                .background(tint.opacity(0.16), in: Capsule())
                .accessibilityLabel(appState.t(NotchRailTool.timer.titleKey))
                .accessibilityValue(timer.formattedClock(at: model.clockTick))
            }
            .transition(footerSubBarTransition)
        } else if model.showTimerPresetBar {
            let presets = UserPreferences.sanitizedFocusTimerPresets(appState.prefs.focusTimerPresetsMinutes)
            HStack(spacing: 4) {
                ForEach(0..<presets.count, id: \.self) { index in
                    let mins = presets[index]
                    footerPresetPill(appState.f("notch.timer.preset_fmt", mins), tint: amber) {
                        onStartTimer(TimeInterval(mins * 60), false)
                    }
                }
                footerPresetCloseButton(action: onToggleTimerPresets)
            }
            .transition(footerSubBarTransition)
        }
    }

    private func fullTimerControls(_ timer: NotchTimerState, tint: Color) -> some View {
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
                    .frame(minWidth: 22, minHeight: 22)
                    .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14))
                    .background(Color.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(NotchTactileButtonStyle())
            .help(appState.t("notch.timer.add_5m"))
            .accessibilityLabel(appState.t("notch.timer.add_5m"))

            Button {
                onToggleTimerPause()
            } label: {
                Image(systemName: timer.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .scaleEffect(0.84)
                    .foregroundStyle(NotchInk.secondary)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .frame(width: 22, height: 22)
                    .contentShape(Circle())
                    .background(HoverHighlightBackdrop(cornerRadius: 10, hoverColor: .white, hoverAlpha: 0.14))
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(NotchTactileButtonStyle())
            .help(appState.t(timer.isPaused ? "notch.timer.resume" : "notch.timer.pause"))

            Button {
                onCancelTimer()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .scaleEffect(0.82)
                    .foregroundStyle(NotchInk.secondary)
                    .frame(width: 22, height: 22)
                    .background(HoverHighlightBackdrop(cornerRadius: 10, hoverColor: .white, hoverAlpha: 0.14))
                    .background(Color.white.opacity(0.10), in: Circle())
                    .frame(minWidth: 26, minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(NotchTactileButtonStyle())
            .help(appState.t("notch.timer.cancel"))
        }
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .background {
            Capsule()
                .fill(tint.opacity(0.16))
                .overlay(Capsule().strokeBorder(tint.opacity(0.32), lineWidth: 0.5))
                .frame(height: 26)
        }
        .fixedSize()
        .contextMenu { timerAdjustments(timer) }
    }

    @ViewBuilder
    private func timerAdjustments(_ timer: NotchTimerState) -> some View {
        Button(appState.f("notch.timer.adjust_plus_fmt", 1)) { onExtendTimer(60) }
        Button(appState.f("notch.timer.adjust_plus_fmt", 5)) { onExtendTimer(5 * 60) }
        Button(appState.f("notch.timer.adjust_plus_fmt", 10)) { onExtendTimer(10 * 60) }
        Divider()
        Button(appState.f("notch.timer.adjust_minus_fmt", 1)) { onExtendTimer(-60) }
            .disabled(timer.remainingSeconds(at: model.clockTick) <= 60)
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
                        .frame(width: 22, height: 22)
                        .background(warmGold.opacity(0.18), in: Capsule())
                        .overlay(Capsule().strokeBorder(warmGold.opacity(0.36), lineWidth: 0.5))
                        .frame(minWidth: 28, minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(NotchTactileButtonStyle())
                .help("\(statusTip) (\(appState.t("keep_awake.stop")))")
                .accessibilityLabel("\(statusTip) \(appState.t("keep_awake.stop"))")
                .contextMenu {
                    keepAwakeContextMenu(for: awake)
                }
                .transition(footerSubBarTransition)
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
                        onStopKeepAwake()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .scaleEffect(0.82)
                            .foregroundStyle(NotchInk.secondary)
                            .frame(width: 22, height: 22)
                            .background(HoverHighlightBackdrop(cornerRadius: 10, hoverColor: .white, hoverAlpha: 0.14))
                            .background(Color.white.opacity(0.10), in: Circle())
                            .frame(minWidth: 28, minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .help(appState.t("keep_awake.stop"))
                }
                .padding(.leading, 8)
                .padding(.trailing, 4)
                .background {
                    Capsule()
                        .fill(warmGold.opacity(0.16))
                        .overlay(Capsule().strokeBorder(warmGold.opacity(0.34), lineWidth: 0.5))
                        .frame(height: 26)
                }
                .fixedSize()
                .help(statusTip)
                .contextMenu {
                    keepAwakeContextMenu(for: awake)
                }
                .transition(footerSubBarTransition)
            }
        } else if model.showKeepAwakePresetBar {
            HStack(spacing: 4) {
                footerPresetPill(appState.t("keep_awake.preset.short_30m"), tint: warmGold) { onStartKeepAwakeTimed(30 * 60) }
                footerPresetPill(appState.t("keep_awake.preset.short_1h"), tint: warmGold) { onStartKeepAwakeTimed(60 * 60) }
                footerPresetPill(appState.t("keep_awake.preset.short_indef"), tint: warmGold) { onStartKeepAwakeIndefinite() }
                footerPresetCloseButton(action: onToggleKeepAwakePresets)
            }
            .transition(footerSubBarTransition)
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

    func footerPresetPill(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.90))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(
                    ZStack {
                        Capsule().fill(tint.opacity(0.18))
                        HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.16)
                    }
                )
                .clipShape(Capsule())
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchTactileButtonStyle())
    }

    func footerPresetCloseButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .scaleEffect(0.84)
                .foregroundStyle(NotchInk.secondary)
                .frame(width: 22, height: 22)
                .background(
                    ZStack {
                        Circle().fill(NotchSurface.controlFill)
                        HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14)
                    }
                )
                .overlay(NotchTopLitBorder(shape: Circle(), topOpacity: NotchSurface.controlTopRimOpacity, bottomOpacity: NotchSurface.controlBottomRimOpacity))
                .clipShape(Circle())
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchTactileButtonStyle())
    }

}
