import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var permissions: PermissionsManager
    @ObservedObject var updateChecker: UpdateChecker
    let onOpenPermissions: () -> Void
    let onCheckForUpdates: () -> Void
    let onShowUpdate: (ReleaseUpdate) -> Void

    var body: some View {
        TabView {
            GeneralSettingsTab(
                settings: settings,
                permissions: permissions,
                updateChecker: updateChecker,
                onOpenPermissions: onOpenPermissions,
                onCheckForUpdates: onCheckForUpdates,
                onShowUpdate: onShowUpdate
            )
            .tabItem {
                Label("General", systemImage: "gearshape")
            }

            AppearanceSettingsTab(settings: settings)
                .tabItem {
                    Label("Appearance", systemImage: "macwindow")
                }

            ExcludedAppsSettingsTab(settings: settings)
                .tabItem {
                    Label("Excluded Apps", systemImage: "nosign")
                }
        }
        .padding(16)
        .frame(minWidth: 520, idealWidth: 540, minHeight: 520, idealHeight: 560)
    }
}

private struct GeneralSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var permissions: PermissionsManager
    @ObservedObject var updateChecker: UpdateChecker
    let onOpenPermissions: () -> Void
    let onCheckForUpdates: () -> Void
    let onShowUpdate: (ReleaseUpdate) -> Void

    var body: some View {
        Form {
            Section("Startup & App Icons") {
                Toggle("Launch Window Switch at login", isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { settings.setLaunchAtLogin($0) }
                ))

                if let error = settings.launchAtLoginError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Toggle("Show Window Switch in Menu Bar", isOn: $settings.showInMenuBar)
                Toggle("Show Window Switch in Dock", isOn: $settings.showInDock)
                Text("If both icons are hidden, open Window Switch again from Spotlight or Finder to access Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Panel Show Delay") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Anti-flicker delay")
                        Spacer()
                        Text("\(Int(settings.showDelayMs)) ms")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $settings.showDelayMs, in: 0...300, step: 10)
                    Text("Quick Cmd+Tab taps shorter than this delay switch immediately without flashing the panel. Set to 0 ms to show immediately.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Shortcuts & Permissions") {
                LabeledContent("All windows") {
                    Text("⌘ Tab  /  ⌘ ⇧ Tab")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Same app windows") {
                    Text("⌘ `  /  ⌘ ⇧ `")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Navigate / Cancel") {
                    Text("Arrow Keys · Click · Esc")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Label(
                        permissions.allGranted ? "All permissions granted" : "Permissions incomplete",
                        systemImage: permissions.allGranted ? "checkmark.shield.fill" : "exclamationmark.shield.fill"
                    )
                    .foregroundStyle(permissions.allGranted ? .green : .orange)
                    Spacer()
                    Button("Permissions Guide…", action: onOpenPermissions)
                }
            }

            Section("Updates") {
                Toggle("Automatically check for updates", isOn: $settings.automaticallyCheckForUpdates)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Current version: v\(updateChecker.currentVersion)")
                            .font(.system(size: 13))
                        Text(updateStatusSummary)
                            .font(.caption)
                            .foregroundStyle(updateStatusColor)
                    }
                    Spacer()
                    if let update = updateChecker.availableUpdate {
                        Button("View Update…") {
                            onShowUpdate(update)
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button(updateChecker.isChecking ? "Checking…" : "Check Now", action: onCheckForUpdates)
                            .disabled(updateChecker.isChecking)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            settings.refreshLaunchAtLoginStatus()
            permissions.refresh()
        }
    }

    private var updateStatusSummary: String {
        switch updateChecker.status {
        case .checking:
            return "Checking GitHub Releases…"
        case .updateAvailable(let update):
            return "New version v\(update.version) available"
        case .upToDate(let checkedAt):
            return "Up to date (checked \(Self.relativeTimeString(from: checkedAt)))"
        case .failed(let message):
            return message
        case .idle:
            if let lastCheck = settings.lastUpdateCheckDate {
                return "Last checked \(Self.relativeTimeString(from: lastCheck))"
            }
            return "Checks GitHub Releases daily"
        }
    }

    private var updateStatusColor: Color {
        switch updateChecker.status {
        case .updateAvailable:
            return .accentColor
        case .failed:
            return .orange
        default:
            return .secondary
        }
    }

    private static func relativeTimeString(from date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

private struct AppearanceSettingsTab: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section("Grid Layout") {
                Picker("Thumbnail card size", selection: $settings.cardSize) {
                    ForEach(CardSize.allCases) { size in
                        Text(size.label).tag(size)
                    }
                }
                .pickerStyle(.segmented)

                Stepper(value: $settings.maxColumns, in: 2...8) {
                    HStack {
                        Text("Max columns per row")
                        Spacer()
                        Text("\(settings.maxColumns)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Card Preview") {
                HStack(spacing: 12) {
                    Image(systemName: "square.grid.2x2")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(settings.cardSize.label) cards · up to \(settings.maxColumns) per row")
                            .font(.headline)
                        Text("Card width \(Int(settings.cardSize.cardWidth)) pt · thumbnail height \(Int(settings.cardSize.thumbnailHeight)) pt. Displayed centered on the focused window's screen.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .formStyle(.grouped)
    }
}

@MainActor
private final class ExcludedAppsFormState: ObservableObject {
    @Published var manualBundleID: String = ""
    @Published var selectedRunningBundleID: String = ""
}

private struct ExcludedAppsSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @StateObject private var formState = ExcludedAppsFormState()

    private var runningApps: [(bundleID: String, name: String)] {
        let ownBundle = Bundle.main.bundleIdentifier
        let excluded = settings.excludedBundleIDSet
        var seen: Set<String> = []
        var list: [(bundleID: String, name: String)] = []

        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let bid = app.bundleIdentifier,
                  bid != ownBundle,
                  !excluded.contains(bid),
                  !seen.contains(bid) else {
                continue
            }
            seen.insert(bid)
            list.append((bundleID: bid, name: app.localizedName ?? bid))
        }
        return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Windows from excluded apps will be omitted from Window Switch.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Picker("Running app", selection: $formState.selectedRunningBundleID) {
                    Text("Select a running app…").tag("")
                    ForEach(runningApps, id: \.bundleID) { app in
                        Text("\(app.name) (\(app.bundleID))").tag(app.bundleID)
                    }
                }
                .labelsHidden()

                Button("Exclude") {
                    guard !formState.selectedRunningBundleID.isEmpty else { return }
                    settings.addExcludedBundleID(formState.selectedRunningBundleID)
                    formState.selectedRunningBundleID = ""
                }
                .disabled(formState.selectedRunningBundleID.isEmpty)
            }

            HStack(spacing: 8) {
                TextField("Or enter Bundle ID (e.g. com.apple.finder)", text: $formState.manualBundleID)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        addManual()
                    }
                Button("Add") {
                    addManual()
                }
                .disabled(formState.manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if settings.excludedBundleIDs.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Image(systemName: "checkmark.circle")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("No apps excluded")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.03))
                )
            } else {
                List {
                    ForEach(settings.excludedBundleIDs, id: \.self) { bundleID in
                        HStack(spacing: 10) {
                            appIconView(for: bundleID)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(appDisplayName(for: bundleID))
                                    .font(.system(size: 13, weight: .medium))
                                Text(bundleID)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                settings.removeExcludedBundleID(bundleID)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listStyle(.inset)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.top, 4)
    }

    private func addManual() {
        settings.addExcludedBundleID(formState.manualBundleID)
        formState.manualBundleID = ""
    }

    @ViewBuilder
    private func appIconView(for bundleID: String) -> some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 22, height: 22)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: 18))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
        }
    }

    private func appDisplayName(for bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url.deletingPathExtension().lastPathComponent
        }
        return bundleID
    }
}
