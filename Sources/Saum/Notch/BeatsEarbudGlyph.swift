import SwiftUI
import SaumCore

struct BeatsMark: Shape {
    static let gold = Color(red: 0.82, green: 0.66, blue: 0.44)

    func path(in rect: CGRect) -> Path {
        var path = Path(ellipseIn: CGRect(x: rect.minX, y: rect.maxY - rect.width, width: rect.width, height: rect.width))
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY - rect.width / 2))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        return path
    }
}

extension AirPodsVectorEarbud {
    func drawBeats(in context: GraphicsContext, size: CGSize) {
        var surface = context
        surface.scaleBy(x: size.width / 10, y: size.height / 10)
        let graphite = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [Color(white: 0.48), Color(white: 0.23), Color(white: 0.12)]),
            startPoint: .zero, endPoint: CGPoint(x: 5, y: 10)
        )
        func shell(_ path: Path, in layer: GraphicsContext) {
            layer.fill(path, with: graphite)
            layer.stroke(path, with: .color(.white.opacity(0.31)), lineWidth: 0.27)
        }
        func mark(_ layer: GraphicsContext, at center: CGPoint, width: CGFloat, gold: Bool = false) {
            var stamp = layer
            stamp.translateBy(x: center.x, y: center.y)
            if right { stamp.scaleBy(x: -1, y: 1) }
            let rect = CGRect(x: -width / 2, y: -width * 0.75, width: width, height: width * 1.5)
            stamp.stroke(BeatsMark().path(in: rect), with: .color(gold ? BeatsMark.gold : .white.opacity(0.9)), lineWidth: width * 0.24)
        }

        switch model {
        case .powerbeatsPro2:
            var hook = Path()
            hook.move(to: CGPoint(x: 5.5, y: 0.8))
            hook.addCurve(to: CGPoint(x: 9, y: 6), control1: CGPoint(x: 8, y: 1.3), control2: CGPoint(x: 9.8, y: 3.8))
            hook.addCurve(to: CGPoint(x: 3.5, y: 8.7), control1: CGPoint(x: 8.3, y: 8.6), control2: CGPoint(x: 5.4, y: 9.8))
            surface.stroke(hook, with: .color(Color(white: 0.39)), style: StrokeStyle(lineWidth: 1.12, lineCap: .round))
            var pod = surface
            pod.translateBy(x: 3.2, y: 5.1)
            pod.rotate(by: .degrees(-24))
            shell(Path(roundedRect: CGRect(x: -2.3, y: -3.9, width: 4.5, height: 7.6), cornerRadius: 2), in: pod)
            shell(Path(ellipseIn: CGRect(x: -1.7, y: -3.4, width: 4.6, height: 5.6)), in: pod)
            shell(Path(roundedRect: CGRect(x: -1.1, y: 1.1, width: 3.5, height: 3.1), cornerRadius: 1.3), in: pod)
        case .powerbeatsFit:
            shell(Path(ellipseIn: CGRect(x: 2.1, y: 4.1, width: 7.3, height: 5.6)), in: surface)
            var wing = Path()
            wing.move(to: CGPoint(x: 1.1, y: 6))
            wing.addCurve(to: CGPoint(x: 4.2, y: 1.4), control1: CGPoint(x: 1.8, y: 3.6), control2: CGPoint(x: 6.7, y: 3))
            wing.addCurve(to: CGPoint(x: 6.3, y: 1), control1: CGPoint(x: 2.9, y: 0.4), control2: CGPoint(x: 4.7, y: -0.2))
            wing.addCurve(to: CGPoint(x: 4, y: 9.5), control1: CGPoint(x: 8.2, y: 2.7), control2: CGPoint(x: 6.5, y: 8.7))
            wing.addCurve(to: CGPoint(x: 1.1, y: 6), control1: CGPoint(x: 1.4, y: 10.2), control2: CGPoint(x: 0.2, y: 8.4))
            shell(wing, in: surface)
            mark(surface, at: CGPoint(x: 2.6, y: 7.6), width: 1.45)
        default:
            let studio = model == .beatsStudioBudsPlus
            var pod = surface
            pod.translateBy(x: 5, y: 5)
            pod.rotate(by: .degrees(studio ? -15 : -39))
            shell(Path(roundedRect: CGRect(x: -3.9, y: -4, width: 7.8, height: 8.6), cornerRadius: 3.4), in: pod)
            let button = CGRect(x: -3.9, y: -4.4, width: 7.8, height: studio ? 3.7 : 4.5)
            shell(Path(roundedRect: button, cornerRadius: 1.9), in: pod)
            mark(pod, at: CGPoint(x: -1.8, y: button.midY), width: studio ? 1.26 : 1.7, gold: studio)
        }
    }
}
