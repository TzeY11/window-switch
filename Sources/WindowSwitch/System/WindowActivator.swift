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

        var axWindow: AXUIElement?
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

        // If the window has an attached modal AXSheet (e.g. Surge Edit Proxy), focus the sheet's window ID
        // while raising the parent window so both the window and its sheet come cleanly to the front.
        var sheet = axWindow.flatMap { attachedSheet(for: $0) }
        let focusWindowID = sheet?.windowID ?? item.id

        // Primary path: SkyLight single-window focus (handles cross-Space jumping and avoids raising sibling windows)
        let usedPrivateFocus = PrivateAPIs.shared.focusSpecificWindow(pid: item.pid, windowID: focusWindowID)

        if axWindow == nil {
            guard usedPrivateFocus else { return }
            if wasHidden { runningApp.unhide() }
            // Re-try AX lookup in case SkyLight just switched Spaces and exposed the window to AX
            if let resolved = findAXWindow(for: item) {
                axWindow = resolved
                sheet = attachedSheet(for: resolved)
            }
        }

        var raisedSucceeded = false
        if let axWindow {
            AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
            let raised = AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
            raisedSucceeded = (raised == .success)
            if let sheet {
                _ = AXUIElementPerformAction(sheet.element, kAXRaiseAction as CFString)
            }
            guard usedPrivateFocus || raisedSucceeded else { return }
        }

        let targetWindowIDs: Set<CGWindowID> = sheet.map { [item.id, $0.windowID] } ?? [item.id]

        // On macOS 14+, SkyLight focus alone without AXRaise (e.g. axWindow == nil or refused AXRaise)
        // and cooperative NSRunningApplication.activate() from a background accessory app may fail to
        // reorder the window above other apps. Escalate via AXFrontmost when needed.
        if axWindow == nil || !usedPrivateFocus || !raisedSucceeded || wasHidden || item.isMinimized {
            bringAppFrontmostViaAX(pid: item.pid)
            runningApp.activate()
            if let axWindow {
                AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
            }
            let capturedAX = axWindow
            let capturedSheet = sheet
            Task {
                try? await Task.sleep(for: .milliseconds(35))
                guard activationGeneration == generation else { return }
                let resolvedAX = capturedAX ?? findAXWindow(for: item)
                if let resolvedAX {
                    AXUIElementSetAttributeValue(resolvedAX, kAXMainAttribute as CFString, kCFBooleanTrue)
                    AXUIElementPerformAction(resolvedAX, kAXRaiseAction as CFString)
                }
                if let capturedSheet {
                    _ = AXUIElementPerformAction(capturedSheet.element, kAXRaiseAction as CFString)
                }
            }
        } else {
            if !runningApp.isActive {
                runningApp.activate()
            }
            // Verify the target window actually rose above other apps (handles modal sheets & custom app wrappers).
            let capturedAX = axWindow
            let capturedSheet = sheet
            Task {
                try? await Task.sleep(for: .milliseconds(35))
                guard activationGeneration == generation else { return }
                guard !isTargetWindowRaised(pid: item.pid, windowIDs: targetWindowIDs) else { return }
                bringAppFrontmostViaAX(pid: item.pid)
                runningApp.activate()
                if let capturedAX {
                    AXUIElementSetAttributeValue(capturedAX, kAXMainAttribute as CFString, kCFBooleanTrue)
                    AXUIElementPerformAction(capturedAX, kAXRaiseAction as CFString)
                }
                if let capturedSheet {
                    _ = AXUIElementPerformAction(capturedSheet.element, kAXRaiseAction as CFString)
                }
            }
        }
        await WindowCatalog.shared.didActivate(item)
    }

    private func attachedSheet(for axWindow: AXUIElement) -> (element: AXUIElement, windowID: CGWindowID)? {
        guard AXIsProcessTrusted() else { return nil }
        AXUIElementSetMessagingTimeout(axWindow, 0.08)
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axWindow, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return nil
        }

        for child in children {
            var roleRef: CFTypeRef?
            let role = AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef) == .success
                ? (roleRef as? String)
                : nil
            var subroleRef: CFTypeRef?
            let subrole = AXUIElementCopyAttributeValue(child, kAXSubroleAttribute as CFString, &subroleRef) == .success
                ? (subroleRef as? String)
                : nil
            if role == "AXSheet" || subrole == "AXSheet",
               let sheetWID = PrivateAPIs.shared.windowID(for: child) {
                return (child, sheetWID)
            }
        }
        return nil
    }

    private func bringAppFrontmostViaAX(pid: pid_t) {
        guard AXIsProcessTrusted() else { return }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.12)
        AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    private func isTargetWindowRaised(pid: pid_t, windowIDs: Set<CGWindowID>) -> Bool {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let rows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return true
        }

        for row in rows {
            let layer = (row[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer == 0 else { continue }
            guard let ownerPID = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  ownerPID != ownPID else {
                continue
            }
            let alpha = (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0.01 else { continue }
            var bounds = CGRect.zero
            if let boundsDict = row[kCGWindowBounds as String] as? NSDictionary {
                CGRectMakeWithDictionaryRepresentation(boundsDict, &bounds)
            }
            guard bounds.width >= 50 && bounds.height >= 40 else { continue }

            let wid = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            return ownerPID == pid && windowIDs.contains(wid)
        }
        return true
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
