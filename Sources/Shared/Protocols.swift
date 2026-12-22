import Foundation

/// Reads the screen as text and as an image.
public protocol ScreenReading: AnyObject, Sendable {
    /// The current element list and front app.
    func snapshot() async -> ScreenSnapshot
    /// A JPEG of the front window or screen.
    func image() async throws -> ScreenImage
    /// Stops any capture running in the background.
    func stop() async
}

/// Performs clicks, typing, keys, scrolls and app actions.
public protocol InputPerforming: AnyObject, Sendable {
    /// Performs one action. Must honour Task cancellation, including between typed characters.
    func perform(_ action: ResolvedAction) async throws
}

/// Something the user did that should interrupt Swoop.
public enum UserInterrupt: Equatable, Sendable {
    /// Double Escape: stop the task.
    case stop
    /// Mouse or keyboard input from the user: pause the task.
    case userInput
}

/// Watches for interrupts from the user.
public protocol InterruptMonitoring: AnyObject, Sendable {
    /// Starts watching; `handler` is called for each interrupt.
    func start(handler: @escaping @Sendable (UserInterrupt) -> Void) throws
    /// Stops watching.
    func stop()
}

/// One request to the model.
public struct ModelRequest: Equatable, Sendable {
    /// The text to send, such as the user's request or a screen update.
    public var text: String
    /// The element list, if sent.
    public var snapshot: ScreenSnapshot?
    /// The image, if sent.
    public var image: ScreenImage?
    /// Tier to answer with.
    public var tier: ModelTier
    /// Short summary of the task, passed when switching tiers.
    public var taskSummary: String?

    public init(
        text: String,
        snapshot: ScreenSnapshot? = nil,
        image: ScreenImage? = nil,
        tier: ModelTier,
        taskSummary: String? = nil
    ) {
        self.text = text
        self.snapshot = snapshot
        self.image = image
        self.tier = tier
        self.taskSummary = taskSummary
    }
}

/// Talks to the model.
public protocol ModelClient: AnyObject, Sendable {
    /// Sends a request. Yields one element per complete reply line, as soon as it arrives.
    func send(_ request: ModelRequest) -> AsyncThrowingStream<String, Error>
    /// Cancels the reply in progress.
    func cancel() async
    /// Starts a fresh task with no earlier context.
    func newTask() async
    /// Tiers that work on the account.
    func availableTiers() async -> [ModelTier]
}

/// A question asking the user to approve an action.
public struct ConfirmationRequest: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var detail: String
    public var confirmLabel: String

    public init(id: UUID = UUID(), title: String, detail: String, confirmLabel: String) {
        self.id = id
        self.title = title
        self.detail = detail
        self.confirmLabel = confirmLabel
    }
}

/// What the assistant is doing right now, for display.
public enum AssistantStatus: Equatable, Sendable {
    case idle
    case listening
    case thinking
    case acting(String)
    case awaitingConfirmation(ConfirmationRequest)
    case paused(String)
    case finished(String)
    case failed(String)
}

/// Shows assistant state on screen.
@MainActor
public protocol AssistantPresenting: AnyObject {
    func show(status: AssistantStatus)
    func showModel(_ tier: ModelTier)
    func showAvailableModels(_ tiers: [ModelTier])
    func showMarker(at point: ScreenPoint, label: String)
    func hideMarker()
}

/// Receives commands from the user interface.
@MainActor
public protocol AssistantControlling: AnyObject {
    func submit(_ text: String)
    func confirm(_ id: UUID, approved: Bool)
    func stop()
    func resume()
    func setModelChoice(_ choice: ModelChoice)
    func setPracticeMode(_ on: Bool)
}
