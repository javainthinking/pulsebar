import Foundation

struct VolumeInfo: Identifiable, Equatable {
    let id: String          // mount path
    let name: String
    let total: Int64
    let available: Int64    // what Finder calls "available" (includes purgeable space)
    let isRoot: Bool
    let isInternal: Bool

    var used: Int64 { max(total - available, 0) }
    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

enum StorageReader {
    private static let keys: [URLResourceKey] = [
        .volumeNameKey, .volumeTotalCapacityKey,
        .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        .volumeIsInternalKey, .volumeIsBrowsableKey, .volumeIsReadOnlyKey, .volumeIsRootFileSystemKey, .volumeIsLocalKey,
    ]

    /// Local, user-visible volumes: the startup disk first, then external disks.
    static func read() -> [VolumeInfo] {
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) else { return [] }
        var out: [VolumeInfo] = []
        for url in urls {
            let path = url.path
            if path.hasPrefix("/System/Volumes") || path.hasPrefix("/Library/Developer") { continue }
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            guard v.volumeIsBrowsable ?? true, v.volumeIsLocal ?? true else { continue }
            let isRoot = v.volumeIsRootFileSystem ?? (path == "/")
            // Mounted .dmg installers are read-only; the startup disk's system volume is too, so keep it.
            if !isRoot && (v.volumeIsReadOnly ?? false) { continue }
            let total = Int64(v.volumeTotalCapacity ?? 0)
            guard total > 0 else { continue }
            var available = v.volumeAvailableCapacityForImportantUsage ?? 0
            if available <= 0 { available = Int64(v.volumeAvailableCapacity ?? 0) }
            out.append(VolumeInfo(
                id: path,
                name: v.volumeName ?? url.lastPathComponent,
                total: total,
                available: available,
                isRoot: isRoot,
                isInternal: v.volumeIsInternal ?? false))
        }
        return out.sorted { a, b in a.isRoot != b.isRoot ? a.isRoot : a.name < b.name }
    }
}

enum Bytes {
    private static let full: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file   // decimal units, same as Finder
        return f
    }()

    static func string(_ n: Int64) -> String { full.string(fromByteCount: n) }

    /// Compact form for the menu bar: "228G", "1.2T", "512M".
    static func short(_ n: Int64) -> String {
        let gb = Double(n) / 1_000_000_000
        if gb >= 1000 { return String(format: "%.1fT", gb / 1000) }
        if gb >= 10 { return String(format: "%.0fG", gb) }
        if gb >= 1 { return String(format: "%.1fG", gb) }
        return String(format: "%.0fM", Double(n) / 1_000_000)
    }
}
