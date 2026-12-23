import SwoopActing
import SwoopBrain
import SwoopShared

/// The model, as the task loop uses it.
protocol AssistantModel: AnyObject, Sendable {
    func send(_ request: ModelRequest, fableApproval: FableApproval?) -> AsyncThrowingStream<String, Error>
    func newTask() async
    func cancel() async
    func availableTiers() async -> [ModelTier]
    func prepare(tier: ModelTier)
    func warm(tier: ModelTier)
}

extension ClaudeClient: AssistantModel {}

/// What may act until the next stop, pause or new beginning.
protocol ActionSession: Sendable {
    func perform(_ action: ResolvedAction, checkedIn app: AppInfo?) async throws
}

extension TaskInput: ActionSession {}

/// The mouse and keyboard, with their stop controls.
protocol AssistantHands: AnyObject, Sendable {
    /// Take it when the user asks, and when a question or the Resume button appears.
    var mark: StopGate.Mark { get }
    /// Only on the user's say-so. Throws if the user stopped after `mark`.
    func begin(since mark: StopGate.Mark) throws -> any ActionSession
    func stop()
    /// Ends what may act now. A new `begin` with an earlier mark is still allowed.
    func pause()
    func setPracticeMode(_ on: Bool)
}

final class LiveHands: AssistantHands {
    private let gate: StopGate
    private let performer: InputPerformer

    init(gate: StopGate) {
        self.gate = gate
        performer = InputPerformer(gate: gate)
    }

    var mark: StopGate.Mark { gate.mark }

    func begin(since mark: StopGate.Mark) throws -> any ActionSession {
        try performer.begin(since: mark)
    }

    func stop() {
        gate.stop()
    }

    func pause() {
        gate.pause()
    }

    func setPracticeMode(_ on: Bool) {
        performer.setPracticeMode(on)
    }
}
