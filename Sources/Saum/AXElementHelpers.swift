import ApplicationServices
import CoreGraphics

/// Architecture: Centralizes typed Accessibility reads and per-element IPC budgets.
/// Performance: Deadline-driven traversal passes its remaining timeout instead of reopening a longer AX call.
/// Troubleshooting: A nil read indicates AX failure. Unsupported or empty child lists fall back to visible children.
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

    static func attributeValue(
        of element: AXUIElement,
        attribute: String,
        timeout: Float = defaultElementTimeout
    ) -> (status: AXError, value: CFTypeRef?) {
        stampTimeout(element, timeout)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return (status, value)
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        frame(of: element, timeout: defaultElementTimeout)
    }

    static func frame(of element: AXUIElement, timeout: Float) -> CGRect? {
        frame(of: element, timeoutForNextCall: { timeout })
    }

    static func frame(of element: AXUIElement, timeoutForNextCall: () -> Float?) -> CGRect? {
        guard let positionTimeout = timeoutForNextCall() else { return nil }
        let position = attributeValue(
            of: element,
            attribute: kAXPositionAttribute as String,
            timeout: positionTimeout
        )
        guard position.status == .success,
              let posRef = position.value,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              let sizeTimeout = timeoutForNextCall() else {
            return nil
        }
        let size = attributeValue(of: element, attribute: kAXSizeAttribute as String, timeout: sizeTimeout)
        guard size.status == .success,
              let sizeRef = size.value,
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(posRef, to: AXValue.self), .cgPoint, &pt),
              AXValueGetValue(unsafeDowncast(sizeRef, to: AXValue.self), .cgSize, &sz) else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        string(element, attribute, timeout: defaultElementTimeout)
    }

    static func string(_ element: AXUIElement, _ attribute: String, timeout: Float) -> String? {
        let result = attributeValue(of: element, attribute: attribute, timeout: timeout)
        return result.status == .success ? result.value as? String : nil
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        Self.element(element, attribute, timeout: defaultElementTimeout)
    }

    static func element(_ element: AXUIElement, _ attribute: String, timeout: Float) -> AXUIElement? {
        let result = attributeValue(of: element, attribute: attribute, timeout: timeout)
        guard result.status == .success,
              let value = result.value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return stampTimeout(unsafeDowncast(value, to: AXUIElement.self), timeout)
    }

    static func bool(_ element: AXUIElement, _ attribute: String, default fallback: Bool) -> Bool {
        bool(element, attribute, default: fallback, timeout: defaultElementTimeout)
    }

    static func bool(_ element: AXUIElement, _ attribute: String, default fallback: Bool, timeout: Float) -> Bool {
        let result = attributeValue(of: element, attribute: attribute, timeout: timeout)
        guard result.status == .success else { return fallback }
        return (result.value as? NSNumber)?.boolValue ?? fallback
    }

    static func children(
        of element: AXUIElement,
        timeout: Float = defaultElementTimeout,
        fallbackOnFailure: Bool = false
    ) -> [AXUIElement]? {
        children(of: element, timeoutForNextCall: { timeout }, fallbackOnFailure: fallbackOnFailure)
    }

    static func children(
        of element: AXUIElement,
        timeoutForNextCall: () -> Float?,
        fallbackOnFailure: Bool = false
    ) -> [AXUIElement]? {
        guard let timeout = timeoutForNextCall() else { return nil }
        let result = attributeValue(of: element, attribute: kAXChildrenAttribute as String, timeout: timeout)
        switch result.status {
        case .success:
            let children = result.value as? [AXUIElement] ?? []
            if !children.isEmpty { return children }
            return visibleChildren(of: element, timeoutForNextCall: timeoutForNextCall, defaultEmpty: true)
        case .attributeUnsupported, .noValue:
            return visibleChildren(of: element, timeoutForNextCall: timeoutForNextCall, defaultEmpty: true)
        default:
            return fallbackOnFailure
                ? visibleChildren(of: element, timeoutForNextCall: timeoutForNextCall, defaultEmpty: false)
                : nil
        }
    }

    private static func visibleChildren(
        of element: AXUIElement,
        timeoutForNextCall: () -> Float?,
        defaultEmpty: Bool
    ) -> [AXUIElement]? {
        guard let timeout = timeoutForNextCall() else { return nil }
        let result = attributeValue(of: element, attribute: kAXVisibleChildrenAttribute as String, timeout: timeout)
        switch result.status {
        case .success:
            return result.value as? [AXUIElement] ?? []
        case .attributeUnsupported, .noValue:
            return defaultEmpty ? [] : nil
        default:
            return nil
        }
    }
}
