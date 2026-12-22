import SwoopShared
import XCTest
@testable import SwoopSeeing

/// A made-up element tree.
final class FakeNode: ElementNode {
    var details: NodeInfo
    var text: String?
    var kids: [FakeNode]
    var failsValue = false
    var failsParent = false
    var failsChildren = false
    weak var up: FakeNode?
    private(set) var valueReads = 0
    private(set) var childReads = 0

    init(
        _ role: String,
        title: String = "",
        value: String? = nil,
        frame: ScreenRect? = ScreenRect(x: 10, y: 10, width: 100, height: 20),
        kids: [FakeNode] = [],
        configure: (inout NodeInfo) -> Void = { _ in }
    ) {
        var info = NodeInfo()
        info.role = role
        info.title = title
        info.frame = frame
        configure(&info)
        details = info
        text = value
        self.kids = kids
        for kid in kids { kid.up = self }
    }

    func info() -> NodeInfo { details }

    func value(isText: Bool) -> Reading<String> {
        valueReads += 1
        if failsValue { return .failed }
        return text.map { .value($0) } ?? .absent
    }

    func children(role: String, limit: Int) -> ChildList<FakeNode> {
        childReads += 1
        if failsChildren { return ChildList(isIncomplete: true) }
        return ChildList(nodes: Array(kids.prefix(limit)), isIncomplete: kids.count > limit)
    }

    func parent() -> Reading<FakeNode> {
        if failsParent { return .failed }
        return up.map { .value($0) } ?? .absent
    }

    func isSame(as other: FakeNode) -> Bool { self === other }
}

final class FlattenerTests: XCTestCase {
    private let windowFrame = ScreenRect(x: 0, y: 0, width: 800, height: 600)

    private func window(_ kids: [FakeNode]) -> FakeNode {
        FakeNode("AXWindow", frame: windowFrame, kids: kids)
    }

    private func flatten(
        _ root: FakeNode?, extra: [FakeNode] = [], focused: FakeNode? = nil,
        limits: TreeLimits = TreeLimits()
    ) -> FlatTree {
        ElementFlattener(limits: limits, now: { 0 })
            .flatten(window: root, extraRoots: extra, focusedNode: focused)
    }

    func testListsControlsAndTextInOrderWithIDs() {
        let root = window([
            FakeNode("AXGroup", kids: [FakeNode("AXButton", title: "Play")]),
            FakeNode("AXStaticText", value: "Now  playing\nsample"),
            FakeNode("AXCheckBox", value: "1") { $0.detail = "Shuffle"; $0.isEnabled = false },
            FakeNode("AXButton"),
        ])
        let tree = flatten(root)
        XCTAssertEqual(tree.elements.map(\.id), [1, 2, 3, 4])
        XCTAssertEqual(tree.elements.map(\.role), ["AXButton", "AXStaticText", "AXCheckBox", "AXButton"])
        XCTAssertEqual(tree.elements.map(\.label), ["Play", "Now playing sample", "Shuffle", ""])
        XCTAssertEqual(tree.elements.map(\.value), [nil, nil, "1", nil])
        XCTAssertFalse(tree.elements[2].isEnabled)
        XCTAssertNil(tree.focused)
    }

    func testLeavesOutHiddenAndOffscreenElements() {
        let root = window([
            FakeNode("AXButton", title: "no frame", frame: nil),
            FakeNode("AXButton", title: "flat", frame: ScreenRect(x: 1, y: 1, width: 0, height: 0)),
            FakeNode("AXButton", title: "below", frame: ScreenRect(x: 0, y: 900, width: 50, height: 20)),
            FakeNode("AXGroup", title: "", kids: [FakeNode("AXLink", title: "shown")]),
        ])
        XCTAssertEqual(flatten(root).elements.map(\.label), ["shown"])
    }

    func testExtraRootsAreNotClippedToTheWindow() {
        let menu = FakeNode("AXMenu", frame: nil, kids: [
            FakeNode("AXMenuItem", title: "Copy", frame: ScreenRect(x: 900, y: 10, width: 80, height: 20)),
        ])
        XCTAssertEqual(flatten(window([]), extra: [menu]).elements.map(\.label), ["Copy"])
    }

    func testSecureFieldValueIsNeverReadAndChildrenAreSkipped() {
        let echo = FakeNode("AXStaticText", value: "made-up-secret")
        let secure = FakeNode("AXTextField", title: "Password", value: "made-up-secret", kids: [echo]) {
            $0.subrole = "AXSecureTextField"
        }
        let tree = flatten(window([secure]), focused: secure)
        XCTAssertEqual(tree.elements.count, 1)
        XCTAssertTrue(tree.elements[0].isSecure)
        XCTAssertNil(tree.elements[0].value)
        XCTAssertEqual(tree.focused, tree.elements[0])
        XCTAssertEqual(secure.valueReads, 0)
        XCTAssertEqual(echo.valueReads, 0)
        XCTAssertEqual(secure.childReads, 0)
    }

    func testUnreadableSubroleOnATextFieldIsTreatedAsSecure() {
        let field = FakeNode("AXTextField", value: "made-up") { $0.isSubroleUnknown = true }
        let button = FakeNode("AXButton", title: "Go", value: "made-up") { $0.isSubroleUnknown = true }
        let tree = flatten(window([field, button]))
        XCTAssertEqual(tree.elements.map(\.isSecure), [true, false])
        XCTAssertEqual(tree.elements.map(\.value), [nil, nil])
        XCTAssertEqual(field.valueReads + button.valueReads, 0)
    }

    func testFocusedElementCutFromTheListIsStillReported() {
        let field = FakeNode("AXTextField", title: "Search", value: "tea")
        let root = window([FakeNode("AXButton", title: "A"), FakeNode("AXButton", title: "B"), field])
        var limits = TreeLimits()
        limits.maxElements = 1
        let tree = flatten(root, focused: field, limits: limits)
        XCTAssertEqual(tree.elements.map(\.label), ["A"])
        XCTAssertEqual(tree.focused?.id, 0)
        XCTAssertEqual(tree.focused?.label, "Search")
        XCTAssertEqual(tree.focused?.value, "tea")
    }

    func testFocusedSecureFieldOutsideTheTreeKeepsNoValue() {
        let secure = FakeNode("AXSecureTextField", value: "made-up-secret")
        let tree = flatten(nil, focused: secure)
        XCTAssertTrue(tree.elements.isEmpty)
        XCTAssertEqual(tree.focused?.isSecure, true)
        XCTAssertNil(tree.focused?.value)
        XCTAssertEqual(secure.valueReads, 0)
    }

    func testDepthAndVisitLimitsBoundTheWalk() {
        let deep = FakeNode("AXButton", title: "deep")
        let root = window([FakeNode("AXGroup", kids: [FakeNode("AXGroup", kids: [deep])])])
        var limits = TreeLimits()
        limits.maxDepth = 2
        XCTAssertTrue(flatten(root, limits: limits).elements.isEmpty)
        limits.maxDepth = 60
        limits.maxVisited = 3
        XCTAssertTrue(flatten(root, limits: limits).elements.isEmpty)
        limits.maxVisited = 4
        XCTAssertEqual(flatten(root, limits: limits).elements.map(\.label), ["deep"])
    }

    func testTimeLimitStopsTheWalk() {
        let root = window((0..<10).map { FakeNode("AXButton", title: "b\($0)") })
        var time = 0.0
        let flattener = ElementFlattener(now: {
            time += 0.4
            return time
        })
        let tree = flattener.flatten(window: root, focusedNode: nil)
        // The clock is read once to set the limit, then once per node: the window and two buttons fit in 1.5 seconds.
        XCTAssertEqual(tree.elements.map(\.label), ["b0", "b1"])
        XCTAssertFalse(tree.isComplete)
    }

    func testLongTextIsCut() {
        let field = FakeNode(
            "AXTextArea", title: String(repeating: "a", count: 300), value: String(repeating: "b", count: 900))
        let element = flatten(window([field])).elements[0]
        XCTAssertEqual(element.label.count, 200)
        XCTAssertEqual(element.value?.count, 500)
    }

    func testTerminalWordsStayInTheLabel() {
        let area = FakeNode("AXTextArea", title: "zsh") {
            $0.detail = "Terminal 1"
            $0.roleDescription = "shell"
        }
        XCTAssertEqual(flatten(window([area])).elements[0].label, "zsh, Terminal 1, shell")
    }

    func testTextFieldsInsideATerminalContainerAreMarked() {
        let input = FakeNode("AXTextArea", title: "input")
        let panel = FakeNode("AXGroup", kids: [input]) { $0.detail = "Terminal panel" }
        let other = FakeNode("AXTextField", title: "Search")
        let tree = flatten(window([panel, other]), focused: input)
        XCTAssertEqual(tree.focused?.label, "input (terminal)")
        XCTAssertEqual(tree.elements.map(\.label), ["Terminal panel", "input (terminal)", "Search"])
    }

    func testWebTerminalClassNameMarksTheFocusedField() {
        let input = FakeNode("AXTextArea") { $0.hints = ["xterm-helper-textarea"] }
        XCTAssertEqual(flatten(nil, focused: input).focused?.label, "terminal")
    }

    func testFocusedFieldOutsideTheTreeLooksAtItsAncestors() {
        let input = FakeNode("AXTextField")
        let panel = FakeNode("AXGroup", kids: [input]) { $0.hints = ["terminal-wrapper"] }
        XCTAssertEqual(flatten(nil, focused: input).focused?.label, "terminal")
        XCTAssertNotNil(panel)
    }

    // MARK: Secure fields

    func testFocusInsideASecureFieldIsSecureAndItsValueIsNeverRead() {
        let echo = FakeNode("AXTextArea", value: "made-up-secret")
        let secure = FakeNode("AXTextField", kids: [FakeNode("AXGroup", kids: [echo])]) {
            $0.subrole = "AXSecureTextField"
        }
        let tree = flatten(window([secure]), focused: echo)
        XCTAssertEqual(tree.focused?.isSecure, true)
        XCTAssertNil(tree.focused?.value)
        XCTAssertEqual(echo.valueReads, 0)
    }

    func testUnreadableOrTooManyAncestorsMakeTheFocusedElementSecureAndATerminal() {
        let orphan = FakeNode("AXTextField", title: "Search", value: "made-up")
        orphan.failsParent = true
        let below = FakeNode("AXTextField", title: "Search", value: "made-up")
        let unreadable = FakeNode("", kids: [below]) { $0.isSubroleUnknown = true }
        let deep = FakeNode("AXTextField", title: "Search", value: "made-up")
        var top = deep
        var chain: [FakeNode] = []
        for _ in 0..<61 {
            top = FakeNode("AXGroup", kids: [top])
            chain.append(top)
        }
        for node in [orphan, below, deep] {
            let focused = flatten(nil, focused: node).focused
            XCTAssertEqual(focused?.isSecure, true)
            XCTAssertEqual(focused?.label, "Search (terminal)")
            XCTAssertEqual(node.valueReads, 0)
        }
        // A listed element gets the same treatment.
        XCTAssertEqual(flatten(window([orphan]), focused: orphan).elements.map(\.isSecure), [true])
        XCTAssertEqual(orphan.valueReads, 0)
        XCTAssertNotNil(unreadable)
        XCTAssertEqual(chain.count, 61)
    }

    func testDeepButReadableAncestorsAreFine() {
        let input = FakeNode("AXTextField", title: "Search", value: "tea")
        var top = input
        for _ in 0..<30 { top = FakeNode("AXGroup", kids: [top]) }
        let focused = flatten(window([top]), focused: input).focused
        XCTAssertEqual(focused?.label, "Search")
        XCTAssertEqual(focused?.value, "tea")
        XCTAssertEqual(focused?.isSecure, false)
    }

    func testUnreadableNodeIsSecure() {
        let node = FakeNode("", value: "made-up")
        node.details = NodeInfo(isSubroleUnknown: true)
        XCTAssertEqual(flatten(nil, focused: node).focused?.isSecure, true)
        node.details.frame = ScreenRect(x: 1, y: 1, width: 50, height: 50)
        XCTAssertEqual(flatten(window([node])).elements.map(\.isSecure), [true])
        XCTAssertEqual(node.valueReads, 0)
    }

    func testUnknownSubroleOnAnyRoleIsSecureWithFocusAndHidesItsChildren() {
        let inner = FakeNode("AXStaticText", value: "made-up-secret")
        let custom = FakeNode("AXGroup", title: "Field", kids: [inner]) { $0.isSubroleUnknown = true }
        XCTAssertEqual(flatten(window([custom]), focused: custom).elements.map(\.isSecure), [true])
        XCTAssertEqual(flatten(window([custom])).elements.map(\.label), ["Field"])
        XCTAssertEqual(custom.childReads + inner.valueReads, 0)
    }

    func testRevealedPasswordFieldsAreSecureByName() {
        func field(_ configure: (inout NodeInfo) -> Void) -> FakeNode {
            FakeNode("AXTextField", value: "made-up-secret", configure: configure)
        }
        let secret = [
            field { $0.title = "Password" }, field { $0.detail = "Enter your passcode:" },
            field { $0.placeholder = "PIN" }, field { $0.hints = ["loginPasswordInput"] },
            field { $0.hints = ["", "new-password"] }, field { $0.hints = ["newpassword"] },
            field { $0.title = "Backup passphrase" }, field { $0.hints = ["PINCode"] },
            field { $0.hints = ["user-pwd"] }, field { $0.hints = ["passwd"] }, field { $0.help = "Your password" },
            field { $0.title = "Passwort" }, field { $0.title = "Mot de passe" }, field { $0.title = "Contraseña" },
        ]
        let plain = [
            field { $0.title = "Pinterest search" }, field { $0.title = "Shipping" },
            field { $0.placeholder = "Search passwords" }, field { $0.title = "Passenger" },
        ]
        XCTAssertEqual(flatten(window(secret)).elements.map(\.isSecure), secret.map { _ in true })
        XCTAssertEqual(secret.map(\.valueReads), secret.map { _ in 0 })
        XCTAssertEqual(flatten(window(plain)).elements.map(\.isSecure), plain.map { _ in false })
        let button = FakeNode("AXButton", title: "Forgot password?")
        XCTAssertEqual(flatten(window([button])).elements.map(\.isSecure), [false])
    }

    func testUnreadableNameMakesATextFieldSecure() {
        let field = FakeNode("AXTextField", value: "made-up-secret") { $0.isNameUnknown = true }
        let button = FakeNode("AXButton", title: "Go") { $0.isNameUnknown = true }
        let tree = flatten(window([field, button]))
        XCTAssertEqual(tree.elements.map(\.isSecure), [true, false])
        XCTAssertEqual(field.valueReads, 0)
        XCTAssertFalse(tree.isComplete)
    }

    // MARK: Terminals

    func testJoinedAndPluralWordsGetTheMarkerThatCoreKnows() {
        for name in ["webterminal", "Terminals", "terminal's", "xterm-view"] {
            let marked = "\(name) (terminal)"
            XCTAssertEqual(flatten(window([FakeNode("AXTextArea", title: name)])).elements.map(\.label), [marked])
            let inside = FakeNode("AXTextArea", title: name)
            let panel = FakeNode("AXGroup", kids: [inside]) { $0.hints = ["xterm"] }
            XCTAssertEqual(flatten(window([panel]), focused: inside).focused?.label, marked)
        }
        for name in ["Terminal", "my terminal: one", "Command Line", "PowerShell"] {
            XCTAssertEqual(flatten(window([FakeNode("AXTextArea", title: name)])).elements.map(\.label), [name])
        }
    }

    func testContainerMarksItsTextFieldsWithoutFocus() {
        let byDetail = FakeNode("AXGroup", kids: [FakeNode("AXTextArea", title: "one")]) { $0.detail = "Terminal" }
        let byTitle = FakeNode("AXGroup", title: "Terminal", kids: [FakeNode("AXTextArea", title: "two")])
        let labels = flatten(window([byDetail, byTitle])).elements.map(\.label)
        XCTAssertEqual(labels, ["Terminal", "one (terminal)", "Terminal", "two (terminal)"])
    }

    func testFocusedTerminalWithACustomRoleIsMarked() {
        let view = FakeNode("AXGroup", title: "session") { $0.hints = ["xterm-screen"] }
        XCTAssertEqual(flatten(window([view]), focused: view).focused?.label, "session (terminal)")
    }

    func testTerminalWordBeyondTheCutLeavesAMarker() {
        let long = String(repeating: "a", count: 300) + " terminal"
        let label = flatten(window([FakeNode("AXTextArea", title: long)])).elements[0].label
        XCTAssertTrue(label.hasSuffix(" (terminal)"))
    }

    func testOnlyWholeWordsNameATerminal() {
        for name in ["Terminal", "zsh terminals", "xterm-helper", "webterminal", "Command Line", "PowerShell", "Console"] {
            XCTAssertTrue(Words.nameTerminal([name]), name)
        }
        for name in ["Nutshell", "Consoled", "Intermittent", "Command", "", "Determined"] {
            XCTAssertFalse(Words.nameTerminal([name]), name)
        }
        XCTAssertFalse(Words.nameTerminal(["Shell station"], inContainer: true))
    }

    // MARK: Frames

    func testFrameIsTheVisiblePartInsideTheWindow() {
        let button = FakeNode("AXButton", title: "wide", frame: ScreenRect(x: 700, y: 10, width: 400, height: 20))
        XCTAssertEqual(
            flatten(window([button])).elements.map(\.frame), [ScreenRect(x: 700, y: 10, width: 100, height: 20)])
    }

    func testScrolledOutElementsAreLeftOutAndPartlyVisibleOnesCut() {
        let area = FakeNode("AXScrollArea", frame: ScreenRect(x: 0, y: 100, width: 800, height: 200), kids: [
            FakeNode("AXButton", title: "under the toolbar", frame: ScreenRect(x: 0, y: 50, width: 100, height: 40)),
            FakeNode("AXButton", title: "half", frame: ScreenRect(x: 0, y: 80, width: 100, height: 40)),
        ])
        let elements = flatten(window([area])).elements
        XCTAssertEqual(elements.map(\.label), ["half"])
        XCTAssertEqual(elements.map(\.frame), [ScreenRect(x: 0, y: 100, width: 100, height: 20)])
    }

    func testFocusedElementWithoutAFrameCannotBeClicked() {
        let field = FakeNode("AXTextField", title: "Search", frame: nil)
        let tree = flatten(window([field]), focused: field)
        XCTAssertEqual(tree.focused?.frame, ScreenRect(x: 0, y: 0, width: 0, height: 0))
        let snapshot = ScreenSnapshot(
            elements: tree.elements, focused: tree.focused, isAccessibilityAvailable: true, isSecureInputActive: false,
            isComplete: true)
        XCTAssertNil(snapshot.element(id: 0))
        XCTAssertNil(snapshot.element(at: ScreenPoint(x: 0, y: 0)))
    }

    func testMenusPopoversAndSheetsMayReachOutsideTheWindow() {
        for role in ["AXMenu", "AXPopover", "AXSheet"] {
            let field = FakeNode("AXTextField", frame: ScreenRect(x: 850, y: 700, width: 100, height: 20)) {
                $0.subrole = "AXSecureTextField"
            }
            let over = FakeNode(role, frame: ScreenRect(x: 780, y: 150, width: 300, height: 600), kids: [field])
            let area = FakeNode("AXScrollArea", frame: ScreenRect(x: 0, y: 100, width: 800, height: 100), kids: [over])
            let tree = flatten(window([area]))
            XCTAssertEqual(tree.elements.map(\.frame), [ScreenRect(x: 850, y: 700, width: 100, height: 20)], role)
            XCTAssertEqual(tree.elements.map(\.isSecure), [true], role)
        }
    }

    func testMenusPopoversAndSheetsInAWebPageAreClipped() {
        for role in ["AXMenu", "AXPopover", "AXSheet"] {
            func item(_ title: String, y: Double) -> FakeNode {
                FakeNode("AXMenuItem", title: title, frame: ScreenRect(x: 10, y: y, width: 100, height: 20))
            }
            let shown = FakeNode(
                role, frame: ScreenRect(x: 10, y: 550, width: 100, height: 100),
                kids: [item("shown", y: 560), item("cut", y: 590), item("hidden", y: 620)])
            let below = FakeNode(
                role, frame: ScreenRect(x: 10, y: 900, width: 100, height: 100), kids: [item("below", y: 910)])
            // The page is longer than the window, which ends at 600.
            let page = FakeNode("AXWebArea", title: "Sample", frame: ScreenRect(x: 0, y: 50, width: 800, height: 5000), kids: [
                FakeNode("AXGroup", frame: ScreenRect(x: 0, y: 50, width: 800, height: 5000), kids: [shown, below]),
            ])
            let elements = flatten(window([page])).elements
            XCTAssertEqual(elements.map(\.label), ["Sample", "shown", "cut"], role)
            XCTAssertEqual(elements.last?.frame, ScreenRect(x: 10, y: 590, width: 100, height: 10), role)
        }
    }

    // MARK: Failed and cut-off reads

    func testUnreadableAttributeMakesTheListIncomplete() {
        // Such as a password field whose position could not be read, which is not listed.
        let lost = FakeNode("AXTextField", frame: nil) {
            $0.subrole = "AXSecureTextField"
            $0.isIncomplete = true
        }
        let tree = flatten(window([lost]))
        XCTAssertTrue(tree.elements.isEmpty)
        XCTAssertFalse(tree.isComplete)
        XCTAssertFalse(flatten(nil, focused: lost).isComplete)

        // An open menu that looks closed.
        let item = FakeNode("AXMenuBarItem", title: "File") { $0.isIncomplete = true }
        let bar = FakeNode("AXMenuBar", kids: [item])
        let app = FakeNode("AXApplication")
        XCTAssertTrue(ElementFlattener(now: { 0 }).openMenus(of: app, menuBar: bar).isIncomplete)
    }

    func testChildrenHiddenByUnknownSurroundingsMakeTheListIncomplete() {
        let row = FakeNode("AXStaticText", value: "row")
        let table = FakeNode("AXTable", kids: [row])
        let root = window([table])
        XCTAssertTrue(flatten(root, focused: table).isComplete)
        table.failsParent = true
        let tree = flatten(root, focused: table)
        XCTAssertEqual(row.valueReads, 1)
        XCTAssertFalse(tree.isComplete)
    }

    func testDeadlineOfTheWholeReadIsKept() {
        let root = window([FakeNode("AXButton", title: "a")])
        let late = ElementFlattener(now: { 10 }, deadline: 10).flatten(window: root, focusedNode: nil)
        XCTAssertTrue(late.elements.isEmpty)
        XCTAssertFalse(late.isComplete)
        XCTAssertTrue(ElementFlattener(now: { 10 }, deadline: 11).flatten(window: root, focusedNode: nil).isComplete)
    }

    func testAnyFailedOrCutOffReadMakesTheListIncomplete() {
        let button = FakeNode("AXButton", title: "Play")
        XCTAssertTrue(flatten(window([button])).isComplete)
        XCTAssertTrue(flatten(nil).isComplete)

        let noChildren = FakeNode("AXGroup")
        noChildren.failsChildren = true
        let noValue = FakeNode("AXStaticText")
        noValue.failsValue = true
        let unknown = FakeNode("AXGroup") { $0.isSubroleUnknown = true }
        for node in [noChildren, noValue, unknown] {
            XCTAssertFalse(flatten(window([button, node])).isComplete)
        }
        XCTAssertFalse(flatten(nil, focused: unknown).isComplete)

        let two = window([button, FakeNode("AXButton", title: "Stop")])
        let limits = [
            TreeLimits(maxElements: 1), TreeLimits(maxVisited: 2), TreeLimits(maxDepth: 0), TreeLimits(maxChildren: 1),
        ]
        for limit in limits { XCTAssertFalse(flatten(two, limits: limit).isComplete, "\(limit)") }
        XCTAssertTrue(flatten(two).isComplete)
    }

    func testCancellationStopsTheWalk() {
        let root = window([FakeNode("AXButton", title: "a")])
        let tree = ElementFlattener(now: { 0 }, isCancelled: { true }).flatten(window: root, focusedNode: nil)
        XCTAssertTrue(tree.elements.isEmpty)
        XCTAssertFalse(tree.isComplete)
        XCTAssertEqual(root.childReads, 0)
    }

    func testUnreadableValueDoesNotLookEmpty() {
        let field = FakeNode("AXTextField", title: "Name")
        field.failsValue = true
        XCTAssertEqual(flatten(window([field])).elements.map(\.label), ["Name (value could not be read)"])
    }

    func testLongStaticTextKeepsItsValue() {
        let text = String(repeating: "word ", count: 60).trimmingCharacters(in: .whitespaces)
        let element = flatten(window([FakeNode("AXStaticText", value: text)])).elements[0]
        XCTAssertEqual(element.label, String(text.prefix(200)))
        XCTAssertEqual(element.value, text)
    }

    func testCleaning() {
        XCTAssertEqual(ElementFlattener.clean("  a \n\t b  ", limit: 10), "a b")
        XCTAssertEqual(ElementFlattener.clean("abc def", limit: 3), "abc")
        XCTAssertEqual(ElementFlattener.clean("abc def", limit: 4), "abc")
        XCTAssertEqual(ElementFlattener.clean(" \n ", limit: 4), "")
        XCTAssertEqual(ElementFlattener.clean("abcd", limit: 3, marksCut: true), "ab…")
        XCTAssertEqual(ElementFlattener.clean("abc def", limit: 4, marksCut: true), "abc…")
        XCTAssertEqual(ElementFlattener.clean("abc  ", limit: 3, marksCut: true), "abc")
    }

    // MARK: What the safety checks need to know a browser's address box

    func testSearchFieldsAreReportedByRole() {
        let search = FakeNode("AXTextField", title: "Find", value: "tea") { $0.subrole = "AXSearchField" }
        let secret = FakeNode("AXTextField", title: "Password", value: "made-up") { $0.subrole = "AXSearchField" }
        let button = FakeNode("AXButton", title: "Go") { $0.subrole = "AXSearchField" }
        let tree = flatten(window([search, secret, button]), focused: search)
        XCTAssertEqual(tree.elements.map(\.role), ["AXSearchField", "AXSearchField", "AXButton"])
        XCTAssertEqual(tree.elements.map(\.value), ["tea", nil, nil])
        XCTAssertEqual(tree.elements.map(\.isSecure), [false, true, false])
        XCTAssertEqual(tree.focused?.role, "AXSearchField")
        XCTAssertEqual(flatten(nil, focused: search).focused?.role, "AXSearchField")
    }

    func testBrowserPageAndAddressBoxAreListedWithTheirPlaceAndValue() {
        let address = FakeNode(
            "AXTextField", value: "https://example.org/tea", frame: ScreenRect(x: 100, y: 10, width: 500, height: 30)
        ) { $0.detail = "Address and search bar" }
        let field = FakeNode("AXTextField", title: "Name", frame: ScreenRect(x: 20, y: 80, width: 100, height: 20))
        // The page has no title and is longer than the window.
        let page = FakeNode("AXWebArea", frame: ScreenRect(x: 0, y: 50, width: 800, height: 5000), kids: [field])
        let tree = flatten(window([FakeNode("AXToolbar", kids: [address]), page]), focused: address)
        XCTAssertEqual(tree.elements.map(\.role), ["AXTextField", "AXWebArea", "AXTextField"])
        XCTAssertEqual(tree.focused, tree.elements[0])
        XCTAssertEqual(tree.focused?.label, "Address and search bar")
        XCTAssertEqual(tree.focused?.value, "https://example.org/tea")
        XCTAssertEqual(tree.focused?.isSecure, false)
        XCTAssertEqual(tree.elements[1].frame, ScreenRect(x: 0, y: 50, width: 800, height: 550))
        XCTAssertTrue(tree.isComplete)
    }

    // MARK: Menus

    func testOpenMenusAreFoundAndListedFirst() {
        let context = FakeNode("AXMenu", kids: [FakeNode("AXMenuItem", title: "Copy")])
        let open = FakeNode("AXMenu", kids: [FakeNode("AXMenuItem", title: "Save")])
        let closed = FakeNode("AXMenu", kids: [FakeNode("AXMenuItem", title: "Undo")])
        let bar = FakeNode("AXMenuBar", kids: [
            FakeNode("AXMenuBarItem", title: "File", kids: [open]) { $0.isSelected = true },
            FakeNode("AXMenuBarItem", title: "Edit", kids: [closed]),
        ])
        let main = window([FakeNode("AXButton", title: "Play")])
        let app = FakeNode("AXApplication", kids: [main, bar, context])
        let menus = ElementFlattener(now: { 0 }).openMenus(of: app, menuBar: bar)
        XCTAssertFalse(menus.isIncomplete)
        XCTAssertEqual(flatten(main, extra: menus.nodes).elements.map(\.label), ["Copy", "Save", "Play"])
        bar.failsChildren = true
        XCTAssertTrue(ElementFlattener(now: { 0 }).openMenus(of: app, menuBar: bar).isIncomplete)
    }

    func testItemsOfAClosedSubmenuAreLeftOut() {
        func menu(isOpen: Bool) -> FakeNode {
            FakeNode("AXMenu", kids: [
                FakeNode("AXMenuItem", title: "Share", kids: [FakeNode("AXMenuItem", title: "Mail")]) {
                    $0.isSelected = isOpen
                },
            ])
        }
        XCTAssertEqual(flatten(nil, extra: [menu(isOpen: false)]).elements.map(\.label), ["Share"])
        XCTAssertEqual(flatten(nil, extra: [menu(isOpen: true)]).elements.map(\.label), ["Share", "Mail"])
    }
}
