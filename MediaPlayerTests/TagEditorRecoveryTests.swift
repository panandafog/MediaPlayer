#if os(macOS)
import Foundation
import Testing
@testable import PlayerApp

struct TagEditorRecoveryTests {
    private func albumEdits(_ library: TagEditorFixtureLibrary) throws -> [TagFileEdit] {
        let tracks = try library.snapshots().filter { $0.album == "Signal Garden" }
        try #require(tracks.count == 3)
        return try TagEditPlan.make(files: tracks, replacements: [.album: ["Updated"]])
    }

    @Test func readOnlyTrackStopsEntireBatchBeforeReplacement() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let edits = try albumEdits(library)
        let locked = edits[1].original.url
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: locked.path)
        let store = TagEditorHistory(directory: library.history)
        let error = await #expect(throws: TagEditorError.self) {
            try await store.apply(edits, folder: library.music) { _ in }
        }
        #expect(error?.localizedDescription.contains("read-only") == true)
        #expect(try await store.operations().isEmpty)
        try library.verifyChecksums()
    }

    @Test(arguments: [true, false])
    func changedAudioWithIdenticalTagsAndSizeInvalidatesPreview(preserveDate: Bool) async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let url = library.music.appendingPathComponent("Duplicates/exact.mp3")
        let other = library.music.appendingPathComponent("Duplicates/candidate.mp3")
        // Use an exactly representable timestamp even on volumes with coarse resolution.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: url.path)
        let original = try TagFileIO.read(url)
        let edits = try TagEditPlan.make(files: [original], replacements: [.title: ["Stale"]])
        let external = try Data(contentsOf: other)
        let modified = try #require(original.modified)
        try external.write(to: url)
        let date = preserveDate ? modified : modified.addingTimeInterval(60)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let replacement = try TagFileIO.read(url)
        #expect(original.size == replacement.size)
        #expect(original.properties == replacement.properties)
        #expect(replacement.modified == date)
        #expect(original.contentHash != replacement.contentHash)
        let store = TagEditorHistory(directory: library.history)
        let error = await #expect(throws: TagEditorError.self) {
            try await store.apply(edits, folder: library.music) { _ in }
        }
        #expect(error?.localizedDescription.contains("changed since it was loaded") == true)
        #expect(try Data(contentsOf: url) == external)
        #expect(try await store.operations().isEmpty)
    }

    @Test(arguments: [true, false])
    func checksBothVolumesBeforeCreatingBackups(historyFull: Bool) async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let edits = try albumEdits(library)
        let store = TagEditorHistory(directory: library.history, diskSpace: { url in
            let history = url == library.history
            return .init(id: history ? 1 : 2, available: history == historyFull ? 1 : 1_000_000_000)
        }, copyFile: { _, _ in Issue.record("No copies should start before preflight succeeds.") })
        let error = await #expect(throws: TagEditorError.self) {
            try await store.apply(edits, folder: library.music) { _ in }
        }
        #expect(error?.localizedDescription.contains("Not enough disk space") == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: library.history.path).isEmpty)
        try library.verifyChecksums()
    }

    @Test func sharedVolumeCombinesStagingAndSourceSpace() throws {
        var space = TagDiskSpace { _ in .init(id: 1, available: 100) }
        let path = FileManager.default.temporaryDirectory
        try space.reserve(at: path, retained: 60)
        try space.replacement(at: path, from: 30, to: 35)
        try space.replacement(at: path, from: 30, to: 35)
        try space.check() // Only one temporary replacement coexists with the two increases.
        try space.reserve(at: path, retained: 1)
        #expect(throws: TagEditorError.self) { try space.check() }
    }

    @Test func capacityDropAfterStagingDoesNotReplaceAnySource() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let edits = try albumEdits(library)
        let store = TagEditorHistory(directory: library.history, diskSpace: { _ in
            let staged = try !FileManager.default.contentsOfDirectory(atPath: library.history.path).isEmpty
            return .init(id: 1, available: staged ? 0 : 1_000_000_000)
        }, copyFile: { from, to in
            #expect(to.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == library.history.standardizedFileURL.path)
            try FileManager.default.copyItem(at: from, to: to)
        })
        let error = await #expect(throws: TagEditorError.self) {
            try await store.apply(edits, folder: library.music) { _ in }
        }
        #expect(error?.localizedDescription.contains("Not enough disk space") == true)
        #expect(try await store.operations().isEmpty)
        try library.verifyChecksums()
    }

    @Test func insufficientSpacePreservesAppliedHistoryUntilUndoCanRetry() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let store = TagEditorHistory(directory: library.history)
        try await store.apply(albumEdits(library), folder: library.music) { _ in }
        let operation = try #require(try await store.operations().first)
        let full = TagEditorHistory(directory: library.history, diskSpace: { _ in .init(id: 1, available: 0) })
        await #expect(throws: TagEditorError.self) { try await full.undo(operation) { _ in } }
        #expect(try await store.operations().first?.status == .applied)
        for file in operation.files { #expect(try TagFileIO.digest(file.url) == file.afterHash) }
        try await store.undo(operation) { _ in }
        try library.verifyChecksums()
    }

    @Test func differentAudioInWorkingCopyNeverReplacesTheOriginal() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let original = try TagFileIO.read(library.music.appendingPathComponent("Duplicates/exact.mp3"))
        let other = library.music.appendingPathComponent("Duplicates/candidate.mp3")
        let edits = try TagEditPlan.make(files: [original], replacements: [.title: ["Proposed"]])
        let store = TagEditorHistory(directory: library.history, copyFile: { from, to in
            try FileManager.default.copyItem(at: to.lastPathComponent == "0-edited.mp3" ? other : from, to: to)
        })
        let failure = await #expect(throws: TagEditorError.self) {
            try await store.apply(edits, folder: library.music) { _ in }
        }
        #expect(failure?.localizedDescription.contains("working copy") == true)
        try library.verifyChecksums()
    }

    @Test func historyWithoutSnapshotFingerprintsCanStillUndo() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let store = TagEditorHistory(directory: library.history)
        try await store.apply(albumEdits(library), folder: library.music) { _ in }
        let operation = try #require(try await store.operations().first)
        let path = library.history.appendingPathComponent(operation.id.uuidString).appendingPathComponent("operation.json")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
        var files = try #require(json["files"] as? [[String: Any]])
        for index in files.indices {
            for key in ["before", "after"] {
                var snapshot = try #require(files[index][key] as? [String: Any])
                snapshot.removeValue(forKey: "contentHash")
                files[index][key] = snapshot
            }
        }
        json["files"] = files
        try JSONSerialization.data(withJSONObject: json).write(to: path, options: .atomic)
        let reopened = TagEditorHistory(directory: library.history)
        let legacy = try #require(try await reopened.operations().first)
        #expect(legacy.files.allSatisfy { $0.before.contentHash == nil && $0.after.contentHash == nil })
        try await reopened.undo(legacy) { _ in }
        try library.verifyChecksums()
    }

    @Test func noSpaceWhileBackingUpNeverTouchesOriginals() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let edits = try albumEdits(library)
        let store = TagEditorHistory(directory: library.history, copyFile: { from, to in
            if from.standardizedFileURL.path == edits[1].id { throw CocoaError(.fileWriteOutOfSpace) }
            try FileManager.default.copyItem(at: from, to: to)
        })
        let error = await #expect(throws: TagEditorError.self) {
            try await store.apply(edits, folder: library.music) { _ in }
        }
        #expect(error?.localizedDescription.contains("disk space") == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: library.history.path).isEmpty)
        try library.verifyChecksums()
    }

    @Test(arguments: [false, true])
    func diskFullAfterFirstReplacementRecoversEvenIfRollbackAlsoFails(blockRollback: Bool) async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let edits = try albumEdits(library)
        let first = edits[0].original.url
        let second = edits[1].original.url
        let store = TagEditorHistory(directory: library.history, copyFile: { from, to in
            // Staging uses numbered private names. Replacement copies use the source filename.
            if to.lastPathComponent == second.lastPathComponent {
                #expect(try TagFileIO.read(first).album == "Updated")
                throw POSIXError(.ENOSPC)
            }
            if blockRollback && to.lastPathComponent == first.lastPathComponent &&
                from.lastPathComponent.contains("-original.") {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try FileManager.default.copyItem(at: from, to: to)
        })
        let error = await #expect(throws: TagEditorError.self) {
            try await store.apply(edits, folder: library.music) { _ in }
        }
        #expect(error?.localizedDescription.contains("disk space") == true)
        let reopened = TagEditorHistory(directory: library.history)
        let pending = try await reopened.operations()
        if blockRollback {
            let recovery = try #require(pending.first)
            #expect(recovery.status == .recovery)
            #expect(recovery.files.map(\.id) == [edits[0].id])
            #expect(try TagFileIO.read(first).album == "Updated")
            #expect(try TagFileIO.read(second).album == "Signal Garden")
            try await reopened.undo(recovery) { _ in }
        } else {
            #expect(pending.isEmpty)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: library.history.path).isEmpty)
        try library.verifyChecksums()
    }

    @Test func externalChangeDuringBatchIsNeverClaimedByRollback() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let edits = try albumEdits(library)
        let first = edits[0].original.url
        let second = edits[1].original.url
        let original = try Data(contentsOf: first)
        let external = try Data(contentsOf: second) + Data([1, 2, 3])
        let store = TagEditorHistory(directory: library.history)
        await #expect(throws: TagEditorError.self) {
            try await store.apply(edits, folder: library.music) { _ in
                if (try? TagFileIO.read(first).album) == "Updated" {
                    try? external.write(to: second)
                }
            }
        }
        #expect(try Data(contentsOf: first) == original)
        #expect(try Data(contentsOf: second) == external)
        #expect(try await store.operations().isEmpty)
    }

    @Test func cancelledBatchRollsBackInsideCancelledTask() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let edits = try albumEdits(library)
        let store = TagEditorHistory(directory: library.history)
        let task = Task {
            try await store.apply(edits, folder: library.music) { _ in
                if (try? TagFileIO.read(edits[0].original.url).album) == "Updated" {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(task.isCancelled)
        #expect(try await store.operations().isEmpty)
        try library.verifyChecksums()
    }

    @Test func corruptBackupBlocksEntireUndoUntilRepaired() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let edits = try albumEdits(library)
        let store = TagEditorHistory(directory: library.history)
        try await store.apply(edits, folder: library.music) { _ in }
        let history = try await store.operations()
        let operation = try #require(history.first)
        let backup = library.history.appendingPathComponent(operation.id.uuidString)
            .appendingPathComponent(operation.files[0].backupName)
        let intact = try Data(contentsOf: backup)
        try Data([0]).write(to: backup)
        await #expect(throws: TagEditorError.self) { try await store.undo(operation) { _ in } }
        for file in operation.files {
            #expect(try TagFileIO.digest(file.url) == file.afterHash)
        }
        #expect(try await store.operations().first?.status == .applied)
        try intact.write(to: backup)
        try await store.undo(operation) { _ in }
        try library.verifyChecksums()
    }

    @Test func interruptedMixedBatchRestoresOnlyChangedFilesAfterRelaunch() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let edits = try albumEdits(library)
        let store = TagEditorHistory(directory: library.history)
        try await store.apply(edits, folder: library.music) { _ in }
        let history = try await store.operations()
        var operation = try #require(history.first)
        let folder = library.history.appendingPathComponent(operation.id.uuidString)
        // Recreate the disk state left by termination after the first atomic replacement.
        for file in operation.files.dropFirst() {
            try Data(contentsOf: folder.appendingPathComponent(file.backupName)).write(to: file.url)
        }
        operation.status = .applying
        try JSONEncoder().encode(operation).write(to: folder.appendingPathComponent("operation.json"), options: .atomic)

        let changed = edits[0].original.url
        let reopened = TagEditorHistory(directory: library.history, copyFile: { from, to in
            #expect(to.lastPathComponent == changed.lastPathComponent)
            try FileManager.default.copyItem(at: from, to: to)
        })
        let pending = try await reopened.operations()
        let recovery = try #require(pending.first)
        #expect(recovery.requiresRecovery)
        try await reopened.undo(recovery) { _ in }
        #expect(try await reopened.operations().isEmpty)
        try library.verifyChecksums()
    }

    @Test func incompleteRestoreCopyNeverReplacesTheSource() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let edits = try albumEdits(library)
        let store = TagEditorHistory(directory: library.history)
        try await store.apply(edits, folder: library.music) { _ in }
        let history = try await store.operations()
        let operation = try #require(history.first)
        let affected = operation.files[1]
        let failing = TagEditorHistory(directory: library.history, copyFile: { from, to in
            if to.lastPathComponent == affected.url.lastPathComponent {
                try Data([1]).write(to: to)
            } else {
                try FileManager.default.copyItem(at: from, to: to)
            }
        })
        await #expect(throws: TagEditorError.self) { try await failing.undo(operation) { _ in } }
        #expect(try TagFileIO.digest(affected.url) == affected.afterHash)
        let pending = try await store.operations()
        let recovery = try #require(pending.first)
        #expect(recovery.status == .recovery)
        try await store.undo(recovery) { _ in }
        try library.verifyChecksums()
    }

    @Test func damagedRecordDoesNotBlockAnotherUndoOrDeleteBackups() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let edits = try albumEdits(library)
        let store = TagEditorHistory(directory: library.history)
        try await store.apply([edits[0]], folder: library.music) { _ in }
        let history = try await store.operations()
        let damaged = try #require(history.first)
        let folder = library.history.appendingPathComponent(damaged.id.uuidString)
        let manifest = folder.appendingPathComponent("operation.json")
        let valid = try Data(contentsOf: manifest)
        let invalid = Data(valid.prefix(12))
        try invalid.write(to: manifest, options: .atomic)
        try await store.apply([edits[1]], folder: library.music) { _ in }
        let reopened = TagEditorHistory(directory: library.history)
        let result = try await reopened.load()
        #expect(result.unreadable.map { $0.standardizedFileURL.path } == [folder.standardizedFileURL.path])
        #expect(result.operations.count == 1)
        let healthy = try #require(result.operations.first)
        try await reopened.undo(healthy) { _ in }
        #expect(try Data(contentsOf: manifest) == invalid)
        #expect(try TagFileIO.read(edits[0].original.url).album == "Updated")
        try valid.write(to: manifest, options: .atomic)
        try await reopened.undo(damaged) { _ in }
        try library.verifyChecksums()
    }
}
#endif
