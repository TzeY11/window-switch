import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

@MainActor
final class PermissionsManager: ObservableObject {
    static let shared = PermissionsManager()

    @Published private(set) var hasAccessibility: Bool = false
    @Published private(set) var hasScreenRecording: Bool = false

    var allGranted: Bool {
        hasAccessibility && hasScreenRecording
    }

    var onAccessibilityGranted: (() -> Void)?
    var onScreenRecordingGranted: (() -> Void)?

    private var pollTimer: Timer?

    private init() {
        refresh()
    }

    func startMonitoring() {
        refresh()
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    func stopMonitoring() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func refresh() {
        let newAccessibility = AXIsProcessTrusted()
        let newScreenRecording = CGPreflightScreenCaptureAccess()

        let becameAccessible = !hasAccessibility && newAccessibility
        let becameScreenRecordable = !hasScreenRecording && newScreenRecording

        if hasAccessibility != newAccessibility {
            hasAccessibility = newAccessibility
        }
        if hasScreenRecording != newScreenRecording {
            hasScreenRecording = newScreenRecording
        }

        if becameAccessible {
            onAccessibilityGranted?()
        }
        if becameScreenRecordable {
            onScreenRecordingGranted?()
        }
    }

    func requestAccessibility() {
        // Use string literal to avoid Swift 6 concurrency warning on global CFString pointer
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openSystemSettings(anchor: "Privacy_Accessibility")
        refresh()
    }

    func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        openSystemSettings(anchor: "Privacy_ScreenCapture")
        refresh()
    }

    func openSystemSettings(anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
