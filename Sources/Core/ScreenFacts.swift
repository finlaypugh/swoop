import Foundation
import SwoopShared

/// Accessibility roles, grouped by what they mean for safety.
enum Roles {
    /// Controls that do something when pressed.
    static let pressable: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXMenuBarItem", "AXPopUpButton", "AXCheckBox",
        "AXRadioButton", "AXDisclosureTriangle", "AXDockItem", "AXSwitch", "AXToggle", "AXTab",
    ]
    static let textEntry: Set<String> = [
        "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField",
    ]
    /// Large areas whose label says nothing about the exact spot being clicked.
    static let area: Set<String> = [
        "AXWindow", "AXApplication", "AXGroup", "AXWebArea", "AXScrollArea", "AXSplitGroup", "AXLayoutArea",
        "AXUnknown", "AXSheet", "AXDialog", "AXList", "AXTable", "AXOutline", "AXToolbar", "AXBrowser", "AXImage",
        "AXCanvas", "AXTabGroup", "AXDrawer", "AXPopover", "AXGrid", "",
    ]
    /// Things that hold other things. Their name says what they are about, not what each spot in them does.
    static let row: Set<String> = ["AXRow", "AXCell", "AXOutlineRow"]
    static let card: Set<String> = row.union(["AXGroup", "AXLayoutItem"])
    /// Controls whose state decides what a form will do.
    static let choice: Set<String> = ["AXCheckBox", "AXRadioButton", "AXSwitch", "AXToggle", "AXPopUpButton", "AXSlider", "AXIncrementor"]
}

/// Which kind of app is in front. Judged by the app's own identity, never by text in its window.
enum AppKinds {
    static func isSwoop(_ app: AppInfo) -> Bool {
        PlainText(app.name).isWord(in: ["swoop"]) || identifier(app) == "swoop" || identifier(app).hasSuffix(".swoop")
    }

    /// Terminals, launchers and script runners: anything where typed text can become a command.
    static func runsCommands(_ app: AppInfo) -> Bool {
        if hasPrefix(app, commandBundles) { return true }
        let name = PlainText(app.name)
        return name.hasWord(in: commandNames) || name.isWord(in: wholeCommandNames)
    }

    static func isBrowser(_ app: AppInfo) -> Bool { hasPrefix(app, browserBundles) }
    static func isMessaging(_ app: AppInfo) -> Bool { hasPrefix(app, messagingBundles) }
    static func isPlainEditor(_ app: AppInfo) -> Bool { hasPrefix(app, editorBundles) }
    static func isFinder(_ app: AppInfo) -> Bool { hasPrefix(app, ["com.apple.finder"]) }

    /// Apps by Apple, whose own search fields only search.
    static func isAppleApp(_ app: AppInfo) -> Bool { hasPrefix(app, ["com.apple"]) }

    static func isSystemSettings(_ app: AppInfo) -> Bool {
        hasPrefix(app, ["com.apple.systempreferences", "com.apple.systemsettings"])
            || PlainText(app.name).isWord(in: ["systemsettings", "systempreferences"])
    }

    /// Code editors with a terminal or command line inside, which may not say what it is.
    static func hasBuiltInTerminal(_ app: AppInfo) -> Bool {
        hasPrefix(app, builtInTerminalBundles) || PlainText(app.name).isWord(in: builtInTerminalNames)
    }

    /// Apps where a text box without a label is normal and not a worry.
    static func mayHaveUnlabelledBoxes(_ app: AppInfo) -> Bool {
        isPlainEditor(app) || isMessaging(app) || isFinder(app)
    }

    private static func identifier(_ app: AppInfo) -> String {
        app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func hasPrefix(_ app: AppInfo, _ list: [String]) -> Bool {
        let id = identifier(app)
        return list.contains { id == $0 || id.hasPrefix($0 + ".") || id.hasPrefix($0 + "-") }
    }

    private static let commandBundles = [
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp", "net.kovidgoyal.kitty", "org.alacritty",
        "io.alacritty", "com.github.wez.wezterm", "org.wezfurlong.wezterm", "com.mitchellh.ghostty", "co.zeit.hyper",
        "org.tabby", "com.raphaelamorim.rio", "com.termius", "com.panic.prompt", "org.xquartz.x11",
        "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts", "com.apple.spotlight",
        "com.runningwithcrayons.alfred", "com.runningwithcrayons.alfred-preferences", "com.raycast", "at.obdev.launchbar",
        "com.blacktree.quicksilver", "dev.commandline.waveterm", "com.vandyke.securecrt",
    ]
    private static let builtInTerminalBundles = [
        "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.vscodium", "com.todesktop.230313mzl4w4u92",
        "com.exafunction.windsurf", "com.jetbrains", "com.google.android.studio", "dev.zed.zed", "com.apple.dt.xcode",
        "org.gnu.emacs", "org.vim.macvim", "com.panic.nova", "org.eclipse",
    ]
    private static let builtInTerminalNames: WordSet = [
        "code", "visualstudiocode", "vscodium", "cursor", "windsurf", "zed", "xcode", "emacs", "macvim", "neovide", "nova",
        "eclipse", "androidstudio", "intellijidea", "intellijideaultimate", "intellijideace", "pycharm", "webstorm",
        "goland", "clion", "rider", "phpstorm", "rubymine", "rustrover", "datagrip",
    ]
    private static let commandNames: WordSet = [
        "terminal", "iterm", "iterm2", "kitty", "alacritty", "wezterm", "ghostty", "tabby", "termius", "xterm",
        "xquartz", "alfred", "raycast", "launchbar", "quicksilver", "spotlight",
    ]
    private static let wholeCommandNames: WordSet = [
        "hyper", "warp", "rio", "scripteditor", "applescripteditor", "automator", "shortcuts", "prompt", "prompt3",
        "warppreview", "wave", "waveterm", "securecrt", "coolretroterm",
    ]
    private static let browserBundles = [
        "com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome", "org.chromium.chromium",
        "org.mozilla.firefox", "company.thebrowser.browser", "com.microsoft.edgemac", "com.brave.browser",
        "com.vivaldi.vivaldi", "com.operasoftware.opera",
    ]
    private static let messagingBundles = [
        "com.apple.mobilesms", "com.apple.mail", "com.tinyspeck.slackmacgap", "com.hnc.discord",
        "net.whatsapp.whatsapp", "ru.keepcoder.telegram", "org.telegram.desktop", "com.microsoft.teams",
        "com.microsoft.teams2", "com.microsoft.outlook", "org.whispersystems.signal-desktop",
        "com.readdle.smartemail-mac", "com.readdle.sparkdesktop", "us.zoom.xos", "com.facebook.archon",
    ]
    /// Editors where return only starts a new line. Editors with a built-in terminal or chat are left out on purpose.
    private static let editorBundles = [
        "com.apple.textedit", "com.apple.notes", "com.apple.stickies", "com.apple.iwork.pages", "com.barebones.bbedit",
        "com.sublimetext.3", "com.sublimetext.4", "com.coteditor.coteditor", "com.macromates.textmate",
        "pro.writer.mac", "net.shinyfrog.bear", "com.microsoft.word",
    ]
}

extension ScreenSnapshot {
    /// The front app, or nil when neither its name nor its identifier is known.
    var knownApp: AppInfo? {
        app.flatMap { app in
            [app.name, app.bundleID].allSatisfy { ScreenText.clean($0).isEmpty } ? nil : app
        }
    }

    /// Like `hasSecureElement`, and also knows a password field by its role.
    func hasPasswordField(at point: ScreenPoint) -> Bool {
        hasSecureElement(at: point)
            || (elements + (focused.map { [$0] } ?? [])).contains { $0.role == "AXSecureTextField" && $0.frame.contains(point) }
    }
}

/// Facts about where the keyboard would type.
struct KeyboardFocus {
    let app: AppInfo?
    /// The focused element, or nil when it is not known for certain.
    let element: UIElement?
    let isSecure: Bool
    let isCommandLine: Bool

    init(_ snapshot: ScreenSnapshot) {
        app = snapshot.knownApp
        let focused = snapshot.focused
        element = snapshot.isAccessibilityAvailable ? focused : nil
        isSecure = snapshot.isSecureInputActive || focused.map { Self.isSecure($0, snapshot) } ?? false
        isCommandLine = snapshot.app.map { AppKinds.runsCommands($0) } ?? false
            || focused.map { Self.isCommandLine($0, snapshot) } ?? false
    }

    var isTextEntry: Bool { element.map { Roles.textEntry.contains($0.role) } ?? false }

    private static func isSecure(_ focused: UIElement, _ snapshot: ScreenSnapshot) -> Bool {
        if focused.isSecure || focused.role == "AXSecureTextField" { return true }
        if snapshot.hasPasswordField(at: focused.frame.center) { return true }
        if snapshot.elements.contains(where: { ($0.isSecure || $0.role == "AXSecureTextField") && $0.frame == focused.frame }) {
            return true
        }
        // A password box that shows its text is an ordinary text field to the system.
        return !Roles.pressable.contains(focused.role) && RiskWords.namesPassword(PlainText(focused.label))
    }

    private static func isCommandLine(_ focused: UIElement, _ snapshot: ScreenSnapshot) -> Bool {
        if namesCommandLine(focused.label) { return true }
        let middle = focused.frame.center
        return snapshot.elements.contains { element in
            !windowRoles.contains(element.role) && !Roles.pressable.contains(element.role)
                && element.frame.contains(middle) && namesCommandLine(element.label)
        }
    }

    private static func namesCommandLine(_ label: String) -> Bool {
        let text = PlainText(label)
        return text.hasWord(in: commandLineWords) || text.hasPhrase("command", "line")
            || text.hasPhrase("command", "prompt") || text.hasPhrase("command", "palette")
    }

    private static let windowRoles: Set<String> = ["AXWindow", "AXWebArea", "AXApplication"]
    private static let commandLineWords: WordSet = [
        "terminal", "xterm", "shell", "console", "bash", "zsh", "tmux", "powershell", "repl", "ssh",
        "spotlight", "alfred", "raycast",
    ]
}
