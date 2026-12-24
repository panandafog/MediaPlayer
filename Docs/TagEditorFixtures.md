# Tag editor test library

`MediaPlayerTests/Fixtures/TagEditor` contains 60 synthetic files (56
readable tracks and four damaged inputs), two PNG covers, a hand-authored
`manifest.json`, and generated SHA-256 checksums. The library occupies about
1.2 MB on disk. The audio consists of quiet test tones, mostly one second
long, with one five-second version for duplicate detection. No Music account,
commercial recordings, or external artwork are used.

## Cases

| Folder | Purpose |
| --- | --- |
| Signal Garden | One album across MP3/ID3v2.3, FLAC and AAC/M4A; track/disc totals; comments and a custom tag |
| Lossless | ALAC/M4A, distinct from AAC in the same container |
| Formats | AIFF, AAC/M4B, ALAC/MP4 with a bitrate atom, Vorbis, Opus, WavPack, True Audio and WMA, transcoded from the bare WAV |
| Credits | Structured multi-value artists/composers/genres in FLAC; combined `feat.` credits in MP3/ID3v2.4; front and back artwork |
| Unicode | Cyrillic tags and filename, emoji, accented Latin and Chinese characters, multiline comment |
| Problems | Bare WAV, whitespace, missing tags/numbers, inconsistent album artists in a compilation |
| Duplicates | Two byte-identical MP3s, a different tone with matching tags and duration, and a longer version |
| Legacy | ID3v1.1, unpadded ID3v2.2 ending in a short track-number frame, UTF-16 and UTF-8 |
| Metadata | ReplayGain, MusicBrainz IDs, ISRC, rating, lyrics, custom fields and MP3 front/back picture roles |
| Multi Disc, Editions, Sampler | Two nested discs, distinct editions of the same title, compilation credits and multiple genres |
| Scripts, Names, Sparse | Arabic, Hebrew, Japanese, combining accents, overlapping artist names, individually omitted fields |
| Broken | Text masquerading as MP3 and truncated MP4, FLAC and Ogg streams |

The manifest specifies exact expected PropertyMaps, artwork counts, durations,
individual problems and grouped problems. These expectations are authored
independently of the production reader. The generator uses Mutagen and writes
the two oldest ID3 variants directly. The expected tags and issues come from the manifest.

## Automated checks

Xcode copies the entire `Fixtures` directory into the unit-test bundle, preserving
subdirectories. Each test copies the bundled library to its own UUID-named temporary
directory and uses its own history directory. Tests never edit bundled originals
or the user's music/settings/history. They run in the existing macOS unit-test CI job.

`TagEditorFixtureTests` checks:

- Recursive scan against the complete manifest, including unreadable files,
  possible duplicates, identical copies and distinct longer versions.
- Mixed-format batch editing and exact preservation of untouched tags and artwork.
  AVFoundation verifies decoded PCM samples for MP3, FLAC, WAV, AIFF and MP4-family
  files. For Vorbis and Opus the test reassembles packets and excludes only the
  comment packet. For WavPack, TTA and WMA it compares the encoded audio regions
  of these specific fixtures. The test helpers assume single-stream files.
- Reopening history and Undo with SHA-256 verification of every original fixture.
- Replacing/removing artwork, including a two-picture FLAC, and undoing both operations.
- Filtering by explicitly registered library URLs, excluding out-of-folder and
  unavailable items without consulting iTunesLibrary.
- Search and navigation with a live editor model, including a duplicate group
  narrowed to one visible file, and write errors returned to the calling sheet.
- All ten editable fields in one batch, long Unicode comments, guest artist
  renaming in MP3 and FLAC, invalid edits and overlapping Undo operations.
- Hidden files, symlinks, alternate extensions, uppercase filenames, a truncated
  MP4, repeated library URLs and a file changed before duplicate analysis.
- Clean Up, Find & Replace, Numbering and From Filename on nine files. The
  test checks preview isolation, audio and artwork preservation, an unmatched
  filename, four history entries and exact restoration after reopening history.

`TagBatchToolsTests` checks literal and regex replacements, separate credits,
invalid input, sequence ordering, protected fields, filename patterns and
planning edits for 10,000 files.

`TagEditorRecoveryTests` uses temporary copies of the Signal Garden and Duplicates tracks.
It injects disk-full errors during backup, replacement and rollback, then reopens
history to verify recovery. Other cases cover cancellation, external writes,
truncated restore copies, damaged journals and backups, and a partially applied
batch reconstructed on disk. The suite also exercises a read-only track and a
same-size external audio replacement with unchanged tags, both with and without
a modification date change. Injected disk probes simulate shared and separate
volumes, space lost during preparation and an Undo that must wait for more space.
The suite also reopens older journals without snapshot hashes. No test fills
the disk or kills the host application.

`TagEditorScaleTests` creates 1,000 temporary MP3 files in 20 folders, checks
one candidate group against two distinct groups of 500 byte-identical copies,
and verifies progress and cancellation. A separate in-memory case analyzes
10,000 snapshots and prepares 9,800 edits. These tests check results without
imposing machine-specific timing thresholds.

`TagEditorCacheTests` covers file moves, additions, deletion, changes with the
same size and modification date, cancellation, library filtering, unreadable
files that become readable, forced rescans and cover previews across Undo.

Run from the repository root. Keep the result bundle for the optional local
Mutagen check below.

```sh
run=$(mktemp -d /tmp/trackfold-test.XXXXXX)
xcodebuild -project MediaPlayer.xcodeproj -scheme MediaPlayer \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -resultBundlePath "$run/TrackfoldTests.xcresult" \
  -only-testing:MediaPlayerTests/TagEditorTests \
  -only-testing:MediaPlayerTests/TagBatchToolsTests \
  -only-testing:MediaPlayerTests/TagEditorFixtureTests \
  -only-testing:MediaPlayerTests/TagEditorRecoveryTests \
  -only-testing:MediaPlayerTests/TagEditorCacheTests \
  -only-testing:MediaPlayerTests/TagEditorScaleTests test
```

No Python dependencies or audio encoding tools are needed to run the Swift tests.

## Independent verification

The macOS CI job runs this check after the unit tests. To reproduce it locally,
use the same shell and result bundle as above.

```sh
python3 -m venv "$run/env"
"$run/env/bin/python" -m pip install -r Scripts/tag-editor-fixtures-requirements.txt
xcrun xcresulttool export attachments --path "$run/TrackfoldTests.xcresult" \
  --output-path "$run/attachments" --filter 'trackfold-*'
"$run/env/bin/python" Scripts/verify-tag-editor.py "$run/attachments"
```

The Swift tests attach the actual bytes after editing and before Undo. Mutagen
independently reads the 56 originals and 96 saved results covering batch edits,
all ten editable fields, the four batch tools, cover replacement and removal. It checks all
expected text values, embedded image bytes and front/back roles. A missing
attachment, missing file or unexpected property fails the check. For MP3s
with ID3v2, Mutagen reads v2 alone so a v1 fallback cannot hide a missing frame.
The four damaged inputs are verified by the scanner and checksum tests.

## Large libraries

Generate a disposable library in a **new** directory with Python 3. The script
reuses the bundled synthetic MP3 audio frames and writes ID3v2.4 metadata and
the bundled PNG cover. It needs no encoder, Mutagen or access to personal music.

```sh
python3 Scripts/generate-tag-editor-library.py \
  --tracks 10000 --albums 500 --duplicates 500 --problems 100 \
  --output /tmp/trackfold-10000
```

Open the generated `Music` folder in the editor. `scale.json` records expected
counts. The total includes the extra copies. Each duplicate is a separate file
paired with one healthy original. Problem tracks have no track number. Defaults
give roughly 20 tracks per album, 5% extra copies and 1% problem tracks.

For automated measurements use the runner below. It creates a temporary
library per size, runs the dedicated Swift test in an unsigned macOS Debug
test host, collects the JSON attachment from Xcode and removes its temporary
library. Allow about 2 GB of free space for the largest set plus Xcode build
products. The benchmark is skipped during ordinary test runs without a library.

```sh
python3 Scripts/benchmark-tag-editor.py --sizes 1000 10000 100000 \
  --report /tmp/trackfold-benchmarks.json
```

The CI job runs `--sizes 1000 --check` separately. It requires at least 99%
cache reuse and a refresh time below the larger of 0.5 s or 60% of the first
scan. The memory budget is 512 MiB plus 0.01 MiB per track. These are generous
regression limits for a local filesystem with high-resolution timestamps.
The runner also validates album counts, issues and byte-identical pairs.

### Local measurements

Single runs on a local Mac with one-second synthetic MP3s. Cold means a new
scan service, with the system filesystem cache left intact. Refresh uses the
same service and unchanged files. Peak RSS includes the whole test host.
Times exclude generation, build, launch and UI rendering. Full-length tracks
require more bytes to hash on the first scan.

| Files | Cold scan | Refresh | Duplicate search | Peak RSS |
| ---: | ---: | ---: | ---: | ---: |
| 1,000 | 1.30 s | 0.032 s | 0.019 s | 154 MiB |
| 10,000 | 6.41 s | 0.143 s | 0.092 s | 252 MiB |
| 100,000 | 98.58 s | 2.926 s | 1.585 s | 481 MiB |

On the same 10,000-file dataset the previous implementation took 17.33 s
to scan, 16.61 s to refresh and 3.01 s for duplicates, with a 208 MiB peak.
Retaining metadata trades some memory for fewer repeated reads.

### Cache lifetime and safety

One completed scan is retained in process memory. Refresh enumerates files
again and checks device, inode, size, modification time and status change time
with nanosecond precision. Only local regular files on the same device as the
root with fine-grained change timestamps are eligible. Errors are retried.
An interrupted scan never publishes partial entries. When membership changes
or a track is reread, the service rebuilds the issue groups and album index.
Restarting the app discards the cache. Cover counts are read during scanning,
while thumbnail decoding is deferred until needed. The thumbnail cache is
limited to 256 entries and 16 MiB of image data.

Every write still hashes the backup, working copy and actual replacement.
Edits, rollback and Undo do not trust filesystem timestamps alone.

## Manual use

Create a disposable copy:

```sh
fixture_copy=$(mktemp -d /tmp/trackfold-tags.XXXXXX)
ditto MediaPlayerTests/Fixtures/TagEditor "$fixture_copy"
printf '%s\n' "$fixture_copy/Music"
```

Open Tag Editor in Trackfold, choose the printed `Music` folder and switch to
**All Audio Files in Folder**. Compare tracks and Problems with the manifest.
Normal manual editing uses the app's regular history and saved folder; the
isolated automated tests use the editor model and file services. Dedicated UI launch
configuration and UI scenarios are future work.

## Regeneration

Regeneration requires Python, ffmpeg on PATH and the pinned Mutagen package.

```sh
python3 -m venv /tmp/trackfold-fixture-env
/tmp/trackfold-fixture-env/bin/pip install -r Scripts/tag-editor-fixtures-requirements.txt
/tmp/trackfold-fixture-env/bin/python Scripts/generate-tag-editor-fixtures.py
```

The generator updates audio, artwork and `checksums.json`; `manifest.json` remains
the source of expected tags/problems. Review binary and checksum changes when
updating fixtures. Codec versions can affect encoded bytes, so committed fixtures
are the canonical inputs, not newly encoded files on every test run.

To rebuild the transcoded, retagged and truncated examples in a separate
library while copying the base files unchanged, use `--reuse-base`. This also works for a
local reproducibility check with the same encoder version.

```sh
/tmp/trackfold-fixture-env/bin/python Scripts/generate-tag-editor-fixtures.py \
  --reuse-base --output /tmp/trackfold-regenerated
diff -qr MediaPlayerTests/Fixtures/TagEditor /tmp/trackfold-regenerated
```
