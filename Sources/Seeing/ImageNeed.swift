import SwoopShared

/// Decides whether the element list is enough or an image should be sent with it. The model can also ask.
public enum ImageNeed {
    /// Fewer enabled elements with something to read than this counts as sparse.
    public static let sparseThreshold = 5

    /// Browsers and apps built on Chromium, which may show only their toolbar to Accessibility. Matched as prefixes.
    /// While they do, their snapshots are never complete, so the safety checks ask before every click. That is
    /// accepted: Swoop does not change settings of other apps to make them show the page.
    private static let chromiumApps = [
        "com.google.Chrome", "org.chromium.Chromium", "com.microsoft.edgemac", "com.brave.Browser",
        "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "company.thebrowser.", "com.tinyspeck.slackmacgap",
        "com.microsoft.VSCode", "com.microsoft.teams2", "com.hnc.Discord", "com.spotify.client", "com.figma.Desktop",
        "com.todesktop.", "notion.id", "md.obsidian",
    ]

    /// True when Accessibility is unavailable or part of the window could not be read, when the element list is sparse
    /// (disabled elements do not count), or when a web page is missing from it.
    public static func isNeeded(for snapshot: ScreenSnapshot) -> Bool {
        guard snapshot.isAccessibilityAvailable, snapshot.isComplete else { return true }
        let readable = snapshot.elements.filter { $0.isEnabled && hasText($0) }
        return readable.count < sparseThreshold || isPageMissing(in: snapshot)
    }

    static func isPageMissing(in snapshot: ScreenSnapshot) -> Bool {
        // The largest one is the page; smaller ones are frames inside it, which may well be empty.
        let page = snapshot.elements.filter { $0.role == "AXWebArea" }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        guard let page else {
            let bundleID = snapshot.app?.bundleID ?? ""
            return chromiumApps.contains { bundleID.hasPrefix($0) }
        }
        return !snapshot.elements.contains {
            $0.role != "AXWebArea" && hasText($0) && page.frame.contains($0.frame.center)
        }
    }

    private static func hasText(_ element: UIElement) -> Bool {
        !element.label.isEmpty || !(element.value ?? "").isEmpty
    }
}
