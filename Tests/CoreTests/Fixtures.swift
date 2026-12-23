import XCTest
import SwoopShared
@testable import SwoopCore

/// Made-up screens for the tests.
enum Fixtures {
    static let editor = AppInfo(bundleID: "com.apple.TextEdit", name: "TextEdit")
    static let browser = AppInfo(bundleID: "com.apple.Safari", name: "Safari")
    static let mail = AppInfo(bundleID: "com.apple.mail", name: "Mail")
    static let messages = AppInfo(bundleID: "com.apple.MobileSMS", name: "Messages")
    static let finder = AppInfo(bundleID: "com.apple.finder", name: "Finder")
    static let terminal = AppInfo(bundleID: "com.apple.Terminal", name: "Terminal")
    static let codeEditor = AppInfo(bundleID: "com.example.codeeditor", name: "Code Editor")

    static func element(
        _ id: Int = 1, _ role: String = "AXButton", _ label: String = "Play", value: String? = nil,
        x: Double = 100, y: Double = 100, width: Double = 80, height: Double = 20,
        enabled: Bool = true, secure: Bool = false
    ) -> UIElement {
        UIElement(
            id: id, role: role, label: label, value: value,
            frame: ScreenRect(x: x, y: y, width: width, height: height), isEnabled: enabled, isSecure: secure
        )
    }

    static func screen(_ app: AppInfo? = editor, _ elements: [UIElement] = [], focus: UIElement? = nil) -> ScreenSnapshot {
        ScreenSnapshot(app: app, windowTitle: "Example", elements: elements, focused: focus,
                       isAccessibilityAvailable: true, isSecureInputActive: false, isComplete: true)
    }

    static let textArea = element(50, "AXTextArea", "Body", x: 0, y: 200, width: 600, height: 400)
    static let writing = screen(editor, [textArea], focus: textArea)

    static func image(width: Int = 1000, height: Int = 500) -> ScreenImage {
        ScreenImage(
            jpeg: Data(), pixelWidth: width, pixelHeight: height,
            screenFrame: ScreenRect(x: 0, y: 0, width: 2000, height: 1000)
        )
    }
}

extension XCTestCase {
    /// Runs one action through a new gate.
    func gate(
        _ action: Action, _ snapshot: ScreenSnapshot, hint: RiskKind? = nil, image: ScreenImage? = nil
    ) -> (decision: StepDecision, rule: SafetyRule?) {
        let gate = StepGate()
        let decision = gate.check(.action(action, riskHint: hint), seen: snapshot, image: image, now: snapshot)
        return (decision, gate.lastRule)
    }

    func assertRuns(
        _ action: Action, _ snapshot: ScreenSnapshot, _ note: String = "", image: ScreenImage? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let result = gate(action, snapshot, image: image)
        XCTAssertEqual(result.decision, .run(expected(action, snapshot)), note, file: file, line: line)
    }

    /// The action exactly as it was asked for, at the middle of its element or at its spot in `Fixtures.image()`.
    private func expected(_ action: Action, _ snapshot: ScreenSnapshot) -> ResolvedAction {
        func place(_ target: ClickTarget) -> ScreenPoint {
            switch target {
            case let .element(id): return snapshot.element(id: id)?.frame.center ?? ScreenPoint(x: -1, y: -1)
            case let .imagePoint(x, y, _): return ScreenPoint(x: x * 2, y: y * 2)
            }
        }
        switch action {
        case let .click(target, button, count): return .click(at: place(target), button: button, count: count)
        case let .type(text): return .type(text: text)
        case let .key(stroke): return .key(stroke)
        case let .scroll(direction, amount, target): return .scroll(direction: direction, amount: amount, at: target.map { place($0) })
        case let .openApp(name): return .openApp(name: name)
        case let .openSite(site): return .openSite(site)
        case let .quitApp(name): return .quitApp(name: name)
        case let .wait(seconds): return .wait(seconds: seconds)
        }
    }

    func assertAsks(
        _ action: Action, _ snapshot: ScreenSnapshot, _ rule: SafetyRule? = nil, _ note: String = "",
        image: ScreenImage? = nil, file: StaticString = #filePath, line: UInt = #line
    ) {
        let result = gate(action, snapshot, image: image)
        guard case .needsConfirmation = result.decision else {
            return XCTFail("\(note) should ask, got \(result)", file: file, line: line)
        }
        if let rule { XCTAssertEqual(result.rule, rule, note, file: file, line: line) }
    }

    func assertRefused(
        _ action: Action, _ snapshot: ScreenSnapshot, _ rule: SafetyRule? = nil, _ note: String = "",
        image: ScreenImage? = nil, file: StaticString = #filePath, line: UInt = #line
    ) {
        let result = gate(action, snapshot, image: image)
        guard case .refused = result.decision else {
            return XCTFail("\(note) should be refused, got \(result)", file: file, line: line)
        }
        if let rule { XCTAssertEqual(result.rule, rule, note, file: file, line: line) }
    }

    func clickOne() -> Action { .click(target: .element(id: 1), button: .left, count: 1) }

    func screen(label: String, role: String = "AXButton", app: AppInfo = Fixtures.browser) -> ScreenSnapshot {
        Fixtures.screen(app, [Fixtures.element(1, role, label)])
    }

    func key(_ text: String) -> Action {
        guard let stroke = KeyNames.parse(text) else {
            XCTFail("bad key in test: \(text)")
            return .wait(seconds: 0)
        }
        return .key(stroke)
    }
}
