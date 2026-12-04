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
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = AppSettings.shared
    private let permissions = PermissionsManager.shared
    private let thumbnailCache = ThumbnailCache.shared
    private let updateChecker = UpdateChecker.shared
    private lazy var panelController = SwitcherPanelController(
        settings: settings,
        thumbnailCache: thumbnailCache,
        permissions: permissions
    )

    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var updateWindow: NSWindow?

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
        updateChecker.stopAutomaticChecks()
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

        updateChecker.onBackgroundUpdateAvailable = { [weak self] update in
            guard let self else { return }
            self.updateStatusIcon()
            if self.onboardingWindow?.isVisible != true {
                self.showUpdateWindow(for: update)
            }
        }
        updateChecker.startAutomaticChecks()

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
        let symbolName: String
        let tooltip: String
        if !permissions.allGranted {
            symbolName = "exclamationmark.triangle"
            tooltip = "Window Switch — Permissions Required"
        } else if let update = updateChecker.availableUpdate, updateChecker.hasUnignoredUpdate {
            symbolName = "macwindow.on.rectangle"
            tooltip = "Window Switch — Update v\(update.version) Available"
        } else {
            symbolName = "macwindow.on.rectangle"
            tooltip = "Window Switch — Active"
        }
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Window Switch")
        image?.isTemplate = true
        button.image = image
        button.toolTip = tooltip
    }

    func menuWillOpen(_ menu: NSMenu) {
        permissions.refresh()
        updateStatusIcon()
        menu.removeAllItems()

        let statusTitle: String
        if !permissions.allGranted {
            statusTitle = "Window Switch v\(updateChecker.currentVersion) — Permissions Needed"
        } else if let update = updateChecker.availableUpdate, updateChecker.hasUnignoredUpdate {
            statusTitle = "Window Switch v\(updateChecker.currentVersion) — Update v\(update.version) Available"
        } else {
            statusTitle = "Window Switch v\(updateChecker.currentVersion) — Active"
        }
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

        if let update = updateChecker.availableUpdate, updateChecker.hasUnignoredUpdate {
            let updateNowItem = NSMenuItem(
                title: "Update Available (v\(update.version))…",
                action: #selector(openAvailableUpdateAction),
                keyEquivalent: ""
            )
            updateNowItem.target = self
            menu.addItem(updateNowItem)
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

        let checkUpdatesItem = NSMenuItem(
            title: updateChecker.isChecking ? "Checking for Updates…" : "Check for Updates…",
            action: #selector(checkForUpdatesAction),
            keyEquivalent: ""
        )
        checkUpdatesItem.target = self
        checkUpdatesItem.isEnabled = !updateChecker.isChecking
        menu.addItem(checkUpdatesItem)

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

    @objc private func openAvailableUpdateAction() {
        if let update = updateChecker.availableUpdate {
            showUpdateWindow(for: update)
        } else {
            performManualUpdateCheck()
        }
    }

    @objc private func checkForUpdatesAction() {
        performManualUpdateCheck()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    private func performManualUpdateCheck() {
        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.updateChecker.checkForUpdatesManually()
            self.updateStatusIcon()

            switch outcome {
            case .updateAvailable(let update):
                self.showUpdateWindow(for: update)

            case .upToDate(let currentVersion):
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.alertStyle = .informational
                alert.messageText = "You’re up to date!"
                alert.informativeText = "Window Switch v\(currentVersion) is currently the latest version available."
                alert.addButton(withTitle: "OK")
                alert.runModal()

            case .failed(let message):
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Unable to Check for Updates"
                alert.informativeText = message
                alert.addButton(withTitle: "OK")
                alert.addButton(withTitle: "Open Releases Page")
                if alert.runModal() == .alertSecondButtonReturn {
                    NSWorkspace.shared.open(UpdateChecker.releasesPageURL)
                }
            }
        }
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
            updateChecker: updateChecker,
            onOpenPermissions: { [weak self] in
                self?.showOnboardingWindow()
            },
            onCheckForUpdates: { [weak self] in
                self?.performManualUpdateCheck()
            },
            onShowUpdate: { [weak self] update in
                self?.showUpdateWindow(for: update)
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

    private func showUpdateWindow(for update: ReleaseUpdate) {
        updateWindow?.close()

        let rootView = UpdateAvailableView(
            currentVersion: updateChecker.currentVersion,
            update: update,
            onDownload: { [weak self] in
                self?.updateChecker.openDownload(for: update)
                self?.updateWindow?.close()
            },
            onOpenReleasePage: { [weak self] in
                self?.updateChecker.openReleasePage(for: update)
            },
            onSkipVersion: { [weak self] in
                self?.updateChecker.skipVersion(update.version)
                self?.updateStatusIcon()
                self?.updateWindow?.close()
            },
            onLater: { [weak self] in
                self?.updateWindow?.close()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.title = "Software Update"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.setContentSize(hosting.view.fittingSize)
        window.center()

        self.updateWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
