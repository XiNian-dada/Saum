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
        Button {
            if !reduceMotion {
                withAnimation(.easeOut(duration: 0.28)) { turns += 1 }
            }
            state.refreshAllNow()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.clockwise")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.readableSecondary)
                    .rotationEffect(.degrees(reduceMotion ? 0 : Double(turns) * 360))
                    .accessibilityLabel(state.t("header.refresh.help"))
                FooterTimestampLabel(state: state)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .interactiveRow()
        }
        .buttonStyle(.plain)
        .keyboardShortcut("r", modifiers: .command)
        .help(state.t("header.refresh.help"))
    }
}

struct PopoverPinButton: View {
    @Bindable var state: AppState
    @State private var pinned = false
    @State private var originalLevel: NSWindow.Level?

    var body: some View {
        Button {
            pinned.toggle()
            let popover = AppDelegate.sharedDelegate.popover
            popover?.behavior = pinned ? .applicationDefined : .transient
            let window = popover?.contentViewController?.view.window
            if pinned { originalLevel = window?.level }
            window?.level = pinned ? .floating : (originalLevel ?? .normal)
            if !pinned { popover?.performClose(nil) }
        } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.callout.weight(.medium))
                .foregroundStyle(pinned ? Color.accentColor : Color.readableSecondary)
                .popoverTool()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.string(pinned ? "header.unpin" : "header.pin", language: state.language))
        .help(L10n.string(pinned ? "header.unpin" : "header.pin", language: state.language))
        .onChange(of: state.isPopoverOpen) { _, open in
            if !open {
                pinned = false
                AppDelegate.sharedDelegate.popover?.behavior = .transient
                if let originalLevel {
                    AppDelegate.sharedDelegate.popover?.contentViewController?.view.window?.level = originalLevel
                }
                originalLevel = nil
            }
        }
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
