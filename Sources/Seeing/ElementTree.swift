import SwoopShared

/// Everything about a node except its value, which is read separately so that secure values are never touched.
struct NodeInfo: Equatable, Sendable {
    var role = ""
    var subrole = ""
    /// True when the subrole could not be read, so the node cannot be ruled out as a password field.
    var isSubroleUnknown = false
    var title = ""
    var detail = ""
    var roleDescription = ""
    var placeholder = ""
    var help = ""
    /// Developer identifiers and web class names. Only used to spot terminals.
    var hints: [String] = []
    var frame: ScreenRect?
    var isEnabled = true
}

/// One node of an accessibility tree.
protocol ElementNode {
    func info() -> NodeInfo
    /// The node's value as text. Never called for secure nodes.
    func value() -> String?
    func children(role: String, limit: Int) -> [Self]
    func parent() -> Self?
    func isSame(as other: Self) -> Bool
}

/// Bounds on one traversal.
struct TreeLimits: Equatable, Sendable {
    var maxElements = 300
    var maxVisited = 2500
    var maxDepth = 60
    var maxChildren = 300
    var maxSeconds = 1.5
    var maxLabel = 200
    var maxValue = 500
}

/// The flattened elements of a window.
struct FlatTree: Equatable, Sendable {
    var elements: [UIElement] = []
    var focused: UIElement?
}

/// Turns an element tree into the flat, filtered list sent to the model.
struct ElementFlattener {
    var limits = TreeLimits()
    /// Monotonic time in seconds.
    var now: () -> Double

    private static let controlRoles: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXMenuItem", "AXMenuBarItem", "AXComboBox", "AXSlider", "AXDisclosureTriangle",
        "AXIncrementor", "AXColorWell", "AXSwitch",
    ]
    private static let textEntryRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]
    private static let terminalWords = ["terminal", "xterm", "shell", "console", "command line"]
    /// Narrower list for words found on a container, to avoid marking unrelated text fields.
    private static let containerWords = ["terminal", "xterm", "command line"]

    private struct Walk<Node: ElementNode> {
        var tree = FlatTree()
        var visited = 0
        var deadline = 0.0
        var focusedNode: Node?
    }

    /// Flattens the trees under `window` (clipped to its frame) and `extraRoots` (not clipped).
    /// `focusedNode` is always reported in `focused`, even when it is left out of the list; it then has id 0.
    func flatten<Node: ElementNode>(window: Node?, extraRoots: [Node] = [], focusedNode: Node?) -> FlatTree {
        var walk = Walk<Node>(deadline: now() + limits.maxSeconds, focusedNode: focusedNode)
        if let window {
            visit(window, depth: 0, clip: window.info().frame, inTerminal: false, walk: &walk)
        }
        for root in extraRoots {
            visit(root, depth: 0, clip: nil, inTerminal: false, walk: &walk)
        }
        if walk.tree.focused == nil, let focusedNode {
            walk.tree.focused = element(
                for: focusedNode, info: focusedNode.info(), id: 0, inTerminal: hasTerminalAncestor(focusedNode))
        }
        return walk.tree
    }

    private func visit<Node: ElementNode>(
        _ node: Node, depth: Int, clip: ScreenRect?, inTerminal: Bool, walk: inout Walk<Node>
    ) {
        guard depth <= limits.maxDepth,
              walk.visited < limits.maxVisited,
              walk.tree.elements.count < limits.maxElements,
              now() < walk.deadline
        else { return }
        walk.visited += 1

        let info = node.info()
        let isFocused = walk.focusedNode.map { node.isSame(as: $0) } ?? false
        let isSecure = Self.isSecure(info)
        if isShown(info.frame, clip: clip) {
            let candidate = element(
                for: node, info: info, id: walk.tree.elements.count + 1,
                inTerminal: inTerminal || (isFocused && hasTerminalAncestor(node)))
            let isInteresting = isSecure || isFocused || Self.controlRoles.contains(info.role)
                || !candidate.label.isEmpty || !(candidate.value ?? "").isEmpty
            // The window's title is reported on its own.
            if isInteresting, info.role != "AXWindow" || isFocused {
                walk.tree.elements.append(candidate)
                if isFocused { walk.tree.focused = candidate }
            }
        }

        // Whatever sits inside a secure field may echo what was typed into it.
        if isSecure { return }
        let marksTerminal = inTerminal || Self.marksTerminal(info)
        for child in node.children(role: info.role, limit: limits.maxChildren) {
            visit(child, depth: depth + 1, clip: clip, inTerminal: marksTerminal, walk: &walk)
        }
    }

    private func isShown(_ frame: ScreenRect?, clip: ScreenRect?) -> Bool {
        guard let frame, frame.width > 1, frame.height > 1 else { return false }
        guard let clip else { return true }
        return Geometry.intersection(frame, clip) != nil
    }

    static func isSecure(_ info: NodeInfo) -> Bool {
        if info.role == "AXSecureTextField" || info.subrole == "AXSecureTextField" { return true }
        return info.isSubroleUnknown && (info.role.isEmpty || textEntryRoles.contains(info.role))
    }

    private static func contains(_ words: [String], in texts: [String]) -> Bool {
        texts.contains { text in
            let lower = text.lowercased()
            return words.contains { lower.contains($0) }
        }
    }

    private static func marksTerminal(_ info: NodeInfo) -> Bool {
        contains(containerWords, in: [info.detail, info.roleDescription] + info.hints)
    }

    private func hasTerminalAncestor<Node: ElementNode>(_ node: Node) -> Bool {
        var current = node.parent()
        var steps = 0
        while let ancestor = current, steps < 12 {
            let info = ancestor.info()
            if info.role == "AXWindow" || info.role == "AXApplication" { return false }
            if Self.marksTerminal(info) { return true }
            current = ancestor.parent()
            steps += 1
        }
        return false
    }

    private func element<Node: ElementNode>(
        for node: Node, info: NodeInfo, id: Int, inTerminal: Bool
    ) -> UIElement {
        let isSecure = Self.isSecure(info)
        // The value is only read once the node is known not to be secure.
        let mayReadValue = !isSecure && !info.role.isEmpty && !info.isSubroleUnknown
        var value = mayReadValue ? node.value().map { Self.clean($0, limit: limits.maxValue) } : nil
        if value?.isEmpty == true { value = nil }

        var label = [info.title, info.detail, info.placeholder, info.help]
            .map { Self.clean($0, limit: limits.maxLabel) }
            .first { !$0.isEmpty } ?? ""
        if label.isEmpty, info.role == "AXStaticText" || info.role == "AXHeading", let text = value {
            label = String(text.prefix(limits.maxLabel))
            value = nil
        }

        // The safety checks look for terminals in the label, so keep every word that gives one away.
        let ownTexts = [info.title, info.detail, info.roleDescription]
        if Self.contains(Self.terminalWords, in: ownTexts) {
            for text in ownTexts.map({ Self.clean($0, limit: limits.maxLabel) })
            where !text.isEmpty && !label.contains(text) {
                label = label.isEmpty ? text : "\(label), \(text)"
            }
        }
        let looksLikeTerminal = inTerminal || Self.contains(["xterm", "terminal"], in: info.hints)
        if looksLikeTerminal, Self.textEntryRoles.contains(info.role),
           !Self.contains(["terminal"], in: [label]) {
            label = label.isEmpty ? "terminal" : "\(label) (terminal)"
        }

        return UIElement(
            id: id,
            role: info.role,
            label: label,
            value: value,
            frame: info.frame ?? ScreenRect(x: 0, y: 0, width: 0, height: 0),
            isEnabled: info.isEnabled,
            isSecure: isSecure
        )
    }

    /// One line of text, cut to `limit` characters.
    private static func clean(_ text: String, limit: Int) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(line.prefix(limit))
    }
}
