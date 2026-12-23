import Foundation

/// Locations of the tools bundled inside combegone.app.
public struct ToolPaths: Sendable {
    public var comskip: URL
    public var ffmpeg: URL
    public var ffprobe: URL
    public var defaultIni: URL

    public init(comskip: URL, ffmpeg: URL, ffprobe: URL, defaultIni: URL) {
        self.comskip = comskip; self.ffmpeg = ffmpeg; self.ffprobe = ffprobe; self.defaultIni = defaultIni
    }

    public static func bundled(_ bundle: Bundle = .main) -> ToolPaths {
        let res = bundle.resourceURL ?? bundle.bundleURL
        let bin = res.appendingPathComponent("bin")
        return ToolPaths(comskip: bin.appendingPathComponent("comskip"),
                         ffmpeg: bin.appendingPathComponent("ffmpeg"),
                         ffprobe: bin.appendingPathComponent("ffprobe"),
                         defaultIni: res.appendingPathComponent("comskip.ini"))
    }

    /// `~/.comskip.ini` if the user has one, otherwise the bundled default.
    public func iniSource(useUserIni: Bool = true) -> URL {
        guard useUserIni else { return defaultIni }
        let user = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".comskip.ini")
        return FileManager.default.fileExists(atPath: user.path) ? user : defaultIni
    }
}

public enum Tools {
    public static func comskipArgs(input: URL, ini: URL, outputDir: URL) -> [String] {
        ["--ini=\(ini.path)", "--output=\(outputDir.path)", input.path]
    }

    /// The ini we hand comskip. comskip takes the FIRST occurrence of each setting
    /// (it uses strstr on the whole file), so overrides and `output_edl=1` go on top.
    public static func iniContents(base: String, overrides: [String] = []) -> String {
        (overrides + ["output_edl=1"]).map { $0 + "\n" }.joined() + base
    }

    /// Extracts one kept piece. Seeks to just before the piece, then trims on the output side,
    /// so video and audio both begin at `segment.start` in every container. Without `encoder`
    /// the video is copied, and `segment.start` must be a keyframe time.
    static func segmentArgs(input: URL, segment: TimeRange, keyframe: Double?, encoder: [String]?, output: URL) -> [String] {
        var args = ["-nostdin", "-hide_banner", "-y"]
        let start = max(0, segment.start)
        let trimsStart = start > 0.02
        let seek = trimsStart ? max(0, min(start - 2, (keyframe ?? start - 10) - 1)) : 0
        if seek > 0 { args += ["-ss", fmt(seek)] }
        args += ["-i", input.path]
        // A copy starts at the first keyframe at or after the trim point. Aim slightly early: in .ts files
        // ffmpeg's clock differs from ffprobe's by a few hundredths, and missing it loses a whole GOP.
        let trim = max(0, start - seek - (encoder == nil ? 0.1 : 0))
        if trimsStart { args += ["-ss", fmt(trim)] }
        args += ["-t", fmt(segment.end - (trimsStart ? seek + trim : 0)),
                 "-map", "0:V?", "-map", "0:a?", "-map", "0:s?", "-c", "copy", "-copypriorss", "0"]
        if let encoder { args += encoder }
        return args + ["-avoid_negative_ts", "make_zero", output.path]
    }

    /// Input list for ffmpeg's concat demuxer.
    public static func concatList(parts: [URL]) -> String {
        parts.map { "file '\($0.path.replacingOccurrences(of: "'", with: "'\\''"))'\n" }.joined()
    }

    public static func joinArgs(concatList: URL, output: URL) -> [String] {
        ["-nostdin", "-hide_banner", "-y", "-f", "concat", "-safe", "0",
         "-i", concatList.path, "-map", "0", "-c", "copy", output.path]
    }

    static func probeArgs(input: URL) -> [String] {
        ["-v", "error", "-select_streams", "V:0", "-show_entries",
         "format=duration,start_time,bit_rate:stream=codec_name,pix_fmt,bit_rate,field_order", "-of", "flat", input.path]
    }

    /// Lists video packets in the stretch before each time, in the file's own timestamps.
    static func keyframeArgs(input: URL, before times: [Double], startTime: Double) -> [String] {
        let intervals = times.map { "\(fmt(startTime + max(0, $0 - Cutting.lookBack)))%\(fmt(startTime + $0 + 0.5))" }
        return ["-v", "error", "-select_streams", "V:0", "-show_entries", "packet=pts_time,flags",
                "-read_intervals", intervals.joined(separator: ","), "-of", "csv=p=0", input.path]
    }

    static func parseKeyframes(_ lines: [String], startTime: Double) -> [Double] {
        lines.compactMap { line in
            let f = line.split(separator: ",")
            guard f.count >= 2, f[1].contains("K"), let t = Double(f[0]) else { return nil }
            return t - startTime
        }
    }

    static func fmt(_ t: Double) -> String { String(format: "%.3f", t) }
}
