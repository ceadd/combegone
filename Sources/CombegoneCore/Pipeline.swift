import Foundation

/// comskip → EDL → ffmpeg stream-copy cut, the same idea as the `comcut` script.
public struct Pipeline: Sendable {
    public var tools: ToolPaths
    /// How a replaced original is put aside (tests swap this out).
    var trash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    public init(tools: ToolPaths) { self.tools = tools }

    @MainActor
    public func process(_ job: Job, options: ProcessingOptions = ProcessingOptions()) async {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent(TempCleanup.name(for: job.id))
        TempRegistry.shared.add(work)
        defer { try? fm.removeItem(at: work); TempRegistry.shared.remove(work) }

        do {
            try Preflight.check(input: job.input, tempDir: fm.temporaryDirectory)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let stamp = FileStamp(job.input)

            job.stage = .detecting
            job.progress = 0
            let info = try await probe(job, job.input)
            let duration = info.duration

            var found = try await detect(job, options: options, duration: duration, dir: work.appendingPathComponent("detect1"))
            // An implausible answer usually means show was mistaken for ads. Ask again with comskip's
            // strict protection for long stretches (unless the user chose their own settings).
            let ownSettings = options.useUserIni || (options.customDetection && !options.trustLogo)
            if !ownSettings, Plausibility.looksWrong(found, duration: duration) {
                job.append("Detection looks implausible; trying again with stricter settings.")
                job.progress = 0
                found = try await detect(job, options: options, duration: duration, strict: true,
                                         dir: work.appendingPathComponent("detect2"))
            }
            let cuts = Segments.protect(cuts: found, duration: duration,
                                        keepFirst: Double(options.keepFirstSeconds),
                                        keepLast: Double(options.keepLastSeconds))
            let keep = Segments.keep(cuts: cuts, duration: duration)
            guard !cuts.isEmpty, keep != [TimeRange(start: 0, end: duration)] else { job.stage = .noCommercials; return }
            guard !keep.isEmpty else { throw ProcessError(message: "The whole recording was detected as commercials, so nothing was saved.") }
            let suspicious = Plausibility.tooMuch(cuts, duration: duration)

            job.stage = .cutting
            job.progress = 0
            let ext = job.input.pathExtension.isEmpty ? "ts" : job.input.pathExtension
            let starts = keep.map(\.start).filter { $0 > 0.02 }
            var keyframes: [Double] = []
            if !starts.isEmpty, info.videoCodec != nil {
                let r = try await run(job, tools.ffprobe,
                                      Tools.keyframeArgs(input: job.input, before: starts, startTime: info.startTime),
                                      captureAll: true) { _ in nil }
                keyframes = Tools.parseKeyframes(r.lines, startTime: info.startTime)
            }
            var notes: [String] = []
            var encoder: [String]?
            if info.videoCodec != nil, Cutting.needsExact(mode: options.cutMode, keep: keep, keyframes: keyframes) {
                encoder = Cutting.encoderArgs(for: info, ext: ext)
                if encoder == nil { notes.append("Exact cuts aren't available for this format, so a few seconds of ads may remain.") }
            }

            // Join into a hidden file in the same folder, so the final rename is instant and on the same disk.
            let base = OutputNaming.shortened(job.input.deletingPathExtension().lastPathComponent, toBytes: 100)
            let tmpOut = job.input.deletingLastPathComponent()
                .appendingPathComponent(".\(base).combegone-\(job.id.uuidString.prefix(8)).\(ext)")
            TempRegistry.shared.add(tmpOut)
            defer { try? fm.removeItem(at: tmpOut); TempRegistry.shared.remove(tmpOut) }

            var newDuration: Double
            do {
                newDuration = try await cut(job, keep: keep, keyframes: keyframes, encoder: encoder, ext: ext, work: work, output: tmpOut)
            } catch let error as ProcessError where encoder != nil {
                job.append("Exact cutting failed (\(error.message)); copying instead.")
                notes.append("Exact cuts didn't work for this file, so a few seconds of ads may remain.")
                newDuration = try await cut(job, keep: keep, keyframes: keyframes, encoder: nil, ext: ext, work: work, output: tmpOut)
            }

            var replace = options.replaceOriginal
            if replace, suspicious {
                replace = false
                notes.append("More than half would have been removed, so the original was kept. Check this copy before deleting it.")
            } else if suspicious {
                notes.append("More than half was removed. Check this copy before deleting the original.")
            }
            if FileStamp(job.input) != stamp {
                throw ProcessError(message: "The recording changed while it was being processed (it may still be recording). Nothing was saved; try again when it's finished.")
            }
            // Save the result first; the original only goes to the Trash once that has worked.
            var output = OutputNaming.outputURL(for: job.input)
            try fm.moveItem(at: tmpOut, to: output)
            if replace {
                do {
                    try trash(job.input)
                    try fm.moveItem(at: output, to: job.input)
                    output = job.input
                } catch {
                    replace = false
                    notes.append("The original couldn't be replaced (\(error.localizedDescription)) The cut version was saved as a separate copy.")
                }
            }

            job.note = notes.isEmpty ? nil : notes.joined(separator: " ")
            job.progress = 1
            job.stage = .done(output: output, breaks: cuts.count,
                              removedSeconds: max(0, duration - newDuration), replacedOriginal: replace)
        } catch is CancellationError {
            job.stage = .cancelled
        } catch {
            job.stage = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
        }
    }

    /// Runs comskip and returns the breaks it found (empty when there are none).
    @MainActor
    private func detect(_ job: Job, options: ProcessingOptions, duration: Double, strict: Bool = false, dir: URL) async throws -> [TimeRange] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let source = tools.iniSource(useUserIni: options.useUserIni)
        let base = (try? String(contentsOf: source, encoding: .utf8))
            ?? (try? String(contentsOf: source, encoding: .isoLatin1)) ?? ""
        let ini = dir.appendingPathComponent("comskip.ini")
        let overrides = (strict ? ["excessive_length_modifier=0.01"] : []) + options.iniOverrides
        try Tools.iniContents(base: base, overrides: overrides).write(to: ini, atomically: true, encoding: .utf8)

        let code = try await run(job, tools.comskip, Tools.comskipArgs(input: job.input, ini: ini, outputDir: dir)) { line in
            Self.leadingTimestamp(line).map { min($0 / duration, 1) }
        }.code
        // comskip exits 0 when it found commercials and 1 when it didn't; anything else is a failure.
        guard code == 0 || code == 1 else {
            throw ProcessError(message: "Commercial detection failed (comskip exit \(code)).")
        }
        let edl = dir.appendingPathComponent(job.input.deletingPathExtension().lastPathComponent + ".edl")
        return EDL.parse((try? String(contentsOf: edl, encoding: .utf8)) ?? "")
    }

    /// Extracts the kept pieces, joins them into `output`, checks the result, and returns its length.
    @MainActor
    private func cut(_ job: Job, keep: [TimeRange], keyframes: [Double], encoder: [String]?, ext: String,
                     work: URL, output: URL) async throws -> Double {
        // Without re-encoding, a piece has to begin at the keyframe before the cut.
        let pieces = keep.map { seg -> (range: TimeRange, keyframe: Double?) in
            let k = seg.start > 0.02 ? Cutting.keyframe(before: seg.start, in: keyframes) : nil
            return (encoder == nil ? TimeRange(start: min(k ?? seg.start, seg.start), end: seg.end) : seg, k)
        }
        let total = pieces.reduce(0) { $0 + $1.range.length }
        var before = 0.0
        var parts: [URL] = []
        for (i, piece) in pieces.enumerated() {
            let part = work.appendingPathComponent("part\(i).\(ext)")
            let done = before
            let c = try await run(job, tools.ffmpeg, Tools.segmentArgs(input: job.input, segment: piece.range, keyframe: piece.keyframe,
                                                                      encoder: encoder, output: part)) { line in
                Self.ffmpegTime(line).map { min((done + max($0, 0)) / total, 1) * 0.95 }
            }.code
            guard c == 0 else { throw ProcessError(message: "Cutting failed (ffmpeg exit \(c)).") }
            before += piece.range.length
            parts.append(part)
        }
        let list = work.appendingPathComponent("list.txt")
        try Tools.concatList(parts: parts).write(to: list, atomically: true, encoding: .utf8)
        let j = try await run(job, tools.ffmpeg, Tools.joinArgs(concatList: list, output: output)) { _ in nil }.code
        guard j == 0 else { throw ProcessError(message: "Joining failed (ffmpeg exit \(j)).") }

        let length = try await probe(job, output).duration
        guard length > total * 0.95 - 1, length < total * 1.05 + 1 else {
            throw ProcessError(message: "The cut file came out the wrong length, so it wasn't saved.")
        }
        return length
    }

    @MainActor
    private func probe(_ job: Job, _ file: URL) async throws -> MediaInfo {
        let r = try await run(job, tools.ffprobe, Tools.probeArgs(input: file)) { _ in nil }
        guard r.code == 0, let info = MediaInfo.parse(r.lines) else {
            throw ProcessError(message: "This doesn't look like a video file ffmpeg can read.")
        }
        return info
    }

    /// Runs a tool, batching its output lines and progress onto the main actor so a chatty
    /// tool can't flood the UI. `progress` turns a line into 0...1 (or nil).
    @MainActor
    private func run(_ job: Job, _ exe: URL, _ args: [String], captureAll: Bool = false,
                     progress: @escaping @Sendable (String) -> Double?) async throws -> (code: Int32, lines: [String]) {
        job.append("$ \(exe.lastPathComponent) \(args.joined(separator: " "))")
        let sink = OutputSink(captureAll: captureAll)
        let code = try await ProcessRunner().run(exe, args) { line in
            if sink.add(line, progress: progress(line)) {
                Task { @MainActor in sink.flush(into: job) }
            }
        }
        sink.flush(into: job)
        try Task.checkCancellation()
        return (code, sink.recent)
    }

    /// comskip progress lines start with the position, e.g. "0:12:34.56 - 18842 frames ..."
    static func leadingTimestamp(_ line: String) -> Double? {
        let token = line.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        return parseClock(token)
    }

    /// ffmpeg stats lines contain "time=00:01:02.34".
    static func ffmpegTime(_ line: String) -> Double? {
        guard let r = line.range(of: "time=") else { return nil }
        let token = line[r.upperBound...].split(separator: " ").first.map(String.init) ?? ""
        return parseClock(token)
    }

    static func parseClock(_ s: String) -> Double? {
        let parts = s.split(separator: ":")
        guard parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]), let sec = Double(parts[2]) else { return nil }
        return h * 3600 + m * 60 + sec
    }
}


/// Collects tool output off the main thread; the first line after each flush asks for one.
final class OutputSink: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [String] = []
    private var latest: Double?
    private var flushScheduled = false
    private var tail: [String] = []
    private let captureAll: Bool

    /// `captureAll` keeps every line for the caller and leaves them out of the job's log.
    init(captureAll: Bool = false) { self.captureAll = captureAll }

    /// Returns true when the caller should schedule a flush.
    func add(_ line: String, progress: Double?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        tail.append(line)
        if captureAll { return false }
        pending.append(line)
        if tail.count > 50 { tail.removeFirst(tail.count - 50) }
        if let progress, progress.isFinite { latest = progress }
        if flushScheduled { return false }
        flushScheduled = true
        return true
    }

    var recent: [String] { lock.lock(); defer { lock.unlock() }; return tail }

    @MainActor
    func flush(into job: Job) {
        lock.lock()
        let lines = pending, p = latest
        pending.removeAll(); latest = nil; flushScheduled = false
        lock.unlock()
        if !lines.isEmpty { job.append(contentsOf: lines) }
        if let p { job.progress = p }
    }
}
