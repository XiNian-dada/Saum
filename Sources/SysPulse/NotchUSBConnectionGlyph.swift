import SwiftUI

/// The cable and socket keep their positions across hardware identification and volume mount.
struct NotchUSBConnectionGlyph: View {
    let storage: Bool
    let ready: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var seated = false

    var body: some View {
        ZStack(alignment: .leading) {
            if storage {
                Image(systemName: "externaldrive")
                    .font(.system(size: 15, weight: .medium))
                    .offset(x: 10)
            } else {
                Path { socket in
                    socket.move(to: CGPoint(x: 21, y: 3))
                    socket.addLine(to: CGPoint(x: 24, y: 3))
                    socket.addQuadCurve(to: CGPoint(x: 26, y: 5), control: CGPoint(x: 26, y: 3))
                    socket.addLine(to: CGPoint(x: 26, y: 13))
                    socket.addQuadCurve(to: CGPoint(x: 24, y: 15), control: CGPoint(x: 26, y: 15))
                    socket.addLine(to: CGPoint(x: 21, y: 15))
                }
                .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }

            Image(systemName: "cable.connector.horizontal")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: storage ? 13 : 19, height: 10)
                .offset(x: (storage ? -1 : 5) - (seated || ready || reduceMotion ? 0 : 8), y: storage ? 3.5 : 0)
        }
        .frame(width: 32, height: 18, alignment: .leading)
        .onAppear {
            withAnimation(reduceMotion || ready ? nil : .spring(duration: 0.28, bounce: 0.12)) {
                seated = true
            }
        }
        .accessibilityHidden(true)
    }
}

/// A pending dot grows into both strokes of the confirmation mark inside the original ring.
struct NotchUSBConfirmationGlyph: View {
    let ready: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        // A card inserted into an already connected reader can arrive as a mount alone.
        let entering = !appeared && !reduceMotion
        let confirmed = ready && !entering
        let motion: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.29)
        ZStack {
            Circle()
                .inset(by: confirmed ? 3.5 : 0.7)
                .trim(from: confirmed ? 0 : 0.09, to: confirmed ? 1 : (entering ? 0.38 : 0.91))
                .stroke(style: StrokeStyle(lineWidth: confirmed ? 7 : 1.4, lineCap: .round))
                .rotationEffect(.degrees(confirmed ? -35 : (entering ? -155 : -90)))
                .foregroundStyle(confirmed ? Color.green : Color.secondary)
            USBConfirmationMark(progress: confirmed ? 1 : 0)
                .stroke(style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                .foregroundStyle(confirmed ? Color.black : Color.secondary)
        }
        .frame(width: 14, height: 14)
        .animation(motion, value: confirmed)
        .onAppear { withAnimation(motion) { appeared = true } }
        .accessibilityHidden(true)
    }
}

private struct USBConfirmationMark: Shape {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var check = Path()
        check.move(to: CGPoint(x: rect.width * 0.26, y: rect.height * 0.52))
        check.addLine(to: CGPoint(x: rect.width * 0.44, y: rect.height * 0.69))
        check.addLine(to: CGPoint(x: rect.width * 0.75, y: rect.height * 0.32))
        // A tiny rounded segment gives the resting dot the same stroke as the check.
        let drawn = check.trimmedPath(from: 0, to: max(0.001, progress))
        return drawn.offsetBy(dx: rect.width * 0.24 * (1 - progress), dy: 0)
    }
}
