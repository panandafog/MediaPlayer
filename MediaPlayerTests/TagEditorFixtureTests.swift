#if os(macOS)
import AVFoundation
import CryptoKit
import Foundation
import Testing
@testable import PlayerApp

struct TagEditorFixtureTests {
    @Test @MainActor func onlyVisibleSelectionIsEditedAfterSearchAndNavigation() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let suite = "trackfold-selection-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TagEditorHistory(directory: library.history)
        let model = TagEditorModel(defaults: defaults, historyStore: store)
        model.setSource(.folder)
        try await model.selectFolder(library.music)
        let allIDs = Set(model.files.map(\.id))
        let first = try #require(model.files.first { $0.title == "First Light" })
        model.selection = allIDs
        model.searchText = "First Light"
        #expect(model.selection == [first.id])
        model.searchText = ""
        #expect(model.selectedFiles.map(\.id) == [first.id])
        model.path = [.issue(.possibleDuplicates)]
        #expect(model.selection.isEmpty)
        model.searchText = "candidate.mp3"
        model.selection = model.issueFileIDs(.possibleDuplicates)
        #expect(model.selectedFiles.map(\.url.lastPathComponent) == ["candidate.mp3"])
        model.path = []
        model.searchText = "First Light"
        model.selection = allIDs
        let edits = try TagEditPlan.make(files: model.selectedFiles, replacements: [.album: ["Visible only"]])
        try await model.apply(edits)
        model.cancelScan()
        let operation = try #require(model.history.first)
        #expect(operation.files.map(\.id) == [first.id])
        #expect(try TagFileIO.read(first.url).album == "Visible only")
        try await model.undo(operation)
        model.cancelScan()
        try library.verifyChecksums()
    }

    @Test @MainActor func failedWritesReachTheSheetAndExposeHistoryWarnings() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let suite = "trackfold-errors-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TagEditorHistory(directory: library.history)
        let model = TagEditorModel(defaults: defaults, historyStore: store)
        model.setSource(.folder)
        try await model.selectFolder(library.music)
        let file = try #require(model.files.first)
        let edits = try TagEditPlan.make(files: [file], replacements: [.album: ["Changed"]])
        try await model.apply(edits)
        model.cancelScan()
        let operation = try #require(model.history.first)
        let damaged = library.history.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: damaged, withIntermediateDirectories: false)
        // The original preview is now stale. Its failure belongs to the presenting sheet.
        await #expect(throws: TagEditorError.self) { try await model.apply(edits) }
        model.cancelScan()
        #expect(!model.isWriting)
        #expect(model.errorMessage == nil)
        #expect(model.historyWarning?.contains(damaged.lastPathComponent) == true)
        #expect(model.history.map(\.id) == [operation.id])
        let backup = library.history.appendingPathComponent(operation.id.uuidString)
            .appendingPathComponent(operation.files[0].backupName)
        let original = try Data(contentsOf: backup)
        try Data().write(to: backup)
        await #expect(throws: TagEditorError.self) { try await model.undo(operation) }
        model.cancelScan()
        #expect(!model.isWriting)
        #expect(model.errorMessage == nil)
        #expect(model.history.first?.id == operation.id)
        try original.write(to: backup)
        try await model.undo(operation)
        model.cancelScan()
        try library.verifyChecksums()
    }

    @Test func scansCommittedLibraryAgainstIndependentManifest() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let service = TagEditorFileService()
        let result = try await service.scan(folder: library.music, library: nil) { _ in }
        #expect(result.excludedLibraryItems == 0)
        #expect(Set(result.files.map { library.path(of: $0.url) }) == Set(library.manifest.files.filter(\.readable).map(\.path)))

        for file in result.files {
            let expected = try #require(library.manifest.files.first { $0.path == library.path(of: file.url) })
            #expect(file.properties == expected.properties, "Tags: \(expected.path)")
            #expect(file.artworkCount == expected.artwork.count, "Artwork: \(expected.path)")
            #expect(file.artworkThumbnail == nil)
            let thumbnail = await service.thumbnail(for: file)
            #expect((thumbnail != nil) == !expected.artwork.isEmpty)
            if let front = expected.artwork.first {
                let image = try Data(contentsOf: library.root.appendingPathComponent("Artwork/\(front)"))
                #expect(thumbnail == TagFileIO.thumbnail(image), "Front cover: \(expected.path)")
            }
            let duration = try #require(file.duration)
            #expect(abs(duration - expected.durationSeconds) < 0.2, "Duration: \(expected.path)")
        }

        let identical = try await service.identicalFiles(result.files, folder: library.music) { _ in }
        let actualIssues = Set((result.issues + identical).map {
            FixtureIssue(kind: $0.kind.rawValue, paths: Set($0.fileIDs.map { library.path(of: URL(fileURLWithPath: $0)) }))
        })
        #expect(actualIssues == library.manifest.expectedIssues)
        try library.verifyChecksums()
    }

    @Test func batchEditsEveryFormatAndUndoRestoresWholeLibraryAfterReopeningHistory() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let before = try library.snapshots()
        let audioBefore = try Dictionary(uniqueKeysWithValues: before.map {
            ($0.id, try library.audioFingerprint($0.url))
        })
        let edits = try TagEditPlan.make(files: before, replacements: [.album: ["Edited Album — Тест"], .comment: []])
        #expect(edits.count == before.count)
        let store = TagEditorHistory(directory: library.history)
        try await store.apply(edits, folder: library.music) { _ in }
        try library.attachFiles(before, scenario: "edited")

        for original in before {
            let saved = try TagFileIO.read(original.url)
            var expected = original.properties
            expected[TagField.album.rawValue] = ["Edited Album — Тест"]
            expected[TagField.comment.rawValue] = nil
            #expect(saved.properties == expected, "Only enabled fields change: \(library.path(of: original.url))")
            #expect(saved.artworkCount == original.artworkCount)
            #expect(saved.artworkThumbnail == original.artworkThumbnail)
            #expect(saved.duration == original.duration)
            #expect(try library.audioFingerprint(original.url) == audioBefore[original.id], "Audio data: \(library.path(of: original.url))")
        }

        let reopened = TagEditorHistory(directory: library.history)
        let operations = try await reopened.operations()
        #expect(operations.count == 1)
        let operation = try #require(operations.first)
        #expect(operation.status == .applied)
        #expect(operation.files.count == before.count)
        try await reopened.undo(operation) { _ in }
        #expect(try await reopened.operations().isEmpty)
        // Includes artwork and the damaged file that was never part of the edit.
        try library.verifyChecksums()
    }

    @Test func replacesAndRemovesEmbeddedArtworkAcrossFormatsWithExactUndo() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let store = TagEditorHistory(directory: library.history)
        let replacement = try Data(contentsOf: library.root.appendingPathComponent("Artwork/back.png"))
        let before = try library.snapshots().filter { $0.artworkCount > 0 }
        // MP3, FLAC (including two embedded images), and AAC/M4A.
        let replace = try TagEditPlan.make(files: before, replacements: [:], artwork: TagArtworkEdit(data: replacement, mimeType: "image/png"))
        try await store.apply(replace, folder: library.music) { _ in }
        try library.attachFiles(before, scenario: "covers")
        for file in before {
            let saved = try TagFileIO.read(file.url)
            #expect(saved.artworkCount == 1)
            #expect(saved.artworkThumbnail == TagFileIO.thumbnail(replacement))
            #expect(saved.properties == file.properties)
        }
        let replaceOperations = try await store.operations()
        let replaceOperation = try #require(replaceOperations.first)

        let covered = try before.map { try TagFileIO.read($0.url) }
        let remove = try TagEditPlan.make(files: covered, replacements: [:], artwork: TagArtworkEdit(data: nil, mimeType: ""))
        try await store.apply(remove, folder: library.music) { _ in }
        try library.attachFiles(covered, scenario: "removed")
        for file in before {
            let saved = try TagFileIO.read(file.url)
            #expect(saved.artworkCount == 0)
            #expect(saved.artworkThumbnail == nil)
            #expect(saved.properties == file.properties)
        }
        let operations = try await store.operations()
        let removeOperation = try #require(operations.first { $0.id != replaceOperation.id })
        try await store.undo(removeOperation) { _ in }
        try await store.undo(replaceOperation) { _ in }
        try library.verifyChecksums()
    }

    @Test func editAllFieldsThenUndoOverlappingChangesNewestFirst() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let store = TagEditorHistory(directory: library.history)
        let tracks = try library.snapshots().filter { $0.album == "Signal Garden" }
        try #require(tracks.count == 3)
        let fields: [TagField: [String]] = [
            .title: ["Ночная запись 🌙"], .artist: ["Künstler"], .album: ["試験"],
            .albumArtist: ["Various Artists"], .composer: ["Zoë"], .genre: ["Jazz"],
            .date: ["2025"], .track: ["12/20"], .disc: ["2/3"],
            .comment: [String(repeating: "Строка 1\n第二行\n", count: 300)]
        ]
        let edits = try TagEditPlan.make(files: tracks, replacements: fields)
        try await store.apply(edits, folder: library.music) { _ in }
        let first = try #require(try await store.operations().first)
        let edited = try tracks.map { try TagFileIO.read($0.url) }
        try library.attachFiles(edited, scenario: "fields")
        for track in edited {
            for (field, values) in fields { #expect(track.values(field) == values) }
        }
        let intermediate = try edited.map { try TagFileIO.digest($0.url) }
        let clear = try TagEditPlan.make(files: [edited[0]], replacements: [.disc: [], .track: [], .comment: []])
        try await store.apply(clear, folder: library.music) { _ in }
        let latest = try TagFileIO.read(edited[0].url)
        for field in [TagField.track, .disc, .comment] { #expect(latest.values(field).isEmpty) }
        let reopened = TagEditorHistory(directory: library.history)
        let second = try #require(try await reopened.operations().first { $0.id != first.id })
        let current = try edited.map { try TagFileIO.digest($0.url) }
        await #expect(throws: TagEditorError.self) { try await reopened.undo(first) { _ in } }
        #expect(try edited.map { try TagFileIO.digest($0.url) } == current)
        try await reopened.undo(second) { _ in }
        #expect(try edited.map { try TagFileIO.digest($0.url) } == intermediate)
        try await reopened.undo(first) { _ in }
        try library.verifyChecksums()
    }

    @Test func renamesGuestInStructuredAndCombinedCreditsOnDisk() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let files = try library.snapshots().filter { library.path(of: $0.url).hasPrefix("Credits/") }
        try #require(files.count == 2)
        let rename = TagArtistRename(name: "Guest", replacement: "Гость", separators: ";,&/")
        let edits = try TagEditPlan.make(files: files, replacements: [:], artistRename: rename)
        let store = TagEditorHistory(directory: library.history)
        try await store.apply(edits, folder: library.music) { _ in }
        for file in files {
            var expected = file.properties
            expected["ARTIST"] = file.url.pathExtension == "flac"
                ? ["Fixture Ensemble", "Гость"] : ["Fixture Ensemble feat. Гость"]
            #expect(try TagFileIO.read(file.url).properties == expected)
        }
        let operation = try #require(try await store.operations().first)
        try await store.undo(operation) { _ in }
        try library.verifyChecksums()
    }

    @Test func invalidInputsAreRejectedBeforeAnyBackupOrWrite() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let file = try TagFileIO.read(library.music.appendingPathComponent("Credits/structured.flac"))
        let store = TagEditorHistory(directory: library.history)
        let valid = try TagEditPlan.make(files: [file], replacements: [.album: ["Changed"]])
        let invalidCover = TagArtworkEdit(data: Data("broken".utf8), mimeType: "image/png")
        var invalid = [[], valid + valid, try TagEditPlan.make(files: [file], replacements: [:], artwork: invalidCover)]
        for (field, text) in [(TagField.title, "a\0b"), (.track, "1/"), (.track, "-1"), (.disc, "2/3/4"), (.disc, "4294967296")] {
            invalid.append(try TagEditPlan.make(files: [file], replacements: [field: [text]]))
        }
        for edits in invalid {
            await #expect(throws: TagEditorError.self) { try await store.apply(edits, folder: library.music) { _ in } }
        }
        #expect(!FileManager.default.fileExists(atPath: library.history.path))
        try library.verifyChecksums()
    }

    @Test func scanSkipsHiddenAndLinkedTracksAndRejectsTruncatedMP4() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let folder = library.root.appendingPathComponent("Selected")
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        let source = library.music.appendingPathComponent("Formats/Archive.mp4")
        let visible = folder.appendingPathComponent("TRACK.MP4")
        for name in ["TRACK.MP4", ".hidden.mp4", "notes.txt"] {
            try manager.copyItem(at: source, to: folder.appendingPathComponent(name))
        }
        let link = folder.appendingPathComponent("alias.mp4")
        try manager.createSymbolicLink(at: link, withDestinationURL: source)
        let truncated = folder.appendingPathComponent("truncated.mp4")
        try Data(contentsOf: source).prefix(64).write(to: truncated)
        let service = TagEditorFileService()
        let result = try await service.scan(folder: folder, library: nil) { _ in }
        #expect(result.files.map(\.id) == [visible.standardizedFileURL.path])
        #expect(result.issues.filter { $0.kind == .unreadable }.map(\.fileIDs) == [[truncated.standardizedFileURL.path]])
        let locations = TagLibraryLocations(folder: folder, files: [link, visible, visible], unavailableCount: 0)
        let registered = try await service.scan(folder: folder, library: locations) { _ in }
        #expect(registered.files.map(\.id) == [visible.standardizedFileURL.path])
        #expect(registered.excludedLibraryItems == 1)
        try library.verifyChecksums()
    }

    @Test func alternateExtensionsSurviveEditingAndUndo() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let folder = library.root.appendingPathComponent("Aliases")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var originals: [String: String] = [:]
        for (name, alias) in [("Studio.aiff", "Studio.AIF"), ("Stereo.ogg", "Stereo.oga")] {
            let source = library.music.appendingPathComponent("Formats/\(name)")
            try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent(alias))
            originals[alias] = try TagFileIO.digest(source)
        }
        let scan = try await TagEditorFileService().scan(folder: folder, library: nil) { _ in }
        try #require(scan.files.count == originals.count)
        let edits = try TagEditPlan.make(files: scan.files, replacements: [.title: ["New title"]])
        let store = TagEditorHistory(directory: library.history)
        try await store.apply(edits, folder: folder) { _ in }
        for file in scan.files { #expect(try TagFileIO.read(file.url).title == "New title") }
        let operation = try #require(try await store.operations().first)
        try await store.undo(operation) { _ in }
        for file in scan.files { #expect(try TagFileIO.digest(file.url) == originals[file.url.lastPathComponent]) }
    }

    @Test func duplicateCheckRejectsFilesChangedAfterScan() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let folder = library.music.appendingPathComponent("Duplicates")
        let service = TagEditorFileService()
        let scan = try await service.scan(folder: folder, library: nil) { _ in }
        let file = try #require(scan.files.first { $0.url.lastPathComponent == "exact.mp3" })
        let replacement = try Data(contentsOf: file.url) + Data([1])
        try replacement.write(to: file.url)
        await #expect(throws: TagEditorError.self) {
            try await service.identicalFiles(scan.files, folder: folder) { _ in }
        }
        #expect(try Data(contentsOf: file.url) == replacement)
    }

    @Test func batchToolsWriteOnlyReviewedFieldsAndUndoAcrossFormats() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let input = try library.snapshots()
        func file(_ path: String) throws -> TagFileSnapshot {
            try #require(input.first { library.path(of: $0.url) == path })
        }
        let discs = input.filter { library.path(of: $0.url).hasPrefix("Multi Disc/") }
        let jobs: [(TagBatchAction, [TagFileSnapshot])] = [
            (.cleanup(.init()), [try file("Problems/whitespace.flac")]),
            (.replace(.init(find: "^Guest$", replacement: "Гость", fields: [.artist], regex: true)),
             [try file("Credits/structured.flac")]),
            (.number(.init(group: .discs, start: "4", firstDisc: "2", totals: .write)), discs),
            (.filename(.init(pattern: "{track}-{title}", onlyMissing: false)),
             [try file("Signal Garden/01-first-light.mp3"), try file("Problems/untagged.wav")])
        ]
        let store = TagEditorHistory(directory: library.history)
        var saved: [TagFileSnapshot] = []
        for (action, files) in jobs {
            let plan = try await action.review(files)
            let audio = try plan.edits.map { try library.audioFingerprint($0.original.url) }
            for file in files { #expect(try TagFileIO.digest(file.url) == file.contentHash) }
            try await store.apply(plan.edits, folder: library.music) { _ in }
            for (index, edit) in plan.edits.enumerated() {
                let result = try TagFileIO.read(edit.original.url)
                var expected = edit.original.properties
                for change in edit.changes { expected[change.field.rawValue] = change.after }
                #expect(result.properties == expected)
                #expect(result.artworkThumbnail == edit.original.artworkThumbnail)
                #expect(try library.audioFingerprint(result.url) == audio[index])
                saved.append(result)
            }
        }
        #expect(saved.count == 9)
        let skipped = try file("Problems/untagged.wav")
        #expect(try TagFileIO.digest(skipped.url) == skipped.contentHash)
        try library.attachFiles(saved, scenario: "tools")
        let reopened = TagEditorHistory(directory: library.history)
        let operations = try await reopened.operations()
        #expect(operations.count == jobs.count)
        for operation in operations { try await reopened.undo(operation) { _ in } }
        try library.verifyChecksums()
    }

    @Test func libraryURLsSelectOnlyRegisteredFixtureFiles() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let registered = ["Signal Garden/01-first-light.mp3", "Credits/structured.flac"]
        let outside = library.root.appendingPathComponent("outside.mp3")
        try FileManager.default.copyItem(at: library.music.appendingPathComponent(registered[0]), to: outside)
        let locations = TagLibraryLocations(folder: library.music,
                                           files: registered.map { library.music.appendingPathComponent($0) } + [outside],
                                           unavailableCount: 2)
        let result = try await TagEditorFileService().scan(folder: library.music, library: locations) { _ in }
        #expect(Set(result.files.map { library.path(of: $0.url) }) == Set(registered))
        #expect(result.excludedLibraryItems == 3)
        try library.verifyChecksums()
    }
}

private struct FixtureIssue: Hashable {
    let kind: String
    let paths: Set<String>
}

private struct TagEditorFixtureManifest: Decodable {
    struct File: Decodable {
        let path: String
        let readable: Bool
        let durationSeconds: Double
        let properties: [String: [String]]
        let artwork: [String]
        let issues: [String]
    }
    struct Group: Decodable {
        let kind: String
        let paths: [String]
    }
    let schemaVersion: Int
    let files: [File]
    let issueGroups: [Group]

    var expectedIssues: Set<FixtureIssue> {
        Set(files.flatMap { file in
            file.issues.map { FixtureIssue(kind: $0, paths: [file.path]) }
        } + issueGroups.map { FixtureIssue(kind: $0.kind, paths: Set($0.paths)) })
    }
}

private final class TagEditorFixtureBundleToken: NSObject {}

private enum FixtureAudioFingerprint: Equatable {
    case decoded(sampleRate: Double, channels: AVAudioChannelCount, frames: AVAudioFramePosition, pcmHash: String)
    case encoded([Data])

    // These small fixtures use single-stream containers. Compare the encoded audio
    // directly for codecs AVAudioFile cannot decode on every supported macOS.
    static func encodedAudio(_ url: URL) throws -> Self? {
        let ext = url.pathExtension.lowercased()
        guard ["ogg", "opus", "wv", "tta", "wma"].contains(ext) else { return nil }
        let data = try Data(contentsOf: url)
        switch ext {
        case "ogg", "opus":
            // Reassemble packets across pages. Only packet 1 (comments) may change.
            var packets: [Data] = []
            var packet = Data()
            var offset = 0
            while offset < data.count {
                try #require(offset + 27 <= data.count && data[offset..<(offset + 4)] == Data("OggS".utf8))
                let table = (offset + 27)..<(offset + 27 + Int(data[offset + 26]))
                try #require(table.upperBound <= data.count)
                offset = table.upperBound
                for length in data[table] {
                    let end = offset + Int(length)
                    try #require(end <= data.count)
                    packet.append(data[offset..<end])
                    offset = end
                    if length < 255 {
                        packets.append(packet)
                        packet = Data()
                    }
                }
            }
            try #require(packet.isEmpty && packets.count > (ext == "ogg" ? 3 : 2))
            let comment = ext == "ogg" ? "\u{03}vorbis" : "OpusTags"
            try #require(packets[1].starts(with: comment.utf8))
            packets.remove(at: 1)
            return .encoded(packets)
        case "wv":
            // WavPack blocks precede the trailing APEv2 tag.
            let tag = try #require(data.range(of: Data("APETAGEX".utf8)))
            try #require(data.starts(with: "wvpk".utf8) && tag.lowerBound > 32)
            return .encoded([data.prefix(tag.lowerBound)])
        case "tta":
            // The TTA stream follows the leading ID3v2 tag.
            let header = try #require(data.range(of: Data("TTA1".utf8)))
            return .encoded([data.subdata(in: header.lowerBound..<data.count)])
        default:
            // ASF Data Object GUID, following the variable-length metadata header.
            let guid = Data([0x36,0x26,0xb2,0x75,0x8e,0x66,0xcf,0x11,0xa6,0xd9,0,0xaa,0,0x62,0xce,0x6c])
            let header = try #require(data.range(of: guid))
            try #require(data.count > header.lowerBound + 50)
            return .encoded([data.subdata(in: header.lowerBound..<data.count)])
        }
    }
}

/// Every test owns a fresh copy. The bundled originals are never edited.
struct TagEditorFixtureLibrary {
    let root: URL
    fileprivate let manifest: TagEditorFixtureManifest
    var music: URL { root.appendingPathComponent("Music", isDirectory: true) }
    var history: URL { root.appendingPathComponent("History", isDirectory: true) }

    init() throws {
        let bundled = try #require(Bundle(for: TagEditorFixtureBundleToken.self)
            .url(forResource: "TagEditor", withExtension: nil, subdirectory: "Fixtures"))
        manifest = try JSONDecoder().decode(TagEditorFixtureManifest.self, from: Data(contentsOf: bundled.appendingPathComponent("manifest.json")))
        #expect(manifest.schemaVersion == 1)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("trackfold-fixture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.copyItem(at: bundled, to: root)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func path(of url: URL) -> String {
        url.standardizedFileURL.pathComponents.dropFirst(music.standardizedFileURL.pathComponents.count).joined(separator: "/")
    }

    func snapshots() throws -> [TagFileSnapshot] {
        try manifest.files.filter(\.readable).map { try TagFileIO.read(music.appendingPathComponent($0.path)) }
    }

    // Export actual post-save bytes through the test result bundle before Undo.
    // The independent reader runs outside the app sandbox and needs no access to user files.
    func attachFiles(_ files: [TagFileSnapshot], scenario: String) throws {
        var saved: [String: Data] = [:]
        for file in files { saved[path(of: file.url)] = try Data(contentsOf: file.url) }
        Attachment.record(try JSONEncoder().encode(saved), named: "trackfold-\(scenario).json")
    }

    // Decode with Apple's audio stack, independently of TagLib's metadata reader.
    fileprivate func audioFingerprint(_ url: URL) throws -> FixtureAudioFingerprint {
        if let encoded = try FixtureAudioFingerprint.encodedAudio(url) { return encoded }
        let audio = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 4_096))
        var hash = SHA256()
        var frames: AVAudioFramePosition = 0
        while audio.framePosition < audio.length {
            let count = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), audio.length - audio.framePosition))
            try audio.read(into: buffer, frameCount: count)
            guard buffer.frameLength > 0 else { break }
            let channels = try #require(buffer.floatChannelData)
            for channel in 0..<Int(buffer.format.channelCount) {
                let samples = UnsafeBufferPointer(start: channels[channel], count: Int(buffer.frameLength))
                hash.update(bufferPointer: UnsafeRawBufferPointer(samples))
            }
            frames += AVAudioFramePosition(buffer.frameLength)
        }
        #expect(frames > 0)
        return .decoded(sampleRate: audio.processingFormat.sampleRate,
                        channels: audio.processingFormat.channelCount, frames: frames,
                        pcmHash: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    func verifyChecksums() throws {
        let hashes = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: root.appendingPathComponent("checksums.json")))
        let expectedPaths = Set(manifest.files.map { "Music/" + $0.path }).union(["Artwork/front.png", "Artwork/back.png"])
        #expect(Set(hashes.keys) == expectedPaths)
        for (path, expectedHash) in hashes {
            #expect(try TagFileIO.digest(root.appendingPathComponent(path)) == expectedHash, "Original bytes: \(path)")
        }
    }
}
#endif
