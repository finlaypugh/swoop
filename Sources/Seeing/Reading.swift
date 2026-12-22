/// The outcome of asking another app for something. "It has none" and "it did not answer" must never look the same.
enum Reading<Value> {
    case value(Value)
    /// The app answered: there is nothing.
    case absent
    /// The app did not answer, or answered with an error.
    case failed

    /// The value, for callers to whom the reason for a missing one does not matter.
    var found: Value? {
        if case .value(let value) = self { return value }
        return nil
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// Some or all children of a node.
struct ChildList<Node> {
    var nodes: [Node] = []
    /// True when children are missing, because the read failed or there were too many.
    var isIncomplete = false

    /// Keeps the first `limit` nodes. Read one more than that to find out whether there are more.
    func cut(to limit: Int) -> ChildList {
        guard nodes.count > limit else { return self }
        return ChildList(nodes: Array(nodes.prefix(limit)), isIncomplete: true)
    }
}
