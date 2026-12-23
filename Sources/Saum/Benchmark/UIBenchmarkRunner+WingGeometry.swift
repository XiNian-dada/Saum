import AppKit

extension UIBenchmarkRunner {
    /// Inspect the settled frame before adding the camera guide. The low threshold
    /// includes the stationary track of a progress arc, even while the arc rotates.
    func verifyCardWings(_ bitmap: NSBitmapImageRep, name: String, model: NotchIslandModel, cutout: CGRect, scale: CGFloat) {
        switch name {
        case "power_connected", "power_disconnected", "battery_limit", "battery_low", "keep_awake_low_battery",
             "bluetooth_keyboard", "bluetooth_mouse", "process_exited", "usb_drive_connecting", "usb_drive_mounted",
             "usb_eject", "usb_unsafe", "usb_iphone", "usb_ipad", "display_connect", "airpods_listening", "airpods",
             "airpods_max", "headphones", "weather_sunny", "weather_rain": break
        default: return
        }
        let width = (model.currentWidth - 2 * model.currentEarRadius) * scale
        let wing = (width - cutout.width) / 2
        guard wing > 0 else {
            log("CARD_WINGS card=\(name) compact=true")
            return
        }
        let leftWall = cutout.minX - wing
        let rightWall = cutout.maxX + wing
        let band = CGRect(x: leftWall, y: scale, width: width, height: cutout.height - 2 * scale).integral
        guard let image = bitmap.cgImage?.cropping(to: band),
              let rgb = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = rgb.data else {
            recordAssertionFailure("Cannot inspect the wing pixels for \(name)")
            return
        }
        rgb.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        func bounds(from start: CGFloat, to end: CGFloat) -> ClosedRange<CGFloat>? {
            let lower = max(0, Int(ceil(start - band.minX)))
            let upper = min(image.width, Int(floor(end - band.minX)))
            guard lower < upper else { return nil }
            func lit(_ x: Int) -> Bool {
                for y in 0..<image.height {
                    let i = y * rgb.bytesPerRow + x * 4
                    if max(bytes[i], bytes[i + 1], bytes[i + 2]) > 32 { return true }
                }
                return false
            }
            guard let first = (lower..<upper).first(where: lit), let last = (lower..<upper).last(where: lit) else { return nil }
            return (band.minX + CGFloat(first))...(band.minX + CGFloat(last + 1))
        }
        guard let left = bounds(from: leftWall, to: cutout.minX), let right = bounds(from: cutout.maxX, to: rightWall) else {
            recordAssertionFailure("Missing wing content for \(name)")
            return
        }
        let l = ((left.lowerBound + left.upperBound) / 2 - leftWall) / scale
        let r = (rightWall - (right.lowerBound + right.upperBound) / 2) / scale
        let inset = min(left.lowerBound - leftWall, rightWall - right.upperBound, cutout.minX - left.upperBound, right.lowerBound - cutout.maxX) / scale
        log(String(format: "CARD_WINGS card=%@ left=%.2f right=%.2f delta=%.2f minInset=%.2f", name, l, r, abs(l - r), inset))
        if abs(l - r) > 1.5 || inset < 3 {
            recordAssertionFailure("Unbalanced or clipped wing content for \(name)")
        }
    }
}
