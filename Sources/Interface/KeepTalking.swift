/// Keep talking: the user gives one command after another, and finished ones are carried out while they still speak.
/// The interface brings the words and shows the list. The App decides what is a command, and runs them one at a time.

/// What turned the microphone on.
public enum TalkSource: Sendable {
    /// Held: letting go ends the recording.
    case key
    /// Clicked: a second click ends the recording.
    case button
}

/// Something heard while the user keeps talking, in the order it came.
public enum HeardSpeech: Equatable, Sendable {
    public enum Mark: Equatable, Sendable {
        /// The words may still change.
        case partial
        /// Speech says that a phrase has ended.
        case phraseEnd
    }

    /// Speech's whole text as it is. After a pause Speech may start it again from nothing.
    case words(String, Mark)
    /// Speech was given a fresh start between two phrases. What comes next is new.
    case startedAgain
    /// The microphone was away for a moment, so words may be missing after the last ones.
    case soundLost
}

/// How a recording ended.
public enum TalkEnd: Equatable, Sendable {
    /// The user ended it, and this is Speech's last text.
    case complete(String)
    /// Words may be missing or wrong at the end, so what has not been taken as a command must be checked.
    case unsure(String, notice: String)
    /// Thrown away. Commands already taken are not.
    case cancelled
}

/// Takes in what the user says while they keep talking. The App implements it.
@MainActor
public protocol KeepTalkingHandling: AnyObject {
    /// The talk key went down or the microphone was clicked on. The microphone is not on yet, and may never be.
    func talkAsked(from source: TalkSource)
    func talkBegan(from source: TalkSource)
    func talkHeard(_ speech: HeardSpeech)
    /// The user clicked the microphone off. `talkEnded` follows.
    func talkClickedOff()
    /// The microphone is off and nothing more comes. Not called when `talkBegan` was not.
    func talkEnded(_ end: TalkEnd)
    /// A command is being carried out, so silence does not mean that the user is done.
    var isCarryingOutCommands: Bool { get }
}

/// What the App asks of the interface while the user keeps talking. The interface controller implements it.
@MainActor
public protocol TalkControlling: AnyObject {
    /// Turns the microphone off and accepts what was said, like a click on the microphone.
    func finishListening()
    /// Turns the microphone off and throws the rest away.
    func stopListening()
    /// Shows the commands. Nil when there are none to show.
    func showCommands(_ view: KeepTalkingView?)
    /// Leaves words that were not carried out in the text field, and says why.
    func keepForChecking(_ text: String, notice: String)
}

/// One spoken command, for the list.
public struct SpokenCommandRow: Equatable, Identifiable, Sendable {
    public enum State: Equatable, Sendable {
        case waiting
        /// It starts only when the user has finished talking.
        case waitingForEnd
        /// Holds what it is waiting for, if anything.
        case doing(String?)
        case done(String?)
        case notDone(String)
    }

    public var id: Int
    /// The user's own words.
    public var text: String
    public var state: State

    public init(id: Int, text: String, state: State) {
        self.id = id
        self.text = text
        self.state = state
    }
}

public struct KeepTalkingView: Equatable, Sendable {
    public var rows: [SpokenCommandRow]
    /// What was heard and not taken as a command yet.
    public var pending: String
    /// Something about the commands as a whole, such as why they are paused.
    public var note: String?
    /// Some commands are not done yet.
    public var isOpen: Bool

    public init(rows: [SpokenCommandRow] = [], pending: String = "", note: String? = nil, isOpen: Bool = false) {
        self.rows = rows
        self.pending = pending
        self.note = note
        self.isOpen = isOpen
    }

    /// Most commands shown at once.
    static let mostRows = 4

    /// The latest commands, but never at the cost of the first one that is not done.
    var shownRows: [SpokenCommandRow] {
        guard rows.count > Self.mostRows else { return rows }
        let firstOpen = rows.firstIndex { !$0.state.isOver } ?? rows.count
        let start = min(firstOpen, rows.count - Self.mostRows)
        return Array(rows[start..<(start + Self.mostRows)])
    }

    /// How many commands wait below the ones shown.
    var hiddenCount: Int {
        guard let last = shownRows.last, let index = rows.firstIndex(where: { $0.id == last.id }) else { return 0 }
        return rows.count - index - 1
    }
}

extension SpokenCommandRow.State {
    var isOver: Bool {
        switch self {
        case .waiting, .waitingForEnd, .doing: return false
        case .done, .notDone: return true
        }
    }

    /// The state in words.
    var label: String {
        switch self {
        case .waiting: return "Next"
        case .waitingForEnd: return "When you finish"
        case .doing(let why): return why ?? "Doing"
        case .done(let answer): return answer ?? "Done"
        case .notDone(let why): return why
        }
    }

    var symbol: String {
        switch self {
        case .waiting: return "circle"
        case .waitingForEnd: return "clock"
        case .doing: return "ellipsis.circle"
        case .done: return "checkmark.circle"
        case .notDone: return "xmark.circle"
        }
    }
}
