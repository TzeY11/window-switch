import Foundation
import ServiceManagement
import SwiftUI

enum CardSize: String, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var label: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }

    var cardWidth: CGFloat {
        switch self {
        case .small: return 196
        case .medium: return 244
        case .large: return 300
        }
    }

    var thumbnailHeight: CGFloat {
        switch self {
        case .small: return 118
        case .medium: return 148
        case .large: return 184
        }
    }

    var iconSize: CGFloat {
        switch self {
        case .small: return 18
        case .medium: return 20
        case .large: return 22
        }
    }

    var titleFontSize: CGFloat {
        switch self {
        case .small: return 11.5
        case .medium: return 12.5
        case .large: return 13.5
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private enum Keys {
        static let showDelayMs = "ws.showDelayMs"
        static let cardSize = "ws.cardSize"
        static let maxColumns = "ws.maxColumns"
        static let excludedBundleIDs = "ws.excludedBundleIDs"
        static let automaticallyCheckForUpdates = "ws.automaticallyCheckForUpdates"
        static let skippedUpdateVersion = "ws.skippedUpdateVersion"
        static let lastUpdateCheckDate = "ws.lastUpdateCheckDate"
        static let showInMenuBar = "ws.showInMenuBar"
        static let showInDock = "ws.showInDock"
    }

    private let defaults: UserDefaults

    @Published var showDelayMs: Double {
        didSet {
            let clamped = min(max(showDelayMs, 0), 300)
            if clamped != showDelayMs {
                showDelayMs = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.showDelayMs)
        }
    }

    @Published var cardSize: CardSize {
        didSet {
            defaults.set(cardSize.rawValue, forKey: Keys.cardSize)
        }
    }

    @Published var maxColumns: Int {
        didSet {
            let clamped = min(max(maxColumns, 2), 8)
            if clamped != maxColumns {
                maxColumns = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.maxColumns)
        }
    }

    @Published var excludedBundleIDs: [String] {
        didSet {
            defaults.set(excludedBundleIDs, forKey: Keys.excludedBundleIDs)
        }
    }

    @Published var automaticallyCheckForUpdates: Bool {
        didSet {
            defaults.set(automaticallyCheckForUpdates, forKey: Keys.automaticallyCheckForUpdates)
        }
    }

    @Published var showInMenuBar: Bool {
        didSet { defaults.set(showInMenuBar, forKey: Keys.showInMenuBar) }
    }

    @Published var showInDock: Bool {
        didSet {
            defaults.set(showInDock, forKey: Keys.showInDock)
        }
    }

    @Published var skippedUpdateVersion: String? {
        didSet {
            if let skippedUpdateVersion, !skippedUpdateVersion.isEmpty {
                defaults.set(skippedUpdateVersion, forKey: Keys.skippedUpdateVersion)
            } else {
                defaults.removeObject(forKey: Keys.skippedUpdateVersion)
            }
        }
    }

    @Published var lastUpdateCheckDate: Date? {
        didSet {
            if let lastUpdateCheckDate {
                defaults.set(lastUpdateCheckDate, forKey: Keys.lastUpdateCheckDate)
            } else {
                defaults.removeObject(forKey: Keys.lastUpdateCheckDate)
            }
        }
    }

    @Published var launchAtLogin: Bool = false
    @Published var launchAtLoginError: String?

    var excludedBundleIDSet: Set<String> {
        Set(excludedBundleIDs)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        if defaults.object(forKey: Keys.showDelayMs) != nil {
            self.showDelayMs = min(max(defaults.double(forKey: Keys.showDelayMs), 0), 300)
        } else {
            self.showDelayMs = 90
        }

        if let rawSize = defaults.string(forKey: Keys.cardSize),
           let parsed = CardSize(rawValue: rawSize) {
            self.cardSize = parsed
        } else {
            self.cardSize = .medium
        }

        if defaults.object(forKey: Keys.maxColumns) != nil {
            self.maxColumns = min(max(defaults.integer(forKey: Keys.maxColumns), 2), 8)
        } else {
            self.maxColumns = 5
        }

        self.excludedBundleIDs = defaults.stringArray(forKey: Keys.excludedBundleIDs) ?? []
        if defaults.object(forKey: Keys.automaticallyCheckForUpdates) != nil {
            self.automaticallyCheckForUpdates = defaults.bool(forKey: Keys.automaticallyCheckForUpdates)
        } else {
            self.automaticallyCheckForUpdates = true
        }
        self.showInMenuBar = defaults.object(forKey: Keys.showInMenuBar) as? Bool ?? true
        self.showInDock = defaults.bool(forKey: Keys.showInDock)
        self.skippedUpdateVersion = defaults.string(forKey: Keys.skippedUpdateVersion)
        self.lastUpdateCheckDate = defaults.object(forKey: Keys.lastUpdateCheckDate) as? Date
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            launchAtLoginError = error.localizedDescription
        }
    }

    func refreshLaunchAtLoginStatus() {
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    func addExcludedBundleID(_ bundleID: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !excludedBundleIDs.contains(trimmed) else { return }
        excludedBundleIDs.append(trimmed)
        excludedBundleIDs.sort()
    }

    func removeExcludedBundleID(_ bundleID: String) {
        excludedBundleIDs.removeAll { $0 == bundleID }
    }
}
