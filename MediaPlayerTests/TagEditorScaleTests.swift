#if os(macOS)
import Foundation
import Testing
@testable import PlayerApp

private actor ScanProgress {
    private var values: [Int] = []
    func record(_ count: Int) { values.append(count) }
    func check(total: Int) {
        #expect(values.first == 1)
        #expect(values.last == total)
        #expect(values.count <= total / 25 + 2)
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 < $1 })
    }
}

struct TagEditorScaleTests {
    @Test func thousandFilesSeparateMatchingTagsFromIdenticalAudioFiles() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let root = library.root.appendingPathComponent("Scale")
        let sources = ["exact.mp3", "candidate.mp3"].map {
            library.music.appendingPathComponent("Duplicates/\($0)")
        }
        var groups = [Set<String>(), Set<String>()]
        for album in 0..<20 {
            let folder = root.appendingPathComponent("Artist \(album / 5)/Album \(album)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for index in 0..<50 {
                let url = folder.appendingPathComponent("\(index).mp3")
                try FileManager.default.copyItem(at: sources[index % 2], to: url)
                groups[index % 2].insert(url.standardizedFileURL.path)
            }
        }
        let service = TagEditorFileService()
        let scanning = ScanProgress()
        let result = try await service.scan(folder: root, library: nil) { await scanning.record($0) }
        await scanning.check(total: 1_000)
        #expect(result.files.count == 1_000)
        let candidates = result.issues.filter { $0.kind == .possibleDuplicates }
        #expect(candidates.count == 1)
        #expect(candidates.first?.fileIDs == groups[0].union(groups[1]))
        let comparing = ScanProgress()
        let identical = try await service.identicalFiles(result.files, folder: root) { await comparing.record($0) }
        await comparing.check(total: 1_000)
        #expect(identical.count == 2)
        #expect(Set(identical.map(\.fileIDs)) == Set(groups))
        try library.verifyChecksums()
    }

    @Test func tenThousandTracksKeepAlbumAndDuplicateGroupsSeparate() throws {
        let root = FileManager.default.temporaryDirectory
        let files = (0..<10_000).map { index in
            let album = index / 20
            let track = index % 20
            return TagFileSnapshot(
                url: root.appendingPathComponent("Album \(album)/\(track).flac"),
                properties: ["TITLE": ["Title \(track % 19)"], "ARTIST": ["Artist \(album % 50)"],
                             "ALBUM": ["Album \(album)"], "TRACKNUMBER": ["\(track + 1)/20"]],
                duration: 180, size: 256, modified: nil, artworkCount: 1, artworkThumbnail: nil
            )
        }
        let issues = TagEditorAnalysis.basicIssues(in: files)
        #expect(issues.count == 500)
        #expect(issues.allSatisfy { $0.kind == .possibleDuplicates })
        let expected = (0..<500).map { Set([files[$0 * 20].id, files[$0 * 20 + 19].id]) }
        #expect(Set(issues.map(\.fileIDs)) == Set(expected))
        let edits = try TagEditPlan.make(files: files, replacements: [.artist: ["Artist 0"]])
        #expect(edits.count == 9_800)
        #expect(Set(edits.map(\.id)).count == edits.count)
    }

    @Test func cancelledScanAndHashingCanRestartWithTheSameService() async throws {
        let library = try TagEditorFixtureLibrary()
        defer { library.remove() }
        let service = TagEditorFileService()
        let folder = library.music.appendingPathComponent("Duplicates")
        let scan = Task {
            try await service.scan(folder: folder, library: nil) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await scan.value }
        let result = try await service.scan(folder: folder, library: nil) { _ in }
        #expect(result.files.count == 4)
        let hashing = Task {
            try await service.identicalFiles(result.files, folder: folder) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await hashing.value }
        let identical = try await service.identicalFiles(result.files, folder: folder) { _ in }
        #expect(identical.count == 1)
        #expect(identical.first?.fileIDs.count == 2)
        try library.verifyChecksums()
    }
}
#endif
