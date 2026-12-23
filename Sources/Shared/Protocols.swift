import Foundation

/// Reads the screen as text and as an image.
public protocol ScreenReading: AnyObject, Sendable {
    /// The current element list and front app. A read that failed, timed out or was cut off must give a snapshot with
    /// `isComplete` set to false, never one that looks like an empty screen.
    func snapshot() async -> ScreenSnapshot
    /// Like `snapshot`, but the window may be left unread, and `isComplete` is then false. For actions that depend on
    /// nothing in the window, such as opening an app.
    func glance() async -> ScreenSnapshot
    /// A JPEG of the front window or screen.
    func image() async throws -> ScreenImage
    /// Stops any capture running in the background.
    func stop() async
}

extension ScreenReading {
    public func glance() async -> ScreenSnapshot { await snapshot() }
}

/// Performs clicks, typing, keys, scrolls and app actions.
///
/// This is the last step before the Mac is touched, and it does not judge actions. The caller (the task loop) may only
/// pass an action that got the verdict `.allow`, or `.ask` followed by the user's approval of that same action.
/// Practice mode is enforced here, by the implementation: while it is on, `perform` records the action and sends
/// nothing to the Mac, whoever calls it.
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
    /// Watching stopped working after it had started, for example because macOS turned the event tap off or took the
    /// permission away. Double Escape can no longer be seen, so stop the task and start no other until `start` succeeds.
    case monitoringLost
}

/// Watches for interrupts from the user.
public protocol InterruptMonitoring: AnyObject, Sendable {
    /// Starts watching; `handler` is called for each interrupt. Throws when watching cannot start.
    /// A failure after that must be reported as `.monitoringLost`, never silently.
    func start(handler: @escaping @Sendable (UserInterrupt) -> Void) throws
    /// Stops watching.
    func stop()
}

/// One request to the model.
///
/// Screen text travels only in `snapshot` and `image`. The model client must pass every string in `snapshot` (app name,
/// window title, roles, labels, values) through `ScreenText.clean` and put them between the `ScreenText` delimiters.
/// Whoever builds the request must keep screen text out of `text` and `taskSummary`, which are not marked as untrusted.
public struct ModelRequest: Equatable, Sendable {
    /// The text to send: the user's request, or Swoop's own words about what happened. Never text from the screen.
    public var text: String
    /// The element list, if sent. Holds raw screen text.
    public var snapshot: ScreenSnapshot?
    /// The image, if sent.
    public var image: ScreenImage?
    /// Tier to answer with.
    public var tier: ModelTier
    /// Short summary of the task, passed when switching tiers. Never holds text from the screen.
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
    /// Something was done while the user was still speaking. Must not disturb the recording.
    func showEarly(_ note: String)
}

extension AssistantPresenting {
    public func showEarly(_ note: String) {}
}

/// Receives commands from the user interface.
@MainActor
public protocol AssistantControlling: AnyObject {
    func submit(_ text: String)
    func confirm(_ id: UUID, approved: Bool)
    func stop()
    func resume()
    /// The talk key went down while a task is under way. The task must do nothing until it is resumed or replaced.
    func talkOver()
    func setModelChoice(_ choice: ModelChoice)
    func setPracticeMode(_ on: Bool)
    /// The microphone came on.
    func voiceBegan()
    /// All the words recognised so far. They may still change.
    func voiceHeard(_ words: String)
    /// The recording is over and nothing was submitted. `unsent` is text left for the user to check.
    func voiceEnded(unsent: String?)
    /// Whether words that may be missing their end can be submitted all the same, because nothing lost from them
    /// could change what they do into something harmful.
    func mayRunUnfinished(_ text: String) -> Bool
}

extension AssistantControlling {
    public func talkOver() {}
    public func voiceBegan() {}
    public func voiceHeard(_ words: String) {}
    public func voiceEnded(unsent: String?) {}
    public func mayRunUnfinished(_ text: String) -> Bool { false }
}
