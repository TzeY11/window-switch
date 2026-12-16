import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

@MainActor
final class ThumbnailCache: ObservableObject {
    static let shared = ThumbnailCache()

    @Published private(set) var thumbnails: [CGWindowID: NSImage] = [:]

    private let maxThumbnailDimension: CGFloat = 560
    private let backgroundLimit = 96
    private var enabled = false
    private var pausedFor: Set<Notification.Name> = []
    private var isSwitcherVisible = false
    private var refreshTask: Task<Void, Never>?
    private var policy = ThumbnailPolicy()
    private var capturedAt: [CGWindowID: ContinuousClock.Instant] = [:]
    private var pending: Set<CGWindowID> = []

    private init() {}

    func startBackgroundCaching() {
        guard !enabled else { return }
        enabled = true
        catalogDidChange()
    }

    func stopBackgroundCaching() {
        enabled = false
        refreshTask?.cancel()
        refreshTask = nil
        pending.removeAll()
        policy = ThumbnailPolicy()
    }

    func setPaused(_ paused: Bool, reason: Notification.Name) {
        if paused {
            pausedFor.insert(reason)
            refreshTask?.cancel()
            pending.removeAll()
            policy = ThumbnailPolicy()
        } else if pausedFor.remove(reason) != nil && pausedFor.isEmpty {
            catalogDidChange()
        }
    }

    private var backgroundWindows: [WindowItem] {
        let excluded = AppSettings.shared.excludedBundleIDSet
        return Array(WindowCatalog.shared.windows.lazy.filter {
            !excluded.contains($0.bundleIdentifier ?? "")
        }.prefix(backgroundLimit))
    }

    // Reuse the tracker's snapshots. Unchanged snapshots never contact ScreenCaptureKit.
    func catalogDidChange() {
        guard enabled, pausedFor.isEmpty, !isSwitcherVisible else { return }
        let windows = backgroundWindows
        let retained = Set(windows.map(\.id))
        let visible = Set(windows.filter { $0.isOnScreen && !$0.isMinimized && !$0.isHidden }.map(\.id))
        let changes = policy.update(visible: visible, focus: WindowCatalog.shared.focusedID)
        for id in Set(thumbnails.keys).subtracting(retained) {
            thumbnails.removeValue(forKey: id)
            capturedAt.removeValue(forKey: id)
        }
        pending.formIntersection(visible)
        guard !changes.isEmpty else { return }
        pending.formUnion(changes)
        refreshTask?.cancel()
        refreshTask = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self else { return }
            let targets = self.pending
            await self.refresh(targets, background: true)
            if !Task.isCancelled { self.pending.subtract(targets) }
        }
    }

    func refreshAllNow() {
        guard !isSwitcherVisible else { return }
        let ids = Set(backgroundWindows.map(\.id))
        refreshTask?.cancel()
        refreshTask = Task(priority: .userInitiated) { [weak self] in
            await self?.refresh(ids, force: true)
        }
    }

    func refreshForSwitcher(windowIDs: [CGWindowID]) {
        isSwitcherVisible = true
        refreshTask?.cancel()
        pending.removeAll()
        refreshTask = Task(priority: .userInitiated) { [weak self] in
            await self?.refresh(Set(windowIDs))
        }
    }

    func switcherDidHide() {
        isSwitcherVisible = false
        refreshTask?.cancel()
        // Keep catalog maintenance off the selection/activation path.
        Task { [weak self] in self?.catalogDidChange() }
    }

    private func refresh(_ ids: Set<CGWindowID>, background: Bool = false, force: Bool = false) async {
        guard pausedFor.isEmpty, !Task.isCancelled else { return }
        let now = ContinuousClock.now
        let targets = ids.filter { id in
            guard !force, let last = capturedAt[id] else { return true }
            return now - last >= .seconds(2)
        }
        guard !targets.isEmpty else { return }
        let stream = Self.captureStream(
            targetIDs: targets,
            existingCachedIDs: Set(thumbnails.keys),
            background: background,
            maxDimension: maxThumbnailDimension
        )
        for await (id, image) in stream {
            guard !Task.isCancelled else { return }
            if background && !pending.contains(id) { continue }
            capturedAt[id] = .now
            thumbnails[id] = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            pending.remove(id)
        }
    }

    private struct SendableSCWindow: @unchecked Sendable {
        let window: SCWindow
    }

    private nonisolated static func captureStream(
        targetIDs: Set<CGWindowID>,
        existingCachedIDs: Set<CGWindowID>,
        background: Bool,
        maxDimension: CGFloat
    ) -> AsyncStream<(CGWindowID, CGImage)> {
        AsyncStream { continuation in
            let task = Task(priority: background ? .utility : .userInitiated) {
                defer { continuation.finish() }
                guard !Task.isCancelled, CGPreflightScreenCaptureAccess() else { return }

                let content: SCShareableContent
                do {
                    content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                } catch {
                    return
                }

                guard !Task.isCancelled else { return }
                let ownPID = ProcessInfo.processInfo.processIdentifier
                let candidates = content.windows.filter { win in
                    guard targetIDs.contains(win.windowID),
                          win.windowLayer == 0,
                          win.frame.width >= 60,
                          win.frame.height >= 40,
                          win.owningApplication?.processID != ownPID else {
                        return false
                    }
                    if win.isOnScreen {
                        return true
                    }
                    return !background && !existingCachedIDs.contains(win.windowID)
                }

                // Prioritize on-screen windows first, then uncached off-screen windows
                let ordered = candidates.sorted { lhs, rhs in
                    if lhs.isOnScreen != rhs.isOnScreen {
                        return lhs.isOnScreen
                    }
                    if existingCachedIDs.contains(lhs.windowID) != existingCachedIDs.contains(rhs.windowID) {
                        return !existingCachedIDs.contains(lhs.windowID)
                    }
                    return lhs.windowID < rhs.windowID
                }.map(SendableSCWindow.init)

                let maxConcurrent = background ? 2 : 4
                await withTaskGroup(of: (CGWindowID, CGImage)?.self) { group in
                    var iterator = ordered.makeIterator()
                    var running = 0

                    while running < maxConcurrent, let next = iterator.next() {
                        running += 1
                        group.addTask {
                            guard let img = await captureSingleWindow(next.window, maxDimension: maxDimension) else {
                                return nil
                            }
                            return (next.window.windowID, img)
                        }
                    }

                    while let result = await group.next() {
                        running -= 1
                        if let pair = result {
                            continuation.yield(pair)
                        }
                        if Task.isCancelled {
                            group.cancelAll()
                            break
                        }
                        if let next = iterator.next() {
                            running += 1
                            group.addTask {
                                guard let img = await captureSingleWindow(next.window, maxDimension: maxDimension) else {
                                    return nil
                                }
                                return (next.window.windowID, img)
                            }
                        }
                    }
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private nonisolated static func captureSingleWindow(
        _ window: SCWindow,
        maxDimension: CGFloat
    ) async -> CGImage? {
        guard !Task.isCancelled, window.frame.width >= 40, window.frame.height >= 30 else { return nil }

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()

        let w = window.frame.width
        let h = window.frame.height
        let scale = min(maxDimension / max(w, h), 2.0)
        let targetW = max(64, Int((w * scale).rounded()) & ~1)
        let targetH = max(48, Int((h * scale).rounded()) & ~1)

        config.width = targetW
        config.height = targetH
        config.showsCursor = false
        config.scalesToFit = true
        config.capturesAudio = false
        config.ignoreShadowsSingleWindow = true

        do {
            return try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
        } catch {
            return nil
        }
    }
}
