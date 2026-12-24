#if os(macOS)
import Foundation

nonisolated enum TagBatchTool: String, CaseIterable, Identifiable, Sendable {
    case manual = "Tags & Art"
    case cleanup = "Clean Up"
    case replace = "Find & Replace"
    case number = "Numbering"
    case filename = "From Filename"
    var id: Self { self }
}

nonisolated struct TagBatchPreview: Sendable {
    var edits: [TagFileEdit] = []
    var skippedPaths: [String] = []
}

nonisolated enum TagBatchAction: Sendable {
    case manual([TagField: [String]], TagArtistRename?, TagArtworkEdit?)
    case cleanup(TagCleanup)
    case replace(TagReplacement)
    case number(TagNumbering)
    case filename(TagFilenameImport)

    // Keep sorting, matching and validation off the main actor for large selections.
    @concurrent func review(_ files: [TagFileSnapshot]) async throws -> TagBatchPreview {
        try Task.checkCancellation()
        var result = TagBatchPreview()
        switch self {
        case let .manual(fields, rename, art):
            result.edits = try TagEditPlan.make(files: files, replacements: fields, artistRename: rename, artwork: art)
        case .cleanup(let options):
            for file in files {
                try Task.checkCancellation()
                if let edit = options.edit(file) { result.edits.append(edit) }
            }
        case .replace(let options):
            result.edits = try options.edits(files)
        case .number(let options):
            result.edits = try options.edits(files)
        case .filename(let options):
            result = try options.plan(files)
        }
        guard !result.edits.isEmpty else {
            if !result.skippedPaths.isEmpty {
                throw TagEditorError.message("No changes. \(result.skippedPaths.count) filenames did not match. Check the pattern and whether existing tags are protected.")
            }
            throw TagEditorError.message("No values would change. Check the selected fields and options.")
        }
        try TagFileIO.validate(result.edits)
        return result
    }
}

nonisolated struct TagCleanup: Sendable {
    var trim = true
    var removeDuplicates = false
    var fillTitle = false
    var fillAlbumArtist = false

    func edit(_ file: TagFileSnapshot) -> TagFileEdit? {
        var fields: [TagField: [String]] = [:]
        for field in TagField.allCases {
            var values = file.values(field)
            if trim {
                values = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
            if removeDuplicates && field.supportsMultipleValues {
                var seen = Set<String>()
                values = values.filter { seen.insert($0).inserted }
            }
            fields[field] = values
        }
        if fillTitle && fields[.title, default: []].isBlank {
            let stem = file.url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            if !stem.isEmpty { fields[.title] = [stem] }
        }
        if fillAlbumArtist && fields[.albumArtist, default: []].isBlank,
           let artists = fields[.artist], !artists.isBlank {
            fields[.albumArtist] = artists
        }
        return TagEditPlan.edit(file, values: fields)
    }
}

private extension Array where Element == String {
    nonisolated var isBlank: Bool { allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
}

nonisolated struct TagReplacement: Sendable {
    var find = ""
    var replacement = ""
    var fields: Set<TagField> = [.title]
    var regex = false
    var matchCase = false

    func edits(_ files: [TagFileSnapshot]) throws -> [TagFileEdit] {
        guard !find.isEmpty, !fields.isEmpty else { throw TagEditorError.message("Enter search text and select at least one field.") }
        let expression: NSRegularExpression
        do {
            expression = try NSRegularExpression(pattern: regex ? find : NSRegularExpression.escapedPattern(for: find),
                                                 options: matchCase ? [] : [.caseInsensitive])
        } catch {
            throw TagEditorError.message("Invalid regular expression. Check the search pattern.")
        }
        let template = regex ? replacement : NSRegularExpression.escapedTemplate(for: replacement)
        if regex {
            // Foundation silently expands a nonexistent capture to an empty string.
            var remaining = template[...]
            while let char = remaining.popFirst() {
                if char == "\\" {
                    guard remaining.popFirst() != nil else {
                        throw TagEditorError.message("Escape a trailing backslash in the replacement with \\\\.")
                    }
                } else if char == "$" {
                    let digits = remaining.prefix { $0.isASCII && $0.isNumber }
                    guard let group = Int(digits), group <= expression.numberOfCaptureGroups else {
                        throw TagEditorError.message("Unknown capture group $\(digits). Use \\$ for a literal dollar sign.")
                    }
                    remaining = remaining.dropFirst(digits.count)
                }
            }
        }
        return try files.compactMap { file in
            try Task.checkCancellation()
            var changes: [TagField: [String]] = [:]
            for field in fields {
                changes[field] = file.values(field).compactMap { value in
                    let range = NSRange(value.startIndex..., in: value)
                    let output = expression.stringByReplacingMatches(in: value, range: range, withTemplate: template)
                    // A cleared value must not remove other artists or split their punctuation.
                    return output.isEmpty && !value.isEmpty ? nil : output
                }
            }
            return TagEditPlan.edit(file, values: changes)
        }
    }
}

nonisolated struct TagNumbering: Sendable {
    enum Order: String, CaseIterable, Sendable {
        case path = "Folder and filename"
        case displayed = "Current list order"
    }
    enum Group: String, CaseIterable, Sendable {
        case albumDisc = "Restart per album and disc"
        case selection = "One sequence"
        case folder = "Restart per folder"
        case discs = "One album, one disc per folder"
    }
    enum Totals: String, CaseIterable, Sendable {
        case preserve = "Keep existing totals"
        case write = "Use last assigned number"
        case remove = "Omit totals"
    }
    var order: Order = .path
    var group: Group = .albumDisc
    var start = "1"
    var firstDisc = "1"
    var totals: Totals = .preserve

    func edits(_ files: [TagFileSnapshot]) throws -> [TagFileEdit] {
        let first = try positive(start, field: .track)
        let discStart = group == .discs ? try positive(firstDisc, field: .disc) : 1
        let albumIDs = group == .albumDisc ? TagEditorAnalysis.albumIDs(in: files) : [:]
        let ordered: [TagFileSnapshot]
        if order == .displayed {
            ordered = files
        } else {
            let paths = files.map(\.id)
            ordered = files.indices.sorted { Self.precedes(paths[$0], paths[$1]) }.map { files[$0] }
        }
        let groups = Dictionary(grouping: ordered) { file in
            let folder = file.url.deletingLastPathComponent().path
            switch group {
            case .selection: return ""
            case .folder, .discs: return folder
            case .albumDisc:
                let album = file.text(.album).isEmpty ? folder : albumIDs[file.id] ?? file.albumID
                let disc = Int(file.text(.disc).split(separator: "/").first ?? "") ?? 1
                return album + "\0" + String(disc)
            }
        }
        var edits: [TagFileEdit] = []
        for (index, key) in groups.keys.sorted(by: Self.precedes).enumerated() {
            guard let tracks = groups[key] else { continue }
            for (offset, track) in tracks.enumerated() {
                try Task.checkCancellation()
                var fields: [TagField: [String]] = [
                    .track: [try number(first + offset, last: first + tracks.count - 1, file: track, field: .track)]
                ]
                if group == .discs {
                    fields[.disc] = [try number(discStart + index, last: discStart + groups.count - 1, file: track, field: .disc)]
                }
                if let edit = TagEditPlan.edit(track, values: fields) { edits.append(edit) }
            }
        }
        return edits
    }

    private static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        let comparison = lhs.localizedStandardCompare(rhs)
        return comparison == .orderedSame ? lhs < rhs : comparison == .orderedAscending
    }

    private func positive(_ text: String, field: TagField) throws -> Int {
        guard let n = UInt32(text), n > 0 else { throw TagEditorError.message("Enter a positive starting \(field.title.lowercased()).") }
        return Int(n)
    }

    private func number(_ n: Int, last: Int, file: TagFileSnapshot, field: TagField) throws -> String {
        switch totals {
        case .write: return "\(n)/\(last)"
        case .remove: return String(n)
        case .preserve:
            let parts = file.text(field).split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count > 1 else { return String(n) }
            guard parts.count == 2, let total = UInt32(parts[1]), n <= total else {
                throw TagEditorError.message("The existing total for \(file.url.lastPathComponent) cannot be kept. Choose a different totals option.")
            }
            return "\(n)/\(parts[1])"
        }
    }
}

nonisolated struct TagFilenameImport: Sendable {
    static let presets = ["{track} - {artist} - {title}", "{artist} - {title}", "{track} - {title}",
                          "{track} {title}", "{disc}-{track} {title}", "{title}"]
    static let tokens: [String: TagField] = [
        "track": .track, "disc": .disc, "title": .title, "artist": .artist, "album": .album,
        "albumArtist": .albumArtist, "date": .date, "composer": .composer, "genre": .genre
    ]
    var pattern = presets[0]
    var onlyMissing = true

    func sample(_ url: URL) throws -> String {
        let parser = try Pattern(pattern)
        guard let fields = parser.parse(url.deletingPathExtension().lastPathComponent) else {
            return "This filename will be skipped."
        }
        return parser.fields.compactMap { field in
            fields[field]?.first.map { "\(field.title) = \($0)" }
        }.joined(separator: "   ·   ")
    }

    func plan(_ files: [TagFileSnapshot]) throws -> TagBatchPreview {
        let parser = try Pattern(pattern)
        var result = TagBatchPreview()
        for file in files {
            try Task.checkCancellation()
            let stem = file.url.deletingPathExtension().lastPathComponent
            guard var fields = parser.parse(stem) else {
                result.skippedPaths.append(file.url.path)
                continue
            }
            if onlyMissing { fields = fields.filter { file.values($0.key).isBlank } }
            if let edit = TagEditPlan.edit(file, values: fields) { result.edits.append(edit) }
        }
        return result
    }

    // Treat separators as literal strings. The last field keeps extra separators
    // in the title. Reject the entire filename if any field cannot be parsed.
    private struct Pattern {
        let fields: [TagField]
        let literals: [String]

        init(_ text: String) throws {
            let invalid = TagEditorError.message("Use supported fields in braces with a separator between them. Each field can appear once.")
            let parts = text.components(separatedBy: "{")
            guard parts.count > 1, !parts[0].contains("}"), !text.contains("/") else { throw invalid }
            var fields: [TagField] = []
            var literals = [parts[0]]
            for part in parts.dropFirst() {
                let pair = part.components(separatedBy: "}")
                guard pair.count == 2, let field = tokens[pair[0]], !fields.contains(field),
                      fields.isEmpty || !literals[fields.count].isEmpty else { throw invalid }
                fields.append(field)
                literals.append(pair[1])
            }
            self.fields = fields
            self.literals = literals
        }

        func parse(_ stem: String) -> [TagField: [String]]? {
            guard stem.hasPrefix(literals[0]) else { return nil }
            var rest = stem.dropFirst(literals[0].count)
            var output: [TagField: [String]] = [:]
            for (index, field) in fields.enumerated() {
                let separator = literals[index + 1]
                let part: Substring
                if index + 1 == fields.count {
                    guard rest.hasSuffix(separator) else { return nil }
                    part = rest.dropLast(separator.count)
                } else {
                    guard let range = rest.range(of: separator) else { return nil }
                    part = rest[..<range.lowerBound]
                    rest = rest[range.upperBound...]
                }
                var value = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { return nil }
                if field == .disc || field == .track {
                    guard value.utf8.allSatisfy({ (48...57).contains($0) }),
                          let number = UInt32(value), number > 0 else { return nil }
                    value = String(number)
                }
                output[field] = [value]
            }
            return output
        }
    }
}
#endif
