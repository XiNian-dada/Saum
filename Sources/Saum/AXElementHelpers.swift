import ApplicationServices
import CoreGraphics

enum AXElementHelpers {
    static let defaultElementTimeout: Float = 0.08
    private static let defaultSystemWideTimeout: Float = 0.12
    private static let systemWideTimeoutLatch: Bool = {
        _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), defaultSystemWideTimeout)
        return true
    }()

    static func ensureSystemWideTimeout(_ seconds: Float = 0.12) {
        _ = systemWideTimeoutLatch
        if seconds != defaultSystemWideTimeout {
            _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), seconds)
        }
    }

    @discardableResult
    static func stampTimeout(_ element: AXUIElement, _ seconds: Float = defaultElementTimeout) -> AXUIElement {
        _ = systemWideTimeoutLatch
        _ = AXUIElementSetMessagingTimeout(element, seconds)
        return element
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        frame(of: element, timeout: defaultElementTimeout)
    }

    static func frame(of element: AXUIElement, timeout: Float) -> CGRect? {
        stampTimeout(element, timeout)
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz) else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        string(element, attribute, timeout: defaultElementTimeout)
    }

    static func string(_ element: AXUIElement, _ attribute: String, timeout: Float) -> String? {
        stampTimeout(element, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        Self.element(element, attribute, timeout: defaultElementTimeout)
    }

    static func element(_ element: AXUIElement, _ attribute: String, timeout: Float) -> AXUIElement? {
        stampTimeout(element, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return stampTimeout(value as! AXUIElement, timeout)
    }

    static func bool(_ element: AXUIElement, _ attribute: String, default fallback: Bool) -> Bool {
        bool(element, attribute, default: fallback, timeout: defaultElementTimeout)
    }

    static func bool(_ element: AXUIElement, _ attribute: String, default fallback: Bool, timeout: Float) -> Bool {
        stampTimeout(element, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return fallback }
        return (value as? NSNumber)?.boolValue ?? fallback
    }
}
