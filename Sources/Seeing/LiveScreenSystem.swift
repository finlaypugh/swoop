import AppKit
import ApplicationServices
import Carbon
import SwoopShared

/// Thin wrapper over the accessibility, window list and keyboard APIs.
struct LiveScreenSystem: ScreenSystem {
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

    func readWindow(processID: Int32) -> WindowContents {
        let app = AXNode(AXUIElementCreateApplication(processID))
        let window = focusedWindow(of: app)
        let menus = app.children(role: "AXApplication", limit: 50).filter { $0.info().role == "AXMenu" }
        let flattener = ElementFlattener(now: { ProcessInfo.processInfo.systemUptime })
        let tree = flattener.flatten(
            window: window,
            extraRoots: menus,
            focusedNode: app.node(kAXFocusedUIElementAttribute)
        )
        let title = window?.info().title
        return WindowContents(
            title: (title?.isEmpty ?? true) ? nil : title,
            elements: tree.elements,
            focused: tree.focused
        )
    }

    func windowFrame(processID: Int32) -> ScreenRect? {
        var main: ScreenRect?
        if isAccessibilityAllowed {
            main = focusedWindow(of: AXNode(AXUIElementCreateApplication(processID)))?.info().frame
        }
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        var menus: [ScreenRect] = []
        // The list runs front to back.
        for entry in list {
            guard (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == processID,
                  let level = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { continue }
            let frame = ScreenRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
            if level == menuLevel {
                menus.append(frame)
            } else if level == 0, main == nil, rect.width >= 50, rect.height >= 50 {
                main = frame
            }
        }
        return main.map { menus.reduce($0, Geometry.union) }
    }

    private func focusedWindow(of app: AXNode) -> AXNode? {
        app.node(kAXFocusedWindowAttribute)
            ?? app.node(kAXMainWindowAttribute)
            ?? app.nodes(kAXWindowsAttribute, limit: 1).first
    }
}
