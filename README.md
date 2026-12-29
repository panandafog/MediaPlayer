# Trackfold

Cross-platform SwiftUI music player for iOS and macOS. Choose **Music Source** in the toolbar to browse Apple Music (MusicKit) or a Sonora FLAC library. The app remembers the last source.

## Sonora

[Sonora in Trackfold (in Russian)](Docs/Sonora.md) walks through the offline demo, Clavis ID sign-in, local playback and the Raspberry Pi remote.

- Choose **Sonora → Try Offline Demo** to browse the bundled *Tide* sample and try a simulated Raspberry Pi. This session uses in-memory data. **Leave Demo** discards it.
- For a real library at **music.mlnn.me**, use **Sign in with Clavis ID**. SonoraKit handles sign-in and stores the session in Keychain. The callback scheme is `me.mlnn.music`. Avoid installing the standalone SonoraDemo app alongside Trackfold because it registers the same scheme.
- Tap a track to play FLAC on this device. Search covers titles, artists, albums and folders. Quick Search uses the selected source. Browsing another source keeps the current track playing. Starting a different source switches local playback. The queues are separate and only Apple Music playback is restored across launches.
- Open **Raspberry Pi** to check playback and control the remote queue. Use a track’s menu to send a track or a visible list of up to 300 tracks. Replacing the Pi queue requires confirmation. If the queue changes, review its current state before trying again.

The local Swift package in `Vendor/SonoraKit` includes the SDK, demo resources, API notes, test suite and the example model used by its tests. The standalone example app is omitted. Run `swift test --package-path Vendor/SonoraKit` for the SDK tests. The app’s offline integration tests are in `MediaPlayerTests/SonoraIntegrationTests.swift`.

## Playback controls

On macOS, use **Playback → Mini Player** for a floating window or click the waveform in the menu bar. Both show the current artwork, favorite status, playback controls and scrubber. Hide the menu bar icon in **Settings → Show Player in Menu Bar**. The shortcuts below work when Trackfold is active.

| Shortcut | Action |
| --- | --- |
| ⌘K | Quick Search |
| ⇧⌘M | Open Mini Player |
| ⇧⌘P | Play or pause |
| ⌥⌘← / ⌥⌘→ | Previous or next track |
| ⌥⌘S | Toggle shuffle |
| ⌘L | Show Current Song |
| ⌘[ / ⌘] | Back or forward |

- **Quick Search** is also in Library Options on iOS and macOS. It opens separately from the current library search. An empty query shows recent songs or the beginning of the sorted library. Type to see up to 50 matches, then tap a song or use ↑, ↓ and Return. Escape cancels. Playback uses the full sorted Songs queue.
- **Show Current Song** in Library Options opens Songs, clears the search and highlights the playing track. Back and Forward remember library sections, search text and detail pages.
- Use **Select** in a song list to mark individual occurrences. **Actions** queues them in visible order with Play Next or Play Last, or adds or removes favorites in one operation. On Mac, Command-click starts a selection and Shift-click extends it. **Done** exits selection mode.
- Choose **Sleep Timer** in the listening mode menu for 5, 15, 30, 45, 60 or 90 minutes. Reopen it to see the pause time or cancel. The timer follows playback across track changes and lasts for the current app session.

## Library and search

- Open **Library Options** to choose a section. In Songs, Artists and Albums, combine words from the same track's title, artist, album, genre or release year in any order. For example, `blue 2021 jazz` matches all three terms across fields. Search ignores case, diacritics and character width. When you narrow a Songs query, Trackfold filters the last matching rows. Changing the sort order, expanding a query or refreshing changed metadata starts a fresh search. Genre, year and playlist lists search their own names.
- Use the song context menu to add or remove a **Favorite**. Pin artists and albums from their context menus to keep them at the top. Favorites, pins, recent playback in Trackfold and smart playlists are stored on this device. These actions leave Apple Music untouched.
- **Recently Added** lists up to 100 tracks with a MusicKit library addition date. **Recently Played** combines available MusicKit play dates with playback starts in Trackfold and keeps up to 100 distinct songs. Paused restoration does not add a play.
- **Genres** includes each track once per distinct genre. **Years** groups by release year. Missing values appear in Unknown Genre or Unknown Year.
- In **Smart Playlists**, choose **New Smart Playlist** and enter a name. All filled rules must match. Genre is an exact folded name, years are inclusive, and minimum plays uses MusicKit's play count (missing counts are treated as zero). The editor previews the number of matches. Edit rules from a playlist or use the context menu to delete it.
- **Refresh Library** reads the paginated MusicKit library to detect additions, edits and removals. The in-memory index reuses unchanged song records and rebuilds affected albums and artist credits. Changing artist grouping rebuilds the index. Playing from a Songs search keeps the full sorted library as the queue. Other collections play their visible songs.

### Library benchmark

Run the optional Swift Testing benchmark on macOS from the project directory.

```sh
TEST_RUNNER_TRACKFOLD_LIBRARY_BENCHMARK=1 xcodebuild \
  -project MediaPlayer.xcodeproj -scheme MediaPlayer -configuration Debug \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:MediaPlayerTests/LibraryIndexTests test
```

The test attaches three JSON reports named `library-*.json` to the Xcode test result. It decodes synthetic MusicKit song metadata for 10,000, 50,000 and 100,000 tracks. Timings cover index construction, nine independent searches in Songs, one refinement from `123` to `1234` and a refresh with one modified track. They exclude fixture decoding, access to the user's library, typing delay and UI rendering.

## Playback queue

- Use **Play Next** or **Play Last** from a track, album, artist or playlist context menu. A group keeps its order. With an empty queue, either action starts playback.
- In **Playing Next**, select a particular occurrence to play it, drag upcoming tracks to reorder them or use **Remove from Queue**. On iOS you can also use **Edit** or swipe to remove.
- **Shuffle** and **Repeat** work independently. Starting a collection with Shuffle enabled includes the entire collection, beginning with your selection. Changing Shuffle during playback changes only upcoming tracks.
- Trackfold saves the full queue and shuffle order in Application Support and checkpoints the current position separately. When reopening the app, missing library items are skipped. The **Start Playback on Launch from Last Position** preference controls automatic playback.

## macOS tag editor

Open **Tag Editor** from the library toolbar, the File menu (Shift–Command–E), or an artist, album or track's Edit button. The editor reads and writes local audio files directly with TagLib; it does not automate the Music app.

- On first launch it looks for the Music media folder and standard music directories. If none is accessible and contains audio, it asks for a folder. The current directory is always visible, changeable and saved with a security-scoped bookmark.
- **Music Library Files** uses iTunesLibrary's exact local file URLs and includes only files inside the chosen folder. Cloud-only, protected and out-of-folder tracks are excluded. **All Audio Files in Folder** recursively scans the directory without querying the music library.
- Browse tracks, artists and albums, search by tags or path, and select multiple tracks using the standard macOS list selection. Edit an entire album or artist from its context menu. Only explicitly enabled fields change; empty enabled values clear a tag. Multi-value artist, album-artist, composer and genre tags use one value per line. Artist-group renaming preserves other credited artists.
- Basic checks run after each scan: missing embedded artwork, missing title/artist/album, missing track numbers, whitespace, inconsistent album artists and possible duplicates with matching tags and similar durations. **Find Problems** additionally hashes same-sized files to find byte-identical copies. Candidates are not proof of identical recordings. No music files are deleted automatically.
- Every edit, including a cover replacement/removal, shows a per-file before/after preview and requires a separate confirmation. The whole batch is prepared and validated on private copies before any source file is replaced. Unsupported or lossy tag conversions stop the operation.
- **History** previews and confirms restoring the exact original file bytes. Backups and an operation journal survive app restarts; interrupted writes can be recovered there. Undo refuses to overwrite later edits, so undo overlapping operations newest-first. Full-file backups use disk space and are retained while the operation is applied; successful Undo removes its private backups. Keep independent backups of important music as well.

The regular player's MusicKit catalog may cache old metadata after a file edit; the tag editor itself refreshes directly from disk. Embedded-cover checks intentionally ignore artwork cached only in Music.

Search removes hidden tracks from the selection. Clearing the search does not reselect them. If a save or restore fails, the review window stays open and shows the error. History lists readable edits even when another journal is damaged and shows where the affected backup folders are kept.

Tag-editor regression coverage is in `MediaPlayerTests/TagEditorTests.swift`, including pure batch planning, issue detection, byte-exact Undo and refusal to overwrite externally modified files.

The first scan reads every track to compute SHA-256. **Refresh** checks folder membership again and reuses metadata and hashes for unchanged local files during the current session. Use **Refresh → Rescan All Files** to bypass the cache. Network paths and files with unreliable change timestamps take the full read path. Cover thumbnails load on demand. See the [scale tests and benchmarks](Docs/TagEditorFixtures.md#large-libraries) for measurements and commands.

The editor verifies file bytes separately before writing. A changed file invalidates the edit even if its tags, size and modification date are unchanged. The editor checks available space by volume before preparing copies, again before replacing files and before Undo. These checks are estimates. Other processes can still consume disk space during a write.

The [synthetic test library](Docs/TagEditorFixtures.md) contains 60 files covering MP3, FLAC, AAC, ALAC, WAV, AIFF, Vorbis, Opus, WavPack, True Audio, WMA and damaged input. Tests use disposable copies to check mixed-format edits, artwork changes, audio preservation, recovery and byte-exact Undo. Scale tests scan 1,000 files on disk and analyze 10,000 tracks in memory. CI also runs an independent Mutagen check on the saved files exported from the Xcode test results. The app and Swift tests require no Python environment.

### Batch tools

Select tracks and open **Edit Selected…** or use **Edit All Shown…**. Choose
one tool in the sheet. **Review Changes…** previews only the active tool.
**Back** retains your options. Confirm **Apply Changes…** to write the files.
Each confirmed batch appears as one operation in **History**.

| Tool | How it works |
| --- | --- |
| Tags & Art | Set or clear specific fields, rename an artist in credits and replace or remove artwork. |
| Clean Up | Trims outer whitespace and removes blank entries by default. Optionally remove exact repeated credits and genres, fill a missing title from the filename or copy track artists to a missing album artist. |
| Find & Replace | Choose fields and replace every match in each value separately. Case matching and regular expressions are optional. An empty replacement removes the matches. |
| Numbering | Sort by natural path order or follow the displayed list. Number continuously, restart by album and disc or folder, or treat folders as discs of a single album. |
| From Filename | Extract tags from the filename without its extension. Existing tags are protected by default. The review lists filenames that did not match. Files keep their names and locations. |

For regular expressions, `^(.+), (.+)$` with replacement `$2 $1` turns
`Family, Given` into `Given Family`. Use `\$` for a literal dollar sign in a
regex replacement. Plain text mode treats punctuation and dollar signs literally.

For numbering, select the whole album when setting totals. Only selected files
participate. The default keeps existing totals and rejects an assigned number
above its total. To number two three-track folders as discs, choose **One album,
one disc per folder** and **Use last assigned number**. With both starting
numbers set to 1, each folder gets tracks `1/3` through `3/3` and its own disc
number, `1/2` or `2/2`.

For `07 - Artist - Song.mp3`, use `{track} - {artist} - {title}`. Supported
fields are `{title}`, `{artist}`, `{album}`, `{albumArtist}`, `{composer}`,
`{genre}`, `{date}`, `{track}` and `{disc}`. Each field can appear once.
Separators match literally from left to right. Numeric fields must be positive
integers. A missing or invalid part skips the entire file.

## Tests

Run the full macOS suite, including UI tests, with a dedicated build directory and local ad-hoc signing for the UI runner:

```sh
xcodebuild -project MediaPlayer.xcodeproj -scheme MediaPlayer \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath /tmp/TrackfoldMacOSTests \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- \
  CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= test
```

GitHub Actions builds Debug, checks unsigned Release archives and runs unit tests for iOS and macOS. See [CI and releases](Docs/Release.md) for local commands, the nightly library benchmark, GitHub Releases and [TestFlight delivery](Docs/Release.md#deliver-to-testflight). The [fixture guide](Docs/TagEditorFixtures.md) covers the tag-editor suites.
