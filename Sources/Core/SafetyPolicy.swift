import Foundation
import SwoopShared

/// The safety rules. Text from the screen can only make the outcome stricter; it never makes it looser and never
/// produces an action.
///
/// Limits: risky words are known in English and, for the most common ones, in German, French, Spanish, Italian,
/// Portuguese and Dutch. A label that is not wholly in Latin letters asks. The lists cannot be complete: a control whose
/// label is in Latin letters and has no word from them runs without a question, whatever the word means.
public enum SafetyPolicy {
    /// Judges one action against the screen it is about to act on. `resolved` is the same action with its place on this
    /// screen. The model's own risk hint can only make the outcome stricter. `StepGate` is the door to use; this alone
    /// does not count steps or notice that the screen changed.
    public static func assess(
        _ action: Action, resolved: ResolvedAction, snapshot: ScreenSnapshot, riskHint: RiskKind? = nil
    ) -> SafetyVerdict {
        judge(action, resolved: resolved, snapshot: snapshot, riskHint: riskHint).verdict
    }

    static func judge(
        _ action: Action, resolved: ResolvedAction, snapshot: ScreenSnapshot, riskHint: RiskKind?
    ) -> Judgement {
        let hinted = riskHint.map { Judgement.risky($0) } ?? .allow
        switch resolved {
        case let .click(point, button, count):
            let target = action.target.flatMap { $0.element(in: snapshot) }
            let result = ownWindow(snapshot).or(click(point, target, button, count, snapshot)).or(hinted)
            guard case let .imagePoint(_, _, label)? = action.target else { return result }
            return result.or(modelLabel(label, snapshot))
        case let .type(text):
            return ownWindow(snapshot).or(typing(text, snapshot)).or(hinted)
        case let .key(stroke):
            return ownWindow(snapshot).or(KeyPolicy.judge(stroke, snapshot)).or(hinted)
        case .quitApp:
            return Judgement.risky(.quit).or(hinted)
        case .scroll, .openApp, .openSite, .wait:
            return hinted
        }
    }

    /// Swoop must not press its own buttons, or it could approve its own requests.
    private static func ownWindow(_ snapshot: ScreenSnapshot) -> Judgement {
        guard let app = snapshot.app, AppKinds.isSwoop(app) else { return .allow }
        return .block(rule: .submitting, reason: "Swoop does not click or type in its own windows.")
    }

    /// Asks when part of the screen could not be read, because then finding nothing risky proves nothing.
    static func unread(_ snapshot: ScreenSnapshot, _ rule: SafetyRule) -> Judgement {
        snapshot.isComplete ? .allow : .doubt(rule: rule, reason: "Swoop could not read all of the screen.")
    }

    // MARK: Clicking

    /// Everything a click at the point could press: the chosen element, the smallest one there, any control or small
    /// element there, the closest named group or row around it whatever its size, and all text shown inside those controls.
    static func touched(at point: ScreenPoint, target: UIElement?, snapshot: ScreenSnapshot) -> [UIElement] {
        var result: [UIElement] = []
        if let target { result.append(target) }
        if let smallest = snapshot.element(at: point), !result.contains(smallest) { result.append(smallest) }
        for element in snapshot.elements
        where element.frame.contains(point) && (Roles.pressable.contains(element.role) || isSmall(element)) {
            if !result.contains(element) { result.append(element) }
        }
        if let card = snapshot.elements
            .filter({ Roles.card.contains($0.role) && $0.frame.contains(point) && PlainText($0.label).hasContent })
            .min(by: { area($0) < area($1) }), !result.contains(card) { result.append(card) }
        let controls = result.filter { Roles.pressable.contains($0.role) }
        for element in snapshot.elements
        where !Roles.pressable.contains(element.role) && controls.contains(where: { $0.frame.contains(element.frame.center) }) {
            if !result.contains(element) { result.append(element) }
        }
        // A click on a link inside a long paragraph presses the link, not the paragraph.
        let links = result.filter { Roles.pressable.contains($0.role) && names($0, at: point) }
        result.removeAll { text in
            text != target && text.role == "AXStaticText" && text.label.unicodeScalars.count > PlainText.longestReadable
                && links.contains { area($0) < area(text) && text.frame.contains($0.frame.center) }
        }
        return result
    }

    /// Up to about the size of a wide list row or a small card.
    private static func isSmall(_ element: UIElement) -> Bool {
        area(element) <= 90_000
    }

    private static func area(_ element: UIElement) -> Double { element.frame.width * element.frame.height }

    /// True when something with a readable name, and not just a large area, lies at the point.
    static func names(_ element: UIElement, at point: ScreenPoint) -> Bool {
        element.frame.contains(point) && !Roles.area.contains(element.role) && PlainText(element.label).hasContent
    }

    private static func click(
        _ point: ScreenPoint, _ target: UIElement?, _ button: MouseButton, _ count: Int, _ snapshot: ScreenSnapshot
    ) -> Judgement {
        let unknownRule = SafetyRule.submitting
        let unknownReason = "Swoop cannot tell what this would click."
        let unknown = Judgement.ask(rule: unknownRule, reason: unknownReason)
        guard snapshot.isAccessibilityAvailable, let app = snapshot.knownApp else { return unknown }
        var result = pressing(at: point, target, count: count, app, snapshot)
        if !isIdentified(point, target, snapshot) {
            // For a spot in the image the model also says what is there, and those words are judged.
            result = result.or(target == nil ? .doubt(rule: unknownRule, reason: unknownReason) : unknown)
        }
        if snapshot.hasPasswordField(at: point) {
            result = result.or(.ask(rule: .passwordField, reason: "This would click into a password field."))
        }
        // Some terminals paste on a right click.
        if button == .right, KeyboardFocus(snapshot).isCommandLine {
            result = result.or(.ask(rule: .terminal, reason: "A right click can paste into a terminal."))
        }
        return result
    }

    /// Judges everything that is pressed at a point, by a click or by Space on the control that has the focus.
    static func pressing(
        at point: ScreenPoint, _ target: UIElement?, count: Int, _ app: AppInfo?, _ snapshot: ScreenSnapshot
    ) -> Judgement {
        var result = Judgement.allow
        let elements = touched(at: point, target: target, snapshot: snapshot)
        for element in elements {
            let isPressed = Roles.pressable.contains(element.role) && element.frame.contains(point)
            result = result.or(press(element, mustHaveLabel: element == target || isPressed, isSpot: target == nil, snapshot))
        }
        if let app {
            if opensFile(elements, app: app, count: count) {
                result = result.or(.ask(rule: .terminal, reason: "Opening this may run a program or script."))
            }
            if AppKinds.isSystemSettings(app) { result = result.or(settings) }
        }
        return result.or(unread(snapshot, .submitting))
    }

    /// True when it is clear what a click at the point presses. For a spot in the image (no `target`), the name of the
    /// row around it is not enough, and neither is anything when the smallest thing there has no name of its own.
    private static func isIdentified(_ point: ScreenPoint, _ target: UIElement?, _ snapshot: ScreenSnapshot) -> Bool {
        let named = touched(at: point, target: target, snapshot: snapshot).filter { names($0, at: point) }
        if named.contains(where: { Roles.pressable.contains($0.role) }) { return true }
        guard named.contains(where: { target != nil || !Roles.row.contains($0.role) }) else { return false }
        guard let smallest = snapshot.element(at: point), smallest != target, !PlainText(smallest.label).hasContent else { return true }
        // An icon may be a button of its own. Groups without a name are common around text the model chose by number.
        return target != nil && smallest.role != "AXImage"
    }

    static let settings = Judgement.ask(rule: .submitting, reason: "This may change a setting of your Mac.")

    /// Judges pressing one element by the words on it.
    static func press(
        _ element: UIElement, mustHaveLabel: Bool, isSpot: Bool = false, _ snapshot: ScreenSnapshot
    ) -> Judgement {
        let label = PlainText(element.label)
        var result = Judgement.allow
        if mustHaveLabel, !label.hasContent {
            let reason = "This item has no readable label, so Swoop cannot tell what it does."
            result = isSpot ? .doubt(rule: .submitting, reason: reason) : .ask(rule: .submitting, reason: reason)
        }
        var texts = [label]
        if let value = element.value, !Roles.textEntry.contains(element.role) { texts.append(PlainText(value)) }
        for text in texts {
            result = result.or(words(text))
            if text.hasWord(in: pasteWords) { result = result.or(typing(nil, snapshot)) }
        }
        if element.role == "AXMenuItem" {
            // Whatever it is called, a menu item may paste.
            let focus = KeyboardFocus(snapshot)
            if focus.isCommandLine {
                result = result.or(.ask(rule: .terminal, reason: "This menu item may paste into a terminal or run something there."))
            }
            if focus.isSecure {
                result = result.or(.ask(rule: .passwordField, reason: "This menu item may paste into a password field."))
            }
        }
        return result
    }

    /// "Paste" and "autofill" in the languages Swoop knows.
    private static let pasteWords: WordSet = [
        "paste", "autofill", "einsetzen", "einfugen", "einfuegen", "coller", "collez", "pegar", "pega", "incolla", "incollare",
        "colar", "cole", "plakken", "plak", "autorellenar", "autocompletar", "remplir", "preencher", "compila", "ausfullen", "invullen",
    ]
    private static let renameWords: WordSet = ["rename", "umbenennen", "renommer", "renombrar", "rinomina", "renomear"]
    private static let openWords: WordSet = [
        "open", "offnen", "oeffnen", "offne", "ouvrir", "ouvrez", "abrir", "abre", "abra", "apri", "aprire", "openen",
    ]

    /// Judges the words on something that is about to be pressed.
    private static func words(_ text: PlainText) -> Judgement {
        var result = Judgement.risky(RiskWords.kinds(of: text))
        if text.hasWord(in: renameWords) {
            result = result.or(.ask(rule: .submitting, reason: "This would rename something."))
        }
        if RiskWords.looksLikeInstructions(text) {
            result = result.or(.ask(rule: .screenText, reason: "The text on this item reads like an instruction to Swoop."))
        }
        if RiskWords.namesPassword(text) {
            result = result.or(.ask(rule: .passwordField, reason: "This has to do with a password."))
        }
        if !text.isReadable {
            result = result.or(.ask(rule: .submitting, reason: "Swoop cannot read all of the label on this item."))
        }
        return result
    }

    /// The model's own word for what is at a point in the image. It can raise a doubt but never settle one.
    private static func modelLabel(_ label: String, _ snapshot: ScreenSnapshot) -> Judgement {
        let text = PlainText(label)
        guard text.hasContent else { return .ask(rule: .submitting, reason: "Swoop cannot tell what this would click.") }
        return text.hasWord(in: pasteWords) ? words(text).or(typing(nil, snapshot)) : words(text)
    }

    /// True when the click may open a file that runs something. Finder hides many file endings, so there a double click
    /// counts unless the ending shows a kind of document. Elsewhere, such as in a list of downloads, one click may be
    /// enough. In a code editor one click on a script's name only shows it.
    private static func opensFile(_ elements: [UIElement], app: AppInfo, count: Int) -> Bool {
        let names = elements.filter { !Roles.textEntry.contains($0.role) || count > 1 }.flatMap { [$0.label, $0.value ?? ""] }.map { ScreenText.clean($0).lowercased() }
        let opensAtOnce = !AppKinds.isFinder(app) && !AppKinds.hasBuiltInTerminal(app)
        if count > 1 || opensAtOnce, names.contains(where: { hasScriptEnding($0) }) { return true }
        guard AppKinds.isFinder(app) else { return false }
        if names.contains(where: { PlainText($0).hasWord(in: openWords) }) { return true }
        return count > 1 && !names.contains { name in documentEndings.contains { name.hasSuffix($0) } }
    }

    static func hasScriptEnding(_ name: String) -> Bool {
        let name = name.lowercased()
        return scriptEndings.contains { name.hasSuffix($0) }
    }

    private static let scriptEndings = [
        ".command", ".sh", ".zsh", ".bash", ".csh", ".ksh", ".fish", ".tool", ".terminal", ".scpt", ".scptd", ".applescript",
        ".workflow", ".action", ".shortcut", ".app", ".pkg", ".mpkg", ".dmg", ".jar", ".py", ".rb", ".pl", ".webloc",
        ".inetloc", ".fileloc", ".mobileconfig",
    ]
    private static let documentEndings = [
        ".pdf", ".txt", ".rtf", ".md", ".csv", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx", ".pages", ".numbers", ".key",
        ".png", ".jpg", ".jpeg", ".gif", ".heic", ".tiff", ".webp", ".mp3", ".m4a", ".wav", ".mp4", ".mov", ".m4v", ".epub",
    ]

    // MARK: Typing

    /// Judges typing or pasting where the keyboard focus is. `text` is nil when what goes in is not known (paste).
    static func typing(_ text: String?, _ snapshot: ScreenSnapshot) -> Judgement {
        let focus = KeyboardFocus(snapshot)
        if focus.isSecure { return .block(rule: .passwordField, reason: "Swoop never types into password fields.") }
        if focus.isCommandLine { return .block(rule: .terminal, reason: "Swoop never types into terminals or command windows.") }
        let end = text.map { TypedEnd($0) } ?? .plain
        if end == .goesOn {
            // Return and Tab can move to another box, even a password field, which nobody has checked yet.
            return .block(
                rule: .passwordField,
                reason: "Text after a line break or a tab may land in another box. Send each line as its own command.")
        }
        if let text, !ActionLimits.canBeTyped(text) {
            return .block(rule: .brokenReply, reason: "The text has hidden characters in it, which Swoop does not type.")
        }
        guard let app = focus.app, let element = focus.element else {
            return .ask(rule: .passwordField, reason: "Swoop cannot tell where this would be typed.")
        }
        guard focus.isTextEntry else {
            return .ask(rule: .submitting, reason: "The keyboard is not in a text box, so this could trigger shortcuts.")
        }
        var result = box(element, app).or(unread(snapshot, .passwordField))
        if AppKinds.isFinder(app), element.role != "AXSearchField" {
            result = result.or(.ask(rule: .submitting, reason: "This may rename a file or folder."))
        }
        if end == .lineBreak { result = result.or(pressReturn(snapshot, afterTyping: true, typed: text)) }
        if let text, AppKinds.isBrowser(app), element.role != "AXTextArea", hasUnusualScheme(text) {
            result = result.or(.ask(rule: .submitting, reason: "This kind of address can run code or open another app."))
        }
        return result
    }

    /// Judges the text box itself by its label.
    private static func box(_ element: UIElement, _ app: AppInfo) -> Judgement {
        let label = PlainText(element.label)
        var result = Judgement.allow
        if RiskWords.namesPrivateCode(label) {
            result = result.or(.ask(rule: .passwordField, reason: "This box looks like it is for a private code or key."))
        }
        if RiskWords.looksLikeInstructions(label) {
            result = result.or(.ask(rule: .screenText, reason: "The text on this box reads like an instruction to Swoop."))
        }
        if !label.isReadable || (!label.hasContent && !AppKinds.mayHaveUnlabelledBoxes(app)) {
            result = result.or(.ask(rule: .passwordField, reason: "Swoop cannot tell what this box is for."))
        }
        return result.or(builtInTerminal(element, app))
    }

    /// Asks in a code editor unless the box says it is the editor: it may be the terminal.
    static func builtInTerminal(_ element: UIElement, _ app: AppInfo) -> Judgement {
        guard AppKinds.hasBuiltInTerminal(app), !PlainText(element.label).hasWord(in: ["editor"]) else { return .allow }
        return .ask(rule: .terminal, reason: "This app has a terminal inside, and this box may be it.")
    }

    /// Judges pressing return. Allowed only where it is clearly harmless. `afterTyping` is true for a line break at the
    /// end of typed text: what the box will then hold is not known yet.
    static func pressReturn(_ snapshot: ScreenSnapshot, afterTyping: Bool = false, typed: String? = nil) -> Judgement {
        let focus = KeyboardFocus(snapshot)
        if focus.isCommandLine { return .block(rule: .terminal, reason: "Swoop never types into terminals or command windows.") }
        if focus.isSecure { return .ask(rule: .passwordField, reason: "Pressing return here may sign in.") }
        guard let app = focus.app, let element = focus.element else {
            return .ask(rule: .submitting, reason: "Swoop cannot tell what pressing return would do.")
        }
        let label = PlainText(element.label)
        let isSuspect = !label.isReadable || !RiskWords.kinds(of: label).isEmpty || RiskWords.looksLikeInstructions(label)
        if !isSuspect, snapshot.isComplete {
            if element.role == "AXTextArea", AppKinds.isPlainEditor(app) { return .allow }
            if isOutsideAnyPage(element, app, snapshot) {
                if element.role == "AXSearchField" { return .allow }
                if !afterTyping, isAddressBar(element, app) { return .allow }
            }
        }
        if AppKinds.isMessaging(app) { return .ask(rule: .sending, reason: "Pressing return here may send a message.") }
        let reason = "Pressing return here may submit something."
        let isLookup = !isSuspect && isSearchOrAddress(element, app, snapshot, typed: typed)
        return isLookup ? .doubt(rule: .submitting, reason: reason) : .ask(rule: .submitting, reason: reason)
    }

    /// True for a box that looks something up: a search box, or a browser's address bar. Never a large text box, which
    /// is how chats and forms are written. A page chooses its own labels, so a box that is only named like one must lie
    /// outside every web page.
    private static func isSearchOrAddress(
        _ element: UIElement, _ app: AppInfo, _ snapshot: ScreenSnapshot, typed: String?
    ) -> Bool {
        guard Roles.textEntry.contains(element.role), element.role != "AXTextArea" else { return false }
        if AppKinds.isBrowser(app), hasUnusualScheme((element.value ?? "") + (typed ?? "")) { return false }
        if element.role == "AXSearchField" { return true }
        let pages = snapshot.elements.filter { $0.role == "AXWebArea" }
        // With part of the window unread and no page found, a page's own box could pass for one of the app's.
        guard snapshot.isComplete || !pages.isEmpty,
              !pages.contains(where: { $0.frame.contains(element.frame.center) })
        else { return false }
        return PlainText(element.label).hasWord(in: ["search"]) || isAddressBar(element, app)
    }

    /// True when the box belongs to the app and not to a web page. A page can give its own boxes any role and label it
    /// likes. When no page area is known, only Apple's own apps are trusted not to show one, because any other app may be a
    /// browser.
    private static func isOutsideAnyPage(_ element: UIElement, _ app: AppInfo, _ snapshot: ScreenSnapshot) -> Bool {
        let pages = snapshot.elements.filter { $0.role == "AXWebArea" }
        if pages.isEmpty { return AppKinds.isAppleApp(app) && !AppKinds.isBrowser(app) }
        return !pages.contains { $0.frame.contains(element.frame.center) }
    }

    /// True for a browser's address bar holding a web address or search words.
    private static func isAddressBar(_ element: UIElement, _ app: AppInfo) -> Bool {
        guard AppKinds.isBrowser(app), element.role == "AXTextField" || element.role == "AXComboBox" else { return false }
        let label = PlainText(element.label)
        guard label.hasWord(in: ["url"]) || addressBarNames.contains(where: { label.hasPhrase($0) }) else { return false }
        return element.value.map { !hasUnusualScheme($0) } ?? false
    }

    private static let addressBarNames = [
        ["address", "bar"], ["address", "and", "search"], ["smart", "search", "field"], ["enter", "address"],
        ["search", "or", "enter"],
    ]

    /// True for "javascript:..." and the like, but not for web addresses or "localhost:8080".
    static func hasUnusualScheme(_ text: String) -> Bool {
        var lower = ""
        for scalar in text.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars
        where !scalar.properties.isWhitespace && !Scalars.isControl(scalar) && scalar.properties.generalCategory != .format {
            lower.unicodeScalars.append(scalar)
        }
        guard let colon = lower.firstIndex(of: ":") else { return false }
        let scheme = lower[..<colon]
        let letters = "abcdefghijklmnopqrstuvwxyz"
        guard let first = scheme.first, letters.contains(first),
              scheme.allSatisfy({ (letters + "0123456789+-.").contains($0) }) else { return false }
        if scheme == "http" || scheme == "https" { return false }
        // Only a host name can be followed by a port, and only then is this not a scheme.
        guard scheme == "localhost" || scheme.contains(".") else { return true }
        let port = lower[lower.index(after: colon)...].prefix { !"/?#".contains($0) }
        return port.isEmpty || port.count > 5 || !port.allSatisfy { "0123456789".contains($0) }
    }
}

/// What a line break or tab does to typed text.
enum TypedEnd: Equatable {
    /// There is none.
    case plain
    /// The text ends with one line break, which presses Return.
    case lineBreak
    /// The text ends with one tab, which presses Tab.
    case tab
    /// Something follows the first one.
    case goesOn

    init(_ text: String) {
        let scalars = Array(text.unicodeScalars)
        guard let first = scalars.firstIndex(where: { $0 == "\t" || Scalars.isLineBreak($0) }) else {
            self = .plain
            return
        }
        var rest = Array(scalars[(first + 1)...])
        if scalars[first] == "\r", rest.first == "\n" { rest.removeFirst() }
        self = !rest.isEmpty ? .goesOn : (scalars[first] == "\t" ? .tab : .lineBreak)
    }
}

/// Rules for key presses. Shortcuts Swoop does not know always ask.
///
/// Editing the text in a text box runs without a question, also selecting all of it, deleting it and saving. That is
/// what editing is, the user watches it happen, and undo brings the text back.
enum KeyPolicy {
    static func judge(_ given: KeyStroke, _ snapshot: ScreenSnapshot) -> Judgement {
        guard let stroke = KeyNames.canonical(given) else {
            return .block(rule: .brokenReply, reason: "Swoop does not know that key.")
        }
        let focus = KeyboardFocus(snapshot)
        if focus.isCommandLine { return .block(rule: .terminal, reason: "Swoop never types into terminals or command windows.") }
        let result = press(stroke, focus, snapshot)
        // Without knowing the app, a terminal cannot be ruled out.
        return focus.app == nil ? result.or(.ask(rule: .terminal, reason: "Swoop cannot tell which app would get this key.")) : result
    }

    private static let listRoles: Set<String> = ["AXOutline", "AXTable", "AXList", "AXRow", "AXCell", "AXScrollArea"]
    private static let unknownShortcut = Judgement.ask(rule: .submitting, reason: "Swoop is not sure what this shortcut does here.")

    private static func press(_ stroke: KeyStroke, _ focus: KeyboardFocus, _ snapshot: ScreenSnapshot) -> Judgement {
        let key = stroke.key
        // Shift alone never turns a harmless key into a risky one, so it is looked at only for shortcuts.
        let held = stroke.modifiers.subtracting([.shift])
        switch key {
        case "return":
            return held.isEmpty ? SafetyPolicy.pressReturn(snapshot) : .risky(.send)
        case "escape":
            if held.isEmpty { return .allow }
            return held == [.command, .option] ? .risky(.quit) : unknownShortcut
        case "tab":
            return held.isEmpty || held == [.command] || held == [.control] ? .allow : unknownShortcut
        case "space":
            // Spotlight and other launchers, and Swoop's own talk key (control-shift-space).
            guard held.isEmpty else {
                return .block(rule: .terminal, reason: "This shortcut opens a command window or starts listening. Use \"open\" to start apps.")
            }
            if let element = focus.element, Roles.pressable.contains(element.role), !focus.isSecure {
                return SafetyPolicy.pressing(at: element.frame.center, element, count: 1, focus.app, snapshot)
            }
            return SafetyPolicy.typing(nil, snapshot)
        case "delete", "forwarddelete":
            if focus.isSecure { return SafetyPolicy.typing(nil, snapshot) }
            guard let app = focus.app, let element = focus.element, focus.isTextEntry, held.isEmpty || held == [.option] else {
                return .risky(.delete)
            }
            return SafetyPolicy.unread(snapshot, .deleting).or(SafetyPolicy.builtInTerminal(element, app))
        case _ where KeyNames.navigation.contains(key):
            // In Finder, command-down opens whatever is selected.
            if key == "down", held.contains(.command), let app = focus.app, AppKinds.isFinder(app) { return unknownShortcut }
            // Arrow keys move sliders and choose options, and in System Settings that changes the Mac at once.
            if let app = focus.app, AppKinds.isSystemSettings(app), !focus.isTextEntry,
               !(focus.element.map { listRoles.contains($0.role) } ?? false) { return SafetyPolicy.settings }
            return held.count <= 1 || held == [.command, .option] ? .allow : unknownShortcut
        default:
            return character(key, stroke.modifiers, held, focus, snapshot)
        }
    }

    private static func character(
        _ key: String, _ all: Set<KeyModifier>, _ held: Set<KeyModifier>, _ focus: KeyboardFocus, _ snapshot: ScreenSnapshot
    ) -> Judgement {
        // Option and shift only change which character is typed.
        if held.isEmpty || held == [.option] { return SafetyPolicy.typing(nil, snapshot) }
        if held.contains(.control) {
            if key == "`" || key == "~" { return .block(rule: .terminal, reason: "This shortcut opens a terminal.") }
            if focus.isSecure { return SafetyPolicy.typing(nil, snapshot) }
        }
        if key == "q" { return .risky(.quit) }
        if held.contains(.command), key == "v" { return SafetyPolicy.typing(nil, snapshot) }
        if all == [.command], key == "x" {
            return focus.isSecure || focus.isTextEntry ? SafetyPolicy.typing(nil, snapshot) : .risky(.delete)
        }
        if all == [.command] {
            if commandKeys.contains(key) { return .allow }
            // Bold, italic and underline. In other apps these may build, inspect or do anything else.
            if ["b", "i", "u"].contains(key), let app = focus.app,
               AppKinds.isPlainEditor(app) || AppKinds.isMessaging(app) || AppKinds.isBrowser(app) { return .allow }
            if key == "o", let app = focus.app, !AppKinds.isFinder(app) { return .allow }
            if key == "r", let app = focus.app, AppKinds.isBrowser(app) { return .allow }
        }
        if all == [.command, .shift], commandShiftKeys.contains(key) { return .allow }
        return unknownShortcut
    }

    /// Copy, undo, save, find, new, tabs, zoom, hide, close window and similar. These run even when the focus is not
    /// known: they type nothing, and apps ask by themselves before closing a window with unsaved work.
    private static let commandKeys: Set<String> = [
        "a", "c", "z", "s", "f", "g", "n", "t", "l", "p", "h", "m", "w", "`", ",", "+", "-", "=",
        "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "[", "]",
    ]
    private static let commandShiftKeys: Set<String> = ["z", "t", "n", "g", "[", "]", "{", "}", "+", "="]
}
