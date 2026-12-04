import AppKit
import SwiftUI

private final class SwitcherPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class SwitcherPanelController {
    private let settings: AppSettings
    private let thumbnailCache: ThumbnailCache
    private let permissions: PermissionsManager
    private let viewModel = SwitcherViewModel()

    private var panel: SwitcherPanel?
    private var hostingView: NSHostingView<SwitcherView>?
    private var showDelayWorkItem: DispatchWorkItem?
    private var activeScreen: NSScreen?

    private var isSessionOpen = false
    private var isPanelVisible = false

    init(
        settings: AppSettings = .shared,
        thumbnailCache: ThumbnailCache = .shared,
        permissions: PermissionsManager = .shared
    ) {
        self.settings = settings
        self.thumbnailCache = thumbnailCache
        self.permissions = permissions

        viewModel.onSelectWindow = { [weak self] item in
            self?.selectAndCommit(item)
        }
    }

    func handle(_ action: HotkeyAction) {
        switch action {
        case .triggerAllWindows(let reverse):
            handleTrigger(mode: .allWindows, reverse: reverse)

        case .triggerSameApp(let reverse):
            guard let frontApp = NSWorkspace.shared.frontmostApplication,
                  frontApp.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
                HotkeyManager.shared.markSessionEnded()
                return
            }
            let mode = SwitcherMode.sameApp(
                pid: frontApp.processIdentifier,
                appName: frontApp.localizedName ?? "App"
            )
            handleTrigger(mode: mode, reverse: reverse)

        case .navigate(let direction):
            guard isSessionOpen, !viewModel.windows.isEmpty else { return }
            moveSelection(direction)
            revealPanelImmediatelyIfPending()

        case .commit:
            commitSelection()

        case .cancel:
            cancelSession()
        }
    }

    private func handleTrigger(mode: SwitcherMode, reverse: Bool) {
        // If already in the same mode, simply step to the next/previous card
        if isSessionOpen && viewModel.mode == mode {
            guard !viewModel.windows.isEmpty else { return }
            stepSelection(reverse: reverse)
            return
        }

        // Start (or switch into) a fresh session
        let wasVisible = isPanelVisible
        showDelayWorkItem?.cancel()
        showDelayWorkItem = nil

        let catalog = WindowCatalog.shared
        let excluded = settings.excludedBundleIDSet
        let windows = catalog.windows.filter { window in
            if let bundleID = window.bundleIdentifier, excluded.contains(bundleID) { return false }
            if case .sameApp(let pid, _) = mode { return window.pid == pid }
            return true
        }

        guard !windows.isEmpty else {
            cancelSession()
            HotkeyManager.shared.markSessionEnded()
            return
        }

        guard let screen = WindowCatalog.shared.focusedWindowScreen() else {
            cancelSession()
            HotkeyManager.shared.markSessionEnded()
            return
        }
        activeScreen = screen

        let layout = computeLayout(for: windows.count, on: screen)

        viewModel.mode = mode
        viewModel.windows = windows
        viewModel.columnCount = layout.columns
        viewModel.totalSpaceCount = catalog.spaceCount

        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let focusedID = catalog.focusedWindow(frontPID: frontPID)?.id
        viewModel.selectedIndex = Self.initialSelection(
            in: windows, focusedID: focusedID, reverse: reverse
        )

        isSessionOpen = true

        // Refresh visible thumbnails asynchronously while cached thumbnails show immediately
        thumbnailCache.refreshForSwitcher(windowIDs: windows.map(\.id))

        let delayMs = wasVisible ? 0 : settings.showDelayMs
        if delayMs <= 0 {
            presentPanel(size: layout.panelSize, on: screen)
        } else {
            let workItem = DispatchWorkItem { [weak self] in
                guard let self, self.isSessionOpen else { return }
                guard let targetScreen = self.activeScreen ?? WindowCatalog.shared.focusedWindowScreen() else { return }
                let updatedLayout = self.computeLayout(for: self.viewModel.windows.count, on: targetScreen)
                self.viewModel.columnCount = updatedLayout.columns
                self.presentPanel(size: updatedLayout.panelSize, on: targetScreen)
            }
            showDelayWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(delayMs)), execute: workItem)
        }
    }

    static func initialSelection(in windows: [WindowItem], focusedID: CGWindowID?, reverse: Bool) -> Int {
        guard !windows.isEmpty else { return 0 }
        guard let current = windows.firstIndex(where: { $0.id == focusedID }) else {
            return reverse ? windows.count - 1 : 0
        }
        let step = reverse ? -1 : 1
        return (current + step + windows.count) % windows.count
    }

    private func stepSelection(reverse: Bool) {
        let count = viewModel.windows.count
        guard count > 0 else { return }
        if reverse {
            viewModel.selectedIndex = (viewModel.selectedIndex - 1 + count) % count
        } else {
            viewModel.selectedIndex = (viewModel.selectedIndex + 1) % count
        }
    }

    private func moveSelection(_ direction: NavigationDirection) {
        let count = viewModel.windows.count
        guard count > 1 else { return }
        let cols = max(1, viewModel.columnCount)
        let current = viewModel.selectedIndex

        switch direction {
        case .left:
            viewModel.selectedIndex = (current - 1 + count) % count

        case .right:
            viewModel.selectedIndex = (current + 1) % count

        case .up:
            if current - cols >= 0 {
                viewModel.selectedIndex = current - cols
            } else {
                let col = current % cols
                let lastRowStart = ((count - 1) / cols) * cols
                let candidate = lastRowStart + col
                viewModel.selectedIndex = candidate < count ? candidate : max(0, candidate - cols)
            }

        case .down:
            if current + cols < count {
                viewModel.selectedIndex = current + cols
            } else {
                viewModel.selectedIndex = current % cols
            }
        }
    }

    private func commitSelection() {
        showDelayWorkItem?.cancel()
        showDelayWorkItem = nil

        guard isSessionOpen else {
            hidePanel()
            return
        }

        let selectedItem: WindowItem? = viewModel.windows.indices.contains(viewModel.selectedIndex)
            ? viewModel.windows[viewModel.selectedIndex]
            : nil

        isSessionOpen = false
        hidePanel()

        if let selectedItem {
            Task { await WindowActivator.shared.activate(selectedItem) }
        }
    }

    private func selectAndCommit(_ item: WindowItem) {
        HotkeyManager.shared.markSessionEnded()
        showDelayWorkItem?.cancel()
        showDelayWorkItem = nil
        isSessionOpen = false
        hidePanel()
        Task { await WindowActivator.shared.activate(item) }
    }

    private func cancelSession() {
        showDelayWorkItem?.cancel()
        showDelayWorkItem = nil
        isSessionOpen = false
        hidePanel()
    }

    private func revealPanelImmediatelyIfPending() {
        guard isSessionOpen, !isPanelVisible else { return }
        showDelayWorkItem?.cancel()
        showDelayWorkItem = nil
        guard let screen = activeScreen ?? WindowCatalog.shared.focusedWindowScreen() else { return }
        let layout = computeLayout(for: viewModel.windows.count, on: screen)
        viewModel.columnCount = layout.columns
        presentPanel(size: layout.panelSize, on: screen)
    }

    // MARK: - Panel Window Management

    private struct PanelLayout {
        let columns: Int
        let panelSize: CGSize
    }

    private func computeLayout(for itemCount: Int, on screen: NSScreen) -> PanelLayout {
        let count = max(1, itemCount)
        let cardSize = settings.cardSize
        let spacing: CGFloat = 14
        let outerPadding: CGFloat = 18
        let maxWidth = floor(screen.visibleFrame.width * 0.88)
        let maxHeight = floor(screen.visibleFrame.height * 0.80)

        let maxFittingCols = max(
            1,
            Int((maxWidth - outerPadding * 2 + spacing) / (cardSize.cardWidth + spacing))
        )
        let columns = max(1, min(count, min(settings.maxColumns, maxFittingCols)))
        let rows = (count + columns - 1) / columns

        let gridWidth = CGFloat(columns) * cardSize.cardWidth + CGFloat(max(0, columns - 1)) * spacing + 4
        let panelWidth = min(maxWidth, max(gridWidth + outerPadding * 2, 260))

        // Card height = thumbnail + spacing(8) + footer(32) + card padding(16) + border buffer(2)
        let cardHeight = cardSize.thumbnailHeight + 58
        let headerAndGap: CGFloat = 44
        let gridHeight = CGFloat(rows) * cardHeight + CGFloat(max(0, rows - 1)) * spacing + 4
        let idealHeight = gridHeight + headerAndGap + outerPadding * 2
        let panelHeight = min(maxHeight, idealHeight)

        return PanelLayout(
            columns: columns,
            panelSize: CGSize(width: panelWidth, height: panelHeight)
        )
    }

    private func ensurePanelCreated() -> SwitcherPanel {
        if let panel {
            return panel
        }

        let newPanel = SwitcherPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 240),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        newPanel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.hidesOnDeactivate = false
        newPanel.isMovable = false
        newPanel.animationBehavior = .none

        let rootView = SwitcherView(
            viewModel: viewModel,
            thumbnailCache: thumbnailCache,
            settings: settings,
            permissions: permissions
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        newPanel.contentView = hosting

        self.panel = newPanel
        self.hostingView = hosting
        return newPanel
    }

    private func presentPanel(size: CGSize, on screen: NSScreen) {
        let panel = ensurePanelCreated()
        let visible = screen.visibleFrame
        let originX = floor(visible.midX - size.width / 2)
        let originY = floor(visible.midY - size.height / 2)
        let frame = NSRect(x: originX, y: originY, width: size.width, height: size.height)

        panel.setFrame(frame, display: true)

        if !isPanelVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.08
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
            isPanelVisible = true
            thumbnailCache.setSwitcherVisible(true)
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    private func hidePanel() {
        viewModel.hoveredWindowID = nil
        guard isPanelVisible else { return }
        isPanelVisible = false
        thumbnailCache.setSwitcherVisible(false)
        panel?.orderOut(nil)
    }
}
