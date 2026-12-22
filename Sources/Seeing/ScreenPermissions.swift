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
        // The value of kAXTrustedCheckOptionPrompt, which is a global variable and so not safe to use concurrently.
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Shows the system's screen recording prompt if needed. Returns whether access is already allowed.
    @discardableResult
    public static func requestScreenRecording() -> Bool {
        CGRequestScreenCaptureAccess()
    }
}
