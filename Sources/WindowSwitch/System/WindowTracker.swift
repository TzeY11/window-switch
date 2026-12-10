import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation

@globalActor
actor WindowTrackingActor {
    static let shared = WindowTrackingActor()
}

// Serialize window discovery and MRU updates away from the main run loop.
@WindowTrackingActor
final class WindowTracker {
    static let shared = WindowTracker()

    private struct CGWindowMetadata {
        let id: CGWindowID
        let pid: pid_t
        let title: String
        let frame: CGRect
        let layer: Int
        let alpha: Double
        let isOnScreen: Bool
        let zOrder: Int
    }

    private var mruCounter: UInt64 = 1
    private var mruByWindowID: [CGWindowID: UInt64] = [:]
    private var cachedAXWindows: [CGWindowID: AXUIElement] = [:]
    private var axObservers: [pid_t: AXObserver] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    private var isStarted = false

    private var refreshTask: Task<Void, Never>?
    private var periodicTask: Task<Void, Never>?
    private var focusedID: CGWindowID?

    private func scheduleRefresh() {
        guard isStarted, refreshTask == nil else { return }
        refreshTask = Task {
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled else { return }
            refreshTask = nil
            await MainActor.run { ThumbnailCache.shared.scheduleActivityRefresh() }
            await publishSnapshot()
        }
    }

    private func publishSnapshot() async {
        let summary = PrivateAPIs.shared.allSpacesSummary()
        let windows = snapshotWindows(spaceSummary: summary)
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let focus = focusedID ?? windows.first(where: { $0.pid == pid && $0.isOnScreen })?.id
        await MainActor.run {
            WindowCatalog.shared.update(windows, focusedID: focus, spaceCount: summary.totalSpaceCount)
        }
    }

    private init() {}

    func start() async {
        guard !isStarted else { return }
        isStarted = true

        seedInitialMRU()
        registerWorkspaceNotifications()
        attachObserversToRunningApps()
        await publishSnapshot()
        periodicTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                await publishSnapshot()
            }
        }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        periodicTask?.cancel()
        refreshTask?.cancel()

        let center = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            center.removeObserver(token)
        }
        workspaceObservers.removeAll()

        for (_, observer) in axObservers {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                AXObserverGetRunLoopSource(observer),
                .defaultMode
            )
        }
        axObservers.removeAll()
    }

    func refreshObserversIfNeeded() {
        guard AXIsProcessTrusted() else { return }
        attachObserversToRunningApps()
        scheduleRefresh()
    }

    private func markWindowAsMostRecent(_ windowID: CGWindowID) {
        mruCounter += 1
        mruByWindowID[windowID] = mruCounter
    }

    private func snapshotWindows(spaceSummary: SpaceSummary) -> [WindowItem] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var allCGMetadata = fetchCGWindowMetadata(onScreenOnly: false)
        let skyLightIDs = Set(PrivateAPIs.shared.windowIDsAcrossAllSpaces(using: spaceSummary))
        let missingIDs = skyLightIDs.subtracting(allCGMetadata.map(\.id))
        if !missingIDs.isEmpty {
            // CoreGraphics expects raw window IDs in a CFArray with no object callbacks.
            var pointers = missingIDs.map { UnsafeRawPointer(bitPattern: UInt($0)) }
            let ids = CFArrayCreate(nil, &pointers, pointers.count, nil)
            if let rows = CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]] {
                allCGMetadata += parseWindowMetadata(rows)
            }
        }
        let onScreenCGMetadata = fetchCGWindowMetadata(onScreenOnly: true)

        let onScreenSet = Set(onScreenCGMetadata.map(\.id))
        var cgByID: [CGWindowID: CGWindowMetadata] = [:]
        cgByID.reserveCapacity(allCGMetadata.count)
        for meta in allCGMetadata {
            cgByID[meta.id] = meta
        }

        // Seed currently focused window to top of MRU right before building list
        recordFrontmostFocusedWindowIfPossible()

        let regularApps = NSWorkspace.shared.runningApplications.filter { app in
            app.activationPolicy == .regular
                && !app.isTerminated
                && app.processIdentifier > 0
                && app.processIdentifier != ownPID
        }

        var itemsByID: [CGWindowID: WindowItem] = [:]
        var rejectedAXWindowIDs: Set<CGWindowID> = []
        let isTrusted = AXIsProcessTrusted()

        // 1. Enumerate windows via AXUIElement for accurate titles, minimized, fullscreen, and AX references
        if isTrusted {
            for app in regularApps {
                let pid = app.processIdentifier
                let appElement = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(appElement, 0.12)

                var axWindows = copyAXElementArrayAttribute(appElement, attribute: kAXWindowsAttribute as CFString)
                if axWindows.isEmpty,
                   let focused = copyAXElementAttribute(appElement, attribute: kAXFocusedWindowAttribute as CFString) {
                    axWindows = [focused]
                }

                let appName = app.localizedName ?? "App"
                let appIcon = app.icon
                let bundleID = app.bundleIdentifier
                let isHidden = app.isHidden

                for axWin in axWindows {
                    AXUIElementSetMessagingTimeout(axWin, 0.12)
                    guard let wid = PrivateAPIs.shared.windowID(for: axWin) else { continue }
                    if itemsByID[wid] != nil { continue }

                    let role = copyStringAttribute(axWin, attribute: kAXRoleAttribute as CFString)
                    let subrole = copyStringAttribute(axWin, attribute: kAXSubroleAttribute as CFString)
                    let isMinimized = copyBoolAttribute(axWin, attribute: kAXMinimizedAttribute as CFString) ?? false
                    let isFullscreen = copyBoolAttribute(axWin, attribute: "AXFullScreen" as CFString) ?? false
                    let axTitle = copyStringAttribute(axWin, attribute: kAXTitleAttribute as CFString) ?? ""

                    let meta = cgByID[wid]
                    let frame = axWindowFrame(axWin) ?? meta?.frame ?? .zero
                    let isOnScreen = onScreenSet.contains(wid)
                    let spaceIDs = PrivateAPIs.shared.spaceIDs(for: wid)
                    let inActiveSpace = spaceIDs.contains { spaceSummary.activeSpaceIDs.contains($0) }

                    // Skip ordered-out internal helper/popup windows (e.g. Chrome omnibox popup)
                    let isOrderedOutHelper = !isMinimized && !isHidden && !isOnScreen
                        && (inActiveSpace || (!skyLightIDs.isEmpty && !skyLightIDs.contains(wid)))

                    guard !isOrderedOutHelper,
                          isEligibleAXWindow(
                              role: role,
                              subrole: subrole,
                              title: axTitle,
                              frame: frame,
                              isMinimized: isMinimized,
                              isHidden: isHidden,
                              meta: meta
                          ) else {
                        rejectedAXWindowIDs.insert(wid)
                        cachedAXWindows.removeValue(forKey: wid)
                        continue
                    }

                    cachedAXWindows[wid] = axWin

                    let spaceID = spaceIDs.first
                    let spaceIndex = spaceID.flatMap { spaceSummary.spaceIndexByID[$0] }
                    let effectiveTitle = axTitle.isEmpty ? (meta?.title ?? "") : axTitle

                    let mru = effectiveMRUOrder(for: wid, zOrder: meta?.zOrder)

                    itemsByID[wid] = WindowItem(
                        id: wid,
                        pid: pid,
                        bundleIdentifier: bundleID,
                        appName: appName,
                        appIcon: appIcon,
                        title: effectiveTitle,
                        frame: frame,
                        spaceID: spaceID,
                        spaceIndex: spaceIndex,
                        isMinimized: isMinimized,
                        isHidden: isHidden,
                        isFullscreen: isFullscreen,
                        isOnScreen: isOnScreen,
                        axWindow: axWin,
                        mruOrder: mru
                    )
                }
            }
        }

        // 2. Supplement with CGWindowList + SkyLight all-spaces windows that AXUIElement might omit on non-active Spaces
        let targetAppByPID = Dictionary(
            regularApps.map { ($0.processIdentifier, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var attachedChildIDsByPID: [pid_t: Set<CGWindowID>] = [:]

        for meta in allCGMetadata {
            guard itemsByID[meta.id] == nil else { continue }
            guard !rejectedAXWindowIDs.contains(meta.id) else { continue }
            guard let app = targetAppByPID[meta.pid] else { continue }
            guard meta.layer == 0 else { continue }
            guard meta.frame.width >= 70 && meta.frame.height >= 50 else { continue }

            // Skip attached sheets/popovers/drawers belonging to an already-enumerated parent AXWindow
            if isTrusted {
                let attachedIDs: Set<CGWindowID>
                if let cached = attachedChildIDsByPID[meta.pid] {
                    attachedIDs = cached
                } else {
                    let computed = collectAttachedChildWindowIDs(for: meta.pid, in: itemsByID)
                    attachedChildIDsByPID[meta.pid] = computed
                    attachedIDs = computed
                }
                if attachedIDs.contains(meta.id) {
                    cachedAXWindows.removeValue(forKey: meta.id)
                    continue
                }
            }

            let cachedAX = cachedAXWindows[meta.id]
            let isMinimized = cachedAX.flatMap { copyBoolAttribute($0, attribute: kAXMinimizedAttribute as CFString) } ?? false
            let isHidden = app.isHidden
            let isOnScreen = onScreenSet.contains(meta.id)
            let spaceIDs = PrivateAPIs.shared.spaceIDs(for: meta.id)
            let inActiveSpace = spaceIDs.contains { spaceSummary.activeSpaceIDs.contains($0) }

            // Skip invisible zero-alpha windows unless minimized or app is hidden
            if !isMinimized && !isHidden && meta.alpha <= 0.01 {
                cachedAXWindows.removeValue(forKey: meta.id)
                continue
            }

            // A non-minimized, non-hidden window that is not on screen cannot be a real visible window on the active Space,
            // and must belong to SkyLight's active/other-space window set when available.
            if !isMinimized && !isHidden && !isOnScreen {
                if inActiveSpace {
                    cachedAXWindows.removeValue(forKey: meta.id)
                    continue
                }
                if !skyLightIDs.isEmpty && !skyLightIDs.contains(meta.id) {
                    cachedAXWindows.removeValue(forKey: meta.id)
                    continue
                }
            }

            // Validate any cached AX window so stale popups/helpers can never be resurrected
            if let cachedAX {
                let role = copyStringAttribute(cachedAX, attribute: kAXRoleAttribute as CFString)
                let subrole = copyStringAttribute(cachedAX, attribute: kAXSubroleAttribute as CFString)
                let axTitle = copyStringAttribute(cachedAX, attribute: kAXTitleAttribute as CFString) ?? ""
                if !isEligibleAXWindow(
                    role: role,
                    subrole: subrole,
                    title: axTitle,
                    frame: meta.frame,
                    isMinimized: isMinimized,
                    isHidden: isHidden,
                    meta: meta
                ) {
                    cachedAXWindows.removeValue(forKey: meta.id)
                    continue
                }
            }

            // Skip empty-titled invisible helper windows with no Space membership
            if spaceIDs.isEmpty && !isOnScreen && !isMinimized && !isHidden && meta.title.isEmpty {
                continue
            }

            let isFullscreen = cachedAX.flatMap { copyBoolAttribute($0, attribute: "AXFullScreen" as CFString) } ?? false
            let axTitle = cachedAX.flatMap { copyStringAttribute($0, attribute: kAXTitleAttribute as CFString) } ?? ""
            let effectiveTitle = axTitle.isEmpty ? meta.title : axTitle

            let spaceID = spaceIDs.first
            let spaceIndex = spaceID.flatMap { spaceSummary.spaceIndexByID[$0] }
            let mru = effectiveMRUOrder(for: meta.id, zOrder: meta.zOrder)

            itemsByID[meta.id] = WindowItem(
                id: meta.id,
                pid: meta.pid,
                bundleIdentifier: app.bundleIdentifier,
                appName: app.localizedName ?? "App",
                appIcon: app.icon,
                title: effectiveTitle,
                frame: meta.frame,
                spaceID: spaceID,
                spaceIndex: spaceIndex,
                isMinimized: isMinimized,
                isHidden: isHidden,
                isFullscreen: isFullscreen,
                isOnScreen: isOnScreen,
                axWindow: cachedAX,
                mruOrder: mru
            )
        }

        // Prune dead cached AX references and stale MRU entries when taking a full snapshot
        let liveIDs = Set(allCGMetadata.map(\.id)).union(itemsByID.keys)
        cachedAXWindows = cachedAXWindows.filter { liveIDs.contains($0.key) }
        mruByWindowID = mruByWindowID.filter { liveIDs.contains($0.key) }

        let sorted = itemsByID.values.sorted { lhs, rhs in
            if lhs.mruOrder != rhs.mruOrder {
                return lhs.mruOrder > rhs.mruOrder
            }
            if lhs.isMinimized != rhs.isMinimized {
                return !lhs.isMinimized
            }
            return lhs.id < rhs.id
        }

        return sorted
    }

    // MARK: - Workspace & AX Observation

    private func seedInitialMRU() {
        let onScreen = fetchCGWindowMetadata(onScreenOnly: true).filter { $0.layer == 0 }
        // Reverse so frontmost window receives highest MRU counter
        for meta in onScreen.reversed() {
            markWindowAsMostRecent(meta.id)
        }
    }

    private func registerWorkspaceNotifications() {
        let center = NSWorkspace.shared.notificationCenter

        let activateToken = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @WindowTrackingActor [weak self] in
                guard let self else { return }
                if let app {
                    self.attachObserver(to: app)
                    self.recordFocusedWindow(for: app.processIdentifier)
                }
                self.scheduleRefresh()
            }
        }

        let launchToken = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @WindowTrackingActor [weak self] in
                guard let self, let app else { return }
                self.attachObserver(to: app)
            }
        }

        let terminateToken = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @WindowTrackingActor [weak self] in
                guard let self, let pid = app?.processIdentifier else { return }
                self.detachObserver(for: pid)
                self.scheduleRefresh()
            }
        }

        let spaceToken = center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @WindowTrackingActor [weak self] in
                guard let self else { return }
                self.recordFrontmostFocusedWindowIfPossible()
                self.scheduleRefresh()
            }
        }

        workspaceObservers = [activateToken, launchToken, terminateToken, spaceToken]
    }

    private func attachObserversToRunningApps() {
        guard AXIsProcessTrusted() else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for app in NSWorkspace.shared.runningApplications
            where app.activationPolicy == .regular && app.processIdentifier > 0 && app.processIdentifier != ownPID {
            attachObserver(to: app)
        }
    }

    private func attachObserver(to app: NSRunningApplication) {
        guard AXIsProcessTrusted() else { return }
        let pid = app.processIdentifier
        guard pid > 0,
              pid != ProcessInfo.processInfo.processIdentifier,
              app.activationPolicy == .regular,
              axObservers[pid] == nil else {
            return
        }

        var observerRef: AXObserver?
        let callback: AXObserverCallback = { @Sendable _, element, notification, refcon in
            guard let refcon else { return }
            let tracker = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue()
            let notifName = notification as String
            Task { @WindowTrackingActor in
                let wid = PrivateAPIs.shared.windowID(for: element)
                tracker.handleAXNotification(name: notifName, element: element, windowID: wid)
            }
        }

        guard AXObserverCreate(pid, callback, &observerRef) == .success,
              let observer = observerRef else {
            return
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.12)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let notifications: [CFString] = [
            kAXFocusedWindowChangedNotification as CFString,
            kAXMainWindowChangedNotification as CFString,
            kAXWindowCreatedNotification as CFString,
            kAXUIElementDestroyedNotification as CFString,
            kAXWindowMiniaturizedNotification as CFString,
            kAXWindowDeminiaturizedNotification as CFString
        ]

        for notif in notifications {
            AXObserverAddNotification(observer, appElement, notif, selfPtr)
        }

        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            .defaultMode
        )

        axObservers[pid] = observer
    }

    private func detachObserver(for pid: pid_t) {
        guard let observer = axObservers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            .defaultMode
        )
    }

    private func handleAXNotification(name: String, element: AXUIElement, windowID: CGWindowID?) {
        defer { scheduleRefresh() }
        switch name {
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowDeminiaturizedNotification:
            if let resolved = resolveOwningWindowElement(element, fallbackWindowID: windowID) {
                cachedAXWindows[resolved.windowID] = resolved.element
                markWindowAsMostRecent(resolved.windowID)
            }
        case kAXWindowCreatedNotification:
            // Let the debounced snapshot validate eligibility before caching AX references
            break
        case kAXUIElementDestroyedNotification:
            if let wid = windowID {
                cachedAXWindows.removeValue(forKey: wid)
                mruByWindowID.removeValue(forKey: wid)
            }
        default:
            break
        }
    }

    private func recordFrontmostFocusedWindowIfPossible() {
        focusedID = nil
        guard let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              frontPID > 0,
              frontPID != ProcessInfo.processInfo.processIdentifier else {
            return
        }
        recordFocusedWindow(for: frontPID)
    }

    private func recordFocusedWindow(for pid: pid_t) {
        guard pid > 0, AXIsProcessTrusted() else { return }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.08)
        if let rawAXWin = copyAXElementAttribute(appElement, attribute: kAXFocusedWindowAttribute as CFString)
            ?? copyAXElementAttribute(appElement, attribute: kAXMainWindowAttribute as CFString),
           let resolved = resolveOwningWindowElement(rawAXWin, fallbackWindowID: PrivateAPIs.shared.windowID(for: rawAXWin)) {
            focusedID = resolved.windowID
            cachedAXWindows[resolved.windowID] = resolved.element
            markWindowAsMostRecent(resolved.windowID)
        }
    }

    /// Collects window IDs of attached child sheets/popovers/drawers owned by enumerated AX windows for a PID.
    private func collectAttachedChildWindowIDs(
        for pid: pid_t,
        in itemsByID: [CGWindowID: WindowItem]
    ) -> Set<CGWindowID> {
        let attachedChildRoles: Set<String> = [
            "AXSheet",
            "AXPopover",
            "AXDrawer",
            "AXMenu",
            "AXHelpTag"
        ]
        var result: Set<CGWindowID> = []
        for item in itemsByID.values where item.pid == pid {
            guard let axWin = item.axWindow else { continue }
            AXUIElementSetMessagingTimeout(axWin, 0.08)
            let children = copyAXElementArrayAttribute(axWin, attribute: kAXChildrenAttribute as CFString)
            for child in children {
                let role = copyStringAttribute(child, attribute: kAXRoleAttribute as CFString)
                let subrole = copyStringAttribute(child, attribute: kAXSubroleAttribute as CFString)
                if (role.map { attachedChildRoles.contains($0) } ?? false) || subrole == "AXSheet" {
                    if let childWID = PrivateAPIs.shared.windowID(for: child), childWID != item.id {
                        result.insert(childWID)
                    }
                }
            }
        }
        return result
    }

    /// Resolves an AXSheet notification/focus element to its owning parent AXWindow so sheets never replace parent MRU/focus.
    private func resolveOwningWindowElement(
        _ element: AXUIElement,
        fallbackWindowID: CGWindowID?
    ) -> (element: AXUIElement, windowID: CGWindowID)? {
        AXUIElementSetMessagingTimeout(element, 0.08)
        let role = copyStringAttribute(element, attribute: kAXRoleAttribute as CFString)
        let subrole = copyStringAttribute(element, attribute: kAXSubroleAttribute as CFString)

        if role == "AXSheet" || subrole == "AXSheet" {
            var current = element
            for _ in 0..<4 {
                guard let parent = copyAXElementAttribute(current, attribute: kAXParentAttribute as CFString) else {
                    break
                }
                AXUIElementSetMessagingTimeout(parent, 0.08)
                let parentRole = copyStringAttribute(parent, attribute: kAXRoleAttribute as CFString)
                if parentRole == (kAXWindowRole as String),
                   let parentWID = PrivateAPIs.shared.windowID(for: parent) {
                    return (parent, parentWID)
                }
                current = parent
            }
            return nil
        }

        guard let wid = fallbackWindowID ?? PrivateAPIs.shared.windowID(for: element) else {
            return nil
        }
        return (element, wid)
    }

    // MARK: - Helpers

    private func effectiveMRUOrder(for wid: CGWindowID, zOrder: Int?) -> UInt64 {
        if let recorded = mruByWindowID[wid] {
            return recorded + 100_000
        }
        if let zOrder {
            return UInt64(max(1, 50_000 - zOrder))
        }
        return 0
    }

    private func isEligibleAXWindow(
        role: String?,
        subrole: String?,
        title: String,
        frame: CGRect,
        isMinimized: Bool,
        isHidden: Bool,
        meta: CGWindowMetadata?
    ) -> Bool {
        if let role, role != (kAXWindowRole as String) {
            return false
        }

        if let subrole {
            let disallowedSubroles: Set<String> = [
                "AXSystemDialog",
                "AXSystemFloatingWindow",
                "AXFloatingWindow",
                "AXPopover",
                "AXMenu",
                "AXSheet",
                "AXDrawer",
                "AXHelpTag"
            ]
            if disallowedSubroles.contains(subrole) {
                return false
            }
            if subrole == "AXUnknown" && title.isEmpty && !isMinimized {
                return false
            }
        }

        if let meta {
            if meta.layer != 0 {
                return false
            }
            if !isMinimized && !isHidden && meta.alpha <= 0.01 {
                return false
            }
        }

        if !isMinimized && (frame.width < 60 || frame.height < 40) {
            return false
        }

        return true
    }

    private func fetchCGWindowMetadata(onScreenOnly: Bool) -> [CGWindowMetadata] {
        let options: CGWindowListOption = onScreenOnly
            ? [.optionOnScreenOnly, .excludeDesktopElements]
            : [.excludeDesktopElements]

        guard let infoList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        return parseWindowMetadata(infoList)
    }

    private func parseWindowMetadata(_ infoList: [[String: Any]]) -> [CGWindowMetadata] {
        var results: [CGWindowMetadata] = []
        results.reserveCapacity(infoList.count)

        for (index, dict) in infoList.enumerated() {
            guard let wid = (dict[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  wid != 0,
                  let pid = (dict[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else {
                continue
            }

            let layer = (dict[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (dict[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            let isOnScreen = (dict[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            let title = (dict[kCGWindowName as String] as? String) ?? ""

            var frame = CGRect.zero
            if let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary {
                CGRectMakeWithDictionaryRepresentation(boundsDict, &frame)
            }

            results.append(CGWindowMetadata(
                id: wid,
                pid: pid,
                title: title,
                frame: frame,
                layer: layer,
                alpha: alpha,
                isOnScreen: isOnScreen,
                zOrder: index
            ))
        }

        return results
    }

    private func copyAXElementAttribute(_ element: AXUIElement, attribute: CFString) -> AXUIElement? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard err == .success, let value else { return nil }
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func copyAXElementArrayAttribute(_ element: AXUIElement, attribute: CFString) -> [AXUIElement] {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard err == .success, let array = value as? [AXUIElement] else { return [] }
        return array
    }

    private func copyStringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard err == .success else { return nil }
        return value as? String
    }

    private func copyBoolAttribute(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard err == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private func axWindowFrame(_ axWin: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axWin, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(axWin, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }

        var origin = CGPoint.zero
        var size = CGSize.zero
        let posVal = posRef as! AXValue
        let sizeVal = sizeRef as! AXValue
        guard AXValueGetValue(posVal, .cgPoint, &origin),
              AXValueGetValue(sizeVal, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

}


// Main-thread reads never wait for another application's accessibility server.
@MainActor
final class WindowCatalog {
    static let shared = WindowCatalog()
    private(set) var windows: [WindowItem] = []
    private(set) var focusedID: CGWindowID?
    private(set) var spaceCount = 1

    func update(_ windows: [WindowItem], focusedID: CGWindowID?, spaceCount: Int) {
        self.windows = windows
        self.focusedID = focusedID
        self.spaceCount = max(1, spaceCount)
    }

    func didActivate(_ item: WindowItem) {
        guard let index = windows.firstIndex(where: { $0.id == item.id && $0.pid == item.pid }) else { return }
        let selected = windows.remove(at: index)
        windows.insert(selected, at: 0)
        focusedID = selected.id
    }

    func focusedWindow(frontPID: pid_t?) -> WindowItem? {
        windows.first { $0.id == focusedID && $0.pid == frontPID }
    }

    func focusedWindowScreen() -> NSScreen? {
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if let window = focusedWindow(frontPID: pid) ?? windows.first(where: { $0.pid == pid && $0.isOnScreen }),
           let screen = screenContainingQuartzRect(window.frame) {
            return screen
        }
        return NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Converts Quartz top-left coordinates (used by AXUIElement & CGWindow) into Cocoa screen space
    /// and returns the NSScreen with the largest intersection area.
    private func screenContainingQuartzRect(_ quartzRect: CGRect) -> NSScreen? {
        guard let primaryScreen = NSScreen.screens.first else { return nil }
        let primaryMaxY = primaryScreen.frame.maxY
        let cocoaRect = CGRect(
            x: quartzRect.origin.x,
            y: primaryMaxY - quartzRect.origin.y - quartzRect.height,
            width: quartzRect.width,
            height: quartzRect.height
        )

        var bestScreen: NSScreen?
        var bestArea: CGFloat = 0

        for screen in NSScreen.screens {
            let intersection = screen.frame.intersection(cocoaRect)
            if !intersection.isNull {
                let area = intersection.width * intersection.height
                if area > bestArea {
                    bestArea = area
                    bestScreen = screen
                }
            }
        }

        return bestScreen
    }
}
