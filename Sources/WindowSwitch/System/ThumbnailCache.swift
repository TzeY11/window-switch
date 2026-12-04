import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

@MainActor
final class ThumbnailCache: ObservableObject {
    static let shared = ThumbnailCache()

    @Published private(set) var thumbnails: [CGWindowID: NSImage] = [:]

    private let maxThumbnailDimension: CGFloat = 560
    private var backgroundLoopTask: Task<Void, Never>?
    private var activityDebounceTask: Task<Void, Never>?
    private var activeRefreshTask: Task<Void, Never>?
    private var isBackgroundPassRunning = false
    private var isSwitcherVisible = false

    private init() {}

    func startBackgroundCaching() {
        guard backgroundLoopTask == nil else { return }
        backgroundLoopTask = Task(priority: .utility) { [weak self] in
            // Initial warm-up shortly after launch
            try? await Task.sleep(for: .milliseconds(350))
            while !Task.isCancelled {
                guard let self else { break }
                if !self.isSwitcherVisible && CGPreflightScreenCaptureAccess() {
                    await self.runBackgroundCapturePass()
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    func stopBackgroundCaching() {
        backgroundLoopTask?.cancel()
        backgroundLoopTask = nil
        activityDebounceTask?.cancel()
        activityDebounceTask = nil
        activeRefreshTask?.cancel()
        activeRefreshTask = nil
    }

    func setSwitcherVisible(_ visible: Bool) {
        isSwitcherVisible = visible
        if !visible {
            activeRefreshTask?.cancel()
            activeRefreshTask = nil
        }
    }

    func thumbnail(for windowID: CGWindowID) -> NSImage? {
        thumbnails[windowID]
    }

    /// Triggered when the user switches windows or Spaces; refreshes visible thumbnails shortly after.
    func scheduleActivityRefresh() {
        guard !isSwitcherVisible, CGPreflightScreenCaptureAccess() else { return }
        activityDebounceTask?.cancel()
        activityDebounceTask = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self, !self.isSwitcherVisible else { return }
            await self.runBackgroundCapturePass()
        }
    }

    /// Manual full cache refresh (e.g., from Menu Bar).
    func refreshAllNow() {
        guard CGPreflightScreenCaptureAccess() else { return }
        Task(priority: .userInitiated) { [weak self] in
            await self?.runBackgroundCapturePass(forceCaptureUncachedOffscreen: true)
        }
    }

    /// On-invoke asynchronous refresh: UI immediately displays cached thumbnails while this refreshes visible ones.
    func refreshForSwitcher(windowIDs: [CGWindowID]) {
        guard CGPreflightScreenCaptureAccess(), !windowIDs.isEmpty else { return }
        activeRefreshTask?.cancel()
        let targetSet = Set(windowIDs)
        let existingCached = Set(thumbnails.keys)
        let maxDim = maxThumbnailDimension

        activeRefreshTask = Task(priority: .userInitiated) { [weak self] in
            let stream = Self.captureStream(
                targetIDs: targetSet,
                existingCachedIDs: existingCached,
                captureUncachedOffscreen: true,
                maxDimension: maxDim
            )

            for await (wid, cgImage) in stream {
                if Task.isCancelled { break }
                let nsImage = NSImage(
                    cgImage: cgImage,
                    size: NSSize(width: cgImage.width, height: cgImage.height)
                )
                await MainActor.run { [weak self] in
                    self?.thumbnails[wid] = nsImage
                }
            }
        }
    }

    // MARK: - Capture Engine

    private func runBackgroundCapturePass(forceCaptureUncachedOffscreen: Bool = false) async {
        guard !isBackgroundPassRunning else { return }
        isBackgroundPassRunning = true
        defer { isBackgroundPassRunning = false }

        let existingCached = Set(thumbnails.keys)
        let maxDim = maxThumbnailDimension

        let result = await Self.captureBatch(
            existingCachedIDs: existingCached,
            captureUncachedOffscreen: forceCaptureUncachedOffscreen,
            maxDimension: maxDim
        )

        guard !Task.isCancelled else { return }

        if !result.allLiveIDs.isEmpty {
            let liveSet = result.allLiveIDs
            for key in Array(thumbnails.keys) where !liveSet.contains(key) {
                thumbnails.removeValue(forKey: key)
            }
        }

        for (wid, cgImage) in result.captured {
            thumbnails[wid] = NSImage(
                cgImage: cgImage,
                size: NSSize(width: cgImage.width, height: cgImage.height)
            )
        }
    }

    private struct SendableSCWindow: @unchecked Sendable {
        let window: SCWindow
    }

    private struct BatchResult: Sendable {
        let captured: [(CGWindowID, CGImage)]
        let allLiveIDs: Set<CGWindowID>
    }

    private nonisolated static func captureBatch(
        existingCachedIDs: Set<CGWindowID>,
        captureUncachedOffscreen: Bool,
        maxDimension: CGFloat
    ) async -> BatchResult {
        guard CGPreflightScreenCaptureAccess() else {
            return BatchResult(captured: [], allLiveIDs: [])
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        } catch {
            return BatchResult(captured: [], allLiveIDs: [])
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let allLiveIDs = Set(content.windows.map(\.windowID))

        let candidates = content.windows.filter { win in
            guard win.windowLayer == 0,
                  win.frame.width >= 60,
                  win.frame.height >= 40,
                  win.owningApplication?.processID != ownPID else {
                return false
            }
            if win.isOnScreen {
                return true
            }
            if captureUncachedOffscreen && !existingCachedIDs.contains(win.windowID) {
                return true
            }
            return false
        }

        let captured = await captureWithBoundedConcurrency(
            windows: candidates,
            maxConcurrent: 4,
            maxDimension: maxDimension
        )

        return BatchResult(captured: captured, allLiveIDs: allLiveIDs)
    }

    private nonisolated static func captureStream(
        targetIDs: Set<CGWindowID>,
        existingCachedIDs: Set<CGWindowID>,
        captureUncachedOffscreen: Bool,
        maxDimension: CGFloat
    ) -> AsyncStream<(CGWindowID, CGImage)> {
        AsyncStream { continuation in
            let task = Task(priority: .userInitiated) {
                defer { continuation.finish() }
                guard CGPreflightScreenCaptureAccess() else { return }

                let content: SCShareableContent
                do {
                    content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                } catch {
                    return
                }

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
                    return captureUncachedOffscreen && !existingCachedIDs.contains(win.windowID)
                }

                // Prioritize on-screen windows first, then uncached off-screen windows
                let ordered = candidates.sorted { lhs, rhs in
                    if lhs.isOnScreen != rhs.isOnScreen {
                        return lhs.isOnScreen
                    }
                    return lhs.windowID < rhs.windowID
                }.map(SendableSCWindow.init)

                let maxConcurrent = 4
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

    private nonisolated static func captureWithBoundedConcurrency(
        windows: [SCWindow],
        maxConcurrent: Int,
        maxDimension: CGFloat
    ) async -> [(CGWindowID, CGImage)] {
        let boxed = windows.map(SendableSCWindow.init)
        var results: [(CGWindowID, CGImage)] = []
        results.reserveCapacity(boxed.count)

        await withTaskGroup(of: (CGWindowID, CGImage)?.self) { group in
            var iterator = boxed.makeIterator()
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
                    results.append(pair)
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

        return results
    }

    private nonisolated static func captureSingleWindow(
        _ window: SCWindow,
        maxDimension: CGFloat
    ) async -> CGImage? {
        guard window.frame.width >= 40, window.frame.height >= 30 else { return nil }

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
