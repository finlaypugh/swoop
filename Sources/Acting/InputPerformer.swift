import Carbon.HIToolbox
import Foundation
import os
import SwoopShared

/// Something practice mode would have done.
public struct PracticeEntry: Equatable, Sendable {
    public var action: ResolvedAction
    public var summary: String

    public init(action: ResolvedAction, summary: String) {
        self.action = action
        self.summary = summary
    }
}

/// Clicks, types, scrolls and controls apps. Run one action at a time.
public final class InputPerformer: InputPerforming {
    private struct State: Sendable {
        var practice: Bool
        var log: [PracticeEntry] = []
    }

    /// The stop switch shared with the interrupt monitor.
    public let gate: StopGate

    private let poster: any EventPosting
    private let apps: any AppControlling
    private let layout: any KeyLayoutResolving
    private let isSecureInputActive: @Sendable () -> Bool
    private let sleep: @Sendable (Double) async throws -> Void
    private let onPractice: (@Sendable (PracticeEntry) -> Void)?
    private let state: OSAllocatedUnfairLock<State>

    static let maxTextLength = 5000
    static let linesPerScrollStep = 3

    public init(
        gate: StopGate,
        practiceMode: Bool = false,
        poster: any EventPosting = CGEventPoster(),
        apps: any AppControlling = WorkspaceApps(),
        layout: any KeyLayoutResolving = SystemKeyLayout(),
        isSecureInputActive: @escaping @Sendable () -> Bool = { IsSecureEventInputEnabled() },
        sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        onPractice: (@Sendable (PracticeEntry) -> Void)? = nil
    ) {
        self.gate = gate
        self.poster = poster
        self.apps = apps
        self.layout = layout
        self.isSecureInputActive = isSecureInputActive
        self.sleep = sleep
        self.onPractice = onPractice
        self.state = OSAllocatedUnfairLock(initialState: State(practice: practiceMode))
    }

    /// While on, nothing is sent to the Mac; actions are only recorded.
    public var isPracticeMode: Bool { state.withLock { $0.practice } }

    public func setPracticeMode(_ on: Bool) {
        state.withLock { $0.practice = on }
    }

    /// The most recent things practice mode would have done, oldest first.
    public var practiceLog: [PracticeEntry] { state.withLock { $0.log } }

    public func perform(_ action: ResolvedAction) async throws {
        try Task.checkCancellation()
        let ticket = try gate.ticket()
        try Self.validate(action)
        if isPracticeMode {
            record(action)
            return
        }
        switch action {
        case .click(let point, let button, let count):
            try await click(at: point, button: button, count: count, ticket: ticket)
        case .type(let text):
            try await type(text, ticket: ticket)
        case .key(let stroke):
            try await press(stroke, ticket: ticket)
        case .scroll(let direction, let amount, let point):
            try await scroll(direction, amount: amount, at: point, ticket: ticket)
        case .openApp(let name):
            try checkpoint(ticket)
            try await apps.open(named: name)
        case .quitApp(let name):
            try checkpoint(ticket)
            try await apps.quit(named: name)
        case .wait(let seconds):
            var left = min(max(seconds, 0), 10)
            while left > 0 {
                try checkpoint(ticket)
                try await sleep(min(left, 0.1))
                left -= 0.1
            }
        }
    }

    /// Called before every event that presses or moves something. Releases skip it.
    private func checkpoint(_ ticket: Int) throws {
        try Task.checkCancellation()
        try gate.validate(ticket)
        // Practice mode switched on part way through: send nothing more.
        if isPracticeMode { throw CancellationError() }
    }

    private func keyboardCheckpoint(_ ticket: Int) throws {
        try checkpoint(ticket)
        if isSecureInputActive() { throw ActingError.secureInputActive }
    }

    /// A short gap so apps keep up. Cancellation is picked up at the next checkpoint.
    private func settle() async {
        try? await sleep(0.008)
    }

    private static func validate(_ action: ResolvedAction) throws {
        func finite(_ point: ScreenPoint) -> Bool { point.x.isFinite && point.y.isFinite }
        switch action {
        case .click(let point, _, let count):
            if !finite(point) { throw ActingError.invalidAction("the click position is not a number") }
            if count != 1 && count != 2 { throw ActingError.invalidAction("only single and double clicks") }
        case .type(let text):
            if text.count > maxTextLength { throw ActingError.invalidAction("the text is too long") }
            for character in text where !isLineBreak(character) && character != "\t" {
                if character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
                    throw ActingError.invalidAction("the text holds control characters")
                }
            }
        case .scroll(_, _, let point):
            if let point, !finite(point) { throw ActingError.invalidAction("the scroll position is not a number") }
        case .wait(let seconds):
            if !seconds.isFinite { throw ActingError.invalidAction("the wait is not a number") }
        case .key, .openApp, .quitApp:
            break
        }
    }

    private static func isLineBreak(_ character: Character) -> Bool {
        character == "\n" || character == "\r" || character == "\r\n"
    }

    private func click(at point: ScreenPoint, button: MouseButton, count: Int, ticket: Int) async throws {
        try checkpoint(ticket)
        try poster.post(.mouseMoved(to: point))
        for clickState in 1...count {
            await settle()
            try checkpoint(ticket)
            try poster.post(.mouseDown(button: button, at: point, clickState: clickState))
            defer { try? poster.post(.mouseUp(button: button, at: point, clickState: clickState)) }
            await settle()
        }
    }

    private func type(_ text: String, ticket: Int) async throws {
        for character in text {
            if Self.isLineBreak(character) {
                try tap(FixedKeyCodes.named["return"] ?? 36, ticket: ticket)
            } else if character == "\t" {
                try tap(FixedKeyCodes.named["tab"] ?? 48, ticket: ticket)
            } else {
                try keyboardCheckpoint(ticket)
                try poster.post(.text(String(character), down: true))
                try poster.post(.text(String(character), down: false))
            }
            await settle()
        }
    }

    private func tap(_ code: UInt16, ticket: Int) throws {
        try keyboardCheckpoint(ticket)
        try poster.post(.key(code: code, down: true, modifiers: []))
        try poster.post(.key(code: code, down: false, modifiers: []))
    }

    private func press(_ stroke: KeyStroke, ticket: Int) async throws {
        try keyboardCheckpoint(ticket)
        let name = stroke.key.lowercased()
        let code: UInt16
        if let fixed = FixedKeyCodes.named[name] {
            code = fixed
        } else if name.count == 1,
                  let found = await layout.keyCode(for: name, command: stroke.modifiers.contains(.command)) {
            code = found
        } else {
            throw ActingError.unsupportedKey(stroke.key)
        }

        var held: Set<KeyModifier> = []
        defer {
            for entry in FixedKeyCodes.modifiers.reversed() where held.contains(entry.modifier) {
                held.remove(entry.modifier)
                try? poster.post(.key(code: entry.code, down: false, modifiers: held))
            }
        }
        for entry in FixedKeyCodes.modifiers where stroke.modifiers.contains(entry.modifier) {
            try keyboardCheckpoint(ticket)
            let next = held.union([entry.modifier])
            try poster.post(.key(code: entry.code, down: true, modifiers: next))
            held = next
            await settle()
        }
        try keyboardCheckpoint(ticket)
        try poster.post(.key(code: code, down: true, modifiers: held))
        defer { try? poster.post(.key(code: code, down: false, modifiers: stroke.modifiers)) }
        await settle()
    }

    private func scroll(_ direction: ScrollDirection, amount: Int, at point: ScreenPoint?, ticket: Int) async throws {
        if let point {
            try checkpoint(ticket)
            try poster.post(.mouseMoved(to: point))
            await settle()
        }
        let lines = Self.linesPerScrollStep
        let vertical = direction == .up ? lines : (direction == .down ? -lines : 0)
        let horizontal = direction == .left ? lines : (direction == .right ? -lines : 0)
        for _ in 0..<min(max(amount, 1), 50) {
            try checkpoint(ticket)
            try poster.post(.scroll(vertical: vertical, horizontal: horizontal))
            await settle()
        }
    }

    private func record(_ action: ResolvedAction) {
        let entry = PracticeEntry(action: action, summary: Self.summary(of: action))
        state.withLock {
            $0.log.append(entry)
            if $0.log.count > 200 { $0.log.removeFirst() }
        }
        onPractice?(entry)
    }

    static func summary(of action: ResolvedAction) -> String {
        switch action {
        case .click(let point, let button, let count):
            let kind = count == 2 ? "double-click" : "click"
            return "Would \(button.rawValue) \(kind) at (\(point.x), \(point.y))"
        case .type(let text):
            return "Would type \"\(text)\""
        case .key(let stroke):
            let held = FixedKeyCodes.modifiers.filter { stroke.modifiers.contains($0.modifier) }
            return "Would press " + (held.map { $0.modifier.rawValue } + [stroke.key]).joined(separator: "+")
        case .scroll(let direction, let amount, _):
            return "Would scroll \(direction.rawValue) \(amount)"
        case .openApp(let name):
            return "Would open \(name)"
        case .quitApp(let name):
            return "Would quit \(name)"
        case .wait(let seconds):
            return "Would wait \(seconds) seconds"
        }
    }
}
