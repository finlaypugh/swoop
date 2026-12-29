import AppKit
import SwoopShared

/// The permissions entry in the menu, supplied by the App.
public struct PermissionsMenuEntry {
    /// Read each time the menu opens, such as "Permissions: all granted".
    public var title: @MainActor () -> String
    /// Called when the entry is chosen.
    public var open: @MainActor () -> Void

    public init(title: @escaping @MainActor () -> String, open: @escaping @MainActor () -> Void) {
        self.title = title
        self.open = open
    }
}

/// What a menu entry does.
enum MenuCommand: Equatable {
    case openCommandBar
    case choose(ModelChoice)
    case practiceMode(Bool)
    case spokenReplies(Bool)
    case keepTalking(Bool)
    case permissions
    case update
    case quit
}

/// One menu row, described without AppKit.
struct MenuEntry: Equatable {
    var title: String
    var command: MenuCommand?
    var isOn = false
    var children: [MenuEntry] = []
    var isSeparator = false

    static let separator = MenuEntry(title: "", isSeparator: true)

    @MainActor
    static func menu(
        for model: AssistantViewModel, permissionsTitle: String, updateTitle: String? = nil,
        timingTitle: String? = nil, offersKeepTalking: Bool = false
    ) -> [MenuEntry] {
        let models = model.modelOptions.map {
            MenuEntry(title: $0.title, command: .choose($0.choice), isOn: $0.choice == model.modelChoice)
        }
        let updates = updateTitle.map { [MenuEntry(title: $0, command: .update)] } ?? []
        let keepTalking = offersKeepTalking ? [
            MenuEntry(
                title: "Keep talking",
                command: .keepTalking(!model.keepsTalking),
                isOn: model.keepsTalking
            ),
        ] : []
        // No command, so the row is only there to be read.
        let timings = timingTitle.map { [MenuEntry(title: $0)] } ?? []
        return [
            MenuEntry(title: "Open command bar", command: .openCommandBar),
            .separator,
            MenuEntry(title: "Model", children: models),
            MenuEntry(
                title: "Practice mode",
                command: .practiceMode(!model.isPracticeSwitchOn),
                isOn: model.isPracticeSwitchOn
            ),
            MenuEntry(
                title: "Spoken replies",
                command: .spokenReplies(!model.speaksReplies),
                isOn: model.speaksReplies
            ),
        ] + keepTalking + [
            .separator,
            MenuEntry(title: permissionsTitle, command: .permissions),
        ] + updates + timings + [
            MenuEntry(title: "Quit Swoop", command: .quit),
        ]
    }
}

/// The menu bar item.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private var item: NSStatusItem?
    private var isMicrophoneOn = false
    private let entries: () -> [MenuEntry]
    private let perform: (MenuCommand) -> Void

    init(entries: @escaping () -> [MenuEntry], perform: @escaping (MenuCommand) -> Void) {
        self.entries = entries
        self.perform = perform
    }

    func install() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.item = item
        showImage()
    }

    /// The sign that stays visible while the command bar is hidden.
    func showMicrophone(on isOn: Bool) {
        guard isOn != isMicrophoneOn else { return }
        isMicrophoneOn = isOn
        showImage()
    }

    private func showImage() {
        item?.button?.image = Self.image(isMicrophoneOn: isMicrophoneOn)
    }

    static func image(isMicrophoneOn: Bool) -> NSImage? {
        NSImage(
            systemSymbolName: isMicrophoneOn ? "mic.fill" : "cursorarrow.rays",
            accessibilityDescription: isMicrophoneOn ? "Swoop, microphone on" : "Swoop")
    }

    func remove() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for entry in entries() { menu.addItem(menuItem(entry)) }
    }

    private func menuItem(_ entry: MenuEntry) -> NSMenuItem {
        if entry.isSeparator { return .separator() }
        let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
        item.state = entry.isOn ? .on : .off
        if let command = entry.command {
            item.target = self
            item.action = #selector(choose(_:))
            item.representedObject = command
        }
        if !entry.children.isEmpty {
            let submenu = NSMenu()
            for child in entry.children { submenu.addItem(menuItem(child)) }
            item.submenu = submenu
        }
        return item
    }

    @objc private func choose(_ sender: NSMenuItem) {
        if let command = sender.representedObject as? MenuCommand { perform(command) }
    }
}
