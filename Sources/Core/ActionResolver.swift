import Foundation
import SwoopShared

/// Why an action could not be tied to a place on the screen.
public enum ResolutionFailure: Error, Equatable, Sendable {
    case unknownElement
    case repeatedElement
    case disabledElement
    case noVisibleArea
    case noImage
    case outsideImage

    public var reason: String {
        switch self {
        case .unknownElement: return "That item is not on the screen any more."
        case .repeatedElement: return "More than one item on the screen has that number."
        case .disabledElement: return "That item is switched off."
        case .noVisibleArea: return "That item cannot be seen on the screen."
        case .noImage: return "There is no picture of the screen to go by."
        case .outsideImage: return "That spot is outside the picture of the screen."
        }
    }
}

extension Action {
    /// Where a click or scroll should land, if it names a place.
    var target: ClickTarget? {
        switch self {
        case let .click(target, _, _): return target
        case let .scroll(_, _, target): return target
        case .type, .key, .openApp, .quitApp, .openSite, .wait: return nil
        }
    }

    /// The same action aimed at the element with another number.
    func aimed(at id: Int) -> Action {
        switch self {
        case let .click(_, button, count): return .click(target: .element(id: id), button: button, count: count)
        case let .scroll(direction, amount, _): return .scroll(direction: direction, amount: amount, target: .element(id: id))
        case .type, .key, .openApp, .quitApp, .openSite, .wait: return self
        }
    }
}

extension ClickTarget {
    func element(in snapshot: ScreenSnapshot) -> UIElement? {
        guard case let .element(id) = self else { return nil }
        return snapshot.element(id: id)
    }
}

/// Turns element numbers and image pixels into screen points.
///
/// The snapshot and image must be the ones the model was looking at; see `ClickTarget`. `StepGate` then checks that
/// the same thing is still there.
public enum ActionResolver {
    public static func resolve(
        _ action: Action, snapshot: ScreenSnapshot, image: ScreenImage?
    ) -> Result<ResolvedAction, ResolutionFailure> {
        switch action {
        case let .click(target, button, count):
            return point(for: target, snapshot, image).map { .click(at: $0, button: button, count: count) }
        case let .type(text):
            return .success(.type(text: text))
        case let .key(stroke):
            return .success(.key(stroke))
        case let .scroll(direction, amount, target):
            guard let target else { return .success(.scroll(direction: direction, amount: amount, at: nil)) }
            return point(for: target, snapshot, image).map { .scroll(direction: direction, amount: amount, at: $0) }
        case let .openApp(name):
            return .success(.openApp(name: name))
        case let .quitApp(name):
            return .success(.quitApp(name: name))
        case let .openSite(site):
            return .success(.openSite(site))
        case let .wait(seconds):
            return .success(.wait(seconds: seconds))
        }
    }

    private static func point(
        for target: ClickTarget, _ snapshot: ScreenSnapshot, _ image: ScreenImage?
    ) -> Result<ScreenPoint, ResolutionFailure> {
        switch target {
        case let .element(id):
            let matches = snapshot.elements.filter { $0.id == id }
            guard let element = matches.first else { return .failure(.unknownElement) }
            guard matches.count == 1 else { return .failure(.repeatedElement) }
            guard element.isEnabled else { return .failure(.disabledElement) }
            guard hasArea(element.frame) else { return .failure(.noVisibleArea) }
            return .success(element.frame.center)
        case let .imagePoint(x, y, _):
            guard let image else { return .failure(.noImage) }
            guard hasArea(image.screenFrame) else { return .failure(.noVisibleArea) }
            guard let point = image.screenPoint(imageX: x, imageY: y) else { return .failure(.outsideImage) }
            if let element = snapshot.element(at: point), Roles.pressable.contains(element.role), !element.isEnabled {
                return .failure(.disabledElement)
            }
            return .success(point)
        }
    }

    private static func hasArea(_ frame: ScreenRect) -> Bool {
        frame.x.isFinite && frame.y.isFinite && frame.width.isFinite && frame.height.isFinite
            && frame.width > 0 && frame.height > 0
    }
}
