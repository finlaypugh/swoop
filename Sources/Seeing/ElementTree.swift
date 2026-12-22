import SwoopShared

/// Everything about a node except its value, which is read separately so that secure values are never touched.
struct NodeInfo: Equatable, Sendable {
    var role = ""
    var subrole = ""
    /// True when the role or subrole could not be read, so the node cannot be ruled out as a password field.
    var isSubroleUnknown = false
    var title = ""
    var detail = ""
    var roleDescription = ""
    var placeholder = ""
    var help = ""
    /// Developer identifiers and web class names. Only used to spot terminals and password fields.
    var hints: [String] = []
    var frame: ScreenRect?
    var isEnabled = true
    /// For a menu item: its submenu is open or about to open.
    var isSelected = false
}

/// One node of an accessibility tree.
protocol ElementNode {
    func info() -> NodeInfo
    /// The node's value as text. Never called for secure nodes.
    func value() -> Reading<String>
    func children(role: String, limit: Int) -> ChildList<Self>
    func parent() -> Reading<Self>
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
    /// A list that was cut short and is shorter than this is missing most of the window.
    static let fewElements = 20

    var elements: [UIElement] = []
    var focused: UIElement?
    var visited = 0
    /// Nodes that did not answer in full.
    var failedReads = 0
    /// True when a limit was reached or children were left out.
    var isCutShort = false

    /// True when the list cannot stand for the window: a quarter of the reads failed, or it was cut short early.
    var isLargelyFailed: Bool {
        (failedReads > 0 && failedReads * 4 >= visited) || (isCutShort && elements.count < Self.fewElements)
    }
}

/// Turns an element tree into the flat, filtered list sent to the model.
struct ElementFlattener {
    var limits = TreeLimits()
    /// Monotonic time in seconds.
    var now: () -> Double
    /// When to give up, on the clock of `now`. Without one, each traversal gets `limits.maxSeconds`.
    var deadline: Double?
    var isCancelled: () -> Bool = { false }

    private static let controlRoles: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXMenuItem", "AXMenuBarItem", "AXComboBox", "AXSlider", "AXDisclosureTriangle",
        "AXIncrementor", "AXColorWell", "AXSwitch",
    ]
    private static let textEntryRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

    private struct Walk<Node: ElementNode> {
        var tree = FlatTree()
        var deadline: Double
        var focusedNode: Node?
        var around = Surroundings()
    }

    /// What the ancestors of the focused element say about it.
    private struct Surroundings {
        var isSecure = false
        var isTerminal = false
        /// Some ancestor could not be read, so neither can be ruled out.
        static let unknown = Surroundings(isSecure: true, isTerminal: true)
    }

    /// Flattens the trees under `openMenus` (not clipped) and then `window` (only what lies inside its frame).
    /// `focusedNode` is always reported in `focused`, even when it is left out of the list. It then has id 0, which no
    /// listed element has, so no click can refer to it; without a frame of its own its frame is empty.
    func flatten<Node: ElementNode>(window: Node?, extraRoots openMenus: [Node] = [], focusedNode: Node?) -> FlatTree {
        var walk = Walk<Node>(deadline: deadline ?? now() + limits.maxSeconds, focusedNode: focusedNode)
        // First, while there is time: what the safety checks need most.
        if let focusedNode { walk.around = surroundings(of: focusedNode, deadline: walk.deadline) }
        for root in openMenus {
            visit(root, depth: 0, clip: nil, inTerminal: false, walk: &walk)
        }
        if let window {
            visit(window, depth: 0, clip: window.info().frame, inTerminal: false, walk: &walk)
        }
        if walk.tree.focused == nil, let focusedNode {
            let info = focusedNode.info()
            walk.tree.focused = element(
                for: focusedNode, info: info, id: 0, frame: info.frame ?? ScreenRect(x: 0, y: 0, width: 0, height: 0),
                isFocused: true, inTerminal: false, walk: &walk)
        }
        return walk.tree
    }

    /// The open menus of an app: context menus sit right under the app, others under the chosen item of the menu bar.
    func openMenus<Node: ElementNode>(of app: Node, menuBar: Node?) -> [Node] {
        let end = deadline ?? now() + limits.maxSeconds
        var menus: [Node] = []
        for child in app.children(role: "AXApplication", limit: 50).nodes {
            if isSpent(end) { return menus }
            if child.info().role == "AXMenu" { menus.append(child) }
        }
        for item in menuBar?.children(role: "AXMenuBar", limit: 50).nodes ?? [] {
            if isSpent(end) { return menus }
            if item.info().isSelected { menus += item.children(role: "AXMenuBarItem", limit: 1).nodes }
        }
        return menus
    }

    private func isSpent(_ deadline: Double) -> Bool {
        now() >= deadline || isCancelled()
    }

    private func visit<Node: ElementNode>(
        _ node: Node, depth: Int, clip: ScreenRect?, inTerminal: Bool, walk: inout Walk<Node>
    ) {
        guard depth <= limits.maxDepth,
              walk.tree.visited < limits.maxVisited,
              walk.tree.elements.count < limits.maxElements,
              !isSpent(walk.deadline)
        else {
            walk.tree.isCutShort = true
            return
        }
        walk.tree.visited += 1

        let info = node.info()
        if info.isSubroleUnknown { walk.tree.failedReads += 1 }
        let isFocused = walk.focusedNode.map { node.isSame(as: $0) } ?? false
        if let frame = visiblePart(of: info.frame, clip: clip) {
            let candidate = element(
                for: node, info: info, id: walk.tree.elements.count + 1, frame: frame,
                isFocused: isFocused, inTerminal: inTerminal, walk: &walk)
            // An empty web area is listed too: it tells `ImageNeed` that the page is missing.
            let isInteresting = candidate.isSecure || isFocused || Self.controlRoles.contains(info.role)
                || info.role == "AXWebArea" || !candidate.label.isEmpty || !(candidate.value ?? "").isEmpty
            // The window's title is reported on its own.
            if isInteresting, info.role != "AXWindow" || isFocused {
                walk.tree.elements.append(candidate)
                if isFocused { walk.tree.focused = candidate }
            }
        }

        // Whatever sits inside a secure field may echo what was typed into it.
        if Self.isSecure(info) || info.isSubroleUnknown || (isFocused && walk.around.isSecure) { return }
        // The items of a closed submenu are in the tree but not on screen.
        if info.role == "AXMenuItem" || info.role == "AXMenuBarItem", !info.isSelected { return }
        var childClip = clip
        if info.role == "AXScrollArea", let frame = info.frame {
            guard let inner = visiblePart(of: frame, clip: clip) else { return }
            childClip = inner
        }
        let marksTerminal = inTerminal || Self.marksTerminal(info)
        let children = node.children(role: info.role, limit: limits.maxChildren)
        if children.isIncomplete {
            walk.tree.isCutShort = true
            if children.nodes.isEmpty { walk.tree.failedReads += 1 }
        }
        for child in children.nodes {
            visit(child, depth: depth + 1, clip: childClip, inTerminal: marksTerminal, walk: &walk)
        }
    }

    /// The part of `frame` inside `clip`, so that its centre can be clicked. Nil when there is nothing to see.
    private func visiblePart(of frame: ScreenRect?, clip: ScreenRect?) -> ScreenRect? {
        guard let frame else { return nil }
        var visible = frame
        if let clip {
            guard let inside = Geometry.intersection(frame, clip) else { return nil }
            visible = inside
        }
        return visible.width > 1 && visible.height > 1 ? visible : nil
    }

    static func isSecure(_ info: NodeInfo) -> Bool {
        if info.role == "AXSecureTextField" || info.subrole == "AXSecureTextField" { return true }
        if info.isSubroleUnknown && info.role.isEmpty { return true }
        guard textEntryRoles.contains(info.role) else { return false }
        // A web field stops being a secure one while its "show password" is on, so its name counts too.
        return info.isSubroleUnknown
            || Words.namePassword([info.title, info.detail, info.placeholder, info.help] + info.hints)
    }

    private static func marksTerminal(_ info: NodeInfo) -> Bool {
        // A window title is about the document, and is reported on its own.
        let title = info.role == "AXWindow" ? "" : info.title
        return Words.nameTerminal([title, info.detail, info.roleDescription] + info.hints, inContainer: true)
    }

    private func surroundings<Node: ElementNode>(of node: Node, deadline: Double) -> Surroundings {
        var found = Surroundings()
        var next = node.parent()
        for _ in 0..<limits.maxDepth {
            switch next {
            case .absent:
                return found
            case .failed:
                return .unknown
            case .value(let ancestor):
                if isSpent(deadline) { return .unknown }
                let info = ancestor.info()
                if info.isSubroleUnknown { return .unknown }
                if info.role == "AXApplication" { return found }
                if Self.isSecure(info) { found.isSecure = true }
                if Self.marksTerminal(info) { found.isTerminal = true }
                if info.role == "AXWindow" { return found }
                next = ancestor.parent()
            }
        }
        return .unknown
    }

    private func element<Node: ElementNode>(
        for node: Node, info: NodeInfo, id: Int, frame: ScreenRect, isFocused: Bool, inTerminal: Bool,
        walk: inout Walk<Node>
    ) -> UIElement {
        let isTextEntry = Self.textEntryRoles.contains(info.role)
        let isSecure = Self.isSecure(info) || (isFocused && (info.isSubroleUnknown || walk.around.isSecure))
        var value: String?
        var isValueUnreadable = false
        // The value is only read once the node is known not to be secure.
        if !isSecure, !info.role.isEmpty, !info.isSubroleUnknown {
            let reading = node.value()
            value = reading.found.map { Self.clean($0, limit: limits.maxValue) }
            if value?.isEmpty == true { value = nil }
            isValueUnreadable = isTextEntry && reading.isFailed
        }

        var label = [info.title, info.detail, info.placeholder, info.help]
            .map { Self.clean($0, limit: limits.maxLabel) }
            .first { !$0.isEmpty } ?? ""
        if label.isEmpty, info.role == "AXStaticText" || info.role == "AXHeading", let text = value {
            label = String(text.prefix(limits.maxLabel))
            // The value stays when the label does not hold all of it.
            if label == text { value = nil }
        }
        if isValueUnreadable {
            // Otherwise a filled field looks empty, and the text might be typed twice.
            walk.tree.failedReads += 1
            label += label.isEmpty ? "(value could not be read)" : " (value could not be read)"
        }

        // The safety checks look for terminals in the label: add the texts that name one, or a marker if they were cut.
        let ownTexts = [info.title, info.detail, info.roleDescription]
        let isNamedTerminal = Words.nameTerminal(ownTexts)
        if isNamedTerminal {
            for text in ownTexts.map({ Self.clean($0, limit: limits.maxLabel) })
            where !text.isEmpty && !label.contains(text) {
                label = label.isEmpty ? text : "\(label), \(text)"
            }
        }
        let isInTerminal = inTerminal || (isFocused && walk.around.isTerminal)
            || Words.nameTerminal(info.hints, inContainer: true)
        let needsMarker = (isNamedTerminal && !Words.nameTerminal([label]))
            || (isInTerminal && (isTextEntry || isFocused) && !label.lowercased().contains("terminal"))
        if needsMarker { label = label.isEmpty ? "terminal" : "\(label) (terminal)" }

        return UIElement(
            id: id, role: info.role, label: label, value: value, frame: frame,
            isEnabled: info.isEnabled, isSecure: isSecure)
    }

    /// One line of text, cut to `limit` characters. Stops reading there, since a value can be a whole document.
    static func clean(_ text: String, limit: Int) -> String {
        var line = ""
        var count = 0
        var needsSpace = false
        for character in text {
            if character.isWhitespace {
                needsSpace = count > 0
                continue
            }
            if count + (needsSpace ? 1 : 0) >= limit { break }
            if needsSpace {
                line.append(" ")
                count += 1
                needsSpace = false
            }
            line.append(character)
            count += 1
        }
        return line
    }
}
