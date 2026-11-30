import XCTest
@testable import CombegoneCore

/// Real bundled tools against awkward inputs. Needs vendor/bin and COMBEGONE_SAMPLE.
/// COMBEGONE_SAMPLE=/path/rec.ts swift test --filter EdgeCaseIntegrationTests
@MainActor
final class EdgeCaseIntegrationTests: XCTestCase {
    private var tools: ToolPaths!
    private var sample: URL!
    private var dir: URL!
    private let fm = FileManager.default

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["COMBEGONE_SAMPLE"] else { throw XCTSkip("no sample") }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bin = root.appendingPathComponent("vendor/bin")
        tools = ToolPaths(comskip: bin.appendingPathComponent("comskip"), ffmpeg: bin.appendingPathComponent("ffmpeg"),
                          ffprobe: bin.appendingPathComponent("ffprobe"), defaultIni: root.appendingPathComponent("Resources/comskip.ini"))
        sample = URL(fileURLWithPath: path)
        dir = fm.temporaryDirectory.appendingPathComponent("cg-edge-\(UUID())")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let dir {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? fm.removeItem(at: dir)
        }
    }

    private func process(_ url: URL, _ o: ProcessingOptions = ProcessingOptions()) async -> Job {
        let job = Job(input: url); await Pipeline(tools: tools).process(job, options: o); return job
    }
    private func failure(_ job: Job) -> String? { if case .failed(let m) = job.stage { return m }; return nil }

    func testNotAVideoFailsWithClearMessage() async throws {
        let f = dir.appendingPathComponent("notes.ts"); try Data("hello, not a video".utf8).write(to: f)
        let job = await process(f)
        XCTAssertEqual(failure(job), "This doesn't look like a video file ffmpeg can read.")
    }

    func testEmptyFileFailsWithClearMessage() async throws {
        let f = dir.appendingPathComponent("empty.ts"); try Data().write(to: f)
        let job = await process(f)
        XCTAssertNotNil(failure(job))
    }

    func testAwkwardFileNameWorks() async throws {
        let f = dir.appendingPathComponent("Bob's \"Big\" Show 🎬 – Épisode 1.ts")
        try fm.copyItem(at: sample, to: f)
        let job = await process(f)
        guard case .done(let out, _, _, _) = job.stage else { return XCTFail("\(job.stage)") }
        XCTAssertTrue(fm.fileExists(atPath: out.path))
        XCTAssertTrue(out.lastPathComponent.hasPrefix("Bob's \"Big\" Show 🎬 – Épisode 1 (no ads)"))
    }

    func testReadOnlyFolderFailsBeforeDoingAnyWork() async throws {
        let f = dir.appendingPathComponent("rec.ts"); try fm.copyItem(at: sample, to: f)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        let start = Date()
        let job = await process(f)
        XCTAssertTrue(failure(job)?.contains("can't save into") ?? false, "\(job.stage)")
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testCancelDuringCuttingLeavesNothingBehind() async throws {
        let f = dir.appendingPathComponent("rec.ts"); try fm.copyItem(at: sample, to: f)
        let job = Job(input: f)
        let task = Task { await Pipeline(tools: tools).process(job, options: ProcessingOptions()) }
        while job.stage != .cutting && !job.stage.isFinished { try await Task.sleep(nanoseconds: 20_000_000) }
        task.cancel()
        await task.value
        XCTAssertEqual(job.stage, .cancelled)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path), ["rec.ts"], "no partial or hidden files left next to the recording")
        let work = fm.temporaryDirectory.appendingPathComponent("combegone-\(job.id.uuidString)")
        XCTAssertFalse(fm.fileExists(atPath: work.path))
    }

    func testProcessingSameFileTwiceGivesNumberedCopy() async throws {
        let f = dir.appendingPathComponent("rec.ts"); try fm.copyItem(at: sample, to: f)
        _ = await process(f)
        let second = await process(f)
        guard case .done(let out, _, _, _) = second.stage else { return XCTFail("\(second.stage)") }
        XCTAssertEqual(out.lastPathComponent, "rec (no ads 2).ts")
    }
}
