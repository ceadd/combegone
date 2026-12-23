import AppKit
import CombegoneCore

/// Checks GitHub for new releases, downloads them in the background, and installs on
/// restart (or when the app quits), clearing the quarantine flag so no warning appears.
@MainActor
final class UpdateManager: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case downloading(AppVersion)
        case available(ReleaseInfo)      // found, not downloaded (auto-install off)
        case ready(AppVersion)           // downloaded, installs on restart/quit
        case unavailable(String)         // can't self-update from this location
        case failed(String)
    }

    enum Key {
        static let autoCheck = "autoCheckUpdates"
        static let autoInstall = "autoInstallUpdates"
        static let lastCheck = "lastUpdateCheck"
    }

    @Published private(set) var state: State = .idle
    private var staged: URL?
    private let defaults = UserDefaults.standard

    var currentVersion: AppVersion? {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)
    }
    private var bundleID: String? { Bundle.main.bundleIdentifier }
    private var isRealAppBundle: Bool { Bundle.main.bundleURL.pathExtension == "app" && bundleID != nil }

    init() {
        defaults.register(defaults: [Key.autoCheck: true, Key.autoInstall: true])
    }

    /// "Check for Updates…" in the menu: always answers, even when there's nothing to install.
    func checkFromMenu() async {
        await check(userInitiated: true)
        let alert = NSAlert()
        switch state {
        case .upToDate: alert.messageText = "ComBeGone is up to date."
        case .ready: alert.messageText = "An update is ready."
        case .failed, .unavailable:
            alert.messageText = "ComBeGone couldn't update."
            alert.alertStyle = .warning
        default: return
        }
        alert.informativeText = statusText
        alert.runModal()
    }

    /// Called once at launch: checks at most once a day.
    func checkOnLaunch() {
        guard isRealAppBundle, ScreenshotMode.outputDir == nil, defaults.bool(forKey: Key.autoCheck) else { return }
        let last = defaults.double(forKey: Key.lastCheck)
        let forced = ProcessInfo.processInfo.environment["COMBEGONE_UPDATE_FEED"] != nil
        guard forced || Date().timeIntervalSince1970 - last > 24 * 3600 else { return }
        Task { await check(userInitiated: false) }
    }

    func check(userInitiated: Bool) async {
        guard isRealAppBundle, let current = currentVersion else {
            state = .failed("Updates only work in the installed app."); return
        }
        switch state { case .checking, .downloading, .ready: return; default: break }
        state = .checking
        do {
            let release = try await UpdateChecker.fetchLatest()
            defaults.set(Date().timeIntervalSince1970, forKey: Key.lastCheck)
            guard current < release.version else { state = .upToDate; return }
            if let reason = UpdateInstaller.cannotReplaceReason(Bundle.main.bundleURL) {
                state = .unavailable("ComBeGone \(release.version) is available. \(reason)"); return
            }
            if defaults.bool(forKey: Key.autoInstall) || userInitiated {
                await download(release)
            } else {
                state = .available(release)
            }
        } catch {
            state = userInitiated ? .failed("Couldn't check for updates: \(error.localizedDescription)") : .idle
        }
    }

    func download(_ release: ReleaseInfo) async {
        guard let bundleID else { return }
        state = .downloading(release.version)
        do {
            staged = try await UpdateInstaller.stage(release, bundleID: bundleID)
            state = .ready(release.version)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private var relaunchAfterInstall = false

    /// Quit, install, and reopen. The install itself only starts once the app is really
    /// quitting, so cancelling the quit (e.g. "Keep Working") leaves everything as it was.
    func restartNow() {
        relaunchAfterInstall = true
        NSApp.terminate(nil)
        relaunchAfterInstall = false   // still running: the quit was cancelled
    }

    /// Called from applicationWillTerminate: installs a downloaded update.
    func installOnQuitIfReady() { _ = install(relaunch: relaunchAfterInstall) }

    private func install(relaunch: Bool) -> Bool {
        guard case .ready = state, let staged else { return false }
        do {
            try UpdateInstaller.launchSwap(staged: staged, target: Bundle.main.bundleURL,
                                           waitForPID: ProcessInfo.processInfo.processIdentifier, relaunch: relaunch)
            self.staged = nil
            state = .idle
            return true
        } catch {
            state = .failed("Couldn't install the update: \(error.localizedDescription)")
            return false
        }
    }

    var statusText: String {
        switch state {
        case .idle: return currentVersion.map { "You have version \($0)." } ?? ""
        case .checking: return "Checking for updates…"
        case .upToDate: return "You're up to date (version \(currentVersion?.description ?? "?"))."
        case .downloading(let v): return "Downloading version \(v)…"
        case .available(let r): return "Version \(r.version) is available."
        case .ready(let v): return "Version \(v) is ready. It installs when you restart ComBeGone."
        case .unavailable(let msg), .failed(let msg): return msg
        }
    }
}
