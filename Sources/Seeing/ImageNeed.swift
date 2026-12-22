import SwoopShared

/// Decides whether the element list is enough or an image should be sent with it. The model can also ask.
public enum ImageNeed {
    /// Fewer elements with something to read than this counts as sparse.
    public static let sparseThreshold = 5

    /// True when Accessibility is unavailable or the element list is sparse.
    public static func isNeeded(for snapshot: ScreenSnapshot) -> Bool {
        guard snapshot.isAccessibilityAvailable else { return true }
        let readable = snapshot.elements.filter { element in
            element.isEnabled && (!element.label.isEmpty || !(element.value ?? "").isEmpty)
        }
        return readable.count < sparseThreshold
    }
}
