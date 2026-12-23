import Foundation

/// Temporary files the app is using right now, so they can be deleted on quit.
public final class TempRegistry: @unchecked Sendable {
    public static let shared = TempRegistry()
    private let lock = NSLock()
    private var paths: Set<URL> = []

    func add(_ url: URL) { lock.lock(); paths.insert(url); lock.unlock() }
    func remove(_ url: URL) { lock.lock(); paths.remove(url); lock.unlock() }

    public func removeAll() {
        lock.lock(); let all = paths; paths.removeAll(); lock.unlock()
        for url in all { try? FileManager.default.removeItem(at: url) }
    }
}

public enum TempCleanup {
    /// Work folders carry the process ID, so another running copy of the app knows to leave them alone.
    static func name(for id: UUID, kind: String = "") -> String {
        "combegone-\(kind)\(ProcessInfo.processInfo.processIdentifier)-\(id.uuidString)"
    }

    /// Deletes "combegone-*" folders left in the temp directory by a crash or force-quit.
    /// Skips folders of copies that are still running, and anything recent without a usable owner
    /// (older versions didn't record one, and an update may be mid-install).
    @discardableResult
    public static func removeLeftovers(in dir: URL = FileManager.default.temporaryDirectory, now: Date = Date()) -> Int {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return 0 }
        var removed = 0
        for item in items where item.lastPathComponent.hasPrefix("combegone-") {
            let isUpdate = item.lastPathComponent.hasPrefix("combegone-update-")
            let fields = item.lastPathComponent.dropFirst(isUpdate ? 17 : 10).split(separator: "-")
            let owner = fields.count == 6 ? fields.first.flatMap { pid_t($0) } : nil
            if let owner, isRunning(owner) { continue }
            let changed = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let age = now.timeIntervalSince(changed)
            if owner == nil, age < 24 * 3600 { continue }
            if isUpdate, age < 600 { continue }
            if (try? fm.removeItem(at: item)) != nil { removed += 1 }
        }
        return removed
    }

    static func isRunning(_ pid: pid_t) -> Bool { pid > 0 && (kill(pid, 0) == 0 || errno == EPERM) }
}

/// Checks that can fail in seconds instead of after minutes of processing.
public enum Preflight {
    public static func check(input: URL, tempDir: URL) throws {
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: input.path) else {
            throw ProcessError(message: "ComBeGone can't read this file.")
        }
        let folder = input.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: folder.path) else {
            throw ProcessError(message: "ComBeGone can't save into “\(folder.lastPathComponent)”. Move the recording to a folder you can write to, like Movies.")
        }
        let size = Int64((try? input.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        // Needs room for the cut pieces (temp) and the joined result (next to the recording).
        let need = size + size / 10
        let tempFree = freeSpace(tempDir), outFree = freeSpace(folder)
        let sameVolume = volumeID(tempDir).map { id in volumeID(folder).map { $0.isEqual(id) } ?? false } ?? false
        let ok = sameVolume ? (tempFree ?? .max) >= need * 2
                            : (tempFree ?? .max) >= need && (outFree ?? .max) >= need
        guard ok else {
            let gb = { (b: Int64) in String(format: "%.1f GB", Double(b) / 1_000_000_000) }
            let free = min(tempFree ?? .max, outFree ?? .max)
            throw ProcessError(message: "Not enough free disk space: this file needs about \(gb(sameVolume ? need * 2 : need)), and only \(gb(free)) is free.")
        }
    }

    static func freeSpace(_ url: URL) -> Int64? {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = v?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return v?.volumeAvailableCapacity.map(Int64.init)
    }

    static func volumeID(_ url: URL) -> NSObjectProtocol? {
        (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObjectProtocol
    }
}
