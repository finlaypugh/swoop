import Foundation
import SwoopShared

/// A short summary of a task, given to a new model when Swoop switches tier.
public enum TaskSummary {
    /// Longest summary, in Unicode scalars.
    static let maxLength = 1200

    /// Builds the summary from the user's request and the most recent steps.
    /// Describe steps by kind ("clicked a button"), without text copied from the screen: a summary is not marked as screen text.
    public static func make(request: String, steps: [String] = []) -> String {
        var parts = ["The user asked: \(ScreenText.clean(request, limit: 500))."]
        if !steps.isEmpty {
            let recent = steps.suffix(8).map { ScreenText.clean($0, limit: 80) }
            parts.append("Done so far: \(recent.joined(separator: "; ")).")
        }
        return parts.joined(separator: " ")
    }
}

/// Builds the messages sent to `claude`.
enum PromptBuilder {
    /// Most elements listed in one message.
    static let maxElements = 500

    /// One stream-json user message, ending in a newline.
    static func message(for request: ModelRequest, includeSummary: Bool) throws -> Data {
        var content: [[String: Any]] = []
        let image = request.image.flatMap { $0.jpeg.isEmpty ? nil : $0 }
        if let image {
            let source: [String: Any] = [
                "type": "base64",
                "media_type": "image/jpeg",
                "data": image.jpeg.base64EncodedString(),
            ]
            content.append(["type": "image", "source": source])
        }
        let text = self.text(for: request, image: image, includeSummary: includeSummary)
        content.append(["type": "text", "text": text])
        let object: [String: Any] = ["type": "user", "message": ["role": "user", "content": content] as [String: Any]]
        var data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        data.append(0x0A)
        return data
    }

    static func text(for request: ModelRequest, image: ScreenImage?, includeSummary: Bool) -> String {
        var parts: [String] = []
        if includeSummary, let summary = request.taskSummary, !summary.isEmpty {
            parts.append("Task so far: \(ScreenText.clean(summary, limit: TaskSummary.maxLength))")
        }
        parts.append(ScreenText.withoutDelimiters(request.text))
        if let image {
            parts.append("The attached image is \(image.pixelWidth) by \(image.pixelHeight) pixels.")
        }
        if let snapshot = request.snapshot {
            parts.append(render(snapshot))
        }
        return parts.joined(separator: "\n")
    }

    /// The screen as text: one element per line, between the delimiters.
    static func render(_ snapshot: ScreenSnapshot) -> String {
        var lines = [ScreenText.openingDelimiter]
        if let app = snapshot.app { lines.append("App: \"\(ScreenText.clean(app.name))\"") }
        if let title = snapshot.windowTitle { lines.append("Window: \"\(ScreenText.clean(title))\"") }
        if !snapshot.isAccessibilityAvailable {
            lines.append("The element list is not available.")
        } else if !snapshot.isComplete {
            lines.append("The element list is incomplete, so something on the screen may be missing from it.")
        }
        if snapshot.isSecureInputActive { lines.append("Secure input is on, so typing is not possible.") }
        if let focused = snapshot.focused { lines.append("Focused: \(describe(focused))") }
        lines += snapshot.elements.prefix(maxElements).map { "- \(describe($0))" }
        let hidden = snapshot.elements.count - maxElements
        if hidden > 0 { lines.append("(\(hidden) more elements not listed)") }
        lines.append(ScreenText.closingDelimiter)
        return lines.joined(separator: "\n")
    }

    private static func describe(_ element: UIElement) -> String {
        let role = ScreenText.clean(element.role, limit: 40)
        // Treat a secure role as secure even if the flag was missed.
        let isSecure = element.isSecure || role.lowercased().contains("secure")
        var line = "[\(element.id)] \(role.hasPrefix("AX") ? String(role.dropFirst(2)) : role)"
        let label = ScreenText.clean(element.label)
        if !label.isEmpty { line += " \"\(label)\"" }
        if isSecure {
            line += " (password field)"
        } else if let value = element.value.map({ ScreenText.clean($0) }), !value.isEmpty, value != label {
            line += " value \"\(value)\""
        }
        if !element.isEnabled { line += " (disabled)" }
        return line
    }
}
