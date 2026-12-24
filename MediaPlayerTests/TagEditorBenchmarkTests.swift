#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import PlayerApp

struct TagEditorBenchmarkTests {
    private struct Scale: Decodable {
        let tracks, albums, duplicatePairs, missingTrackNumbers: Int
    }

    private struct Report: Encodable {
        let tracks: Int
        let reused: Int
        let coldSeconds, refreshSeconds, duplicateSeconds, peakRSSMiB: Double
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TRACKFOLD_BENCHMARK"] != nil))
    func benchmarkGeneratedLibrary() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["TRACKFOLD_BENCHMARK"])
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let scale = try JSONDecoder().decode(Scale.self, from: Data(contentsOf: root.appendingPathComponent("scale.json")))
        let music = root.appendingPathComponent("Music")
        let service = TagEditorFileService()
        let start = ProcessInfo.processInfo.systemUptime
        var result = try await service.scan(folder: music, library: nil) { _ in }
        let cold = ProcessInfo.processInfo.systemUptime - start
        try #require(result.files.count == scale.tracks)
        #expect(Set(result.files.map(\.album)).count == scale.albums)
        #expect(result.issues.filter { $0.kind == .missingTrackNumber }.count == scale.missingTrackNumbers)
        #expect(result.issues.filter { $0.kind == .possibleDuplicates }.count == scale.duplicatePairs)
        #expect(result.issues.count == scale.missingTrackNumbers + scale.duplicatePairs)
        let refreshStart = ProcessInfo.processInfo.systemUptime
        result = try await service.scan(folder: music, library: nil) { _ in }
        let refresh = ProcessInfo.processInfo.systemUptime - refreshStart
        #expect(result.files.count == scale.tracks)
        let duplicateStart = ProcessInfo.processInfo.systemUptime
        let duplicates = try await service.identicalFiles(result.files, folder: music) { _ in }
        let duplicateTime = ProcessInfo.processInfo.systemUptime - duplicateStart
        #expect(duplicates.count == scale.duplicatePairs)
        #expect(duplicates.allSatisfy { $0.fileIDs.count == 2 })
        var usage = rusage()
        try #require(getrusage(RUSAGE_SELF, &usage) == 0)
        let report = Report(tracks: scale.tracks, reused: result.reusedFileCount, coldSeconds: cold, refreshSeconds: refresh,
                            duplicateSeconds: duplicateTime, peakRSSMiB: Double(usage.ru_maxrss) / 1_048_576)
        let data = try JSONEncoder().encode(report)
        print("Trackfold benchmark", String(decoding: data, as: UTF8.self))
        Attachment.record(data, named: "scale-report.json")
    }
}
#endif
