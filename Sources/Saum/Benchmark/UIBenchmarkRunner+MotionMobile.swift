import AppKit
import SwiftUI
import SaumCore

@available(macOS 15.0, *)
extension UIBenchmarkRunner {
    func motionMobile() async {
        let controller = NotchIslandController(appState: appState, isEmbeddedShowcase: true)
        let view = controller.makeEmbeddedSurfaceView().frame(width: 544, height: 460, alignment: .top)
        let panel = motionPanel(view, width: 544, height: 460)
        defer {
            controller.teardownEmbeddedShowcase()
            panel.close()
        }

        controller.playEmbeddedShowcase(.usbDevice)
        controller.previewCollapse()
        await motionPause(420)

        let variants = USBConnectionNotice.AppleMobileDeviceVariant.allCases
        var steps: [MotionStep] = []

        for (index, variant) in variants.enumerated() {
            let name: String = switch variant {
            case .iPhoneClassic: "iPhone 8"
            case .iPhoneSE: "iPhone SE"
            case .iPhoneNotch: "iPhone 13"
            case .iPhoneDynamicIsland: "iPhone 16 Pro"
            case .iPadHomeButton: "iPad 9"
            case .iPadMini: "iPad mini"
            case .iPadPro: "iPad Pro"
            }
            let id = UInt64(0x4D4F_4249 + index)
            let category: USBConnectionNotice.AccessoryCategory = variant.isIPad ? .iPad : .iPhone
            let connected = USBConnectionNotice(
                id: id, name: name, kind: .accessory, category: category, mobileVariant: variant
            )
            let disconnected = USBConnectionNotice(
                id: id, name: name, kind: .disconnected, category: category, mobileVariant: variant
            )
            let label = variant.rawValue

            steps.append((420, "\(label)-connect", { controller.receiveUSBEvent(connected) }))
            steps.append((570, "\(label)-check-connect", {
                guard controller.model.phase == .usbConnection,
                      let actual = controller.model.usbNotice,
                      actual == connected,
                      actual.mobileVariant == variant,
                      actual.category == category else {
                    self.recordAssertionFailure("mobile \(label) connect notice mismatch")
                    return
                }
            }))
            steps.append((620, "\(label)-disconnect", { controller.receiveUSBEvent(disconnected) }))
            steps.append((570, "\(label)-check-disconnect", {
                guard controller.model.phase == .usbConnection,
                      let actual = controller.model.usbNotice,
                      actual == disconnected,
                      actual.mobileVariant == variant,
                      actual.category == category else {
                    self.recordAssertionFailure("mobile \(label) disconnect notice mismatch")
                    return
                }
            }))
            steps.append((450, "\(label)-collapse", { controller.previewCollapse() }))
        }

        await recordMotion("mobile", panel, steps)
    }
}
