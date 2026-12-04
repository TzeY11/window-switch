import AppKit
import ApplicationServices
import CoreGraphics

enum SwitcherMode: Equatable, Sendable {
    case allWindows
    case sameApp(pid: pid_t, appName: String)

    var isSameApp: Bool {
        if case .sameApp = self { return true }
        return false
    }
}

struct WindowItem: Identifiable, @unchecked Sendable {
    let id: CGWindowID
    let pid: pid_t
    let bundleIdentifier: String?
    let appName: String
    let appIcon: NSImage?
    let title: String
    let frame: CGRect
    let spaceID: UInt64?
    let spaceIndex: Int?
    let isMinimized: Bool
    let isHidden: Bool
    let isFullscreen: Bool
    let isOnScreen: Bool
    let axWindow: AXUIElement?
    let mruOrder: UInt64

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? appName : trimmed
    }

    var aspectRatio: CGFloat {
        guard frame.width > 10, frame.height > 10 else { return 16.0 / 10.0 }
        return min(max(frame.width / frame.height, 0.5), 2.5)
    }
}
