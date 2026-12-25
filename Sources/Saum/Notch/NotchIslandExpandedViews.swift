import AppKit
import SwiftUI
import SaumCore

// Keep lighting inside the inner modules so the hardware cutout and shell stay black.
extension View {
    func notchGlassInset<S: InsettableShape>(in shape: S, fill: Color = NotchSurface.cardFill) -> some View {
        modifier(NotchGlassInset(shape: shape, fill: fill))
    }

    func notchInsetFocus<S: InsettableShape>(in shape: S) -> some View {
        modifier(NotchInsetFocus(shape: shape))
    }
}

private struct NotchGlassInset<S: InsettableShape>: ViewModifier {
    let shape: S
    let fill: Color
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content
            .background(fill, in: shape)
            .background {
                // Keep the foreground tint, including the opaque calendar Join color.
                if reduceTransparency { shape.fill(Color.black) }
            }
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(SaumSurface.increasedDarkRim, lineWidth: SaumStroke.increased)
                        .allowsHitTesting(false)
                } else {
                    NotchTopLitBorder(shape: shape, topOpacity: reduceTransparency ? 0.24 : 0.16, bottomOpacity: reduceTransparency ? 0.12 : 0.05)
                }
            }
    }
}

/// Follow the existing control's focus, keeping the indicator inside clipped cards and scroll views.
private struct NotchInsetFocus<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focusEffectDisabled()
            .focused($focused)
            .overlay {
                if focused {
                    let increased = contrast == .increased
                    shape.strokeBorder(Color.black, lineWidth: increased ? SaumStroke.ring : SaumStroke.focus)
                        .overlay(shape.strokeBorder(Color.white, lineWidth: increased ? SaumStroke.glyph : SaumStroke.regular))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// Expanded content anchors side controls to the hardware notch and reveals the agenda before the utility footer.
/// Troubleshooting: reduced motion disables wall fades while the same layout and actions remain available.
extension NotchIslandSurfaceView {
    // MARK: - Expanded Minimalist Peninsula (Hardware-Notch Flanking Header + Airy Content)

    var expandedContent: some View {
        let topBarHeight: CGFloat = model.hasHardwareNotch ? max(model.notchHeight, 32) : 30
        let allowWallFade = !reduceMotion
        let horizontalInset = earRadius + 12
        let notchClearanceWidth = model.hasHardwareNotch ? model.notchWidth + 10 : 8
        let sideContentWidth = max(0, (model.currentWidth - 2 * horizontalInset - notchClearanceWidth) / 2)
        let battery = appState.prefs.notchShowSystemPulse ? appState.battery : nil
        // At the canvas width limit, reserve two 28 pt targets and 62 pt for the full battery pill.
        let batteryFitsInEar = sideContentWidth >= 118

        return VStack(alignment: .leading, spacing: 9) {
            // Tier 1: Flanking the hardware notch directly in the top-left & top-right ears (zero wasted top void)
            HStack(spacing: 0) {
                // Top-Left Ear: Persistent Privacy Indicator + Active Focus pill or concise date
                HStack(spacing: 5) {
                    let privacySnap = model.privacySensorSnapshot
                    if privacySnap.screenRecordingActive {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(SaumPalette.screenRecordingInUse.gradient)
                                .frame(width: 6, height: 6)
                            Text(appState.t("notch.privacy.state.recording"))
                                .font(NotchType.micro)
                                .foregroundStyle(SaumPalette.screenRecordingInUse)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .notchGlassInset(in: Capsule(), fill: SaumPalette.screenRecordingInUse.opacity(0.15))
                        .help(appState.t("notch.privacy.screen_active"))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(appState.t("notch.privacy.screen_active"))
                    }

                    expandedCameraMicDots(privacySnap)

                    expandedFocusStatus(isScreenRecording: privacySnap.screenRecordingActive)
                }
                .frame(width: sideContentWidth, alignment: .leading)

                Spacer()
                    .frame(width: notchClearanceWidth)

                // Top-Right Ear: Battery pill + Settings + Collapse
                // Each circular button already includes a 3 pt hit margin around its visible edge.
                HStack(spacing: 0) {
                    if batteryFitsInEar, let battery {
                        expandedBatteryButton(battery)
                    }

                    NotchCircleIconButton(
                        systemName: "gearshape",
                        helpText: appState.t("header.settings.help"),
                        action: actions.handler(.openSettings)
                    )
                    .notchInsetFocus(in: Circle())

                    NotchCircleIconButton(
                        systemName: "chevron.up",
                        fontSize: 10,
                        helpText: appState.t("notch.action.collapse"),
                        action: actions.handler(.collapse)
                    )
                    .notchInsetFocus(in: Circle())
                }
                .frame(width: sideContentWidth, alignment: .trailing)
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
                if !batteryFitsInEar, let battery {
                    expandedBatteryButton(battery)
                } else {
                    footerStatusButton()
                }

                Spacer(minLength: 4)

                let hidingSecondaryFooterControls = model.showTimerPresetBar || model.showKeepAwakePresetBar
                if !hidingSecondaryFooterControls, let track = model.nowPlayingTrack {
                    let musicTint = Color(nsColor: model.nowPlayingAccentColor)
                    Button(action: actions.handler(.openNowPlaying)) {
                        HStack(spacing: 4) {
                            Image(systemName: track.source.symbolName)
                                .font(NotchType.micro)
                                .foregroundStyle(musicTint)
                            NotchMiniSpectrumView(
                                tint: model.nowPlayingAccentColor,
                                isPlaying: track.isPlaying,
                                reduceMotion: reduceMotion,
                                barWidth: 1.8,
                                spacing: 2,
                                maxHeight: 10
                            )
                            .frame(width: 13, height: 11)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.14))
                        .notchGlassInset(in: Capsule(), fill: musicTint.opacity(0.16))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .notchInsetFocus(in: Capsule())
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
        .padding(.horizontal, horizontalInset)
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
    private func expandedFocusStatus(isScreenRecording: Bool) -> some View {
        let tint = NotchIslandController.color(for: model.focusState.tint)
        if isScreenRecording {
            if model.focusState.isActive {
                Image(systemName: model.focusState.symbolName)
                    .symbolRenderingMode(.monochrome)
                    .font(NotchType.micro)
                    .foregroundStyle(tint)
                    .frame(width: 20, height: 20)
                    .notchGlassInset(in: Circle(), fill: tint.opacity(0.16))
                    .help(model.focusState.displayName)
            }
        } else if model.focusState.isActive {
            let name = Text(model.focusState.displayName)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    Image(systemName: model.focusState.symbolName)
                        .symbolRenderingMode(.monochrome)
                        .font(NotchType.micro)
                    name.font(NotchType.captionSemibold)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .notchGlassInset(in: Capsule(), fill: tint.opacity(0.16))

                name.font(NotchType.micro)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(tint)
        } else {
            Text(formattedShortDate)
                .font(NotchType.caption)
                .monospacedDigit()
                .foregroundStyle(NotchInk.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private func expandedBatteryButton(_ bat: BatteryTelemetry) -> some View {
        let batteryState = MenuBarReading.batteryState(
            for: bat,
            isDischargeActive: appState.isDischargeActive,
            chargeLimitEnabled: appState.prefs.chargeLimitEnabled
        )
        let batteryItem = MenuBarReading.battery(bat.chargePercent, batteryState)
            .item(icon: appState.prefs.menuBarIcons[.battery])
        let batteryGlyph = MenuBarRenderer.darkNotchGlyph(batteryItem, scale: displayScale)
        return Button(action: actions.handler(.openMainPopover)) {
            HStack(spacing: 2) {
                Image(nsImage: batteryGlyph)
                    .interpolation(.high)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 17, height: 13)
                    .opacity(batteryItem.symbolTone == .monochrome ? 0.88 : 1.0)
                Text("\(bat.chargePercent)%")
                    .font(NotchType.caption)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(NotchInk.secondary)
                    .appleNumericRoll(value: Double(bat.chargePercent))
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .fixedSize(horizontal: true, vertical: false)
            .notchControlChrome(in: Capsule())
        }
        .buttonStyle(NotchTactileButtonStyle())
        .notchInsetFocus(in: Capsule())
        .help(appState.t("notch.action.open_saum"))
    }

    private func footerStatusButton() -> some View {
        return Button(action: actions.handler(.openMainPopover)) {
            HStack(spacing: 5) {
                Image(systemName: "waveform.path.ecg")
                    .font(NotchType.caption)
                    .foregroundStyle(NotchInk.secondary.opacity(0.85))
                Text(appState.t("notch.action.open_saum"))
                    .font(NotchType.caption)
                    .foregroundStyle(NotchInk.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background {
                HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.10)
            }
            .clipShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(NotchTactileButtonStyle())
        .notchInsetFocus(in: Capsule())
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
                        .fill(SaumPalette.cameraInUse.gradient)
                        .frame(width: 6.5, height: 6.5)
                }
                if privacySnap.microphoneActive {
                    Circle()
                        .fill(SaumPalette.microphoneInUse.gradient)
                        .frame(width: 6.5, height: 6.5)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .help(helpText)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(helpText)
        }
    }

    var footerSubBarTransition: AnyTransition {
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
                        Button(action: actions.handler(.triggerMenuBarShelf)) {
                            Label(shelfActionTitle, systemImage: appState.prefs.menuBarShelfMode == .bartenderBar ? "menubar.dock.rectangle" : "arrow.left.to.line")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(NotchType.captionSemibold)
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
                .notchInsetFocus(in: Capsule())
                .help(appState.t("footer.more"))
                .accessibilityLabel(appState.t("footer.more"))
            }
        }
        .padding(.horizontal, 2)
        .frame(minHeight: 28)
        .background {
            Color.clear
                .notchGlassInset(in: Capsule(), fill: NotchSurface.tileFill)
                .frame(height: 22)
                .allowsHitTesting(false)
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
        case .mirror: actions.handler(.openMirror)
        case .screenshot: actions.handler(.captureScreenshot)
        case .shelf: actions.handler(.openDropShelf)
        case .keepAwake: actions.handler(.toggleKeepAwakePresets)
        case .timer: actions.handler(.toggleTimerPresets)
        case .cleaning: actions.handler(.startCleaningMode)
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
            .notchInsetFocus(in: Capsule())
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
                onSelectDevice: { actions.send(.selectAudioOutputDevice($0)) },
                onMenuPresentationChanged: { actions.send(.audioOutputMenuPresentationChanged($0)) }
            )
            .notchInsetFocus(in: Circle())
            NotchMicMuteButton(
                micState: model.audioRoutingSnapshot.micState,
                isMicActiveInUse: model.privacySensorSnapshot.microphoneActive,
                language: appState.language,
                isBenchMode: bench,
                onToggleMute: actions.handler(.toggleMicMute)
            )
            .notchInsetFocus(in: Circle())
        }
        .fixedSize()
    }
}

private struct FooterCapsuleHitShape: ViewModifier {
    let isEnabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content.contentShape(Capsule())
        } else {
            content
        }
    }
}
