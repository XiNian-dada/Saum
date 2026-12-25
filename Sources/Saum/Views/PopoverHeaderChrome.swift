import AppKit
import SwiftUI
import SaumCore

extension View {
    func popoverTool(active: Bool = false) -> some View {
        modifier(PopoverToolChrome(active: active))
    }
}

private struct PopoverToolChrome: ViewModifier {
    let active: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let increased = contrast == .increased
        let ink = increased ? Color.primary : (active ? Color.accentColor : Color.primary.opacity(0.8))
        content
            .font(.callout.weight(.medium))
            .foregroundStyle(ink)
            .frame(width: 28, height: 28)
            .background(HoverHighlightBackdrop(isCapsule: true, hoverAlpha: increased ? 0.18 : 0.09))
            .contentShape(Rectangle())
    }
}

struct PopoverRefreshButton: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var turns = 0

    var body: some View {
        let help = state.t(state.showingCaches ? "caches.scan" : "header.refresh.help")
        let timestamp = timestampLabel
        let increased = contrast == .increased
        Button {
            if !reduceMotion { turns += 1 }
            state.refreshCurrentPage()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.clockwise")
                    .font(.callout.weight(.medium))
                    .rotationEffect(.degrees(Double(turns) * 360))
                    .animation(reduceMotion ? nil : SaumMotion.swiftEase, value: turns)
                    .id(reduceMotion)
                    .accessibilityHidden(true)
                Text(timestamp)
                    .font(.subheadline)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .foregroundStyle(increased ? Color.primary : Color.primary.opacity(0.8))
            .padding(.horizontal, 6)
            .frame(height: 28)
            .background(HoverHighlightBackdrop(isCapsule: true, hoverAlpha: increased ? 0.18 : 0.09))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(state.showingCaches && state.isScanningCaches)
        .keyboardShortcut("r", modifiers: .command)
        .accessibilityLabel(help)
        .accessibilityValue(timestamp)
        .help(help)
    }

    private var timestamp: Date? {
        switch state.selectedTab {
        case .processes: return state.lastFullProcessSampleAt
        case .startup: return state.lastStartupAuditAt
        case .ports:
            switch state.activePortsSection {
            case .ports: return state.lastPortsAuditAt
            case .logs: return state.lastLogsAuditAt
            case .caches: return state.lastCacheAuditAt
            }
        default: return state.lastUpdated
        }
    }

    private var timestampLabel: String {
        if state.showingCaches && state.isScanningCaches { return state.t("caches.scanning") }
        guard let updated = timestamp else {
            return state.t(state.showingCaches ? "caches.not_scanned" : "footer.sampling")
        }
        let key = state.showingCaches ? "caches.last_scan_fmt" : "footer.updated"
        return state.f(key, updated.formatted(date: .omitted, time: .standard))
    }
}

@MainActor
@Observable
final class PopoverPinState {
    @ObservationIgnored private weak var popover: NSPopover?
    @ObservationIgnored private weak var window: NSWindow?
    private var original: (behavior: NSPopover.Behavior, level: NSWindow.Level)?

    var isPinned: Bool { original != nil }

    func toggle(_ target: NSPopover?) {
        if isPinned {
            release()
            return
        }
        guard let target, target.isShown, let window = target.contentViewController?.view.window else { return }
        popover = target
        self.window = window
        original = (target.behavior, window.level)
        target.behavior = .applicationDefined
        window.level = .floating
    }

    func release() {
        guard let original else { return }
        popover?.behavior = original.behavior
        window?.level = original.level
        self.original = nil
        window = nil
        popover = nil
    }
}

struct PopoverPinButton: View {
    let state: AppState

    var body: some View {
        let pinned = state.popoverPin.isPinned
        Button {
            state.popoverPin.toggle(AppDelegate.sharedDelegate.popover)
        } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .popoverTool(active: pinned)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(pinned ? .isSelected : [])
        .accessibilityLabel(L10n.string(pinned ? "header.unpin" : "header.pin", language: state.language))
        .help(L10n.string(pinned ? "header.unpin" : "header.pin", language: state.language))
    }
}

struct DiagnosticCopyFeedbackReset: ViewModifier {
    @Binding var copied: Bool

    func body(content: Content) -> some View {
        content.task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .milliseconds(1800)) } catch { return }
            copied = false
        }
    }
}
