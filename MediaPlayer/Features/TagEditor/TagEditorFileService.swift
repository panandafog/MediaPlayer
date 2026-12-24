#if os(macOS)
import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import TagLibSwift
import UniformTypeIdentifiers
import iTunesLibrary

nonisolated struct TagLibraryLocations: Sendable {
    let folder: URL?
    let files: [URL]
    let unavailableCount: Int
}

actor TagEditorFileService {
    private var cache: TagScanCache?
    private var scanGeneration = 0
    private let thumbnails: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 256
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    func libraryLocations() throws -> TagLibraryLocations {
        let library = try ITLibrary(apiVersion: "1.0")
        var urls: [URL] = []
        var unavailable = 0
        for item in library.allMediaItems where item.mediaKind == .kindSong {
            try Task.checkCancellation()
            guard !item.isDRMProtected, let url = item.location, url.isFileURL else {
                unavailable += 1
                continue
            }
            urls.append(url)
        }
        return TagLibraryLocations(folder: library.mediaFolderLocation, files: urls, unavailableCount: unavailable)
    }

    func scan(folder: URL, library: TagLibraryLocations?, forceReload: Bool = false,
              progress: @Sendable (Int) async -> Void) async throws -> TagScanResult {
        let accessed = folder.startAccessingSecurityScopedResource()
        defer { if accessed { folder.stopAccessingSecurityScopedResource() } }
        scanGeneration += 1
        let generation = scanGeneration
        var next = TagScanCache(folder: folder)
        let previous = !forceReload && cache?.root == next.root ? cache : nil
        var urls: [URL] = []
        var issues: [TagEditorIssue] = []
        var excluded = library?.unavailableCount ?? 0
        if let library {
            var seen = Set<String>()
            for url in library.files {
                try Task.checkCancellation()
                guard seen.insert(url.standardizedFileURL.path).inserted else { continue }
                if TagEditorAnalysis.contains(url, in: folder) { urls.append(url) }
                else { excluded += 1 }
            }
        } else {
            guard FileManager.default.isReadableFile(atPath: folder.path),
                  let enumerator = FileManager.default.enumerator(
                    at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants],
                    errorHandler: { url, error in
                        issues.append(.init(kind: .unreadable, fileIDs: [url.standardizedFileURL.path], detail: error.localizedDescription))
                        return true
                    }
                  ) else { throw TagEditorError.message("This folder cannot be read. Choose it again to grant access.") }
            while let url = enumerator.nextObject() as? URL {
                try Task.checkCancellation()
                guard TagFileIO.extensions.contains(url.pathExtension.lowercased()) else { continue }
                do {
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    if values.isRegularFile == true && values.isSymbolicLink != true { urls.append(url) }
                } catch {
                    issues.append(.init(kind: .unreadable, fileIDs: [url.standardizedFileURL.path], detail: error.localizedDescription))
                }
            }
        }
        var files: [TagFileSnapshot] = []
        files.reserveCapacity(urls.count)
        next.entries.reserveCapacity(urls.count)
        var reused = 0
        for (index, url) in urls.enumerated() {
            try Task.checkCancellation()
            let key = url.path
            let stamp = TagScanCache.Stamp.read(url, on: next.device)
            if let entry = previous?.entries[key], entry.stamp == stamp {
                files.append(entry.snapshot)
                next.entries[key] = entry
                reused += 1
            } else {
                let fileAccess = url.startAccessingSecurityScopedResource()
                defer { if fileAccess { url.stopAccessingSecurityScopedResource() } }
                do {
                    let (file, stableStamp) = try readForScan(url, initial: stamp, device: next.device)
                    if let stableStamp {
                        next.entries[key] = .init(stamp: stableStamp, snapshot: file)
                    }
                    files.append(file)
                } catch is CancellationError { throw CancellationError() }
                catch { issues.append(.init(kind: .unreadable, fileIDs: [url.standardizedFileURL.path], detail: "\(url.lastPathComponent): \(error.localizedDescription)")) }
            }
            if index % 25 == 0 || index + 1 == urls.count { await progress(index + 1) }
        }
        try Task.checkCancellation()
        if let previous, reused == files.count, reused == previous.sorted.count {
            next.sorted = previous.sorted
            next.issues = previous.issues
            next.albumIDs = previous.albumIDs
        } else {
            next.issues = TagEditorAnalysis.basicIssues(in: files)
            try Task.checkCancellation()
            files.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            next.sorted = files
            next.albumIDs = TagEditorAnalysis.albumIDs(in: files)
        }
        try Task.checkCancellation()
        if generation == scanGeneration { cache = next }
        return TagScanResult(files: next.sorted, issues: issues + next.issues, excludedLibraryItems: excluded,
                             reusedFileCount: reused, albumIDs: next.albumIDs)
    }

    private func readForScan(_ url: URL, initial: TagScanCache.Stamp?, device: dev_t?) throws
        -> (TagFileSnapshot, TagScanCache.Stamp?) {
        let file = try autoreleasepool { try TagFileIO.read(url, loadThumbnail: false) }
        guard let initial else { return (file, nil) }
        let current = TagScanCache.Stamp.read(url, on: device)
        if current == initial { return (file, current) }

        // A coordinated replacement may finish updating filesystem metadata
        // during the first read. Discard that snapshot and retry once.
        try Task.checkCancellation()
        let fresh = try autoreleasepool { try TagFileIO.read(url, loadThumbnail: false) }
        guard current == TagScanCache.Stamp.read(url, on: device) else {
            throw TagEditorError.message("File changed during scan. Refresh and try again.")
        }
        return (fresh, current)
    }

    func thumbnail(for file: TagFileSnapshot) -> Data? {
        guard !Task.isCancelled, file.artworkCount > 0, let hash = file.contentHash else { return nil }
        if let image = thumbnails.object(forKey: hash as NSString) { return image as Data }
        let access = file.url.startAccessingSecurityScopedResource()
        defer { if access { file.url.stopAccessingSecurityScopedResource() } }
        guard cache?.matching(file) == true || (try? TagFileIO.digest(file.url)) == hash,
              let image = TagFileIO.coverThumbnail(file.url), !Task.isCancelled else { return nil }
        thumbnails.setObject(image as NSData, forKey: hash as NSString, cost: image.count)
        return image
    }

    func identicalFiles(_ files: [TagFileSnapshot], folder: URL, progress: @Sendable (Int) async -> Void) async throws -> [TagEditorIssue] {
        let accessed = folder.startAccessingSecurityScopedResource()
        defer { if accessed { folder.stopAccessingSecurityScopedResource() } }
        let groups = Dictionary(grouping: files, by: \.size).values.filter { $0.count > 1 }
        var results: [TagEditorIssue] = []
        var count = 0
        for group in groups {
            var hashes: [String: [TagFileSnapshot]] = [:]
            for file in group {
                try Task.checkCancellation()
                let access = file.url.startAccessingSecurityScopedResource()
                defer { if access { file.url.stopAccessingSecurityScopedResource() } }
                let digest: String
                if let hash = file.contentHash, cache?.matching(file) == true {
                    digest = hash
                } else {
                    try verifyUnchanged(file)
                    digest = try TagFileIO.digest(file.url)
                    try verifyUnchanged(file)
                    guard digest == file.contentHash else {
                        throw TagEditorError.message("File contents changed during analysis. Refresh the folder and try again.")
                    }
                }
                hashes[digest, default: []].append(file)
                count += 1
                if count == 1 || count.isMultiple(of: 25) { await progress(count) }
            }
            for matches in hashes.values where matches.count > 1 {
                results.append(.init(kind: .identicalFiles, fileIDs: Set(matches.map(\.id)), detail: "\(matches.count) byte-for-byte identical files: \(matches[0].title)"))
            }
        }
        if count > 1 && !count.isMultiple(of: 25) { await progress(count) }
        try Task.checkCancellation()
        return results
    }

    private func verifyUnchanged(_ file: TagFileSnapshot) throws {
        let values = try TagFileIO.currentAttributes(file.url)
        guard values.size == file.size, values.modified == file.modified else {
            throw TagEditorError.message("Files changed during analysis. Refresh the folder and try again.")
        }
    }

    func readableMusicFolder(candidates: [URL], requiringAudio: Bool = false) -> URL? {
        for url in candidates {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard FileManager.default.isReadableFile(atPath: url.path),
                  let values = try? url.resourceValues(forKeys: [.isDirectoryKey]), values.isDirectory == true else { continue }
            if requiringAudio {
                guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                var found = false
                for case let file as URL in enumerator {
                    if TagFileIO.extensions.contains(file.pathExtension.lowercased()),
                       (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                        found = true
                        break
                    }
                }
                if !found { continue }
            }
            return url
        }
        return nil
    }
}

nonisolated enum TagFileIO {
    static let extensions: Set<String> = ["mp3", "m4a", "m4b", "mp4", "aac", "flac", "ogg", "oga", "opus", "wav", "aif", "aiff", "ape", "wv", "wma", "mpc", "tta", "dsf", "dff"]

    // URL.resourceValues can return the size and date cached by a previous scan.
    static func currentAttributes(_ url: URL) throws -> (size: Int64, modified: Date?) {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber else { throw CocoaError(.fileReadUnknown) }
        return (size.int64Value, attributes[.modificationDate] as? Date)
    }

    static func read(_ url: URL) throws -> TagFileSnapshot {
        try read(url, loadThumbnail: true)
    }

    static func read(_ url: URL, loadThumbnail: Bool) throws -> TagFileSnapshot {
        let initial = try currentAttributes(url)
        let padded = try paddedLegacyCopy(url, in: FileManager.default.temporaryDirectory)
        defer { if let padded { try? FileManager.default.removeItem(at: padded) } }
        guard let file = AudioFile(path: (padded ?? url).path), file.isValid else {
            throw TagEditorError.message("Unsupported or damaged audio file.")
        }
        let duration: Double
        if let audio = file.audioProperties, audio.sampleRate > 0, audio.channels > 0 {
            duration = Double(audio.lengthInMilliseconds) / 1000
        } else {
            // TagLib misses ALAC stream properties when stsd contains an extra btrt atom.
            guard ["mp4", "m4a", "m4b"].contains(url.pathExtension.lowercased()),
                  let audio = try? AVAudioFile(forReading: url),
                  audio.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatAppleLossless,
                  audio.length > 0, audio.fileFormat.sampleRate > 0, audio.fileFormat.channelCount > 0 else {
                throw TagEditorError.message("Unsupported or damaged audio file.")
            }
            duration = Double(audio.length) / audio.fileFormat.sampleRate
        }
        let pictures = file.pictures
        let cover = pictures.first { $0.pictureType == .frontCover } ?? pictures.first
        let properties = file.properties
        let hash = try digest(url)
        let values = try currentAttributes(url)
        guard initial == values else {
            throw TagEditorError.message("The file changed while being read. Refresh the folder and try again.")
        }
        return TagFileSnapshot(
            url: url, properties: properties,
            duration: duration,
            size: values.size, modified: values.modified,
            artworkCount: pictures.count, artworkThumbnail: loadThumbnail ? cover.flatMap { thumbnail($0.data) } : nil,
            contentHash: hash
        )
    }

    // ID3v2.2 has six-byte frame headers. TagLib stops when ten bytes or
    // fewer remain, silently dropping a short final frame without padding.
    // Extend only the tag on a private copy. Keep the original bytes for Undo.
    private static func paddedLegacyCopy(_ url: URL, in directory: URL) throws -> URL? {
        guard url.pathExtension.lowercased() == "mp3" else { return nil }
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        guard var header = try source.read(upToCount: 10), header.count == 10,
              header.starts(with: [0x49, 0x44, 0x33, 2]) else { return nil }
        let sizeBytes = header[6...9]
        let size = sizeBytes.reduce(0) { ($0 << 7) | Int($1) }
        guard sizeBytes.allSatisfy({ $0 < 128 }), size < (1 << 28) - 16,
              header[5] & 0x40 == 0, try source.seekToEnd() >= UInt64(size + 10) else {
            throw TagEditorError.message("Invalid or compressed ID3v2.2 tag.")
        }
        try source.seek(toOffset: UInt64(size))
        if try source.read(upToCount: 10) == Data(count: 10) { return nil }
        try source.seek(toOffset: 10)
        for index in 6...9 { header[index] = UInt8(((size + 16) >> (7 * (9 - index))) & 127) }
        let copy = directory.appendingPathComponent(UUID().uuidString + ".mp3")
        try header.write(to: copy, options: .withoutOverwriting)
        do {
            let output = try FileHandle(forWritingTo: copy)
            defer { try? output.close() }
            try output.seekToEnd()
            var remaining = size
            while remaining > 0 {
                try Task.checkCancellation()
                guard let chunk = try source.read(upToCount: min(remaining, 1_048_576)), !chunk.isEmpty else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try output.write(contentsOf: chunk)
                remaining -= chunk.count
            }
            try output.write(contentsOf: Data(count: 16))
            while let chunk = try source.read(upToCount: 1_048_576), !chunk.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: chunk)
            }
            try output.close()
            return copy
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw error
        }
    }

    static func coverThumbnail(_ url: URL) -> Data? {
        guard let pictures = AudioFile(path: url.path)?.pictures else { return nil }
        let cover = pictures.first { $0.pictureType == .frontCover } ?? pictures.first
        return cover.flatMap { thumbnail($0.data) }
    }

    static func thumbnail(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 160,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    static func validate(_ edits: [TagFileEdit]) throws {
        guard !edits.isEmpty, Set(edits.map(\.id)).count == edits.count else {
            throw TagEditorError.message("The selection is empty or contains the same file more than once.")
        }
        for edit in edits {
            for change in edit.changes {
                guard change.before == edit.original.values(change.field),
                      !change.after.contains(where: { $0.contains("\0") }) else {
                    throw TagEditorError.message("Invalid value for \(change.field.title).")
                }
                if [.track, .disc].contains(change.field), let text = change.after.first {
                    let parts = text.split(separator: "/", omittingEmptySubsequences: false)
                    guard (1...2).contains(parts.count), parts.allSatisfy({ UInt32($0) != nil }) else {
                        throw TagEditorError.message("Use a number or number/total for \(change.field.title).")
                    }
                }
            }
            if let image = edit.artwork?.data, thumbnail(image) == nil {
                throw TagEditorError.message("The selected cover is not a readable image.")
            }
        }
    }

    // Called only for a private working copy. The source file is replaced after
    // every file in the operation has passed validation and has a durable backup.
    @discardableResult
    static func write(_ edit: TagFileEdit, to workingCopy: URL) throws -> TagFileSnapshot {
        let originalPictures = try save(edit, to: workingCopy)
        let result = try read(workingCopy)
        for change in edit.changes where result.values(change.field) != change.after {
            throw TagEditorError.message("\(change.field.title) could not be stored exactly as shown for \(edit.original.title). No source files were changed.")
        }
        let allKeys = Set(edit.original.properties.keys).union(result.properties.keys)
        for key in allKeys where !edit.changes.contains(where: { $0.field.rawValue == key }) {
            guard result.properties[key] == edit.original.properties[key] else {
                throw TagEditorError.message("Saving would alter another tag in \(edit.original.title). No source files were changed.")
            }
        }
        let savedPictures = AudioFile(path: workingCopy.path)?.pictures
        if let artwork = edit.artwork {
            let expectedData = artwork.data.map { [$0] } ?? []
            guard savedPictures?.map(\.data) == expectedData else { throw TagEditorError.message("Artwork verification failed.") }
        } else if savedPictures != originalPictures {
            throw TagEditorError.message("Saving would change existing artwork. No source files were changed.")
        }
        return result
    }

    // Release TagLib's file handle before reopening the copy for verification.
    // MP4 writes can remain buffered until the writer is destroyed.
    private static func save(_ edit: TagFileEdit, to workingCopy: URL) throws -> [TagLibSwift.Picture] {
        if let padded = try paddedLegacyCopy(workingCopy, in: workingCopy.deletingLastPathComponent()) {
            defer { try? FileManager.default.removeItem(at: padded) }
            _ = try FileManager.default.replaceItemAt(workingCopy, withItemAt: padded)
        }
        guard let file = AudioFile(path: workingCopy.path), file.isValid else {
            throw TagEditorError.message("Could not read \(edit.original.url.lastPathComponent).")
        }
        var properties = file.properties
        let originalPictures = file.pictures
        for change in edit.changes {
            properties[change.field.rawValue] = change.after.isEmpty ? nil : change.after
        }
        let rejected = file.setProperties(properties)
        guard rejected.isEmpty else {
            throw TagEditorError.message("\(edit.original.url.lastPathComponent) cannot store: \(rejected.keys.sorted().joined(separator: ", ")).")
        }
        if let artwork = edit.artwork {
            let pictures = artwork.data.map {
                [TagLibSwift.Picture(data: $0, mimeType: artwork.mimeType, description: "", pictureType: .frontCover)]
            } ?? []
            guard file.setPictures(pictures) else { throw TagEditorError.message("This file format cannot store the selected artwork change.") }
        }
        try file.save()
        return originalPictures
    }

    static func digest(_ url: URL, checkingCancellation: Bool = true) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            if checkingCancellation { try Task.checkCancellation() }
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension Notification.Name {
    static let musicTrackMetadataDidChange = Notification.Name("musicTrackMetadataDidChange")
}
#endif
