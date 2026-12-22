import AppKit
import SwiftUI
import SwoopDesign
import SwoopShared

/// The windows Swoop puts on screen.
@MainActor
protocol InterfaceWindows: AnyObject {
    func showCommandBar(takingKeyboard: Bool)
    func hideCommandBar()
    var isCommandBarVisible: Bool { get }
    func releaseKeyboard()
    func showConfirmation(_ request: ConfirmationRequest)
    func hideConfirmation()
    func showMarker(at point: ScreenPoint, label: String)
    func hideMarker()
    /// Reads a change out to VoiceOver users.
    func announce(_ text: String)
}

/// A borderless panel that never activates Swoop, so the app in front stays in front.
private final class SwoopPanel: NSPanel {
    var allowsKey = true
    var onCancel: () -> Void = {}

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel()
    }

    /// The marker must sit exactly on its point, even at a screen edge.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    static func make() -> SwoopPanel {
        let panel = SwoopPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Keep Swoop's own windows out of screenshots where the system allows it.
        panel.sharingType = .none
        return panel
    }
}

/// The real windows.
@MainActor
final class AppKitWindows: InterfaceWindows {
    private static let barSize = CGSize(width: 568, height: 320)

    private let model: AssistantViewModel
    private var bar: SwoopPanel?
    private var card: SwoopPanel?
    private var marker: SwoopPanel?
    /// The command bar was moved aside so a click can reach what is under it.
    private var isBarSteppedAside = false

    init(model: AssistantViewModel) {
        self.model = model
    }

    var isCommandBarVisible: Bool {
        isBarSteppedAside || (bar?.isVisible ?? false)
    }

    func showCommandBar(takingKeyboard: Bool) {
        let panel = bar ?? makeBar()
        bar = panel
        if !panel.isVisible { place(panel) }
        isBarSteppedAside = false
        if takingKeyboard {
            panel.makeKeyAndOrderFront(nil)
            model.requestFocus()
        } else {
            panel.orderFrontRegardless()
        }
    }

    func hideCommandBar() {
        isBarSteppedAside = false
        bar?.orderOut(nil)
    }

    func releaseKeyboard() {
        guard let bar, bar.isKeyWindow else { return }
        bar.orderOut(nil)
        bar.orderFrontRegardless()
    }

    func showConfirmation(_ request: ConfirmationRequest) {
        hideConfirmation()
        let panel = SwoopPanel.make()
        panel.level = .modalPanel
        panel.onCancel = { [weak model] in model?.answer(request.id, approved: false) }
        let view = NSHostingView(rootView: ConfirmationView(model: model, request: request))
        panel.contentView = view
        panel.setContentSize(view.fittingSize)
        panel.center()
        card = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func hideConfirmation() {
        card?.orderOut(nil)
        card = nil
    }

    func showMarker(at point: ScreenPoint, label: String) {
        guard let mainHeight = NSScreen.screens.first?.frame.height else { return }
        let frame = ScreenGeometry.markerFrame(at: point, diameter: ClickMarker.diameter, mainDisplayHeight: mainHeight)
        if let bar, bar.isVisible, bar.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) {
            isBarSteppedAside = true
            bar.orderOut(nil)
        }
        let panel = marker ?? makeMarker()
        marker = panel
        panel.contentView = NSHostingView(rootView: ClickMarker(target: label))
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    func hideMarker() {
        marker?.orderOut(nil)
        marker?.contentView = nil
        if isBarSteppedAside {
            isBarSteppedAside = false
            bar?.orderFrontRegardless()
        }
    }

    func announce(_ text: String) {
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    private func makeBar() -> SwoopPanel {
        let panel = SwoopPanel.make()
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.onCancel = { [weak model] in model?.escape() }
        let root = CommandBarView(model: model)
            .padding(Spacing.extraLarge)
            .frame(width: Self.barSize.width, height: Self.barSize.height, alignment: .top)
        panel.contentView = NSHostingView(rootView: root)
        panel.setContentSize(Self.barSize)
        return panel
    }

    private func makeMarker() -> SwoopPanel {
        let panel = SwoopPanel.make()
        panel.allowsKey = false
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        return panel
    }

    private func place(_ panel: NSPanel) {
        guard let visible = NSScreen.main?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(CGPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 96))
    }
}
