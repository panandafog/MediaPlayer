#if os(macOS)
import Foundation
import Testing
@testable import PlayerApp

struct TagBatchToolsTests {
    private func track(_ name: String, _ fields: [String: [String]] = [:]) -> TagFileSnapshot {
        TagFileSnapshot(url: URL(fileURLWithPath: "/tmp/TagTools/\(name)"), properties: fields,
                        duration: 1, size: 100, modified: nil, artworkCount: 0, artworkThumbnail: nil)
    }

    private func values(_ edit: TagFileEdit) -> [TagField: [String]] {
        Dictionary(uniqueKeysWithValues: edit.changes.map { ($0.field, $0.after) })
    }

    @Test func cleanupPreservesPunctuationInternalSpacingAndOtherFields() async throws {
        let file = track("Sample.mp3", [
            "ARTIST": ["  Duo & Co  ", "Duo & Co", "duo & co", " ", "Solo"],
            "COMMENT": ["  One  two\nThree\n"], "ALBUM": ["   "], "CUSTOM": ["  Leave  "]
        ])
        let simple = try await TagBatchAction.cleanup(.init()).review([file])
        #expect(values(simple.edits[0]) == [
            .artist: ["Duo & Co", "Duo & Co", "duo & co", "Solo"], .comment: ["One  two\nThree"], .album: []
        ])
        let options = TagCleanup(removeDuplicates: true, fillTitle: true, fillAlbumArtist: true)
        let result = try await TagBatchAction.cleanup(options).review([file])
        let updated = values(result.edits[0])
        #expect(updated[.artist] == ["Duo & Co", "duo & co", "Solo"])
        #expect(updated[.albumArtist] == updated[.artist])
        #expect(updated[.title] == ["Sample"])
    }

    @Test func literalReplacementTreatsRegexSyntaxAsText() async throws {
        let file = track("Song.flac", ["TITLE": ["A.B / a.b / A0B"], "ALBUM": ["a.b"]])
        let options = TagReplacement(find: "a.b", replacement: "$1\\")
        let result = try await TagBatchAction.replace(options).review([file])
        #expect(values(result.edits[0]) == [.title: ["$1\\ / $1\\ / A0B"]])
    }

    @Test func regexCapturesUnicodeAndRemovesOnlyMatchingValues() async throws {
        let file = track("Track.flac", ["ARTIST": ["Иванов, Иван", "Solo", "Иванов, Антон"], "COMPOSER": ["李, 华"]])
        let options = TagReplacement(find: "^(.+), (.+)$", replacement: "$2 $1", fields: [.artist, .composer], regex: true)
        let result = try await TagBatchAction.replace(options).review([file])
        #expect(values(result.edits[0]) == [.artist: ["Иван Иванов", "Solo", "Антон Иванов"], .composer: ["华 李"]])
        let clear = TagReplacement(find: "^Solo$", replacement: "", fields: [.artist], regex: true)
        let removed = try await TagBatchAction.replace(clear).review([file])
        #expect(values(removed.edits[0]) == [.artist: ["Иванов, Иван", "Иванов, Антон"]])
    }

    @Test func invalidOrUnmatchedReplacementsCannotReachApply() async {
        let file = track("Track.mp3", ["TITLE": ["One"], "TRACKNUMBER": ["1/2"]])
        let cases = [
            TagReplacement(find: ""), TagReplacement(find: "one", matchCase: true),
            TagReplacement(find: "(", regex: true),
            TagReplacement(find: "(One)", replacement: "$2", regex: true),
            TagReplacement(find: "(One)", replacement: "$19", regex: true),
            TagReplacement(find: "One", replacement: "\\", regex: true),
            TagReplacement(find: "One", replacement: "\0"), TagReplacement(find: "1", replacement: "x", fields: [.track])
        ]
        for invalid in cases {
            await #expect(throws: TagEditorError.self) { try await TagBatchAction.replace(invalid).review([file]) }
        }
    }

    @Test func numberingFollowsNaturalOrderAndRestartsEachDisc() async throws {
        let input = [track("CD 10/1.flac"), track("CD 2/10.flac"), track("CD 2/2.flac")]
        let options = TagNumbering(group: .discs, start: "3", firstDisc: "2", totals: .write)
        let result = try await TagBatchAction.number(options).review(input)
        #expect(result.edits.map(\.original.id) == input.reversed().map(\.id))
        #expect(result.edits.map { values($0)[.track] } == [["3/4"], ["4/4"], ["3/3"]])
        #expect(result.edits.map { values($0)[.disc] } == [["2/3"], ["2/3"], ["3/3"]])
    }

    @Test func albumSequenceSeparatesArtistsAndDiscsAndKeepsDisplayOrder() async throws {
        func song(_ name: String, _ artist: String, _ disc: String) -> TagFileSnapshot {
            track(name, ["ARTIST": [artist], "DISCNUMBER": [disc], "ALBUM": ["Same"],
                         "TRACKNUMBER": ["9/12"]])
        }
        let input = [song("Z.mp3", "A", "1/2"), song("B.mp3", "B", "1"),
                     song("A.mp3", "A", "1"), song("Y.mp3", "A", "2")]
        let options = TagNumbering(order: .displayed)
        let result = try await TagBatchAction.number(options).review(input)
        let tracks = try Dictionary(uniqueKeysWithValues: result.edits.map { ($0.original.title, try #require(values($0)[.track])) })
        #expect(tracks == ["Z": ["1/12"], "A": ["2/12"], "B": ["1/12"], "Y": ["1/12"]])
        #expect(result.edits.allSatisfy { $0.changes.count == 1 })
    }

    @Test func unchangedTracksStillOccupyTheirPosition() async throws {
        let input = [track("01.flac", ["TRACKNUMBER": ["1"]]), track("02.flac")]
        let result = try await TagBatchAction.number(.init(group: .selection)).review(input)
        #expect(result.edits.count == 1)
        #expect(values(result.edits[0]) == [.track: ["2"]])
    }

    @Test func rejectsInvalidNumbersAndConflictingTotals() async {
        let file = track("Sample.mp3", ["TRACKNUMBER": ["1/2"]])
        for start in ["0", "-1", "3", "1.5", "4294967296"] {
            await #expect(throws: TagEditorError.self) {
                try await TagBatchAction.number(.init(start: start)).review([file])
            }
        }
    }

    @Test func filenameImportProtectsCreditsAndSkipsPartialMatches() async throws {
        let valid = track("07 - Алина - Город - Live.2026.mp3", ["ARTIST": ["Existing", "Guest"]])
        let invalid = [track("xx - Alpha - Song.mp3"), track("01 -  - Missing.flac"), track("No separators.mp3")]
        let result = try await TagBatchAction.filename(.init()).review([valid] + invalid)
        #expect(result.skippedPaths == invalid.map(\.url.path))
        #expect(result.edits.count == 1)
        #expect(values(result.edits[0]) == [.track: ["7"], .title: ["Город - Live.2026"]])
        let overwrite = try await TagBatchAction.filename(.init(onlyMissing: false)).review([valid])
        #expect(values(overwrite.edits[0])[.artist] == ["Алина"])
    }

    @Test func customFilenamePatternUsesLiteralPunctuationAndAnchors() async throws {
        let options = TagFilenameImport(pattern: "[{date}] {album} ({disc}.{track}) {title} [live]")
        let input = [track("[2025] Tracks (02.09) Run [live].m4a"), track("[2025] Tracks (02.09) Run.mp3")]
        let result = try await TagBatchAction.filename(options).review(input)
        #expect(result.skippedPaths == [input[1].url.path])
        #expect(values(result.edits[0]) == [
            .date: ["2025"], .album: ["Tracks"], .disc: ["2"], .track: ["9"], .title: ["Run"]
        ])
    }

    @Test func malformedFilenamePatternsAndEmptyPlansFailBeforeWriting() async {
        let file = track("Sample.flac", ["TITLE": ["Keep"]])
        for pattern in ["", "{bad}", "{title", "{title}{artist}", "{track}-{track}", "{title}", "{track}"] {
            await #expect(throws: TagEditorError.self) {
                try await TagBatchAction.filename(.init(pattern: pattern)).review([file])
            }
        }
    }

    @Test func bulkImportAndNumberingHandleTenThousandFiles() async throws {
        let files = (1...10_000).map { track("Album/\($0) - Guest - Title \($0).mp3") }
        let imported = try await TagBatchAction.filename(.init()).review(files)
        #expect(imported.edits.count == files.count)
        #expect(imported.skippedPaths.isEmpty)
        let numbered = try await TagBatchAction.number(.init(group: .folder, totals: .write)).review(files.reversed())
        #expect(numbered.edits.count == files.count)
        let last = try #require(numbered.edits.last)
        #expect(last.id == files.last?.id)
        #expect(values(last)[.track] == ["10000/10000"])
    }
}
#endif
