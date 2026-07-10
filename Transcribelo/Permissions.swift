import AppKit
import AVFoundation
import ApplicationServices
import CoreGraphics

/// Helpers for the two permissions Transcríbelo needs: microphone (recording) and
/// Accessibility (typing into other apps / global hotkey delivery).
enum Permissions {

    // MARK: Microphone

    static var micAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    static var micDenied: Bool {
        let s = AVCaptureDevice.authorizationStatus(for: .audio)
        return s == .denied || s == .restricted
    }

    static func requestMic(_ completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    static func openMicrophoneSettings() {
        openPrivacy("Privacy_Microphone")
    }

    // MARK: Accessibility

    static var accessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    /// Prompts the user (one-time) to grant Accessibility, returning the current state.
    @discardableResult
    static func requestAccessibility(prompt: Bool = true) -> Bool {
        let options: CFDictionary? = prompt
            ? ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            : nil
        return AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        openPrivacy("Privacy_Accessibility")
    }

    // MARK: Input Monitoring

    /// Required only by the Fn/🌐 hotkey backends, which use a capturing
    /// `CGEventTap`. Distinct from Accessibility (typing) and Microphone.
    static var inputMonitoringGranted: Bool {
        CGPreflightListenEventAccess()
    }

    /// Prompts once (system dialog) if access is undecided; returns the current state.
    @discardableResult
    static func requestInputMonitoring() -> Bool {
        CGRequestListenEventAccess()
    }

    static func openInputMonitoringSettings() {
        openPrivacy("Privacy_ListenEvent")
    }

    // MARK: Navigation

    private static func openPrivacy(_ anchor: String) {
        // Use the standard and most reliable macOS System Settings URL for privacy panes.
        // We only open a single URL to prevent double-activation which breaks navigation.
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NSWorkspace.shared.open(url)
    }
}