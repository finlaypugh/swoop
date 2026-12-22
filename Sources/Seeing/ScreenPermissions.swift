import ApplicationServices
import CoreGraphics

/// The two permissions screen reading needs. The `has` checks never prompt; the `request` calls may.
public enum ScreenPermissions {
    public static var hasAccessibility: Bool {
        AXIsProcessTrusted()
    }

    public static var hasScreenRecording: Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Shows the system's Accessibility prompt if needed. Returns whether access is already allowed.
    @discardableResult
    public static func requestAccessibility() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Shows the system's screen recording prompt if needed. Returns whether access is already allowed.
    @discardableResult
    public static func requestScreenRecording() -> Bool {
        CGRequestScreenCaptureAccess()
    }
}
