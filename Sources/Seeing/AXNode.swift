import ApplicationServices
import Foundation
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

    /// What `decode` expects, in this order.
    static let attributes: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXRoleDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute, kAXIdentifierAttribute,
        "AXDOMClassList", kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute, kAXSelectedAttribute,
        "AXDOMIdentifier",
    ]

    func info() -> NodeInfo {
        var copied: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(
            element, Self.attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &copied)
        guard status == .success, let values = copied as? [AnyObject] else { return NodeInfo(isSubroleUnknown: true) }
        return Self.decode(values)
    }

    /// Turns the answer for `attributes` into a `NodeInfo`. An attribute that could not be read holds an error.
    static func decode(_ values: [AnyObject]) -> NodeInfo {
        guard values.count == attributes.count else { return NodeInfo(isSubroleUnknown: true) }
        var info = NodeInfo()
        info.role = values[0] as? String ?? ""
        info.subrole = values[1] as? String ?? ""
        // Without either of them a password field cannot be ruled out.
        info.isSubroleUnknown = values[0...1].contains(where: isUnreadable)
        // The texts that may name a password field: 2 to 8 and 13, but not the role description.
        info.isNameUnknown = ([2, 3] + Array(5...8) + [13]).contains { isUnreadable(values[$0]) }
        info.isIncomplete = values.contains(where: isUnreadable)
        info.title = values[2] as? String ?? ""
        info.detail = values[3] as? String ?? ""
        info.roleDescription = values[4] as? String ?? ""
        info.placeholder = values[5] as? String ?? ""
        info.help = values[6] as? String ?? ""
        info.hints = [values[7] as? String ?? ""] + (values[8] as? [String] ?? [])
            + [values[13] as? String ?? ""]
        var origin = CGPoint.zero
        var size = CGSize.zero
        if read(values[9], .cgPoint, into: &origin), read(values[10], .cgSize, into: &size) {
            // Accessibility positions are already global points from the top-left.
            info.frame = ScreenRect(x: origin.x, y: origin.y, width: size.width, height: size.height)
        }
        info.isEnabled = values[11] as? Bool ?? true
        info.isSelected = values[12] as? Bool ?? false
        return info
    }

    func value(isText: Bool) -> Reading<String> {
        switch copy(kAXValueAttribute) {
        case .value(let raw):
            return Self.text(from: raw, isText: isText)
        case .absent:
            return .absent
        case .failed:
            return .failed
        }
    }

    /// A value of another type is normal for a tab group, for example, but in a text field it must not look empty.
    static func text(from raw: AnyObject, isText: Bool) -> Reading<String> {
        if let text = raw as? String { return .value(text) }
        if let text = raw as? NSAttributedString { return .value(text.string) }
        if let number = raw as? NSNumber { return .value(number.stringValue) }
        return isText ? .failed : .absent
    }

    func children(role: String, limit: Int) -> ChildList<AXNode> {
        if role == "AXTable" || role == "AXOutline" {
            var rows = nodes(kAXVisibleRowsAttribute, from: 0, limit: limit + 1).cut(to: limit)
            if !rows.nodes.isEmpty {
                let header = node("AXHeader")
                if let found = header.found { rows.nodes.insert(found, at: 0) }
                if header.isFailed { rows.isIncomplete = true }
                return rows
            }
        }
        let first = nodes(kAXChildrenAttribute, from: 0, limit: limit)
        guard first.nodes.count >= limit else { return first }

        // A long list: prefer what is on screen, or else read both ends, since a chat is scrolled to the bottom.
        let visible = nodes("AXVisibleChildren", from: 0, limit: limit + 1).cut(to: limit)
        if !visible.nodes.isEmpty { return visible }
        var count: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &count) == .success
        else { return ChildList(nodes: first.nodes, isIncomplete: true) }
        guard count > limit else { return first }
        let ends = Self.ends(count: count, limit: limit)
        let last = nodes(kAXChildrenAttribute, from: ends.lastStart, limit: ends.lastCount)
        return ChildList(nodes: Array(first.nodes.prefix(ends.firstCount)) + last.nodes, isIncomplete: true)
    }

    /// Splits `limit` children between the start and the end of a list of `count`, which is longer than `limit`.
    static func ends(count: Int, limit: Int) -> (firstCount: Int, lastStart: Int, lastCount: Int) {
        let lastCount = limit - limit / 2
        return (limit / 2, count - lastCount, lastCount)
    }

    func parent() -> Reading<AXNode> {
        node(kAXParentAttribute)
    }

    func isSame(as other: AXNode) -> Bool {
        CFEqual(element, other.element)
    }

    func node(_ attribute: String) -> Reading<AXNode> {
        switch copy(attribute) {
        case .value(let raw):
            guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return .absent }
            return .value(AXNode(raw as! AXUIElement))
        case .absent:
            return .absent
        case .failed:
            return .failed
        }
    }

    func nodes(_ attribute: String, from start: Int, limit: Int) -> ChildList<AXNode> {
        var copied: CFArray?
        let status = AXUIElementCopyAttributeValues(element, attribute as CFString, start, limit, &copied)
        guard status == .success, let elements = copied as? [AXUIElement] else {
            // An element without children may answer with one of several errors, so only a lost answer counts as a failure.
            let isLost = status == .cannotComplete || status == .apiDisabled || status == .invalidUIElement
            return ChildList(isIncomplete: isLost)
        }
        return ChildList(nodes: elements.map { AXNode($0) })
    }

    private func copy(_ attribute: String) -> Reading<CFTypeRef> {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        if status == .success {
            guard let value else { return .absent }
            return .value(value)
        }
        return Self.meansAbsent(status) ? .absent : .failed
    }

    /// True for the errors that say "there is none" rather than "no answer".
    private static func meansAbsent(_ error: AXError) -> Bool {
        error == .noValue || error == .attributeUnsupported
    }

    private static func isUnreadable(_ value: AnyObject) -> Bool {
        error(in: value).map { !meansAbsent($0) } ?? false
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
