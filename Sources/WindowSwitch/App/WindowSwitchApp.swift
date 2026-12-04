import AppKit
import SwiftUI

@main
@MainActor
struct WindowSwitchMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = AppSettings.shared
    private let permissions = PermissionsManager.shared
    private let thumbnailCache = ThumbnailCache.shared
    private lazy var panelController = SwitcherPanelController(
        settings: settings,
        thumbnailCache: thumbnailCache,
        permissions: permissions
    )

    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusBarItem()
        setupCoreServices()

        if !permissions.allGranted {
            showOnboardingWindow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotkeyManager.shared.stop()
        Task { await WindowTracker.shared.stop() }
        thumbnailCache.stopBackgroundCaching()
        permissions.stopMonitoring()
    }

    // MARK: - Core Wiring

    private func setupCoreServices() {
        Task {
            await WindowTracker.shared.start()
            if permissions.hasAccessibility { _ = HotkeyManager.shared.start() }
        }

        HotkeyManager.shared.setActionHandler { [weak self] action in
            self?.panelController.handle(action)
        }

        permissions.onAccessibilityGranted = { [weak self] in
            _ = HotkeyManager.shared.start()
            Task { await WindowTracker.shared.refreshObserversIfNeeded() }
            self?.updateStatusIcon()
        }

        permissions.onScreenRecordingGranted = { [weak self] in
            self?.thumbnailCache.startBackgroundCaching()
            self?.thumbnailCache.refreshAllNow()
            self?.updateStatusIcon()
        }

        permissions.startMonitoring()

        if permissions.hasScreenRecording {
            thumbnailCache.startBackgroundCaching()
        }

        updateStatusIcon()
    }

    // MARK: - Menu Bar

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        self.statusItem = item
        self.statusMenu = menu
        updateStatusIcon()
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let symbolName = permissions.allGranted
            ? "macwindow.on.rectangle"
            : "exclamationmark.triangle"
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Window Switch")
        image?.isTemplate = true
        button.image = image
        button.toolTip = permissions.allGranted
            ? "Window Switch — Active"
            : "Window Switch — Permissions Required"
    }

    func menuWillOpen(_ menu: NSMenu) {
        permissions.refresh()
        updateStatusIcon()
        menu.removeAllItems()

        let statusTitle = permissions.allGranted
            ? "Window Switch — Active"
            : "Window Switch — Permissions Needed"
        let statusHeader = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusHeader.isEnabled = false
        menu.addItem(statusHeader)

        if !permissions.allGranted {
            let permItem = NSMenuItem(
                title: "Open Permissions Guide…",
                action: #selector(openOnboardingAction),
                keyEquivalent: ""
            )
            permItem.target = self
            menu.addItem(permItem)
        }

        menu.addItem(.separator())

        let refreshItem = NSMenuItem(
            title: "Refresh Thumbnail Cache",
            action: #selector(refreshCacheAction),
            keyEquivalent: "r"
        )
        refreshItem.target = self
        menu.addItem(refreshItem)

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(openSettingsAction),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        let permsStatusItem = NSMenuItem(
            title: "Permissions Status…",
            action: #selector(openOnboardingAction),
            keyEquivalent: ""
        )
        permsStatusItem.target = self
        menu.addItem(permsStatusItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit Window Switch",
            action: #selector(quitAction),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Menu Actions & Windows

    @objc private func refreshCacheAction() {
        Task { await WindowTracker.shared.refreshObserversIfNeeded() }
        thumbnailCache.refreshAllNow()
    }

    @objc private func openSettingsAction() {
        showSettingsWindow()
    }

    @objc private func openOnboardingAction() {
        showOnboardingWindow()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    private func showSettingsWindow() {
        if let existing = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = SettingsView(
            settings: settings,
            permissions: permissions,
            onOpenPermissions: { [weak self] in
                self?.showOnboardingWindow()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = [.minSize, .intrinsicContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.title = "Window Switch Settings"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(hosting.view.fittingSize)
        window.center()

        self.settingsWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func showOnboardingWindow() {
        if let existing = onboardingWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = OnboardingView(
            permissions: permissions,
            onClose: { [weak self] in
                self?.onboardingWindow?.close()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.title = "Window Switch Permissions"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.setContentSize(hosting.view.fittingSize)
        window.center()

        self.onboardingWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
