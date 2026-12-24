#if os(macOS)
import Darwin
import Foundation

/// Session-only. A new complete scan replaces the previous folder's entries.
/// Never used as authorization to write a file or restore a backup.
nonisolated struct TagScanCache {
    struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds, modifiedNanos, changedSeconds, changedNanos: Int

        static func read(_ url: URL, on device: dev_t?) -> Stamp? {
            guard let device else { return nil }
            var value = stat()
            guard url.withUnsafeFileSystemRepresentation({ path in
                guard let path else { return false }
                return lstat(path, &value) == 0
            }), value.st_dev == device, value.st_mode & S_IFMT == S_IFREG,
               value.st_ctimespec.tv_nsec != 0 else { return nil }
            return Stamp(device: device, inode: value.st_ino, size: value.st_size,
                         modifiedSeconds: value.st_mtimespec.tv_sec, modifiedNanos: value.st_mtimespec.tv_nsec,
                         changedSeconds: value.st_ctimespec.tv_sec, changedNanos: value.st_ctimespec.tv_nsec)
        }
    }

    struct Entry {
        let stamp: Stamp
        let snapshot: TagFileSnapshot
    }

    let root: URL
    let device: dev_t?
    var entries: [String: Entry] = [:]
    var sorted: [TagFileSnapshot] = []
    var issues: [TagEditorIssue] = []
    var albumIDs: [String: String] = [:]

    init(folder: URL) {
        root = folder.standardizedFileURL
        // Avoid trusting network attributes or coarse timestamps. Descendant
        // mount points on a different device also take the full verification path.
        if (try? root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true,
           let attributes = try? FileManager.default.attributesOfItem(atPath: root.path),
           let number = attributes[.systemNumber] as? NSNumber {
            device = number.int32Value
        } else {
            device = nil
        }
    }

    func matching(_ file: TagFileSnapshot) -> Bool {
        guard let entry = entries[file.url.path], entry.snapshot.contentHash == file.contentHash else { return false }
        return Stamp.read(file.url, on: device) == entry.stamp
    }
}
#endif
