#if os(macOS)
import Foundation

/// Estimate peak use per filesystem. Backups and staged edits coexist, but
/// coordinated replacement only creates one temporary file at a time.
nonisolated struct TagDiskSpace {
    struct Volume: Sendable {
        let id: UInt64
        let available: Int64

        static func read(_ url: URL) throws -> Self {
            let values = try FileManager.default.attributesOfFileSystem(forPath: url.path)
            guard let number = values[.systemNumber] as? NSNumber,
                  let free = values[.systemFreeSize] as? NSNumber else {
                throw TagEditorError.message("Could not check free disk space at \(url.path).")
            }
            return Self(id: number.uint64Value, available: free.int64Value)
        }
    }

    typealias Probe = @Sendable (URL) throws -> Volume
    private struct Budget {
        let location: URL
        var available: Int64
        var retained: Int64 = 0
        var temporary: Int64 = 0
    }

    private let probe: Probe
    private var budgets: [UInt64: Budget] = [:]

    init(probe: @escaping Probe) { self.probe = probe }

    mutating func reserve(at url: URL, retained: Int64, temporary: Int64 = 0) throws {
        let volume = try probe(url)
        var budget = budgets[volume.id] ?? Budget(location: url, available: volume.available)
        budget.available = min(budget.available, volume.available)
        budget.retained += retained
        budget.temporary = max(budget.temporary, temporary)
        budgets[volume.id] = budget
    }

    mutating func replacement(at url: URL, from original: Int64, to updated: Int64) throws {
        // Account for cumulative growth and enough scratch space for a rollback.
        try reserve(at: url, retained: max(0, updated - original), temporary: original)
    }

    func check() throws {
        for budget in budgets.values {
            let required = budget.retained + budget.temporary
            guard budget.available < required else { continue }
            let need = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
            let free = ByteCountFormatter.string(fromByteCount: budget.available, countStyle: .file)
            throw TagEditorError.message("Not enough disk space at \(budget.location.path). Estimated requirement: \(need). Available: \(free). No source files were changed.")
        }
    }

    static func checkStaging(_ edits: [TagFileEdit], history: URL, probe: @escaping Probe) throws {
        var space = Self(probe: probe)
        var staging: Int64 = 0
        var scratch: Int64 = 0
        for edit in edits {
            try Task.checkCancellation()
            let size = edit.original.size
            let cover = Int64(edit.artwork?.data?.count ?? 0)
            let text = edit.changes.flatMap(\.after).reduce(Int64(0)) { $0 + Int64($1.utf8.count) }
            // Allow for UTF-16, base64 artwork, tag padding and the history journal.
            let growth = 2 * text + (cover * 4 + 2) / 3 + 4096
            let thumbnail = Int64(edit.original.artworkThumbnail?.count ?? 0)
            let journal = 16384 + 4 * (text + thumbnail)
            staging += 2 * size + growth + journal
            // Legacy MP3 tag normalization can require one extra staged file.
            if edit.original.url.pathExtension.lowercased() == "mp3" {
                scratch = max(scratch, size + 16)
            }
            try space.replacement(at: edit.original.url, from: size, to: size + growth)
        }
        try space.reserve(at: history, retained: staging, temporary: scratch)
        try space.check()
    }
}
#endif
