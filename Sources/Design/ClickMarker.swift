import SwiftUI

/// A ring showing where Swoop is about to click. The click point is the exact centre of the view.
///
/// The window that shows it must set `ignoresMouseEvents = true`. The view ignores the mouse, but only the
/// window can let a click through to the app underneath; without that Swoop would click its own marker.
public struct ClickMarker: View {
    /// Width and height of the view, pulse included.
    public nonisolated static let diameter: CGFloat = 48
    private static let ringDiameter: CGFloat = 28

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false
    private let target: String?

    /// - Parameter target: Name of the element about to be clicked. VoiceOver reads it if the user moves to
    ///   the marker. It is not announced when the marker appears; the caller must post that.
    public init(target: String? = nil) {
        self.target = target
    }

    public var body: some View {
        ZStack {
            if let pulse = Motion.animation(Motion.pulse, reduceMotion: reduceMotion) {
                Circle()
                    .stroke(SwoopColor.accent, lineWidth: 2)
                    .frame(width: Self.ringDiameter, height: Self.ringDiameter)
                    .scaleEffect(isPulsing ? 1.6 : 1)
                    .opacity(isPulsing ? 0 : 0.8)
                    .onAppear {
                        withAnimation(pulse) { isPulsing = true }
                    }
                    .onDisappear { isPulsing = false }
            }
            // A white edge stands out on dark backgrounds, and the thin dark line around it on light ones.
            Circle()
                .stroke(.black.opacity(0.6), lineWidth: 8)
                .overlay { Circle().stroke(.white, lineWidth: 6) }
                .overlay { Circle().stroke(SwoopColor.accent, lineWidth: 3) }
                .frame(width: Self.ringDiameter, height: Self.ringDiameter)
                .elevation(.marker)
            Circle()
                .fill(SwoopColor.accent)
                .overlay { Circle().stroke(.white, lineWidth: 1) }
                .frame(width: 6, height: 6)
        }
        .frame(width: Self.diameter, height: Self.diameter)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spokenLabel(target: target))
    }

    static func spokenLabel(target: String?) -> String {
        guard let target = target?.nilIfBlank else { return "About to click here" }
        return "About to click \(target)"
    }
}
