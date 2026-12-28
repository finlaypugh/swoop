/// How long the parts of one task took. Durations only: no words and nothing from the screen. Kept in memory for the
/// menu, never written down or sent.
struct TaskTimings: Equatable, Sendable {
    /// From letting go of the talk key to the final text. Nil for a typed request.
    var toText: Duration?
    /// Counted from letting go of the key, or from the request when it was typed.
    var toCommand: Duration?
    var toAction: Duration?
    /// Each action after the one before it, and the first one after the text.
    var steps: [Duration] = []

    var summary: String {
        var parts: [String] = []
        if let toText { parts.append("text \(Self.seconds(toText))") }
        if let toCommand { parts.append("model \(Self.seconds(toCommand))") }
        if let toAction { parts.append("first step \(Self.seconds(toAction))") }
        if steps.count > 1 { parts.append("then \(steps.dropFirst().map(Self.seconds).joined(separator: ", "))") }
        return parts.isEmpty ? "Last task: no steps" : "Last task: " + parts.joined(separator: "; ")
    }

    private static func seconds(_ duration: Duration) -> String {
        let parts = duration.components
        let tenths = Int(((Double(parts.seconds) + Double(parts.attoseconds) / 1e18) * 10).rounded())
        return "\(tenths / 10).\(tenths % 10) s"
    }
}

/// Times one task while it runs.
struct Stopwatch {
    private(set) var timings = TaskTimings()
    private var start: ContinuousClock.Instant?
    private var last: ContinuousClock.Instant?

    init() {}

    init(releasedAt: ContinuousClock.Instant?, textAt: ContinuousClock.Instant) {
        start = releasedAt ?? textAt
        last = textAt
        timings.toText = releasedAt.map { $0.duration(to: textAt) }
    }

    mutating func command(at time: ContinuousClock.Instant) {
        guard timings.toCommand == nil, let start else { return }
        timings.toCommand = start.duration(to: time)
    }

    mutating func action(at time: ContinuousClock.Instant) {
        guard let start, let last else { return }
        if timings.toAction == nil { timings.toAction = start.duration(to: time) }
        timings.steps.append(last.duration(to: time))
        self.last = time
    }
}
