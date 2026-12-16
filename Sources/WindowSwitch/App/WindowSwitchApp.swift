import AppKit
import Combine
import SwiftUI

@main
@MainActor
struct WindowSwitchMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(AppSettings.shared.showInDock ? .regular : .accessory)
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
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var updateWindow: NSWindow?
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        observeSettings()
        setupCoreServices()

        if !permissions.allGranted {
            showOnboardingWindow()
        } else if !settings.showInMenuBar,
                  notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool == true,
                  NSAppleEventManager.shared().currentAppleEvent?
                    .paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue != keyAELaunchedAsLogInItem {
            showSettingsWindow()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !permissions.allGranted {
            showOnboardingWindow()
            return false
        }

        showSettingsWindow()
        return false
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
            self?.updateStatusIcon()
        }

        observeCaptureSuspension()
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

    private func observeCaptureSuspension() {
        // Sleep, screen power and lock can overlap. Resume only after all have cleared.
        let workspace = NSWorkspace.shared.notificationCenter
        let pairs: [(NotificationCenter, Notification.Name, Notification.Name)] = [
            (workspace, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
            (workspace, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification),
            (DistributedNotificationCenter.default(), .init("com.apple.screenIsLocked"), .init("com.apple.screenIsUnlocked"))
        ]
        for (center, pause, resume) in pairs {
            center.publisher(for: pause).map { _ in true }
                .merge(with: center.publisher(for: resume).map { _ in false })
                .receive(on: DispatchQueue.main)
                .sink { [weak self] paused in
                    self?.thumbnailCache.setPaused(paused, reason: pause)
                }
                .store(in: &cancellables)
        }
    }

    private func observeSettings() {
        settings.$showInMenuBar
            .removeDuplicates()
            .sink { [weak self] visible in
                guard let self else { return }
                if visible {
                    setupStatusBarItem()
                } else if let item = statusItem {
                    NSStatusBar.system.removeStatusItem(item)
                    statusItem = nil
                }
            }
            .store(in: &cancellables)

        settings.$showInDock
            .removeDuplicates()
            .sink { [weak self] visible in
                self?.applyDockVisibility(visible)
            }
            .store(in: &cancellables)
    }

    private func applyDockVisibility(_ showInDock: Bool) {
        let targetPolicy: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
        guard NSApp.activationPolicy() != targetPolicy else { return }

        // AppKit can hide the app during the transition to accessory mode.
        // Remember visibility before changing policy and keep Settings on screen.
        guard let window = settingsWindow, window.isVisible, !window.isMiniaturized else {
            NSApp.setActivationPolicy(targetPolicy)
            return
        }

        window.canHide = false
        NSApp.setActivationPolicy(targetPolicy)
        // Removing the Dock icon can steal focus after the next run loop.
        DispatchQueue.main.asyncAfter(deadline: .now() + (showInDock ? 0 : 0.2)) {
            window.canHide = true
            guard window.isVisible, !window.isMiniaturized,
                  NSApp.activationPolicy() == targetPolicy else { return }
            NSApp.unhide(nil)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(openSettingsAction),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)

        let checkUpdatesItem = NSMenuItem(
            title: "Check for Updates…",
            action: #selector(checkForUpdatesAction),
            keyEquivalent: ""
        )
        checkUpdatesItem.target = self
        appMenu.addItem(checkUpdatesItem)

        appMenu.addItem(.separator())
        appMenu.addItem(
            NSMenuItem(
                title: "Hide Window Switch",
                action: #selector(NSApplication.hide(_:)),
                keyEquivalent: "h"
            )
        )
        let hideOthersItem = NSMenuItem(
            title: "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthersItem)
        appMenu.addItem(
            NSMenuItem(
                title: "Show All",
                action: #selector(NSApplication.unhideAllApplications(_:)),
                keyEquivalent: ""
            )
        )
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(
            title: "Quit Window Switch",
            action: #selector(quitAction),
            keyEquivalent: "q"
        )
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit menu (enables Cmd+C/V/X/A in Settings text fields)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window menu (enables Cmd+W / Cmd+M)
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    // MARK: - Menu Bar

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        self.statusItem = item
        updateStatusIcon()
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        if !permissions.allGranted {
            let image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "Window Switch — Permissions Required")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Window Switch — Permissions Required"
        } else if let update = updateChecker.availableUpdate, updateChecker.hasUnignoredUpdate {
            button.image = MenuBarIcon.makeStatusIcon(hasUpdateBadge: true)
            button.toolTip = "Window Switch — Update v\(update.version) Available"
        } else {
            button.image = MenuBarIcon.makeStatusIcon(hasUpdateBadge: false)
            button.toolTip = "Window Switch — Active"
        }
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
            if existing.isMiniaturized { existing.deminiaturize(nil) }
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
