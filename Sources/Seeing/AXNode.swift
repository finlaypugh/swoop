import ApplicationServices
import SwoopShared

/// An `ElementNode` backed by a live accessibility element.
struct AXNode: ElementNode {
    /// How long one request to another app may take before it is given up.
    static let messagingTimeout: Float = 0.25

    let element: AXUIElement

    init(_ element: AXUIElement) {
        self.element = element
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
    }

    private static let attributes: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXRoleDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute, kAXIdentifierAttribute,
        "AXDOMClassList", kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute,
    ]

    func info() -> NodeInfo {
        var copied: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(
            element, Self.attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &copied)
        guard status == .success, let values = copied as? [AnyObject], values.count == Self.attributes.count
        else { return NodeInfo(isSubroleUnknown: true) }

        var info = NodeInfo()
        info.role = values[0] as? String ?? ""
        info.subrole = values[1] as? String ?? ""
        if let error = Self.error(in: values[1]) {
            info.isSubroleUnknown = error != .noValue && error != .attributeUnsupported
        }
        info.title = values[2] as? String ?? ""
        info.detail = values[3] as? String ?? ""
        info.roleDescription = values[4] as? String ?? ""
        info.placeholder = values[5] as? String ?? ""
        info.help = values[6] as? String ?? ""
        info.hints = [values[7] as? String ?? ""] + (values[8] as? [String] ?? [])
        var origin = CGPoint.zero
        var size = CGSize.zero
        if Self.read(values[9], .cgPoint, into: &origin), Self.read(values[10], .cgSize, into: &size) {
            // Accessibility positions are already global points from the top-left.
            info.frame = ScreenRect(x: origin.x, y: origin.y, width: size.width, height: size.height)
        }
        info.isEnabled = values[11] as? Bool ?? true
        return info
    }

    func value() -> String? {
        let raw = copy(kAXValueAttribute)
        if let text = raw as? String { return text }
        if let number = raw as? NSNumber { return number.stringValue }
        return nil
    }

    func children(role: String, limit: Int) -> [AXNode] {
        if role == "AXTable" || role == "AXOutline" {
            let rows = nodes(kAXVisibleRowsAttribute, limit: limit)
            if !rows.isEmpty { return rows }
        }
        return nodes(kAXChildrenAttribute, limit: limit)
    }

    func parent() -> AXNode? {
        node(kAXParentAttribute)
    }

    func isSame(as other: AXNode) -> Bool {
        CFEqual(element, other.element)
    }

    func node(_ attribute: String) -> AXNode? {
        guard let raw = copy(attribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return AXNode(raw as! AXUIElement)
    }

    func nodes(_ attribute: String, limit: Int) -> [AXNode] {
        var copied: CFArray?
        let status = AXUIElementCopyAttributeValues(element, attribute as CFString, 0, limit, &copied)
        guard status == .success, let elements = copied as? [AXUIElement] else { return [] }
        return elements.map { AXNode($0) }
    }

    private func copy(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private static func error(in value: AnyObject) -> AXError? {
        var error = AXError.success
        return read(value, .axError, into: &error) ? error : nil
    }

    private static func read<T>(_ value: AnyObject, _ type: AXValueType, into result: inout T) -> Bool {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return false }
        let boxed = value as! AXValue
        guard AXValueGetType(boxed) == type else { return false }
        return withUnsafeMutablePointer(to: &result) { AXValueGetValue(boxed, type, $0) }
    }
}
