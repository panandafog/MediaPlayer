#if os(macOS)
import Foundation
import Testing
@testable import PlayerApp

struct TagEditorCacheTests {
    @Test func refreshReusesOnlyUnchangedFilesAndRebuildsIssues() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let folder = library.music.appendingPathComponent("Duplicates")
        let service = TagEditorFileService()
        let first = try await service.scan(folder: folder, library: nil) { _ in }
        #expect(first.reusedFileCount == 0)
        let second = try await service.scan(folder: folder, library: nil) { _ in }
        #expect(second.reusedFileCount == 4)
        #expect(second.albumIDs == first.albumIDs)
        #expect(second.issues.map(\.id) == first.issues.map(\.id))
        let manager = FileManager.default
        let added = folder.appendingPathComponent("added.flac")
        try manager.copyItem(at: library.music.appendingPathComponent("Credits/structured.flac"), to: added)
        try manager.moveItem(at: folder.appendingPathComponent("candidate.mp3"), to: folder.appendingPathComponent("moved.mp3"))
        try manager.removeItem(at: folder.appendingPathComponent("exact-copy.mp3"))
        let updated = try await service.scan(folder: folder, library: nil) { _ in }
        #expect(updated.reusedFileCount == 2)
        #expect(Set(updated.files.map(\.url.lastPathComponent)) == ["exact.mp3", "moved.mp3", "extended.mp3", "added.flac"])
        #expect(updated.issues.first { $0.kind == .possibleDuplicates }?.fileIDs.count == 2)
        let forced = try await service.scan(folder: folder, library: nil, forceReload: true) { _ in }
        #expect(forced.reusedFileCount == 0)
        #expect(forced.albumIDs == updated.albumIDs)
        #expect(Set(forced.issues.map(\.id)) == Set(updated.issues.map(\.id)))
        #expect(forced.files.map(\.contentHash) == updated.files.map(\.contentHash))
    }

    @Test func restoredModificationDateDoesNotConcealAudioReplacement() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let folder = library.music.appendingPathComponent("Duplicates")
        let url = folder.appendingPathComponent("exact.mp3")
        let manager = FileManager.default
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try manager.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let service = TagEditorFileService()
        let first = try await service.scan(folder: folder, library: nil) { _ in }
        let warm = try await service.scan(folder: folder, library: nil) { _ in }
        #expect(warm.reusedFileCount == 4)
        let old = try #require(first.files.first { $0.url.lastPathComponent == "exact.mp3" })
        let external = try Data(contentsOf: folder.appendingPathComponent("candidate.mp3"))
        try external.write(to: url)
        try manager.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        await #expect(throws: TagEditorError.self) {
            try await service.identicalFiles(warm.files, folder: folder) { _ in }
        }
        let edits = try TagEditPlan.make(files: [old], replacements: [.title: ["Stale"]])
        let history = TagEditorHistory(directory: library.history)
        await #expect(throws: TagEditorError.self) { try await history.apply(edits, folder: folder) { _ in } }
        #expect(try Data(contentsOf: url) == external)
        let refreshed = try await service.scan(folder: folder, library: nil) { _ in }
        #expect(refreshed.reusedFileCount == 3)
        let new = try #require(refreshed.files.first { $0.id == old.id })
        #expect(new.modified == old.modified && new.size == old.size)
        #expect(new.contentHash != old.contentHash)
        #expect(try TagFileIO.digest(url) == new.contentHash)
    }

    @Test func failedAndCancelledScansDoNotPublishPartialCaches() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let folder = library.music.appendingPathComponent("Duplicates")
        let service = TagEditorFileService()
        let first = try await service.scan(folder: folder, library: nil) { _ in }
        let aborted = Task {
            try await service.scan(folder: folder, library: nil, forceReload: true) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await aborted.value }
        let again = try await service.scan(folder: folder, library: nil) { _ in }
        #expect(again.reusedFileCount == first.files.count)
        let subset = TagLibraryLocations(folder: folder, files: [first.files[0].url], unavailableCount: 1)
        let filtered = try await service.scan(folder: folder, library: subset) { _ in }
        #expect(filtered.files.count == 1 && filtered.reusedFileCount == 1)
        #expect(filtered.excludedLibraryItems == 1)
        #expect(!filtered.issues.contains { $0.kind == .possibleDuplicates })
        let restored = try await service.scan(folder: folder, library: nil) { _ in }
        #expect(restored.reusedFileCount == 1)
        #expect(restored.files.count == 4)
        let broken = folder.appendingPathComponent("broken.mp3")
        try Data([0]).write(to: broken)
        let damaged = try await service.scan(folder: folder, library: nil) { _ in }
        #expect(damaged.issues.contains { $0.kind == .unreadable })
        try Data(contentsOf: first.files[0].url).write(to: broken)
        let repaired = try await service.scan(folder: folder, library: nil) { _ in }
        #expect(repaired.files.count == 5 && repaired.reusedFileCount == 4)
        #expect(!repaired.issues.contains { $0.kind == .unreadable })
    }

    @Test func artworkIsDeferredAndHistoryKeepsBothThumbnails() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let folder = library.music.appendingPathComponent("Credits")
        let service = TagEditorFileService()
        let history = TagEditorHistory(directory: library.history)
        let initial = try await service.scan(folder: folder, library: nil) { _ in }
        let track = try #require(initial.files.first { $0.artworkCount == 2 })
        #expect(track.artworkThumbnail == nil)
        let front = try #require(await service.thumbnail(for: track))
        let back = try Data(contentsOf: library.root.appendingPathComponent("Artwork/back.png"))
        let artwork = TagArtworkEdit(data: back, mimeType: "image/png")
        let edits = try TagEditPlan.make(files: [track], replacements: [:], artwork: artwork)
        try await history.apply(edits, folder: folder) { _ in }
        let updated = try await service.scan(folder: folder, library: nil) { _ in }
        #expect(updated.reusedFileCount == 1)
        let saved = try #require(updated.files.first { $0.id == track.id },
                                 "Missing \(track.id), found \(updated.files.map(\.id)), issues \(updated.issues.map(\.detail))")
        let thumbnail = try #require(await service.thumbnail(for: saved))
        #expect(thumbnail == TagFileIO.thumbnail(back) && thumbnail != front)
        let operation = try #require(try await history.operations().first)
        #expect(operation.files.first?.before.artworkThumbnail == front)
        #expect(operation.files.first?.after.artworkThumbnail == thumbnail)
        try await history.undo(operation) { _ in }
        let restored = try await service.scan(folder: folder, library: nil) { _ in }
        let original = try #require(restored.files.first { $0.id == track.id })
        #expect(await service.thumbnail(for: original) == front)
        try library.verifyChecksums()
    }
}
#endif
