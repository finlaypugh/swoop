import AppKit
import ApplicationServices
import Carbon
import SwoopShared

/// Thin wrapper over the accessibility, window list and keyboard APIs.
struct LiveScreenSystem: ScreenSystem {
    private static var menuLevel: Int { Int(CGWindowLevelForKey(.popUpMenuWindow)) }

    var isAccessibilityAllowed: Bool { ScreenPermissions.hasAccessibility }
    var isScreenRecordingAllowed: Bool { ScreenPermissions.hasScreenRecording }
    var isSecureInputActive: Bool { IsSecureEventInputEnabled() }
    var ownProcessID: Int32 { ProcessInfo.processInfo.processIdentifier }

    func frontApp() async -> FrontApp? {
        await MainActor.run {
            NSWorkspace.shared.frontmostApplication.map { app in
                FrontApp(
                    processID: app.processIdentifier,
                    bundleID: app.bundleIdentifier ?? "",
                    name: app.localizedName ?? ""
                )
            }
        }
    }

    func readWindow(
        processID: Int32, deadline: Double, isCancelled: @escaping @Sendable () -> Bool
    ) -> WindowContents {
        let app = AXNode(AXUIElementCreateApplication(processID))
        let flattener = ElementFlattener(
            now: { ProcessInfo.processInfo.systemUptime }, deadline: deadline, isCancelled: isCancelled)
        let focused = app.node(kAXFocusedUIElementAttribute)
        let window = focusedWindow(of: app, processID: processID)
        let menuBar = app.node(kAXMenuBarAttribute)
        let menus = flattener.openMenus(of: app, menuBar: menuBar.found)
        let tree = flattener.flatten(window: window.found, extraRoots: menus.nodes, focusedNode: focused.found)
        // An app that does not support Accessibility says it has no window, whatever is on screen.
        let missesWindow = window.found == nil
            && Geometry.showsWindow(WindowList.onScreen(processID: processID), menuLevel: Self.menuLevel)
        let title = window.found?.info().title ?? ""
        return WindowContents(
            title: title.isEmpty ? nil : title,
            elements: tree.elements,
            focused: tree.focused,
            isComplete: tree.isComplete && !menus.isIncomplete && !missesWindow && !isCancelled()
                && !window.isFailed && !focused.isFailed && !menuBar.isFailed
        )
    }

    func windowFrame(processID: Int32) -> ScreenRect? {
        var reported: ScreenRect?
        if isAccessibilityAllowed {
            let app = AXNode(AXUIElementCreateApplication(processID))
            reported = focusedWindow(of: app, processID: processID).found?.info().frame
        }
        return Geometry.frontWindow(
            reported: reported,
            onScreen: WindowList.onScreen(processID: processID),
            menuLevel: Self.menuLevel
        )
    }

    func windowTitle(processID: Int32) -> String? {
        guard isAccessibilityAllowed else { return nil }
        let app = AXNode(AXUIElementCreateApplication(processID))
        return focusedWindow(of: app, processID: processID).found?.info().title
    }

    /// Falls back to another window only when the app says that none has focus, and only to one that is on screen.
    private func focusedWindow(of app: AXNode, processID: Int32) -> Reading<AXNode> {
        let focused = app.node(kAXFocusedWindowAttribute)
        guard case .absent = focused else { return focused }
        let main = app.node(kAXMainWindowAttribute)
        if main.isFailed { return .failed }
        guard let other = main.found ?? app.nodes(kAXWindowsAttribute, from: 0, limit: 1).nodes.first,
              let frame = other.info().frame,
              Geometry.isListed(frame, in: WindowList.onScreen(processID: processID))
        else { return .absent }
        return .value(other)
    }
}

/// A window the system says is on screen.
struct ListedWindow: Equatable, Sendable {
    var level: Int
    var frame: ScreenRect
}

enum WindowList {
    /// The windows of one process on the current Space, front to back.
    static func onScreen(processID: Int32) -> [ListedWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { entry in
            guard (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == processID,
                  let level = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            return ListedWindow(
                level: level,
                frame: ScreenRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height))
        }
    }
}
