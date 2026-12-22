import Foundation

extension String {
    /// The text without surrounding blanks, or nil when nothing visible is left.
    var nilIfBlank: String? {
        // Control characters include invisible ones such as the zero-width space.
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return trimmed.isEmpty ? nil : trimmed
    }
}
