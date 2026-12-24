#if os(macOS)
import SwiftUI

struct TagToolOptionsView: View {
    let tool: TagBatchTool
    @Binding var cleanup: TagCleanup
    @Binding var replacement: TagReplacement
    @Binding var numbering: TagNumbering
    @Binding var filename: TagFilenameImport
    let example: URL?

    var body: some View {
        Form {
            switch tool {
            case .cleanup: cleanupOptions
            case .replace: replaceOptions
            case .number: numberOptions
            case .filename: filenameOptions
            case .manual: EmptyView()
            }
            Text("Review Changes uses only the current tool. Nothing is written until you confirm.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var cleanupOptions: some View {
        Section("Existing tags") {
            Toggle("Trim leading and trailing whitespace", isOn: $cleanup.trim)
            Text("Trims each tag value and removes blank entries. Internal spaces and line breaks stay intact.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Remove repeated artists, album artists, composers and genres", isOn: $cleanup.removeDuplicates)
            Text("Keeps the first occurrence of each exact value, in order.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Fill missing tags") {
            Toggle("Use the filename without its extension for missing titles", isOn: $cleanup.fillTitle)
            Toggle("Copy track artists to missing album artists", isOn: $cleanup.fillAlbumArtist)
            Text("For compilations, check whether a shared album artist would be more appropriate.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var replaceOptions: some View {
        Section("Replace all matches") {
            TextField("Find", text: $replacement.find)
            TextField("Replace with", text: $replacement.replacement, prompt: Text("Leave empty to remove matches"))
            HStack(spacing: 24) {
                Toggle("Match case", isOn: $replacement.matchCase)
                Toggle("Regular expression", isOn: $replacement.regex)
            }
            if replacement.regex {
                Text("Use capture groups such as (.+), (.+) and replace with $2 $1. Escape a literal dollar sign with \\$.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        Section {
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)]) {
                ForEach(TagField.allCases) { field in
                    Toggle(field.title, isOn: Binding(
                        get: { replacement.fields.contains(field) },
                        set: { enabled in
                            if enabled { replacement.fields.insert(field) }
                            else { replacement.fields.remove(field) }
                        }
                    ))
                }
            }
        } header: {
            HStack {
                Text("Fields")
                Spacer()
                Button("All") { replacement.fields = Set(TagField.allCases) }
                Button("None") { replacement.fields.removeAll() }
            }.buttonStyle(.link)
        }
        Text("Each value is searched separately. Removing an entire value leaves other credits intact.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var numberOptions: some View {
        Section("Track numbers") {
            Picker("Order", selection: $numbering.order) {
                ForEach(TagNumbering.Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Grouping", selection: $numbering.group) {
                ForEach(TagNumbering.Group.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            TextField("First track", text: $numbering.start)
            if numbering.group == .discs {
                TextField("First disc", text: $numbering.firstDisc)
                Text("Each selected folder becomes a disc in natural path order. Track numbers restart in each folder.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Totals", selection: $numbering.totals) {
                ForEach(TagNumbering.Totals.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
        }
        Section("Before numbering") {
            Text("Only the chosen files count toward the sequence. Select a complete album to set its totals. Tracks outside the selection keep their existing numbers.")
            if numbering.group != .discs {
                Text("Disc tags stay unchanged. Choose “One album, one disc per folder” to assign them.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var filenameOptions: some View {
        Section("Read tags from filenames") {
            if let example { LabeledContent("First file", value: example.lastPathComponent) }
            HStack {
                TextField("Pattern", text: $filename.pattern).monospaced()
                Menu("Presets") {
                    ForEach(TagFilenameImport.presets, id: \.self) { preset in
                        Button(preset) { filename.pattern = preset }
                    }
                }.fixedSize()
            }
            if let example {
                Text((try? filename.sample(example)) ?? "Check the pattern and field names.")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Toggle("Fill missing tags only", isOn: $filename.onlyMissing)
            if !filename.onlyMissing {
                Text("Matching fields will replace existing values, including multiple credits.").foregroundStyle(.orange)
            }
        }
        Section("Pattern guide") {
            Text("For 01 - Artist - Song.mp3 use {track} - {artist} - {title}. Match the separators exactly and leave out the extension.")
            Text(TagFilenameImport.tokens.keys.sorted().map { "{\($0)}" }.joined(separator: "  "))
                .monospaced().textSelection(.enabled)
            Text("Nonmatching names are skipped. Files stay in place with their original names.")
                .foregroundStyle(.secondary)
        }
    }
}
#endif
