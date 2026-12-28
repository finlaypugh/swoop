import AppKit
import SwiftUI
import SwoopDesign
import SwoopShared

/// The windows Swoop puts on screen.
@MainActor
protocol InterfaceWindows: AnyObject {
    /// While the marker is where the bar would be, the bar waits and appears at `hideMarker()`.
    func showCommandBar(takingKeyboard: Bool)
    func hideCommandBar()
    /// True also while the bar is out of the marker's way.
    var isCommandBarVisible: Bool { get }
    func releaseKeyboard()
    func showConfirmation(_ request: ConfirmationRequest)
    func hideConfirmation()
    func showMarker(at point: ScreenPoint, label: String)
    func hideMarker()
    /// Reads a change out to VoiceOver users.
    func announce(_ text: String)
    /// Displays were added, removed or rearranged.
    func displaysChanged()
}

/// A borderless panel that never activates Swoop, so the app in front stays in front.
final class SwoopPanel: NSPanel {
    var allowsKey: () -> Bool = { true }
    /// For the marker, which must sit exactly on its point even at a screen edge.
    var mayLeaveScreen = false
    var onCancel: () -> Void = {}

    override var canBecomeKey: Bool { allowsKey() }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel()
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        mayLeaveScreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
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
        // Keeps Swoop out of older kinds of screenshot only: newer capture APIs ignore this. What counts is that
        // the screen reader leaves Swoop's own windows out.
        panel.sharingType = .none
        return panel
    }
}

/// Buttons work at the first click. Otherwise that click could be lost, because the bar is hardly ever the key window.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The real windows.
@MainActor
final class AppKitWindows: InterfaceWindows {
    /// The command bar's content, its panel's padding and the clear space for the shadow.
    private static let barWidth: CGFloat = CommandBarView.contentWidth + 2 * (Spacing.large + Spacing.extraLarge)
    /// Used until the content has been measured.
    private static let firstBarHeight: CGFloat = 320

    private let model: AssistantViewModel
    private(set) var bar: SwoopPanel?
    private(set) var card: SwoopPanel?
    private(set) var marker: SwoopPanel?
    /// The command bar should be on screen, unless the marker needs the place.
    private var wantsBar = false
    /// Where Swoop is about to click, in AppKit coordinates.
    private var markerCentre: CGPoint?

    init(model: AssistantViewModel) {
        self.model = model
    }

    var isCommandBarVisible: Bool { wantsBar }

    func showCommandBar(takingKeyboard: Bool) {
        let panel = bar ?? makeBar()
        bar = panel
        if !wantsBar { place(panel) }
        wantsBar = true
        updateBar()
        guard takingKeyboard, panel.isVisible, panel.canBecomeKey else { return }
        panel.makeKeyAndOrderFront(nil)
        model.requestFocus()
    }

    func hideCommandBar() {
        wantsBar = false
        updateBar()
    }

    func releaseKeyboard() {
        guard let bar, bar.isKeyWindow else { return }
        bar.orderOut(nil)
        updateBar()
    }

    /// Shows or hides the bar. It is never over the marker, because the click would land on it.
    private func updateBar() {
        guard let bar else { return }
        let isInTheWay = markerCentre.map { bar.frame.contains($0) } ?? false
        if wantsBar, !isInTheWay {
            bar.orderFrontRegardless()
        } else {
            bar.orderOut(nil)
        }
    }

    func showConfirmation(_ request: ConfirmationRequest) {
        hideConfirmation()
        let panel = SwoopPanel.make()
        panel.level = .modalPanel
        panel.onCancel = { [weak model] in model?.answer(request, approved: false) }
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
        markerCentre = CGPoint(x: frame.midX, y: frame.midY)
        updateBar()
        let panel = marker ?? makeMarker()
        marker = panel
        panel.contentView = NSHostingView(rootView: ClickMarker(target: label))
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    func hideMarker() {
        guard markerCentre != nil else { return }
        markerCentre = nil
        marker?.orderOut(nil)
        marker?.contentView = nil
        updateBar()
    }

    func announce(_ text: String) {
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    func displaysChanged() {
        let screens = NSScreen.screens.map(\.visibleFrame)
        if let bar, wantsBar, !ScreenGeometry.isOnScreen(bar.frame, margin: Spacing.extraLarge, screens: screens) {
            place(bar)
            updateBar()
        }
        if let card, !ScreenGeometry.isOnScreen(card.frame, margin: Spacing.extraLarge, screens: screens) {
            card.center()
        }
    }

    private func makeBar() -> SwoopPanel {
        let panel = SwoopPanel.make()
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.allowsKey = { [weak model] in model?.allowsKeyboard ?? false }
        panel.onCancel = { [weak model] in model?.escape() }
        let root = CommandBarView(model: model)
            .padding(Spacing.extraLarge)
            .frame(width: Self.barWidth)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { [weak self] height in
                // After the layout pass that measured it.
                let owner = self
                Task { @MainActor in owner?.setBarHeight(height) }
            }
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        let view = FirstClickHostingView(rootView: root)
        // The panel follows the content through `setBarHeight` alone.
        view.sizingOptions = []
        panel.contentView = view
        panel.setContentSize(CGSize(width: Self.barWidth, height: Self.firstBarHeight))
        return panel
    }

    /// Fits the panel to its content. The top edge stays where it is.
    private func setBarHeight(_ height: CGFloat) {
        guard let bar, height > 0, height != bar.frame.height else { return }
        var frame = bar.frame
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        bar.setFrame(frame, display: true)
        // A taller bar may now reach the marker.
        if markerCentre != nil { updateBar() }
    }

    private func makeMarker() -> SwoopPanel {
        let panel = SwoopPanel.make()
        panel.allowsKey = { false }
        panel.mayLeaveScreen = true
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
