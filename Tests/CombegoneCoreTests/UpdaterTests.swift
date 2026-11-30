import XCTest
@testable import CombegoneCore

final class UpdaterTests: XCTestCase {
    func testVersionParsingAndOrdering() {
        XCTAssertEqual(AppVersion("v1.0.3")?.description, "1.0.3")
        XCTAssertEqual(AppVersion("1.2"), AppVersion("1.2.0"))
        XCTAssertLessThan(AppVersion("1.0.2")!, AppVersion("v1.0.10")!)
        XCTAssertLessThan(AppVersion("1.9.9")!, AppVersion("2.0")!)
        XCTAssertNil(AppVersion("latest"))
        XCTAssertNil(AppVersion(""))
    }

    func testParsesGitHubReleaseAndPicksZip() throws {
        let json = """
        {"tag_name":"v1.0.3","html_url":"https://github.com/ceadd/combegone/releases/tag/v1.0.3",
         "body":"notes","draft":false,"prerelease":false,
         "assets":[{"name":"other.txt","browser_download_url":"https://example.com/other.txt"},
                   {"name":"ComBeGone.zip","browser_download_url":"https://github.com/ceadd/combegone/releases/download/v1.0.3/ComBeGone.zip"}]}
        """
        let r = try UpdateChecker.parse(Data(json.utf8))
        XCTAssertEqual(r.version, AppVersion("1.0.3"))
        XCTAssertEqual(r.zipURL.lastPathComponent, "ComBeGone.zip")
        XCTAssertEqual(r.notes, "notes")
    }

    func testReleaseWithoutZipIsRejected() {
        let json = #"{"tag_name":"v1.0.3","html_url":"https://x","body":"","assets":[]}"#
        XCTAssertThrowsError(try UpdateChecker.parse(Data(json.utf8)))
    }

    func testTranslocatedOrReadOnlyLocationsCannotUpdate() {
        let translocated = URL(fileURLWithPath: "/private/var/folders/xy/AppTranslocation/ABC/d/ComBeGone.app")
        XCTAssertNotNil(UpdateInstaller.cannotReplaceReason(translocated))
        XCTAssertNotNil(UpdateInstaller.cannotReplaceReason(URL(fileURLWithPath: "/Volumes/ComBeGone/ComBeGone.app")))
    }

    /// Builds two fake app bundles and runs the real swap script on them.
    func testSwapScriptReplacesAppAndClearsQuarantine() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("cg-swap-\(UUID()) it's here")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        func fakeApp(_ name: String, version: String) throws -> URL {
            let app = dir.appendingPathComponent(name)
            try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            try version.write(to: app.appendingPathComponent("Contents/version.txt"), atomically: true, encoding: .utf8)
            return app
        }
        let target = try fakeApp("ComBeGone.app", version: "old")
        let staged = try fakeApp("combegone-update-TEST/ComBeGone.app", version: "new")
        setxattr(staged.path, "com.apple.quarantine", "0081;00000000;Test;", 19, 0, 0)

        let p = try UpdateInstaller.launchSwap(staged: staged, target: target, waitForPID: 0, relaunch: false)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("Contents/version.txt"), encoding: .utf8), "new")
        XCTAssertLessThan(getxattr(target.path, "com.apple.quarantine", nil, 0, 0, 0), 0, "quarantine flag should be gone")
        XCTAssertFalse(fm.fileExists(atPath: staged.deletingLastPathComponent().path), "update work folder should be cleaned up")
        let leftovers = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.contains(".old-") }
        XCTAssertEqual(leftovers, [])
    }
}
