import DiskArbitration
import Foundation

struct VolumeInfo: Identifiable, Equatable {
    let id: String          // mount path
    let name: String
    let total: Int64
    let available: Int64    // what Finder calls "available" (includes purgeable space)
    let isRoot: Bool
    let isInternal: Bool
    /// Where the free space comes from: APFS volumes in one container share it.
    /// nil for space that shouldn't be added up (read-only disks, disk images).
    let pool: String?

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
            // Hide mounted .dmg installers, but keep real read-only disks (e.g. NTFS drives).
            let readOnly = !isRoot && (v.volumeIsReadOnly ?? false)
            let image = !isRoot && isDiskImage(url)
            if readOnly && image { continue }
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
                isInternal: v.volumeIsInternal ?? false,
                pool: readOnly || image ? nil : pool(path)))
        }
        return out.sorted { a, b in a.isRoot != b.isRoot ? a.isRoot : a.name < b.name }
    }

    /// Free space across all writable disks, counting each APFS container once.
    static func totalAvailable(_ volumes: [VolumeInfo]) -> Int64 {
        var seen = Set<String>()
        return volumes.reduce(0) { sum, v in
            guard let pool = v.pool, seen.insert(pool).inserted else { return sum }
            return sum + v.available
        }
    }

    /// APFS: the container's disk ("/dev/disk3" for /dev/disk3s1s1). Others: the volume itself.
    private static func pool(_ path: String) -> String {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return path }
        let type = withUnsafeBytes(of: fs.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let device = withUnsafeBytes(of: fs.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard type == "apfs",
              let r = device.range(of: #"^/dev/disk\d+"#, options: .regularExpression) else { return path }
        return String(device[r])
    }

    private static func isDiskImage(_ url: URL) -> Bool {
        guard let session = DASessionCreate(nil),
              let disk = DADiskCreateFromVolumePath(nil, session, url as CFURL),
              let info = DADiskCopyDescription(disk) as? [String: Any] else { return false }
        return info[kDADiskDescriptionDeviceModelKey as String] as? String == "Disk Image"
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
