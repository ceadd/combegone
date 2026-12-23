import Foundation

/// What ffprobe says about a recording, as far as cutting needs to know.
public struct MediaInfo: Equatable, Sendable {
    public var duration: Double
    public var startTime = 0.0
    public var bitRate: Int?
    public var videoCodec: String?
    public var pixelFormat = ""
    public var fieldOrder = ""

    var isTenBit: Bool { pixelFormat.contains("10") }
    var isInterlaced: Bool { ["tt", "bb", "tb", "bt"].contains(fieldOrder) }

    /// Parses `ffprobe -of flat` output (key="value" lines).
    static func parse(_ lines: [String]) -> MediaInfo? {
        var v: [String: String] = [:]
        for line in lines {
            guard let eq = line.firstIndex(of: "=") else { continue }
            v[String(line[..<eq])] = line[line.index(after: eq)...].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        }
        guard let d = v["format.duration"].flatMap(Double.init), d > 0, d.isFinite else { return nil }
        var info = MediaInfo(duration: d)
        info.startTime = v["format.start_time"].flatMap(Double.init) ?? 0
        info.bitRate = v["streams.stream.0.bit_rate"].flatMap(Int.init) ?? v["format.bit_rate"].flatMap(Int.init)
        info.videoCodec = v["streams.stream.0.codec_name"]
        info.pixelFormat = v["streams.stream.0.pix_fmt"] ?? ""
        info.fieldOrder = v["streams.stream.0.field_order"] ?? ""
        return info
    }
}

/// How to treat the start of each kept piece, where the video may not have a keyframe.
public enum CutMode: String, CaseIterable, Sendable {
    /// Copy without re-encoding when keyframes are close enough, otherwise cut exactly.
    case automatic
    /// Never re-encode; pieces start at the keyframe before the cut (some ad may remain).
    case lossless
    /// Always re-encode the video for frame-exact cuts.
    case exact
}

public enum Cutting {
    /// In automatic mode, up to this many seconds of leftover ad per cut is accepted to stay lossless.
    static let acceptableLeftover = 1.0
    static let lookBack = 30.0

    /// The last keyframe at or before `time`.
    static func keyframe(before time: Double, in keyframes: [Double]) -> Double? {
        keyframes.filter { $0 <= time + 0.02 && $0 >= time - Cutting.lookBack - 1 }.max()
    }

    static func needsExact(mode: CutMode, keep: [TimeRange], keyframes: [Double]) -> Bool {
        switch mode {
        case .exact: return true
        case .lossless: return false
        case .automatic:
            return keep.contains { seg in
                guard seg.start > 0.02 else { return false }
                guard let k = keyframe(before: seg.start, in: keyframes) else { return true }
                return seg.start - k > acceptableLeftover
            }
        }
    }

    /// Encoder settings that keep the recording's own codec where possible; nil if there isn't a suitable one.
    static func encoderArgs(for info: MediaInfo, ext: String) -> [String]? {
        let ext = ext.lowercased()
        guard let codec = info.videoCodec, ext != "webm" else { return nil }
        let rate = max(500_000, Int(Double(info.bitRate ?? 6_000_000) * 1.1))
        let common = ["-b:v", String(rate), "-g", "120"]
        let deinterlace = info.isInterlaced ? ["-vf", "bwdif=mode=send_frame:deint=interlaced"] : []
        let hvc1 = ["mp4", "m4v", "mov"].contains(ext) ? ["-tag:v", "hvc1"] : []
        let hevc = ["-c:v", "hevc_videotoolbox", "-allow_sw", "1"] + common + hvc1 + deinterlace
            + (info.isTenBit ? ["-profile:v", "main10", "-pix_fmt", "p010le"] : ["-pix_fmt", "yuv420p"])
        switch codec {
        case "h264" where !info.isTenBit:
            return ["-c:v", "h264_videotoolbox", "-allow_sw", "1"] + common + deinterlace + ["-pix_fmt", "yuv420p"]
        case "h264", "hevc", "av1", "vp9":
            return hevc
        case "mpeg2video":
            return ["-c:v", "mpeg2video", "-b:v", String(rate), "-g", "15"] + (info.isInterlaced ? ["-flags", "+ilme+ildct"] : [])
        case "mpeg4":
            return ["-c:v", "mpeg4", "-b:v", String(rate), "-g", "120"]
        default:
            return nil
        }
    }
}

/// Decides whether comskip's answer is believable enough to act on.
enum Plausibility {
    static let retryFraction = 0.45
    static let retrySingleCut = 300.0
    static let warnFraction = 0.5

    static func looksWrong(_ cuts: [TimeRange], duration: Double) -> Bool {
        removed(cuts) > duration * retryFraction || cuts.contains { $0.length > retrySingleCut }
    }
    static func tooMuch(_ cuts: [TimeRange], duration: Double) -> Bool { removed(cuts) > duration * warnFraction }
    private static func removed(_ cuts: [TimeRange]) -> Double { cuts.reduce(0) { $0 + $1.length } }
}

/// Size and date of a file, to notice a recording that is still being written.
struct FileStamp: Equatable {
    var size: Int?
    var modified: Date?
    init(_ url: URL) {
        let a = try? FileManager.default.attributesOfItem(atPath: url.path)
        size = (a?[.size] as? NSNumber)?.intValue
        modified = a?[.modificationDate] as? Date
    }
}
