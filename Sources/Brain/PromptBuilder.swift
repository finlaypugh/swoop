import Foundation
import SwoopShared

/// A kind of step Swoop took. A fixed list, so that no screen text can get into a summary.
public enum TaskStep: String, CaseIterable, Sendable {
    case clicked = "clicked"
    case typed = "typed text"
    case pressedKey = "pressed a key"
    case scrolled = "scrolled"
    case openedApp = "opened an app"
    case quitApp = "quit an app"
    case openedSite = "opened a website"
    case waited = "waited"
    case looked = "looked at the screen"
    case failed = "a step failed"

    /// The step for an action that was performed.
    public init(_ action: Action) {
        switch action {
        case .click: self = .clicked
        case .type: self = .typed
        case .key: self = .pressedKey
        case .scroll: self = .scrolled
        case .openApp: self = .openedApp
        case .quitApp: self = .quitApp
        case .openSite: self = .openedSite
        case .wait: self = .waited
        }
    }
}

/// A short summary of a task, given to a new process when Swoop switches tier or has to start again.
public enum TaskSummary {
    /// Longest user request kept, in Unicode scalars.
    static let maxRequest = 4_000
    /// Longest summary, in Unicode scalars.
    static let maxLength = 5_000

    /// Builds the summary from the user's request and the most recent steps. `earlier` holds requests of the user's
    /// from shortly before, oldest first.
    public static func make(request: String, steps: [TaskStep] = [], earlier: [String] = []) -> String {
        var parts: [String] = []
        if !earlier.isEmpty {
            let list = earlier.map { "\"\(ScreenText.clean($0, limit: 200))\"" }.joined(separator: ", ")
            parts.append("The user's earlier requests, already dealt with, only to show what words like \"it\" mean: \(list).")
        }
        parts.append("The user asked: \(ScreenText.clean(request, limit: maxRequest)).")
        if !steps.isEmpty {
            parts.append("Done so far: \(steps.suffix(12).map(\.rawValue).joined(separator: "; ")).")
        }
        return parts.joined(separator: " ")
    }
}

/// Builds the messages sent to `claude`.
enum PromptBuilder {
    /// Most text spent on the element list in one message, in Unicode scalars. A process keeps every earlier message.
    static let maxListLength = 30_000

    /// One stream-json user message, ending in a newline.
    static func message(for request: ModelRequest, includeSummary: Bool) throws -> Data {
        var content: [[String: Any]] = []
        if let image = request.image {
            guard !image.jpeg.isEmpty, image.pixelWidth > 0, image.pixelHeight > 0 else { throw BrainError.badImage }
            let source: [String: Any] = [
                "type": "base64",
                "media_type": "image/jpeg",
                "data": image.jpeg.base64EncodedString(),
            ]
            content.append(["type": "image", "source": source])
        }
        let text = self.text(for: request, includeSummary: includeSummary)
        content.append(["type": "text", "text": text])
        let object: [String: Any] = ["type": "user", "message": ["role": "user", "content": content] as [String: Any]]
        var data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        data.append(0x0A)
        return data
    }

    static func text(for request: ModelRequest, includeSummary: Bool) -> String {
        var parts: [String] = []
        if includeSummary, let summary = request.taskSummary, !summary.isEmpty {
            parts.append("Task so far: \(ScreenText.clean(summary, limit: TaskSummary.maxLength))")
        }
        parts.append(ScreenText.withoutDelimiters(request.text))
        if let image = request.image {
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
        var listed = 0
        var length = 0
        for element in snapshot.elements {
            let line = "- \(describe(element))"
            length += line.unicodeScalars.count + 1
            if length > maxListLength { break }
            lines.append(line)
            listed += 1
        }
        let hidden = snapshot.elements.count - listed
        if hidden > 0 { lines.append("(\(hidden) more elements not listed)") }
        lines.append(ScreenText.closingDelimiter)
        return lines.joined(separator: "\n")
    }

    private static func describe(_ element: UIElement) -> String {
        let role = ScreenText.clean(element.role, limit: 40)
        // Treat a secure role as secure even if the flag was missed. Reads the whole role, not the shortened one.
        let wholeRole = ScreenText.clean(element.role, limit: max(element.role.unicodeScalars.count, 1))
        let isSecure = element.isSecure || wholeRole.lowercased().contains("secure")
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
