import Foundation

/// "1.0.3" / "v1.0.3", compared numerically part by part.
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]

    public init?(_ string: String) {
        var s = string.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        let parts = s.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        self.parts = parts.compactMap { $0 }
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    private func padded(_ n: Int) -> [Int] { parts + Array(repeating: 0, count: max(0, n - parts.count)) }

    public static func == (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.parts.count, b.parts.count); return a.padded(n) == b.padded(n)
    }
    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.parts.count, b.parts.count); return a.padded(n).lexicographicallyPrecedes(b.padded(n))
    }
}

public struct ReleaseInfo: Sendable, Equatable {
    public var version: AppVersion
    public var zipURL: URL
    public var pageURL: URL
    public var notes: String
}

public struct UpdateError: Error, LocalizedError {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum UpdateChecker {
    public static let assetName = "ComBeGone.zip"
    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/ceadd/combegone/releases/latest")!

    /// COMBEGONE_UPDATE_FEED lets tests point at a local JSON file instead of GitHub.
    public static var feedURL: URL {
        ProcessInfo.processInfo.environment["COMBEGONE_UPDATE_FEED"].flatMap(URL.init(string:)) ?? latestReleaseURL
    }

    public static func fetchLatest(from url: URL = feedURL) async throws -> ReleaseInfo {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ComBeGone-Updater", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw UpdateError("GitHub answered with status \(http.statusCode).")
        }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> ReleaseInfo {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        struct Release: Decodable {
            let tag_name: String; let html_url: URL; let body: String?
            let draft: Bool?; let prerelease: Bool?; let assets: [Asset]
        }
        let r = try JSONDecoder().decode(Release.self, from: data)
        guard r.draft != true, r.prerelease != true, let version = AppVersion(r.tag_name) else {
            throw UpdateError("The latest release isn't a normal version (\(r.tag_name)).")
        }
        guard let zip = r.assets.first(where: { $0.name == assetName }) else {
            throw UpdateError("The latest release has no \(assetName) to download.")
        }
        return ReleaseInfo(version: version, zipURL: zip.browser_download_url, pageURL: r.html_url, notes: r.body ?? "")
    }
}

public enum UpdateInstaller {
    /// nil when the app at `target` can be replaced in place, otherwise a reason to show the user.
    public static func cannotReplaceReason(_ target: URL) -> String? {
        let path = target.path
        if path.contains("/AppTranslocation/") {
            return "Move ComBeGone to your Applications folder to turn on automatic updates."
        }
        if path.hasPrefix("/Volumes/") {
            return "ComBeGone is running from a disk image. Copy it to Applications to turn on automatic updates."
        }
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: target.deletingLastPathComponent().path),
              fm.isWritableFile(atPath: target.path) else {
            return "ComBeGone can't write to \(target.deletingLastPathComponent().path), so it can't update itself there."
        }
        return nil
    }

    /// Downloads and unpacks the release, checks it really is ComBeGone at the expected
    /// version, and clears the quarantine flag. Returns the staged .app, ready to swap in.
    public static func stage(_ release: ReleaseInfo, bundleID: String,
                             progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("combegone-update-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)

        progress(0.05)
        let (downloaded, response) = try await URLSession.shared.download(from: release.zipURL)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw UpdateError("Download failed (status \(http.statusCode)).")
        }
        let zip = work.appendingPathComponent(UpdateChecker.assetName)
        try fm.moveItem(at: downloaded, to: zip)
        progress(0.7)

        let unzipDir = work.appendingPathComponent("unzipped")
        try fm.createDirectory(at: unzipDir, withIntermediateDirectories: true)
        guard try run("/usr/bin/ditto", ["-x", "-k", zip.path, unzipDir.path]) == 0 else {
            throw UpdateError("The downloaded update couldn't be unzipped.")
        }
        guard let found = try fm.contentsOfDirectory(at: unzipDir, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }) else {
            throw UpdateError("The download didn't contain the app.")
        }

        // Keep just the app: move it to the top of the work folder and drop the zip.
        let app = work.appendingPathComponent(found.lastPathComponent)
        try fm.moveItem(at: found, to: app)
        try? fm.removeItem(at: zip)
        try? fm.removeItem(at: unzipDir)

        guard let info = Bundle(url: app)?.infoDictionary,
              info["CFBundleIdentifier"] as? String == bundleID,
              let v = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init),
              v == release.version else {
            throw UpdateError("The download doesn't look like ComBeGone \(release.version), so it wasn't installed.")
        }
        // Same as running `xattr -cr` on it: removes the "downloaded from the internet" warning.
        _ = try run("/usr/bin/xattr", ["-cr", app.path])
        guard try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) == 0 else {
            throw UpdateError("The downloaded app is damaged (signature check failed).")
        }
        progress(1)
        return app
    }

    /// Starts a small background script that waits for this app to quit, swaps the staged
    /// app into place, runs `xattr -cr` on it, and (optionally) opens it again.
    @discardableResult
    public static func launchSwap(staged: URL, target: URL, waitForPID: Int32, relaunch: Bool) throws -> Process {
        let script = """
        pid="$1"; staged="$2"; target="$3"; relaunch="$4"
        if [ "$pid" -gt 0 ]; then
          n=0; while kill -0 "$pid" 2>/dev/null && [ $n -lt 300 ]; do sleep 0.2; n=$((n+1)); done
        fi
        backup="$target.old-$$"
        if mv "$target" "$backup" 2>/dev/null; then
          if mv "$staged" "$target"; then rm -rf "$backup"; else mv "$backup" "$target"; exit 1; fi
        else
          exit 1
        fi
        /usr/bin/xattr -cr "$target"
        workdir=$(dirname "$staged")
        case "$(basename "$workdir")" in combegone-update-*) rm -rf "$workdir" ;; esac
        [ "$relaunch" = 1 ] && /usr/bin/open "$target"
        exit 0
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "combegone-update", String(waitForPID), staged.path, target.path, relaunch ? "1" : "0"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }

    @discardableResult
    static func run(_ exe: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }
}
