import AppKit
import SwiftUI
import SaumCore

struct MusicScrubGesture: ViewModifier {
    let width: CGFloat
    @Binding var fraction: Double?
    @Binding var hover: Double?
    let onSeek: (Double) -> Void
    @State private var position = MusicScrubPosition()
    @GestureState private var dragging = false

    func body(content: Content) -> some View {
        content.gesture(
            DragGesture(minimumDistance: 0)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { value in fraction = update(value) }
                .onEnded { value in
                    let target = update(value)
                    reset()
                    onSeek(target)
                }
        )
        .onChange(of: dragging) { _, active in
            if !active { reset() }
        }
        .onDisappear { reset() }
    }

    private func update(_ value: DragGesture.Value) -> Double {
        position.update(startX: value.startLocation.x, x: value.location.x, width: width,
                        drop: value.translation.height, option: NSEvent.modifierFlags.contains(.option))
    }

    private func reset() {
        position = MusicScrubPosition()
        fraction = nil
        hover = nil
    }
}
