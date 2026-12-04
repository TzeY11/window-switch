import AppKit
import Foundation

struct SemanticVersion: Comparable, Equatable, Sendable {
    let core: [Int]
    let prerelease: [String]

    init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        // Strip optional build metadata (+...)
        if let plusIdx = trimmed.firstIndex(of: "+") {
            trimmed = String(trimmed[..<plusIdx])
        }
        guard !trimmed.isEmpty else { return nil }

        let parts = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let corePart = String(parts[0])
        let coreTokens = corePart.split(separator: ".")
        guard !coreTokens.isEmpty else { return nil }

        var parsedCore: [Int] = []
        parsedCore.reserveCapacity(coreTokens.count)
        for token in coreTokens {
            guard let num = Int(token), num >= 0 else { return nil }
            parsedCore.append(num)
        }
        self.core = parsedCore

        if parts.count > 1 && !parts[1].isEmpty {
            self.prerelease = parts[1].split(separator: ".").map(String.init)
        } else {
            self.prerelease = []
        }
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let count = max(lhs.core.count, rhs.core.count)
        for idx in 0..<count {
            let l = idx < lhs.core.count ? lhs.core[idx] : 0
            let r = idx < rhs.core.count ? rhs.core[idx] : 0
            if l != r {
                return l < r
            }
        }

        // Stable release (no prerelease) is newer than a prerelease of the same core version
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty {
            return false
        }
        if lhs.prerelease.isEmpty {
            return false
        }
        if rhs.prerelease.isEmpty {
            return true
        }

        let preCount = max(lhs.prerelease.count, rhs.prerelease.count)
        for idx in 0..<preCount {
            if idx >= lhs.prerelease.count { return true }
            if idx >= rhs.prerelease.count { return false }
            let l = lhs.prerelease[idx]
            let r = rhs.prerelease[idx]
            if l == r { continue }
            if let li = Int(l), let ri = Int(r) {
                return li < ri
            }
            return l.localizedStandardCompare(r) == .orderedAscending
        }
        return false
    }
}

struct ReleaseUpdate: Equatable, Sendable {
    let version: String
    let tagName: String
    let title: String
    let releaseNotes: String
    let releasePageURL: URL
    let dmgDownloadURL: URL?
    let publishedAt: Date?

    var primaryDownloadURL: URL {
        dmgDownloadURL ?? releasePageURL
    }
}

enum UpdateCheckStatus: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case updateAvailable(ReleaseUpdate)
    case failed(String)
}

enum ManualCheckOutcome: Sendable {
    case updateAvailable(ReleaseUpdate)
    case upToDate(currentVersion: String)
    case failed(String)
}

@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    nonisolated static let latestReleaseEndpoint = URL(
        string: "https://api.github.com/repos/TzeY11/window-switch/releases/latest"
    )!
    nonisolated static let releasesPageURL = URL(
        string: "https://github.com/TzeY11/window-switch/releases"
    )!

    private let checkInterval: TimeInterval = 24 * 60 * 60
    private let settings: AppSettings

    @Published private(set) var status: UpdateCheckStatus = .idle
    @Published private(set) var availableUpdate: ReleaseUpdate?

    var onBackgroundUpdateAvailable: ((ReleaseUpdate) -> Void)?

    private var backgroundLoopTask: Task<Void, Never>?
    private var activeCheckTask: Task<ManualCheckOutcome, Never>?
    private var promptedVersionsThisSession: Set<String> = []

    var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty ?? "0.1.0"
    }

    var isChecking: Bool {
        if case .checking = status { return true }
        return false
    }

    var hasUnignoredUpdate: Bool {
        guard let availableUpdate else { return false }
        return settings.skippedUpdateVersion != availableUpdate.version
    }

    private init(settings: AppSettings = .shared) {
        self.settings = settings
    }

    func startAutomaticChecks() {
        guard backgroundLoopTask == nil else { return }

        backgroundLoopTask = Task { [weak self] in
            // Wait a few seconds after launch so startup stays fast and unobtrusive
            try? await Task.sleep(for: .seconds(5))

            while !Task.isCancelled {
                guard let self else { break }
                if self.shouldPerformAutomaticCheck() {
                    let outcome = await self.performCheck(userInitiated: false)
                    if case .updateAvailable(let update) = outcome,
                       self.settings.skippedUpdateVersion != update.version,
                       !self.promptedVersionsThisSession.contains(update.version) {
                        self.promptedVersionsThisSession.insert(update.version)
                        self.onBackgroundUpdateAvailable?(update)
                    }
                }
                // Re-evaluate every 6 hours whether 24 hours have elapsed
                try? await Task.sleep(for: .seconds(6 * 60 * 60))
            }
        }
    }

    func stopAutomaticChecks() {
        backgroundLoopTask?.cancel()
        backgroundLoopTask = nil
        activeCheckTask?.cancel()
        activeCheckTask = nil
    }

    func checkForUpdatesManually() async -> ManualCheckOutcome {
        await performCheck(userInitiated: true)
    }

    func skipVersion(_ version: String) {
        settings.skippedUpdateVersion = version
    }

    func openDownload(for update: ReleaseUpdate) {
        NSWorkspace.shared.open(update.primaryDownloadURL)
    }

    func openReleasePage(for update: ReleaseUpdate) {
        NSWorkspace.shared.open(update.releasePageURL)
    }

    // MARK: - Internal

    private func shouldPerformAutomaticCheck() -> Bool {
        guard settings.automaticallyCheckForUpdates else { return false }
        guard let lastCheck = settings.lastUpdateCheckDate else { return true }
        return Date().timeIntervalSince(lastCheck) >= checkInterval
    }

    private func performCheck(userInitiated: Bool) async -> ManualCheckOutcome {
        if let existingTask = activeCheckTask {
            return await existingTask.value
        }

        status = .checking
        let current = currentVersion

        let task = Task<ManualCheckOutcome, Never> {
            await Self.fetchLatestRelease(currentVersion: current)
        }
        activeCheckTask = task
        let outcome = await task.value
        activeCheckTask = nil

        switch outcome {
        case .updateAvailable(let update):
            settings.lastUpdateCheckDate = Date()
            availableUpdate = update
            status = .updateAvailable(update)

        case .upToDate:
            settings.lastUpdateCheckDate = Date()
            availableUpdate = nil
            status = .upToDate(checkedAt: Date())

        case .failed(let message):
            if userInitiated {
                status = .failed(message)
            } else if let existing = availableUpdate {
                status = .updateAvailable(existing)
            } else {
                status = .idle
            }
        }

        return outcome
    }

    private struct GitHubReleaseResponse: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }

        let tag_name: String
        let name: String?
        let body: String?
        let html_url: String
        let draft: Bool?
        let prerelease: Bool?
        let published_at: String?
        let assets: [Asset]?
    }

    private nonisolated static func fetchLatestRelease(currentVersion: String) async -> ManualCheckOutcome {
        var request = URLRequest(url: latestReleaseEndpoint)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 12
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("WindowSwitch/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            return .failed("Unable to reach GitHub: \(error.localizedDescription)")
        }

        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 {
                return .upToDate(currentVersion: currentVersion)
            }
            if http.statusCode == 403 || http.statusCode == 429 {
                return .failed("GitHub API rate limit reached. Please try again later.")
            }
            guard (200...299).contains(http.statusCode) else {
                return .failed("GitHub returned HTTP \(http.statusCode).")
            }
        }

        let decoded: GitHubReleaseResponse
        do {
            decoded = try JSONDecoder().decode(GitHubReleaseResponse.self, from: data)
        } catch {
            return .failed("Could not parse release information from GitHub.")
        }

        if decoded.draft == true || decoded.prerelease == true {
            return .upToDate(currentVersion: currentVersion)
        }

        guard let remoteSemver = SemanticVersion(decoded.tag_name),
              let localSemver = SemanticVersion(currentVersion) else {
            return .failed("Unrecognized version format (\(decoded.tag_name)).")
        }

        guard remoteSemver > localSemver else {
            return .upToDate(currentVersion: currentVersion)
        }

        let normalizedVersion = decoded.tag_name.hasPrefix("v") || decoded.tag_name.hasPrefix("V")
            ? String(decoded.tag_name.dropFirst())
            : decoded.tag_name

        let pageURL = URL(string: decoded.html_url) ?? releasesPageURL
        let dmgURL = pickBestDMGAssetURL(from: decoded.assets ?? [])

        let isoFormatter = ISO8601DateFormatter()
        let publishedDate = decoded.published_at.flatMap { isoFormatter.date(from: $0) }

        let notes = (decoded.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (decoded.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let release = ReleaseUpdate(
            version: normalizedVersion,
            tagName: decoded.tag_name,
            title: title.isEmpty ? "Window Switch \(decoded.tag_name)" : title,
            releaseNotes: notes.isEmpty ? "No release notes provided." : notes,
            releasePageURL: pageURL,
            dmgDownloadURL: dmgURL,
            publishedAt: publishedDate
        )

        return .updateAvailable(release)
    }

    private nonisolated static func pickBestDMGAssetURL(from assets: [GitHubReleaseResponse.Asset]) -> URL? {
        let dmgAssets = assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        if let universal = dmgAssets.first(where: { $0.name.lowercased().contains("universal") }),
           let url = URL(string: universal.browser_download_url) {
            return url
        }
        if let first = dmgAssets.first, let url = URL(string: first.browser_download_url) {
            return url
        }
        return nil
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
