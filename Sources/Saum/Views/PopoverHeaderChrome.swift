import AppKit
import SwiftUI
import SaumCore

extension View {
    func popoverTool() -> some View {
        frame(width: 28, height: 28)
            .background(HoverHighlightBackdrop(isCapsule: true, hoverAlpha: 0.09))
            .contentShape(Circle())
    }
}

struct PopoverRefreshButton: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turns = 0

    var body: some View {
        let help = state.t(state.showingCaches ? "caches.scan" : "header.refresh.help")
        Button {
            if !reduceMotion {
                withAnimation(.easeOut(duration: 0.28)) { turns += 1 }
            }
            state.refreshCurrentPage()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.clockwise")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.readableSecondary)
                    .rotationEffect(.degrees(reduceMotion ? 0 : Double(turns) * 360))
                    .accessibilityLabel(help)
                FooterTimestampLabel(state: state)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .interactiveRow()
        }
        .buttonStyle(.plain)
        .disabled(state.showingCaches && state.isScanningCaches)
        .keyboardShortcut("r", modifiers: .command)
        .help(help)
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
                .font(.callout.weight(.medium))
                .foregroundStyle(pinned ? Color.accentColor : Color.readableSecondary)
                .popoverTool()
        }
        .buttonStyle(.plain)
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
