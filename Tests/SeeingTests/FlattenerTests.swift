import SwoopShared
import XCTest
@testable import SwoopSeeing

/// A made-up element tree.
final class FakeNode: ElementNode {
    var details: NodeInfo
    var text: String?
    var kids: [FakeNode]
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

    func value() -> String? {
        valueReads += 1
        return text
    }

    func children(role: String, limit: Int) -> [FakeNode] {
        childReads += 1
        return Array(kids.prefix(limit))
    }

    func parent() -> FakeNode? { up }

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
        XCTAssertLessThan(tree.elements.count, 10)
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
}
