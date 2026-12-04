import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

actor WindowActivator {
    static let shared = WindowActivator()

    private var activationGeneration = 0

    private init() {}

    func activate(_ item: WindowItem) async {
        activationGeneration += 1
        let generation = activationGeneration
        guard let runningApp = NSRunningApplication(processIdentifier: item.pid) else {
            return
        }

        let axWindow: AXUIElement?
        if let cached = item.axWindow, PrivateAPIs.shared.windowID(for: cached) == item.id {
            axWindow = cached
        } else {
            axWindow = findAXWindow(for: item)
        }
        let wasHidden = runningApp.isHidden
        if wasHidden && axWindow != nil {
            runningApp.unhide()
        }

        // Restore minimized window first
        if let axWindow {
            AXUIElementSetMessagingTimeout(axWindow, 0.12)
            var minimizedRef: CFTypeRef?
            let isMin: Bool
            if AXUIElementCopyAttributeValue(axWindow, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
               let num = minimizedRef as? NSNumber {
                isMin = num.boolValue
            } else {
                isMin = item.isMinimized
            }

            if isMin {
                AXUIElementSetAttributeValue(axWindow, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
        }

        // Primary path: SkyLight single-window focus (handles cross-Space jumping and avoids raising sibling windows)
        let usedPrivateFocus = PrivateAPIs.shared.focusSpecificWindow(pid: item.pid, windowID: item.id)

        if axWindow == nil {
            guard usedPrivateFocus else { return }
            if wasHidden { runningApp.unhide() }
        }

        // Only activate the owner after a window-specific focus request succeeds.
        if let axWindow {
            AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
            let raised = AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
            guard usedPrivateFocus || raised == .success else { return }
        }

        // Fallback or reinforce activation if private focus wasn't available, app was hidden, or window was minimized
        if !usedPrivateFocus || wasHidden || item.isMinimized {
            runningApp.activate()
            if let axWindow {
                // Re-assert raise shortly after unhiding/unminimizing so the exact window lands on top
                Task {
                    try? await Task.sleep(for: .milliseconds(35))
                    guard runningApp.isActive, activationGeneration == generation else { return }
                    AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
                    AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
                }
            }
        } else if !runningApp.isActive {
            runningApp.activate()
        }
        await WindowCatalog.shared.didActivate(item)
    }

    private func findAXWindow(for item: WindowItem) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(item.pid)
        AXUIElementSetMessagingTimeout(appElement, 0.12)

        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else {
            return nil
        }

        if let matchByID = windows.first(where: { PrivateAPIs.shared.windowID(for: $0) == item.id }) {
            return matchByID
        }

        guard !PrivateAPIs.shared.hasAXWindowIDAPI, !item.title.isEmpty else { return nil }

        // Public fallback requires a unique title on both sides, including the requested CG ID.
        let rows = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let candidates = rows.filter {
            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == item.pid &&
            ($0[kCGWindowName as String] as? String) == item.title
        }
        guard candidates.count == 1,
              (candidates[0][kCGWindowNumber as String] as? NSNumber)?.uint32Value == item.id else { return nil }
        var matches: [AXUIElement] = []
        for window in windows {
            AXUIElementSetMessagingTimeout(window, 0.12)
            var title: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success else {
                return nil
            }
            if title as? String == item.title { matches.append(window) }
        }
        return matches.count == 1 ? matches[0] : nil
    }
}
