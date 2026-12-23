import Foundation

public enum OutputNaming {
    /// Cuts a name to fit the file system's 255-byte limit without splitting a character.
    static func shortened(_ name: String, toBytes limit: Int) -> String {
        var s = name
        while s.utf8.count > max(limit, 1) { s.removeLast() }
        return s
    }

    /// `<name> (no ads).<ext>` next to the input, adding a number instead of overwriting.
    public static func outputURL(for input: URL,
                                 fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let dir = input.deletingLastPathComponent()
        let ext = input.pathExtension
        let base = input.deletingPathExtension().lastPathComponent
        var n = 1
        while true {
            let tag = n == 1 ? "(no ads)" : "(no ads \(n))"
            let room = 255 - tag.utf8.count - 1 - (ext.isEmpty ? 0 : ext.utf8.count + 1)
            var url = dir.appendingPathComponent("\(shortened(base, toBytes: room)) \(tag)")
            if !ext.isEmpty { url = url.appendingPathExtension(ext) }
            if !fileExists(url) { return url }
            n += 1
        }
    }
}
