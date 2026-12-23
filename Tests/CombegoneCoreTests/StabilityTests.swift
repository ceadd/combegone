import XCTest
@testable import CombegoneCore

final class StabilityTests: XCTestCase {
    private var made: [URL] = []

    private func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("cg-stab-\(UUID())")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        made.append(d)
        return d
    }

    override func tearDown() {
        for d in made {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: d.path)
            try? FileManager.default.removeItem(at: d)
        }
    }

    // Output used to be handed to the UI asynchronously, so a fast tool's last line could
    // arrive after `run` returned (ffprobe's duration was read before it was set).
    func testProcessRunnerDeliversEveryLineBeforeReturning() async throws {
        final class Box: @unchecked Sendable { var lines: [String] = []; let lock = NSLock() }
        let box = Box()
        let code = try await ProcessRunner().run(URL(fileURLWithPath: "/bin/sh"),
                                                 ["-c", "i=0; while [ $i -lt 5000 ]; do echo line$i; i=$((i+1)); done; printf tail"]) { l in
            box.lock.lock(); box.lines.append(l); box.lock.unlock()
        }
        XCTAssertEqual(code, 0)
        XCTAssertEqual(box.lines.count, 5001)
        XCTAssertEqual(box.lines.last, "tail")
    }

    func testLineSplitterHandlesCarriageReturnsAndSplitChunks() {
        var s = LineSplitter(); var out: [String] = []
        s.feed(Data("frame=1\rframe=2\r\nhel".utf8)) { out.append($0) }
        s.feed(Data("lo\nwor".utf8)) { out.append($0) }
        s.finish { out.append($0) }
        XCTAssertEqual(out, ["frame=1", "frame=2", "hello", "wor"])
    }

    func testSettingsValuesAreClampedToSaneRanges() {
        var o = ProcessingOptions()
        o.minCommercialBreak = 0; o.maxCommercialBreak = -5; o.threadCount = 500
        o.keepLastSeconds = -10; o.minCommercialSize = 90; o.maxCommercialSize = 30
        o.detectMethods = []
        let s = o.sanitized()
        XCTAssertEqual(s.minCommercialBreak, 1); XCTAssertEqual(s.maxCommercialBreak, 1)
        XCTAssertEqual(s.threadCount, 32); XCTAssertEqual(s.keepLastSeconds, 0)
        XCTAssertEqual(s.minCommercialSize, 30); XCTAssertEqual(s.maxCommercialSize, 90)
        XCTAssertEqual(s.detectMethods.bitmask, 111)
    }

    func testLoadSanitizesStoredGarbage() {
        let d = UserDefaults(suiteName: "cg-stab-\(UUID())")!
        d.set(0, forKey: ProcessingOptions.Key.threadCount)
        d.set(0, forKey: ProcessingOptions.Key.detectMethod)
        let o = ProcessingOptions.load(from: d)
        XCTAssertEqual(o.threadCount, 1)
        XCTAssertEqual(o.detectMethods.bitmask, 111)
    }

    func testLeftoverCleanupSkipsRunningCopiesAndRecentUnknownFolders() throws {
        let dir = try tempDir(), fm = FileManager.default, id = UUID().uuidString
        let mine = TempCleanup.name(for: UUID()), dead = "combegone-99999999-\(id)", old = "combegone-\(id)"
        let update = "combegone-update-99999999-\(id)"
        for n in [mine, dead, old, update, "someone-else"] { try fm.createDirectory(at: dir.appendingPathComponent(n), withIntermediateDirectories: true) }
        XCTAssertEqual(TempCleanup.removeLeftovers(in: dir), 1)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: dir.path)), [mine, old, update, "someone-else"])
        XCTAssertEqual(TempCleanup.removeLeftovers(in: dir, now: Date().addingTimeInterval(2 * 86400)), 2)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: dir.path)), [mine, "someone-else"])
    }

    func testVeryLongNamesFitTheFileSystem() throws {
        let dir = try tempDir()
        for name in [String(repeating: "a", count: 250), String(repeating: "🎬", count: 60)] {
            let out = OutputNaming.outputURL(for: dir.appendingPathComponent(name + ".ts"))
            XCTAssertLessThanOrEqual(out.lastPathComponent.utf8.count, 255)
            XCTAssertTrue(out.lastPathComponent.hasSuffix(" (no ads).ts"))
            XCTAssertNoThrow(try Data().write(to: out))
        }
    }

    func testRegistryDeletesTrackedFilesOnShutdown() throws {
        let f = try tempDir().appendingPathComponent(".show.combegone-1234.ts")
        try Data("x".utf8).write(to: f)
        TempRegistry.shared.add(f)
        TempRegistry.shared.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.path))
    }

    func testPreflightRejectsReadOnlyFolderImmediately() throws {
        let dir = try tempDir()
        let file = dir.appendingPathComponent("rec.ts")
        try Data(count: 1000).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        XCTAssertThrowsError(try Preflight.check(input: file, tempDir: FileManager.default.temporaryDirectory)) {
            XCTAssertTrue($0.localizedDescription.contains("can't save into"))
        }
    }

    func testPreflightPassesForNormalFile() throws {
        let file = try tempDir().appendingPathComponent("rec.ts")
        try Data(count: 1000).write(to: file)
        XCTAssertNoThrow(try Preflight.check(input: file, tempDir: FileManager.default.temporaryDirectory))
    }

    @MainActor
    func testQueueSkipsFoldersMissingFilesOwnTempFilesAndDuplicates() throws {
        let dir = try tempDir()
        let rec = dir.appendingPathComponent("rec.ts"); try Data().write(to: rec)
        let partial = dir.appendingPathComponent(".rec.combegone-1234.ts"); try Data().write(to: partial)
        XCTAssertTrue(JobQueue.isProcessable(rec))
        XCTAssertFalse(JobQueue.isProcessable(partial))
        XCTAssertFalse(JobQueue.isProcessable(dir))
        XCTAssertFalse(JobQueue.isProcessable(dir.appendingPathComponent("missing.ts")))

        // Tools that don't exist: the job fails fast, but de-duplication is what's checked here.
        let fake = URL(fileURLWithPath: "/nonexistent")
        let q = JobQueue(pipeline: Pipeline(tools: ToolPaths(comskip: fake, ffmpeg: fake, ffprobe: fake, defaultIni: fake)))
        q.add([rec, rec, URL(fileURLWithPath: dir.path + "/./rec.ts"), dir, partial])
        XCTAssertEqual(q.jobs.count, 1)
    }
}
