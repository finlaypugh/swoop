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
}

/// Which kind of app is in front. Judged by the app's own identity, never by text in its window.
enum AppKinds {
    static func isSwoop(_ app: AppInfo) -> Bool {
        let id = app.bundleID.lowercased()
        return PlainText(app.name).squashed.contains("swoop") || id == "swoop" || id.hasSuffix(".swoop")
    }

    /// Terminals, launchers and script runners: anything where typed text can become a command.
    static func runsCommands(_ app: AppInfo) -> Bool {
        if hasPrefix(app, commandBundles) { return true }
        let name = PlainText(app.name)
        return name.hasWord(in: commandNames) || name.squashed.contains { wholeCommandNames.contains($0) }
    }

    static func isBrowser(_ app: AppInfo) -> Bool { hasPrefix(app, browserBundles) }
    static func isMessaging(_ app: AppInfo) -> Bool { hasPrefix(app, messagingBundles) }
    static func isPlainEditor(_ app: AppInfo) -> Bool { hasPrefix(app, editorBundles) }
    static func isFinder(_ app: AppInfo) -> Bool { hasPrefix(app, ["com.apple.finder"]) }

    private static func hasPrefix(_ app: AppInfo, _ list: [String]) -> Bool {
        let id = app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return list.contains { id == $0 || id.hasPrefix($0 + ".") || id.hasPrefix($0 + "-") }
    }

    private static let commandBundles = [
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp", "net.kovidgoyal.kitty", "org.alacritty",
        "io.alacritty", "com.github.wez.wezterm", "org.wezfurlong.wezterm", "com.mitchellh.ghostty", "co.zeit.hyper",
        "org.tabby", "com.raphaelamorim.rio", "com.termius", "com.panic.prompt", "org.xquartz.x11",
        "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts", "com.apple.spotlight",
        "com.runningwithcrayons.alfred", "com.runningwithcrayons.alfred-preferences", "com.raycast", "at.obdev.launchbar",
        "com.blacktree.quicksilver",
    ]
    private static let commandNames: Set<String> = [
        "terminal", "iterm", "iterm2", "kitty", "alacritty", "wezterm", "ghostty", "tabby", "termius", "xterm",
        "xquartz", "alfred", "raycast", "launchbar", "quicksilver", "spotlight",
    ]
    private static let wholeCommandNames: Set<String> = [
        "hyper", "warp", "rio", "scripteditor", "applescripteditor", "automator", "shortcuts", "prompt", "prompt3",
        "warppreview",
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

/// Facts about where the keyboard would type.
struct KeyboardFocus {
    let app: AppInfo?
    /// The focused element, or nil when it is not known for certain.
    let element: UIElement?
    let isSecure: Bool
    let isCommandLine: Bool

    init(_ snapshot: ScreenSnapshot) {
        app = snapshot.app
        let focused = snapshot.focused
        element = snapshot.isAccessibilityAvailable ? focused : nil
        isSecure = snapshot.isSecureInputActive || focused.map { Self.isSecure($0, snapshot) } ?? false
        isCommandLine = snapshot.app.map { AppKinds.runsCommands($0) } ?? false
            || focused.map { Self.isCommandLine($0, snapshot) } ?? false
    }

    var isTextEntry: Bool { element.map { Roles.textEntry.contains($0.role) } ?? false }

    private static func isSecure(_ focused: UIElement, _ snapshot: ScreenSnapshot) -> Bool {
        if focused.isSecure || focused.role == "AXSecureTextField" { return true }
        if snapshot.hasSecureElement(at: focused.frame.center) { return true }
        if snapshot.elements.contains(where: { ($0.isSecure || $0.role == "AXSecureTextField") && $0.frame == focused.frame }) {
            return true
        }
        // A password box that shows its text is an ordinary text field to the system.
        return !Roles.pressable.contains(focused.role) && PlainText(focused.label).hasWord(in: passwordWords)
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
        return text.hasWord(in: commandLineWords) || text.hasPhrase(["command", "line"])
            || text.hasPhrase(["command", "prompt"]) || text.hasPhrase(["command", "palette"])
    }

    private static let windowRoles: Set<String> = ["AXWindow", "AXWebArea", "AXApplication"]
    private static let passwordWords: Set<String> = ["password", "passcode", "passphrase", "passwd", "pwd"]
    private static let commandLineWords: Set<String> = [
        "terminal", "xterm", "shell", "console", "bash", "zsh", "tmux", "powershell", "repl", "ssh",
        "spotlight", "alfred", "raycast",
    ]
}
