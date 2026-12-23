import XCTest
@testable import CombegoneCore

final class CuttingPlanTests: XCTestCase {
    func testAutomaticModeOnlyReencodesWhenKeyframesAreFarApart() {
        let keep = [TimeRange(start: 0, end: 100), TimeRange(start: 160, end: 300)]
        XCTAssertFalse(Cutting.needsExact(mode: .automatic, keep: keep, keyframes: [159.5, 160.5]))
        XCTAssertTrue(Cutting.needsExact(mode: .automatic, keep: keep, keyframes: [155, 165]))
        XCTAssertTrue(Cutting.needsExact(mode: .automatic, keep: keep, keyframes: []))
        XCTAssertFalse(Cutting.needsExact(mode: .automatic, keep: [keep[0]], keyframes: []))
        XCTAssertFalse(Cutting.needsExact(mode: .lossless, keep: keep, keyframes: []))
        XCTAssertTrue(Cutting.needsExact(mode: .exact, keep: keep, keyframes: [160]))
    }

    func testProbeParsingAndEncoderChoice() throws {
        let info = try XCTUnwrap(MediaInfo.parse(["noise", "streams.stream.0.codec_name=\"hevc\"", "streams.stream.0.pix_fmt=\"yuv420p10le\"",
                                                  "streams.stream.0.field_order=\"progressive\"", "streams.stream.0.bit_rate=\"N/A\"",
                                                  "format.start_time=\"1.400000\"", "format.duration=\"60.5\"", "format.bit_rate=\"2000000\""]))
        XCTAssertEqual(info.duration, 60.5); XCTAssertEqual(info.startTime, 1.4); XCTAssertEqual(info.bitRate, 2_000_000)
        let args = try XCTUnwrap(Cutting.encoderArgs(for: info, ext: "MP4"))
        XCTAssertTrue(args.contains("hevc_videotoolbox")); XCTAssertTrue(args.contains("hvc1")); XCTAssertTrue(args.contains("p010le"))
        XCTAssertNil(Cutting.encoderArgs(for: info, ext: "webm"))
        XCTAssertNil(MediaInfo.parse(["format.duration=\"N/A\""]))
    }

    func testKeyframeParsing() {
        XCTAssertEqual(Tools.parseKeyframes(["11.4,K__,", "11.5,___,", "N/A,K__", "21.4,K__"], startTime: 1.4), [10, 20])
    }

    func testPlausibility() {
        XCTAssertFalse(Plausibility.looksWrong([TimeRange(start: 0, end: 493)], duration: 1967) == false, "one 8-minute cut is suspicious")
        XCTAssertFalse(Plausibility.looksWrong([TimeRange(start: 0, end: 92), TimeRange(start: 629, end: 830)], duration: 1967))
        XCTAssertTrue(Plausibility.looksWrong([TimeRange(start: 0, end: 211)], duration: 363))
    }
}

/// Stand-in tools, so each safety rule can be checked without real video.
@MainActor
final class SafetyTests: XCTestCase {
    private let fm = FileManager.default
    private var dir: URL!
    private var input: URL!

    override func setUp() async throws {
        dir = fm.temporaryDirectory.appendingPathComponent("cg-safe-\(UUID())")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        input = dir.appendingPathComponent("rec.ts")
        try "original".write(to: input, atomically: true, encoding: .utf8)
    }
    override func tearDown() async throws { try? fm.removeItem(at: dir) }

    private func tool(_ name: String, _ body: String) throws -> URL {
        let u = dir.appendingPathComponent(name)
        try ("#!/bin/bash\n" + body + "\n").write(to: u, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
        return u
    }

    /// A 100 s "recording" cut according to `edl`; `strict` is what detection says on the second try.
    private func pipeline(edl: String, strict: String? = nil, resultLength: Int, delay: String = "0", exit: Int = 0) throws -> Pipeline {
        let probe = try tool("ffprobe", """
        case "$*" in *packet=*) for t in 0 10 20 30 40 50 60 70 80 90 95 98; do echo "$t.0,K__"; done; exit;; esac
        d=100; case "${@: -1}" in *.combegone-*) d=\(resultLength);; esac
        echo 'streams.stream.0.codec_name="h264"'; echo "format.duration=\\"$d\\""
        """)
        let comskip = try tool("comskip", """
        for a in "$@"; do case $a in --output=*) o=${a#--output=};; --ini=*) i=${a#--ini=};; esac; done
        r='\(edl)'; head -1 "$i" | grep -q 'modifier=0.01' && r='\(strict ?? edl)'
        printf "$r" > "$o/rec.edl"; exit \(exit)
        """)
        let ffmpeg = try tool("ffmpeg", "sleep \(delay); echo cut > \"${@: -1}\"")
        var p = Pipeline(tools: ToolPaths(comskip: comskip, ffmpeg: ffmpeg, ffprobe: probe, defaultIni: dir.appendingPathComponent("none")))
        let trashed = dir.appendingPathComponent("trashed")
        p.trash = { try FileManager.default.moveItem(at: $0, to: trashed) }
        return p
    }
    private var replacing: ProcessingOptions { var o = ProcessingOptions(); o.replaceOriginal = true; return o }
    private func text(_ name: String) -> String? {
        (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8))?.trimmingCharacters(in: .newlines)
    }

    func testReplacedOriginalGoesToTheTrash() async throws {
        let job = Job(input: input)
        await (try pipeline(edl: "10\\t20\\t0\\n", resultLength: 90)).process(job, options: replacing)
        XCTAssertEqual(job.stage, .done(output: input, breaks: 1, removedSeconds: 10, replacedOriginal: true))
        XCTAssertEqual(text("rec.ts"), "cut"); XCTAssertEqual(text("trashed"), "original")
    }

    func testOriginalIsKeptWhenTheTrashIsUnavailable() async throws {
        var p = try pipeline(edl: "10\\t20\\t0\\n", resultLength: 90)
        p.trash = { _ in throw ProcessError(message: "No Trash here.") }
        let job = Job(input: input); await p.process(job, options: replacing)
        XCTAssertEqual(text("rec.ts"), "original"); XCTAssertEqual(text("rec (no ads).ts"), "cut"); XCTAssertNotNil(job.note)
    }

    func testMostlyCutRecordingIsNeverReplaced() async throws {
        let job = Job(input: input)
        await (try pipeline(edl: "20\\t98\\t0\\n", resultLength: 22)).process(job, options: replacing)
        XCTAssertEqual(text("rec.ts"), "original"); XCTAssertEqual(text("rec (no ads).ts"), "cut"); XCTAssertNotNil(job.note)
    }

    func testImplausibleDetectionIsRetriedStrictly() async throws {
        let job = Job(input: input)
        await (try pipeline(edl: "0\\t60\\t0\\n", strict: "50\\t60\\t0\\n", resultLength: 90)).process(job)
        guard case .done(_, _, let removed, _) = job.stage else { return XCTFail("\(job.stage)") }
        XCTAssertEqual(removed, 10); XCTAssertNil(job.note)
    }

    func testRecordingThatIsStillGrowingIsLeftAlone() async throws {
        let p = try pipeline(edl: "10\\t20\\t0\\n", resultLength: 90, delay: "0.4")
        let job = Job(input: input)
        let task = Task { await p.process(job, options: replacing) }
        while job.stage != .cutting && !job.stage.isFinished { try await Task.sleep(nanoseconds: 10_000_000) }
        let h = try FileHandle(forWritingTo: input); h.seekToEndOfFile(); h.write(Data("+more".utf8)); try h.close()
        await task.value
        guard case .failed(let m) = job.stage else { return XCTFail("\(job.stage)") }
        XCTAssertTrue(m.contains("still be recording")); XCTAssertEqual(text("rec.ts"), "original+more")
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: dir.path).contains { $0.contains("combegone-") || $0.contains("no ads") })
    }

    func testDetectorCrashIsNotReportedAsNoCommercials() async throws {
        let job = Job(input: input)
        await (try pipeline(edl: "", resultLength: 90, exit: 6)).process(job)
        guard case .failed = job.stage else { return XCTFail("\(job.stage)") }
    }

    func testWrongLengthResultIsNotSaved() async throws {
        let job = Job(input: input)
        await (try pipeline(edl: "10\\t20\\t0\\n", resultLength: 60)).process(job, options: replacing)
        guard case .failed = job.stage else { return XCTFail("\(job.stage)") }
        XCTAssertEqual(text("rec.ts"), "original")
    }
}

/// Real ffmpeg on short generated clips; comskip is replaced by a fixed answer (cut 12.3–27.7 and 41–47 of 60 s).
/// Set COMBEGONE_REAL_TOOLS=1 to run.
@MainActor
class RealCutCase: XCTestCase {
    let fm = FileManager.default
    var dir: URL!
    var bin: URL!

    override func setUp() async throws {
        guard ProcessInfo.processInfo.environment["COMBEGONE_REAL_TOOLS"] != nil else { throw XCTSkip("set COMBEGONE_REAL_TOOLS=1") }
        bin = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("vendor/bin")
        dir = fm.temporaryDirectory.appendingPathComponent("cg-cut-\(UUID())")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { if let dir { try? fm.removeItem(at: dir) } }

    func ffmpeg(_ args: [String]) async throws -> [String] {
        final class Box: @unchecked Sendable { let l = NSLock(); var lines: [String] = [] }
        let box = Box()
        let code = try await ProcessRunner().run(bin.appendingPathComponent("ffmpeg"), ["-nostdin", "-v", "error", "-y"] + args) { s in
            box.l.lock(); box.lines.append(s); box.l.unlock()
        }
        XCTAssertEqual(code, 0, box.lines.joined(separator: "\n"))
        return box.lines
    }

    /// Green while it's show, red while it's ad, so leftovers and losses are visible in the result.
    func check(_ ext: String, codec: [String], gop: Int, mode: CutMode = .automatic, copied: Bool, tolerance: Double) async throws {
        let f = dir.appendingPathComponent("clip.\(ext)")
        let ad = "between(t,12.3,27.7)+between(t,41,47)"
        _ = try await ffmpeg(["-f", "lavfi", "-i", "color=c=green:s=320x240:r=30,drawbox=c=red:t=fill:enable='\(ad)'",
                              "-f", "lavfi", "-i", "sine=440:r=48000", "-t", "60"] + codec + ["-g", "\(gop)", "-c:a", ext == "ts" ? "ac3" : "aac", f.path])
        let comskip = dir.appendingPathComponent("comskip")
        try "#!/bin/bash\nfor a in \"$@\"; do case $a in --output=*) o=${a#--output=};; esac; done\nprintf '12.3\\t27.7\\t0\\n41\\t47\\t0\\n' > \"$o/clip.edl\"\n"
            .write(to: comskip, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: comskip.path)
        var o = ProcessingOptions(); o.cutMode = mode
        let job = Job(input: f)
        await Pipeline(tools: ToolPaths(comskip: comskip, ffmpeg: bin.appendingPathComponent("ffmpeg"), ffprobe: bin.appendingPathComponent("ffprobe"),
                                        defaultIni: comskip)).process(job, options: o)
        guard case .done(let out, _, let removed, _) = job.stage else { return XCTFail("\(job.stage)\n" + job.log.suffix(12).joined(separator: "\n")) }
        XCTAssertNil(job.note)
        XCTAssertEqual(removed, 21.4, accuracy: tolerance)
        XCTAssertEqual(job.log.contains { $0.hasPrefix("$ ffmpeg") && $0.contains("-b:v") }, !copied)
        // Average colour of every frame: V is above 128 for red and below for green.
        let frames = try await ffmpeg(["-i", out.path, "-map", "0:v:0", "-vf", "signalstats,metadata=print:key=lavfi.signalstats.VAVG:file=-", "-f", "null", "-"])
            .filter { $0.contains("VAVG=") }.compactMap { Double($0.split(separator: "=").last ?? "") }
        let red = frames.filter { $0 > 140 }.count, green = frames.count - red
        XCTAssertLessThanOrEqual(Double(red) / 30, tolerance, "seconds of ad left in")
        XCTAssertEqual(Double(green) / 30, 38.6, accuracy: 0.3, "seconds of show kept")
        // Picture and sound have to stay the same length, or they drift apart after each cut.
        let soundOnly = dir.appendingPathComponent("a.wav"), v = Double(frames.count) / 30
        _ = try await ffmpeg(["-i", out.path, "-map", "0:a:0", "-ac", "1", soundOnly.path])
        let a = Double((try fm.attributesOfItem(atPath: soundOnly.path)[.size] as! NSNumber).intValue) / 96000
        XCTAssertEqual(a, v, accuracy: 0.25, "sound vs picture length")
    }
    let h264 = ["-c:v", "h264_videotoolbox", "-allow_sw", "1", "-b:v", "800k"]
    let hevc = ["-c:v", "hevc_videotoolbox", "-allow_sw", "1", "-b:v", "800k"]
}
final class RealCutMP4Tests: RealCutCase {
    func testH264SparseKeyframes() async throws { try await check("mp4", codec: h264, gop: 300, copied: false, tolerance: 0.3) }
    func testHEVCSparseKeyframes() async throws { try await check("mp4", codec: hevc + ["-tag:v", "hvc1"], gop: 300, copied: false, tolerance: 0.3) }
    func testDenseKeyframesStayLossless() async throws { try await check("mp4", codec: h264, gop: 10, copied: true, tolerance: 0.9) }
    func testLosslessModeKeepsAllShow() async throws { try await check("mp4", codec: h264, gop: 90, mode: .lossless, copied: true, tolerance: 6.2) }
}
final class RealCutOtherContainerTests: RealCutCase {
    func testTSSparseKeyframes() async throws { try await check("ts", codec: h264, gop: 300, copied: false, tolerance: 0.3) }
    func testTSLosslessModeKeepsAllShow() async throws { try await check("ts", codec: h264, gop: 90, mode: .lossless, copied: true, tolerance: 6.2) }
    func testBroadcastMPEG2StaysLossless() async throws { try await check("ts", codec: ["-c:v", "mpeg2video", "-b:v", "2M"], gop: 15, copied: true, tolerance: 1.4) }
    func testMPEG2Exact() async throws { try await check("ts", codec: ["-c:v", "mpeg2video", "-b:v", "2M"], gop: 15, mode: .exact, copied: false, tolerance: 0.3) }
    func testMKVSparseKeyframes() async throws { try await check("mkv", codec: h264, gop: 300, copied: false, tolerance: 0.3) }
}
